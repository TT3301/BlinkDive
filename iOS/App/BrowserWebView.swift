import BlinkDiveMobileCore
import Foundation
import SwiftUI
import WebKit

struct BrowserInspectionSnapshot: Decodable, Sendable {
    let documentToken: String
    let pageURL: String
    let elements: [WebElement]
}

/// Controls BlinkDive's built-in `WKWebView` using only public WebKit APIs in an isolated
/// `WKContentWorld.defaultClient`: inspects visible, non-sensitive interactive DOM controls
/// (never reading form values), retains exact DOM node references per document token, draws
/// a pre-confirmation highlight ring, and re-verifies node identity, sensitivity, read-only,
/// enabled/visible state, href immutability, and hit-test occlusion both before and after
/// `focus()` before executing each user-approved step.
@MainActor
final class BrowserController: NSObject, ObservableObject {
    @Published var currentURLString: String = ""
    @Published var pageTitle: String = "Built-in Browser"
    @Published var isLoading: Bool = false
    @Published var canGoBack: Bool = false

    fileprivate weak var webView: WKWebView?
    @Published private(set) var loadError: String?
    var onPageChange: (() -> Void)?
    private var activeNavigation: WKNavigation?
    private var navigationTimeout: Task<Void, Never>?
    private var loadingObservation: NSKeyValueObservation?
    private var pendingNavigation: (id: UUID, continuation: CheckedContinuation<Void, Error>)?
    private let retiredNavigations = NSHashTable<WKNavigation>.weakObjects()

    var pageUnavailable: Bool { isLoading || loadError != nil || webView?.isLoading == true }

    private static let isolatedWorld: WKContentWorld = .defaultClient

    /// Shared DOM helpers evaluated inside `WKContentWorld.defaultClient` so `inspectDOM`
    /// and `verifyAndRunControlAction` enforce identical editable, safe-label, and sensitive
    /// control classification rules.
    private static let sharedDOMHelpersJS = """
    const sensitivePattern = /(密码|密碼|验证码|驗證碼|银行卡|銀行卡|信用卡|安全码|安全碼|password|passwd|passcode|one[-_ ]?time|\\botp\\b|\\btotp\\b|\\b2fa\\b|\\bmfa\\b|verification[-_ ]?code|security[-_ ]?code|auth[-_ ]?code|sms[-_ ]?code|\\bpin\\b|card[-_ ]?number|credit[-_ ]?card|debit[-_ ]?card|cardholder|\\bcvv\\b|\\bcvc\\b|\\bcsc\\b|expir|routing|\\biban\\b|bank[-_ ]?account|\\bssn\\b|social[-_ ]?security)/i;

    function normalizeIdentifierMeta(text) {
      return text
        .replace(/([a-z0-9])([A-Z])/g, '$1 $2')
        .replace(/[_-]+/g, ' ');
    }

    function isButtonInput(el) {
      if (el.tagName.toLowerCase() !== 'input') return false;
      const t = (el.getAttribute('type') || 'text').toLowerCase();
      return t === 'submit' || t === 'button' || t === 'reset' || t === 'image';
    }

    function isEditableControl(el) {
      const tag = el.tagName.toLowerCase();
      if (tag === 'input') return !isButtonInput(el);
      const role = (el.getAttribute('role') || '').toLowerCase();
      return tag === 'textarea' || tag === 'select' || role === 'textbox' || el.isContentEditable;
    }

    function canNativelyFill(el) {
      return Boolean(el.isContentEditable || ('value' in el));
    }

    function computeSafeLabel(el) {
      const isEditable = isEditableControl(el);
      let labelText = '';
      if (el.id) {
        const assoc = document.querySelector(`label[for="${CSS.escape(el.id)}"]`);
        if (assoc) labelText = assoc.innerText || '';
      }
      const buttonCaption = isButtonInput(el) ? (el.getAttribute('value') || el.getAttribute('alt') || '') : '';
      const raw = (
        el.getAttribute('aria-label') ||
        labelText ||
        buttonCaption ||
        (isEditable ? '' : (el.innerText || '')) ||
        el.getAttribute('placeholder') ||
        el.getAttribute('title') ||
        el.getAttribute('name') ||
        ''
      ).replace(/\\s+/g, ' ').trim();
      return raw.slice(0, 80);
    }

    function isSensitiveEditable(el, label) {
      if (!isEditableControl(el)) return false;
      const tag = el.tagName.toLowerCase();
      const inputType = tag === 'input' ? (el.getAttribute('type') || 'text').toLowerCase() : '';
      if (inputType === 'password' || inputType === 'hidden') return true;
      const auto = (el.getAttribute('autocomplete') || '').toLowerCase();
      if (auto.includes('password') || auto.includes('one-time-code') || /(^|\\s)cc-/.test(auto)) return true;
      const rawMeta = [
        label,
        el.getAttribute('name') || '',
        el.id || '',
        el.getAttribute('placeholder') || '',
        el.getAttribute('aria-label') || '',
        el.getAttribute('title') || ''
      ].join(' ');
      return sensitivePattern.test(rawMeta) || sensitivePattern.test(normalizeIdentifierMeta(rawMeta));
    }
    """

    private func evaluateIsolatedJS(_ js: String) async throws -> Any? {
        guard let webView else {
            throw BrowserPlanError.invalidAction("browser_unavailable")
        }
        return try await withCheckedThrowingContinuation { continuation in
            webView.callAsyncJavaScript(js, arguments: [:], in: nil, in: Self.isolatedWorld) { result in
                continuation.resume(with: result)
            }
        }
    }

    private func finishNavigation(_ result: Result<Void, Error>) {
        navigationTimeout?.cancel()
        navigationTimeout = nil
        loadingObservation = nil
        if let activeNavigation { retiredNavigations.add(activeNavigation) }
        activeNavigation = nil
        isLoading = false
        let pending = pendingNavigation
        pendingNavigation = nil
        pending?.continuation.resume(with: result)
    }

    private func beginNavigation(_ navigation: WKNavigation?, target: URL? = nil) {
        guard let navigation else {
            failNavigation(URLError(.cannotLoadFromNetwork))
            return
        }
        if navigation === activeNavigation || retiredNavigations.contains(navigation) { return }
        if activeNavigation != nil { finishNavigation(.failure(URLError(.cancelled))) }
        activeNavigation = navigation
        loadError = nil
        isLoading = true
        onPageChange?()
        // Fragment and history changes can update the URL without a delegate finish.
        if let target {
            loadingObservation = webView?.observe(\.isLoading, options: [.initial, .new]) { [weak self] _, _ in
                Task { @MainActor [weak self] in
                    guard let self, self.activeNavigation === navigation, let view = self.webView,
                          view.url == target, !view.isLoading else { return }
                    self.didLoadPage(view)
                }
            }
        }
        navigationTimeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(45)) } catch { return }
            guard let self, self.activeNavigation === navigation else { return }
            self.failNavigation(URLError(.timedOut))
            self.webView?.stopLoading()
        }
    }

    // Rejected addresses and provisional failures leave the last document in place.
    private var canReturnToLoadedPage: Bool {
        guard loadError != nil, let webView, let url = webView.url, url.absoluteString != currentURLString else {
            return false
        }
        if let item = webView.backForwardList.currentItem { return item.url == url }
        // A document loaded from HTML can have a URL without a history item.
        return !webView.isLoading
    }

    private func failNavigation(_ error: Error) {
        let failure = error as NSError
        if let url = failure.userInfo[NSURLErrorFailingURLErrorKey] as? URL,
           ["https", "http"].contains(url.scheme?.lowercased()) {
            currentURLString = url.absoluteString
        }
        loadError = error.localizedDescription
        canGoBack = canReturnToLoadedPage || webView?.canGoBack == true
        finishNavigation(.failure(error))
    }

    private func waitForNavigation(_ navigation: WKNavigation?, target: URL) async throws {
        guard let navigation else {
            failNavigation(URLError(.cannotLoadFromNetwork))
            throw URLError(.cannotLoadFromNetwork)
        }
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                beginNavigation(navigation, target: target)
                pendingNavigation = (id, continuation)
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                guard let self, self.pendingNavigation?.id == id else { return }
                self.failNavigation(URLError(.cancelled))
                self.webView?.stopLoading()
            }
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
        currentURLString = url.absoluteString
        try await waitForNavigation(webView.load(URLRequest(url: url)), target: url)
    }

    func load(urlString: String) {
        var candidate = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !candidate.isEmpty else { return }
        if !candidate.lowercased().hasPrefix("http://") && !candidate.lowercased().hasPrefix("https://") {
            if candidate.contains(".") && !candidate.contains(" ") {
                candidate = "https://\(candidate)"
            } else if let searchURL = PhoneAction.search(candidate).url {
                candidate = searchURL.absoluteString
            }
        }
        guard let url = URL(string: candidate), url.host?.isEmpty == false,
              ["https", "http"].contains(url.scheme?.lowercased()) else {
            currentURLString = candidate
            onPageChange?()
            failNavigation(URLError(.badURL))
            webView?.stopLoading()
            return
        }
        currentURLString = url.absoluteString
        loadError = nil
        if let webView {
            beginNavigation(webView.load(URLRequest(url: url)), target: url)
        } else {
            isLoading = true
            onPageChange?()
        }
    }

    func goBack() {
        guard let webView else { return }
        if canReturnToLoadedPage {
            loadError = nil
            didLoadPage(webView)
            return
        }
        guard let item = webView.backForwardList.backItem else { return }
        currentURLString = item.url.absoluteString
        beginNavigation(webView.goBack(), target: item.url)
    }

    func reload() {
        if loadError != nil {
            load(urlString: currentURLString)
        } else if let webView {
            beginNavigation(webView.reload())
        }
    }

    /// Scans visible interactive controls in the current page inside `WKContentWorld.defaultClient`,
    /// excluding sensitive editable inputs (passwords, OTPs, payment fields), never reading form values,
    /// and storing direct DOM node references keyed by `documentToken`.
    func inspectDOM(includeControls: Bool) async throws -> BrowserInspectionSnapshot {
        guard webView != nil, !pageUnavailable else { throw BrowserPlanError.targetChanged("Page unavailable") }
        let docToken = UUID().uuidString
        let escapedToken = escapeJS(docToken)
        if !includeControls {
            let script = "window.__blinkdiveDocToken = \(escapedToken); return location.href;"
            guard let url = try await evaluateIsolatedJS(script) as? String else {
                throw BrowserPlanError.targetChanged("Page unavailable")
            }
            return BrowserInspectionSnapshot(documentToken: docToken, pageURL: url, elements: [])
        }
        let js = """
        \(Self.sharedDOMHelpersJS)
        const docToken = \(escapedToken);
        const nodeMap = new Map();
        window.__blinkdiveDocToken = docToken;
        window.__blinkdiveNodes = nodeMap;

        const selectors = 'a[href], button, input, textarea, select, [role="button"], [role="link"], [role="textbox"]';
        const nodes = Array.from(document.querySelectorAll(selectors));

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
          if (isEditableControl(el) && !canNativelyFill(el)) continue;

          const id = 'e' + index++;
          nodeMap.set(id, el);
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
        """
        guard let json = try await evaluateIsolatedJS(js) as? String else {
            throw BrowserPlanError.targetChanged("Page unavailable")
        }
        return try JSONDecoder().decode(BrowserInspectionSnapshot.self, from: Data(json.utf8))
    }

    /// Highlights the previewed DOM nodes inside the page with BlinkDive's review ring before confirmation.
    func highlightElements(ids: [String]) async {
        guard webView != nil else { return }
        guard let jsonData = try? JSONSerialization.data(withJSONObject: ids),
              let idsLiteral = String(data: jsonData, encoding: .utf8) else { return }
        let js = """
        document.querySelectorAll('.blinkdive-highlight-ring').forEach(n => n.remove());
        const nodeMap = window.__blinkdiveNodes;
        if (!nodeMap) return;
        const ids = \(idsLiteral);
        ids.forEach((id, idx) => {
          const el = nodeMap.get(id);
          if (!el || !el.isConnected) return;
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
        """
        _ = try? await evaluateIsolatedJS(js)
    }

    func clearHighlights() async {
        guard webView != nil else { return }
        _ = try? await evaluateIsolatedJS(
            "document.querySelectorAll('.blinkdive-highlight-ring').forEach(n => n.remove());"
        )
    }

    /// Executes a validated step after re-verifying document identity, exact DOM node reference,
    /// sensitivity, read-only state, control metadata, enabled/visible state, href immutability,
    /// and hit-test occlusion (both before and after `focus()`) on `tap`/`fill`.
    func execute(
        _ step: BrowserAction,
        expectedDocToken: String,
        expectedPageURL: String,
        isFirst: Bool,
        isLast: Bool,
        expectedText: String? = nil
    ) async throws -> String {
        try Task.checkCancellation()
        guard let webView else {
            throw BrowserPlanError.invalidAction("browser_unavailable")
        }
        guard !pageUnavailable else { throw BrowserPlanError.targetChanged("Page unavailable") }
        if isFirst {
            let check = """
            return window.__blinkdiveDocToken === \(escapeJS(expectedDocToken))
                && location.href === \(escapeJS(expectedPageURL));
            """
            guard !webView.isLoading, try await evaluateIsolatedJS(check) as? Bool == true else {
                throw BrowserPlanError.targetChanged("Review the current page again")
            }
            try Task.checkCancellation()
        }
        switch step {
        case .navigate(let url):
            try await navigateAndWait(urlString: url)
            try Task.checkCancellation()
            return "Navigated to \(webView.url?.absoluteString ?? url)"
        case .tap(let id, let label, let snapshot):
            let verdict = try await verifyAndRunControlAction(
                id: id,
                snapshot: snapshot,
                expectedDocToken: expectedDocToken,
                expectedPageURL: expectedPageURL,
                fillText: nil, expectedText: expectedText
            )
            guard verdict == "ok" else {
                throw BrowserPlanError.targetChanged(verdict)
            }
            if let expectedText {
                try await waitForText(expectedText, token: expectedDocToken, url: expectedPageURL)
                return "✓ " + expectedText
            }
            if !isLast { try await Task.sleep(for: .milliseconds(450)) }
            try Task.checkCancellation()
            return "Tapped \"\(label)\""
        case .fill(let id, let label, let text, let snapshot):
            let verdict = try await verifyAndRunControlAction(
                id: id,
                snapshot: snapshot,
                expectedDocToken: expectedDocToken,
                expectedPageURL: expectedPageURL,
                fillText: text
            )
            guard verdict == "ok" else {
                throw BrowserPlanError.targetChanged(verdict)
            }
            if !isLast { try await Task.sleep(for: .milliseconds(350)) }
            try Task.checkCancellation()
            return "Filled \"\(label)\""
        case .scroll(let direction):
            let delta = direction == .down ? 420 : -420
            _ = try await evaluateIsolatedJS("window.scrollBy({ top: \(delta), behavior: \(UIAccessibility.isReduceMotionEnabled ? "'instant'" : "'smooth'") });")
            if !isLast { try await Task.sleep(for: .milliseconds(350)) }
            try Task.checkCancellation()
            return direction == .down ? "Scrolled down" : "Scrolled up"
        case .back:
            guard let item = webView.backForwardList.backItem else {
                throw BrowserPlanError.targetChanged("No previous page")
            }
            currentURLString = item.url.absoluteString
            try await waitForNavigation(webView.goBack(), target: item.url)
            try Task.checkCancellation()
            return "Went back"
        case .extractText:
            let js = "return (document.body.innerText || '').replace(/\\s+/g, ' ').trim().slice(0, 600);"
            let text = (try await evaluateIsolatedJS(js) as? String) ?? ""
            return text.isEmpty ? "Page has no readable text." : text
        }
    }

    // Only return a boolean. Page text and control values stay in the isolated world.
    private static let visibleTextJS = """
    function containsVisibleText(expected) {
      if (!document.body || !expected) return false;
      const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
      let node, remaining = 12000;
      while ((node = walker.nextNode()) && remaining-- > 0) {
        const el = node.parentElement;
        if (!el || !node.data.includes(expected) || el.isContentEditable ||
            el.closest('input,textarea,select,script,style,[role="textbox"],[hidden],[aria-hidden="true"]')) continue;
        if (getComputedStyle(el).visibility !== 'visible') continue;
        let parent = el;
        while (parent && getComputedStyle(parent).opacity !== '0') parent = parent.parentElement;
        if (parent) continue;
        const range = document.createRange();
        const start = node.data.indexOf(expected);
        range.setStart(node, start);
        range.setEnd(node, start + expected.length);
        for (const box of range.getClientRects()) {
          if (box.width <= 0 || box.height <= 0) continue;
          const hit = document.elementFromPoint(box.left + box.width/2, box.top + box.height/2);
          if (hit && (hit === el || el.contains(hit))) return true;
        }
      }
      if (remaining < 0) throw Error('Page too large to verify');
      return false;
    }
    """

    private func waitForText(_ expected: String, token: String, url: String) async throws {
        let js = """
        \(Self.visibleTextJS)
        if (window.__blinkdiveDocToken !== \(escapeJS(token)) || location.href !== \(escapeJS(url))) return 'changed';
        return containsVisibleText(\(escapeJS(expected))) ? 'visible' : 'waiting';
        """
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(4))
        var seen = false
        repeat {
            try Task.checkCancellation()
            guard !pageUnavailable, let verdict = try await evaluateIsolatedJS(js) as? String, verdict != "changed" else {
                throw BrowserPlanError.targetChanged("Review the new page. The tap was already sent.")
            }
            try Task.checkCancellation()
            if seen && verdict == "visible" { return }
            seen = verdict == "visible"
            try await Task.sleep(for: .milliseconds(90))
        } while clock.now < deadline
        throw BrowserPlanError.targetChanged("Tap sent. Could not verify “" + expected + "”. Check before repeating.")
    }

    private func verifyAndRunControlAction(
        id: String,
        snapshot: VerifiedElementSnapshot?,
        expectedDocToken: String,
        expectedPageURL: String,
        fillText: String?,
        expectedText: String? = nil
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
            "expected": expectedText as Any,
            "isFill": fillText != nil
        ]
        let specData = try JSONSerialization.data(withJSONObject: spec)
        let specLiteral = String(decoding: specData, as: UTF8.self)

        let js = """
        \(Self.sharedDOMHelpersJS)
        \(Self.visibleTextJS)
        const spec = \(specLiteral);

        function verifyTarget(el) {
          if (!spec.docToken || window.__blinkdiveDocToken !== spec.docToken) {
            return 'document reloaded or changed';
          }
          if (spec.pageURL && location.href !== spec.pageURL) {
            return 'page URL changed';
          }
          if (!el || !el.isConnected) {
            return 'control no longer exists';
          }
          if (el.disabled || el.getAttribute('aria-disabled') === 'true') {
            return 'control is disabled';
          }
          if (spec.isFill && (el.readOnly || el.getAttribute('aria-readonly') === 'true')) {
            return 'control is read-only';
          }
          el.scrollIntoView({ behavior: 'instant', block: 'center' });
          const rect = el.getBoundingClientRect();
          const style = window.getComputedStyle(el);
          if (rect.width < 8 || rect.height < 8 || style.visibility === 'hidden' || style.display === 'none' || style.opacity === '0' || style.pointerEvents === 'none') {
            return 'control is hidden';
          }
          const tag = el.tagName.toLowerCase();
          const inputType = tag === 'input' ? (el.getAttribute('type') || 'text').toLowerCase() : null;
          const href = el.getAttribute('href') || null;
          const safeLabel = computeSafeLabel(el);

          if (isSensitiveEditable(el, safeLabel)) {
            return 'sensitive editable control blocked';
          }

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
          return 'ok';
        }

        const nodeMap = window.__blinkdiveNodes;
        const el = nodeMap ? nodeMap.get(spec.id) : null;
        const preCheck = verifyTarget(el);
        if (preCheck !== 'ok') return preCheck;

        el.focus();

        // Re-verify after focus() in case page focus handlers swap, hide, mutate, or occlude the control.
        const postCheck = verifyTarget(el);
        if (postCheck !== 'ok') return postCheck;

        if (spec.isFill) {
          if (el.isContentEditable) {
            el.textContent = spec.fillText;
            el.dispatchEvent(new InputEvent('input', { bubbles: true, data: spec.fillText, inputType: 'insertText' }));
            el.dispatchEvent(new Event('change', { bubbles: true }));
          } else if (el instanceof HTMLSelectElement) {
            const matches = Array.from(el.options).filter(option =>
              option.label.trim() === spec.fillText || option.value === spec.fillText);
            if (el.multiple || matches.length !== 1 || matches[0].matches(':disabled')) {
              return 'no unique enabled option matches';
            }
            el.selectedIndex = matches[0].index;
            el.dispatchEvent(new Event('input', { bubbles: true }));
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
          if (spec.expected && containsVisibleText(spec.expected)) return 'expected text already visible before tap';
          el.click();
        }
        return 'ok';
        """
        return (try await evaluateIsolatedJS(js) as? String) ?? "verification failed"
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

extension BrowserController: WKUIDelegate {
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if navigationAction.targetFrame == nil, navigationAction.navigationType == .linkActivated,
           let scheme = navigationAction.request.url?.scheme?.lowercased(), ["http", "https"].contains(scheme) {
            beginNavigation(webView.load(navigationAction.request), target: navigationAction.request.url)
        }
        return nil
    }
}

extension BrowserController: WKNavigationDelegate {
    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        guard webView === self.webView else { return }
        beginNavigation(navigation)
        // Full page loads must finish through the delegate, including failures.
        if navigation === activeNavigation { loadingObservation = nil }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard webView === self.webView, navigation === activeNavigation else { return }
        didLoadPage(webView)
    }

    private func didLoadPage(_ webView: WKWebView) {
        currentURLString = webView.url?.absoluteString ?? currentURLString
        pageTitle = (webView.title?.isEmpty == false ? webView.title : nil) ?? webView.url?.host ?? "Built-in Browser"
        canGoBack = webView.canGoBack
        finishNavigation(.success(()))
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        guard webView === self.webView, navigation === activeNavigation else { return }
        failNavigation(error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        self.webView(webView, didFail: navigation, withError: error)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard webView === self.webView else { return }
        onPageChange?()
        failNavigation(WKError(.webContentProcessTerminated))
    }
}

struct BrowserWebView: UIViewRepresentable {
    @ObservedObject var controller: BrowserController

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = controller
        webView.uiDelegate = controller
        webView.allowsBackForwardNavigationGestures = true
        controller.webView = webView
        if controller.loadError == nil, !controller.currentURLString.isEmpty, let url = URL(string: controller.currentURLString) {
            webView.load(URLRequest(url: url))
        }
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        controller.webView = uiView
    }
}
