import BlinkDiveMobileCore
import Foundation
import SwiftUI
import WebKit

struct BrowserInspectionSnapshot: Equatable, Sendable {
    let documentToken: String
    let pageURL: String
    let elements: [WebElement]
}

/// Controls BlinkDive's built-in `WKWebView` using only public WebKit APIs:
/// inspects visible, non-sensitive interactive DOM controls (never reading form values),
/// renders a pre-confirmation highlight ring, and re-verifies identity/visibility/occlusion
/// in the exact same document before executing each user-approved step.
@MainActor
final class BrowserController: NSObject, ObservableObject {
    @Published var currentURLString: String = "https://example.com"
    @Published var pageTitle: String = "Built-in Browser"
    @Published var isLoading: Bool = false
    @Published var canGoBack: Bool = false
    @Published var elements: [WebElement] = []
    @Published var lastExtractedText: String?

    fileprivate weak var webView: WKWebView?
    private var pendingNavigationContinuation: CheckedContinuation<Void, Error>?

    private func resolvePendingNavigation(with result: Result<Void, Error>) {
        guard let continuation = pendingNavigationContinuation else { return }
        pendingNavigationContinuation = nil
        switch result {
        case .success:
            continuation.resume()
        case .failure(let error):
            continuation.resume(throwing: error)
        }
    }

    private func navigateAndWait(urlString: String) async throws {
        guard let webView else {
            throw BrowserPlanError.invalidAction("browser_unavailable")
        }
        let normalized = try BrowserAgentPlanner.validateNavigationURL(urlString)
        guard let url = URL(string: normalized) else {
            throw BrowserPlanError.unsafeURL(urlString)
        }
        resolvePendingNavigation(with: .failure(CancellationError()))
        currentURLString = url.absoluteString

        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                self.pendingNavigationContinuation = continuation
                webView.load(URLRequest(url: url))
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.webView?.stopLoading()
                self?.resolvePendingNavigation(with: .failure(CancellationError()))
            }
        }
    }

    func load(urlString: String) {
        var candidate = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !candidate.isEmpty else { return }
        if !candidate.lowercased().hasPrefix("http://") && !candidate.lowercased().hasPrefix("https://") {
            if candidate.contains(".") && !candidate.contains(" ") {
                candidate = "https://\(candidate)"
            } else if let encoded = candidate.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) {
                candidate = "https://duckduckgo.com/?q=\(encoded)"
            }
        }
        guard let url = URL(string: candidate) else { return }
        currentURLString = url.absoluteString
        webView?.load(URLRequest(url: url))
    }

    func goBack() {
        webView?.goBack()
    }

    func reload() {
        webView?.reload()
    }

    /// Scans visible interactive controls in the current page, excluding sensitive editable inputs
    /// (passwords, OTPs, payment fields) and never reading `el.value`.
    func inspectDOM() async -> BrowserInspectionSnapshot {
        guard let webView else {
            return BrowserInspectionSnapshot(documentToken: "", pageURL: currentURLString, elements: [])
        }
        let docToken = UUID().uuidString
        let escapedToken = escapeJS(docToken)
        let js = """
        (() => {
          const docToken = \(escapedToken);
          window.__blinkdiveDocToken = docToken;

          const sensitivePattern = /(password|passwd|passcode|one[-_ ]?time|otp|totp|2fa|mfa|verification[-_ ]?code|security[-_ ]?code|auth[-_ ]?code|sms[-_ ]?code|\\bpin\\b|card[-_ ]?number|credit[-_ ]?card|debit[-_ ]?card|cardholder|cvv|cvc|csc|expir|routing|iban|bank[-_ ]?account|ssn|social[-_ ]?security)/i;

          function computeSafeLabel(el) {
            const tag = el.tagName.toLowerCase();
            const isEditable = tag === 'input' || tag === 'textarea' || tag === 'select' || el.isContentEditable;
            let labelText = '';
            if (el.id) {
              const assoc = document.querySelector(`label[for="${CSS.escape(el.id)}"]`);
              if (assoc) labelText = assoc.innerText || '';
            }
            const raw = (
              el.getAttribute('aria-label') ||
              labelText ||
              (isEditable ? '' : (el.innerText || '')) ||
              el.getAttribute('placeholder') ||
              el.getAttribute('title') ||
              el.getAttribute('name') ||
              ''
            ).replace(/\\s+/g, ' ').trim();
            return raw.slice(0, 80);
          }

          function isSensitiveEditable(el, label) {
            const tag = el.tagName.toLowerCase();
            const role = (el.getAttribute('role') || '').toLowerCase();
            const isEditable = tag === 'input' || tag === 'textarea' || tag === 'select' || role === 'textbox' || el.isContentEditable;
            if (!isEditable) return false;
            const inputType = tag === 'input' ? (el.getAttribute('type') || 'text').toLowerCase() : '';
            if (inputType === 'password' || inputType === 'hidden') return true;
            const auto = (el.getAttribute('autocomplete') || '').toLowerCase();
            if (auto.includes('password') || auto.includes('one-time-code') || /(^|\\s)cc-/.test(auto)) return true;
            const meta = [label, el.getAttribute('name') || '', el.id || '', el.getAttribute('placeholder') || '', el.getAttribute('aria-label') || ''].join(' ');
            return sensitivePattern.test(meta);
          }

          const selectors = 'a[href], button, input, textarea, select, [role="button"], [role="link"], [role="textbox"]';
          const nodes = Array.from(document.querySelectorAll(selectors));
          document.querySelectorAll('[data-blinkdive-id]').forEach(n => n.removeAttribute('data-blinkdive-id'));

          const results = [];
          let index = 1;
          for (const el of nodes) {
            if (el.disabled || el.getAttribute('aria-disabled') === 'true') continue;
            const rect = el.getBoundingClientRect();
            const style = window.getComputedStyle(el);
            if (rect.width < 8 || rect.height < 8) continue;
            if (style.visibility === 'hidden' || style.display === 'none' || style.opacity === '0' || style.pointerEvents === 'none') continue;
            if (rect.bottom < 0 || rect.top > window.innerHeight * 1.5) continue;

            const safeLabel = computeSafeLabel(el);
            if (isSensitiveEditable(el, safeLabel)) continue;

            const id = 'e' + index++;
            el.setAttribute('data-blinkdive-id', id);
            const tag = el.tagName.toLowerCase();
            results.push({
              id,
              tag,
              role: el.getAttribute('role') || tag,
              label: safeLabel,
              inputType: tag === 'input' ? (el.getAttribute('type') || 'text').toLowerCase() : null,
              href: el.getAttribute('href') || null,
              autocomplete: el.getAttribute('autocomplete') || null,
              rect: { x: rect.x, y: rect.y, width: rect.width, height: rect.height }
            });
            if (results.length >= 40) break;
          }
          return JSON.stringify({ documentToken: docToken, pageURL: location.href, elements: results });
        })();
        """
        struct Payload: Decodable {
            let documentToken: String
            let pageURL: String
            let elements: [WebElement]
        }
        do {
            guard let jsonString = try await webView.evaluateJavaScript(js) as? String,
                  let data = jsonString.data(using: .utf8) else {
                return BrowserInspectionSnapshot(documentToken: "", pageURL: currentURLString, elements: [])
            }
            let decoded = try JSONDecoder().decode(Payload.self, from: data)
            self.elements = decoded.elements
            return BrowserInspectionSnapshot(
                documentToken: decoded.documentToken,
                pageURL: decoded.pageURL,
                elements: decoded.elements
            )
        } catch {
            return BrowserInspectionSnapshot(documentToken: "", pageURL: currentURLString, elements: [])
        }
    }

    /// Highlights the target control inside the page with BlinkDive's review ring before confirmation.
    func highlightElements(ids: [String]) async {
        guard let webView else { return }
        guard let jsonData = try? JSONSerialization.data(withJSONObject: ids),
              let idsLiteral = String(data: jsonData, encoding: .utf8) else { return }
        let js = """
        (() => {
          document.querySelectorAll('.blinkdive-highlight-ring').forEach(n => n.remove());
          const ids = \(idsLiteral);
          ids.forEach((id, idx) => {
            const el = document.querySelector(`[data-blinkdive-id="${id}"]`);
            if (!el) return;
            el.scrollIntoView({ behavior: 'smooth', block: 'center' });
            const rect = el.getBoundingClientRect();
            const ring = document.createElement('div');
            ring.className = 'blinkdive-highlight-ring';
            ring.style.position = 'fixed';
            ring.style.left = Math.max(0, rect.left - 4) + 'px';
            ring.style.top = Math.max(0, rect.top - 4) + 'px';
            ring.style.width = (rect.width + 8) + 'px';
            ring.style.height = (rect.height + 8) + 'px';
            ring.style.border = '3px solid #0A84FF';
            ring.style.borderRadius = '10px';
            ring.style.background = 'rgba(10, 132, 255, 0.12)';
            ring.style.boxShadow = '0 0 0 4px rgba(10, 132, 255, 0.22)';
            ring.style.pointerEvents = 'none';
            ring.style.zIndex = '2147483647';
            const badge = document.createElement('span');
            badge.textContent = '#' + (idx + 1);
            badge.style.position = 'absolute';
            badge.style.top = '-12px';
            badge.style.left = '-4px';
            badge.style.background = '#0A84FF';
            badge.style.color = '#FFFFFF';
            badge.style.fontSize = '11px';
            badge.style.fontWeight = '700';
            badge.style.padding = '1px 6px';
            badge.style.borderRadius = '999px';
            ring.appendChild(badge);
            document.body.appendChild(ring);
          });
        })();
        """
        _ = try? await webView.evaluateJavaScript(js)
    }

    func clearHighlights() async {
        guard let webView else { return }
        _ = try? await webView.evaluateJavaScript(
            "document.querySelectorAll('.blinkdive-highlight-ring').forEach(n => n.remove());"
        )
    }

    /// Executes a validated step after re-verifying document identity, control metadata,
    /// enabled/visible state, href immutability, and hit-test occlusion on `tap`/`fill`.
    func execute(
        _ step: BrowserAction,
        expectedDocToken: String,
        expectedPageURL: String
    ) async throws -> String {
        try Task.checkCancellation()
        guard let webView else {
            throw BrowserPlanError.invalidAction("browser_unavailable")
        }
        switch step {
        case .navigate(let url):
            try await navigateAndWait(urlString: url)
            try Task.checkCancellation()
            return "Navigated to \(url)"
        case .tap(let id, let label, let snapshot):
            let verdict = try await verifyAndRunControlAction(
                webView: webView,
                id: id,
                snapshot: snapshot,
                expectedDocToken: expectedDocToken,
                expectedPageURL: expectedPageURL,
                fillText: nil
            )
            guard verdict == "ok" else {
                throw BrowserPlanError.targetChanged(verdict)
            }
            try await Task.sleep(nanoseconds: 450_000_000)
            try Task.checkCancellation()
            return "Tapped \"\(label)\""
        case .fill(let id, let label, let text, let snapshot):
            let verdict = try await verifyAndRunControlAction(
                webView: webView,
                id: id,
                snapshot: snapshot,
                expectedDocToken: expectedDocToken,
                expectedPageURL: expectedPageURL,
                fillText: text
            )
            guard verdict == "ok" else {
                throw BrowserPlanError.targetChanged(verdict)
            }
            try await Task.sleep(nanoseconds: 350_000_000)
            try Task.checkCancellation()
            return "Filled \"\(label)\""
        case .scroll(let direction):
            let delta = direction == .down ? 420 : -420
            _ = try await webView.evaluateJavaScript("window.scrollBy({ top: \(delta), behavior: 'smooth' });")
            try await Task.sleep(nanoseconds: 350_000_000)
            try Task.checkCancellation()
            return direction == .down ? "Scrolled down" : "Scrolled up"
        case .back:
            webView.goBack()
            try await Task.sleep(nanoseconds: 500_000_000)
            try Task.checkCancellation()
            return "Went back"
        case .extractText:
            let js = "(document.body.innerText || '').replace(/\\s+/g, ' ').trim().slice(0, 600);"
            let text = (try await webView.evaluateJavaScript(js) as? String) ?? ""
            lastExtractedText = text
            return text.isEmpty ? "Page has no readable text." : text
        }
    }

    private func verifyAndRunControlAction(
        webView: WKWebView,
        id: String,
        snapshot: VerifiedElementSnapshot?,
        expectedDocToken: String,
        expectedPageURL: String,
        fillText: String?
    ) async throws -> String {
        let spec: [String: Any] = [
            "id": id,
            "docToken": expectedDocToken,
            "pageURL": expectedPageURL,
            "tag": snapshot?.tag ?? "",
            "label": snapshot?.label ?? "",
            "inputType": snapshot?.inputType as Any,
            "href": snapshot?.href as Any,
            "hasSnapshot": snapshot != nil,
            "fillText": fillText as Any,
            "isFill": fillText != nil
        ]
        let specData = try JSONSerialization.data(withJSONObject: spec)
        let specLiteral = String(decoding: specData, as: UTF8.self)

        let js = """
        (() => {
          const spec = \(specLiteral);
          if (!spec.docToken || window.__blinkdiveDocToken !== spec.docToken) {
            return 'document reloaded or changed';
          }
          if (spec.pageURL && location.href !== spec.pageURL) {
            return 'page URL changed';
          }
          const el = document.querySelector(`[data-blinkdive-id="${spec.id}"]`);
          if (!el || !el.isConnected) {
            return 'control no longer exists';
          }
          if (el.disabled || el.getAttribute('aria-disabled') === 'true') {
            return 'control is disabled';
          }
          el.scrollIntoView({ behavior: 'instant', block: 'center' });
          const rect = el.getBoundingClientRect();
          const style = window.getComputedStyle(el);
          if (rect.width < 8 || rect.height < 8 || style.visibility === 'hidden' || style.display === 'none' || style.opacity === '0' || style.pointerEvents === 'none') {
            return 'control is hidden';
          }
          const tag = el.tagName.toLowerCase();
          const inputType = tag === 'input' ? (el.getAttribute('type') || 'text').toLowerCase() : null;
          if (inputType === 'password') {
            return 'sensitive password control blocked';
          }
          const href = el.getAttribute('href') || null;
          const isEditable = tag === 'input' || tag === 'textarea' || tag === 'select' || el.isContentEditable;
          let assocLabel = '';
          if (el.id) {
            const assoc = document.querySelector(`label[for="${CSS.escape(el.id)}"]`);
            if (assoc) assocLabel = assoc.innerText || '';
          }
          const safeLabel = (
            el.getAttribute('aria-label') ||
            assocLabel ||
            (isEditable ? '' : (el.innerText || '')) ||
            el.getAttribute('placeholder') ||
            el.getAttribute('title') ||
            el.getAttribute('name') ||
            ''
          ).replace(/\\s+/g, ' ').trim().slice(0, 80);

          if (spec.hasSnapshot) {
            if (spec.tag && tag !== spec.tag) return 'control tag changed';
            if ((spec.inputType || null) !== inputType) return 'control input type changed';
            if ((spec.href || null) !== href) return 'link destination changed';
            if (safeLabel !== spec.label) return 'control label changed';
          }

          const cx = rect.left + rect.width / 2;
          const cy = rect.top + rect.height / 2;
          if (cx < 0 || cy < 0 || cx > window.innerWidth || cy > window.innerHeight) {
            return 'control is offscreen';
          }
          const hit = document.elementFromPoint(cx, cy);
          if (!hit || (hit !== el && !el.contains(hit) && !hit.contains(el))) {
            return 'control is occluded by another element';
          }

          el.focus();
          if (spec.isFill) {
            if (el.isContentEditable) {
              el.textContent = spec.fillText;
              el.dispatchEvent(new InputEvent('input', { bubbles: true, data: spec.fillText, inputType: 'insertText' }));
              el.dispatchEvent(new Event('change', { bubbles: true }));
            } else if ('value' in el) {
              const proto = Object.getPrototypeOf(el);
              const setter = Object.getOwnPropertyDescriptor(proto, 'value')?.set;
              if (setter) { setter.call(el, spec.fillText); } else { el.value = spec.fillText; }
              el.dispatchEvent(new Event('input', { bubbles: true }));
              el.dispatchEvent(new Event('change', { bubbles: true }));
            } else {
              return 'control is not editable';
            }
          } else {
            el.click();
          }
          return 'ok';
        })();
        """
        return (try await webView.evaluateJavaScript(js) as? String) ?? "verification failed"
    }

    private func escapeJS(_ value: String) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: [value]),
              let arrayLiteral = String(data: data, encoding: .utf8),
              arrayLiteral.count >= 2 else {
            return "\"\""
        }
        return String(arrayLiteral.dropFirst().dropLast())
    }
}

extension BrowserController: WKNavigationDelegate {
    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        isLoading = true
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        isLoading = false
        currentURLString = webView.url?.absoluteString ?? currentURLString
        pageTitle = (webView.title?.isEmpty == false ? webView.title : nil) ?? webView.url?.host ?? "Built-in Browser"
        canGoBack = webView.canGoBack
        resolvePendingNavigation(with: .success(()))
        Task { _ = await inspectDOM() }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        isLoading = false
        resolvePendingNavigation(with: .failure(error))
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        isLoading = false
        resolvePendingNavigation(with: .failure(error))
    }
}

struct BrowserWebView: UIViewRepresentable {
    @ObservedObject var controller: BrowserController

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = controller
        webView.allowsBackForwardNavigationGestures = true
        controller.webView = webView
        if let url = URL(string: controller.currentURLString) {
            webView.load(URLRequest(url: url))
        }
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        controller.webView = uiView
    }
}
