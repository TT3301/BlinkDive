import BlinkDiveMobileCore
import Foundation
import SwiftUI
import WebKit

/// Controls BlinkDive's built-in `WKWebView` using only public WebKit APIs:
/// inspects visible interactive DOM controls, renders a pre-confirmation highlight ring,
/// and executes user-approved steps.
@MainActor
final class BrowserController: NSObject, ObservableObject {
    @Published var currentURLString: String = "https://example.com"
    @Published var pageTitle: String = "Built-in Browser"
    @Published var isLoading: Bool = false
    @Published var canGoBack: Bool = false
    @Published var elements: [WebElement] = []
    @Published var lastExtractedText: String?

    fileprivate weak var webView: WKWebView?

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

    /// Scans visible interactive controls in the current page and tags them with `data-blinkdive-id`.
    func inspectDOM() async -> [WebElement] {
        guard let webView else { return [] }
        let js = """
        (() => {
          const selectors = 'a[href], button, input, textarea, select, [role="button"], [role="link"], [role="textbox"]';
          const nodes = Array.from(document.querySelectorAll(selectors));
          const results = [];
          let index = 1;
          for (const el of nodes) {
            const rect = el.getBoundingClientRect();
            const style = window.getComputedStyle(el);
            if (rect.width < 8 || rect.height < 8) continue;
            if (style.visibility === 'hidden' || style.display === 'none' || style.opacity === '0') continue;
            if (rect.bottom < 0 || rect.top > window.innerHeight * 1.5) continue;
            const id = 'e' + index++;
            el.setAttribute('data-blinkdive-id', id);
            const rawLabel = (
              el.getAttribute('aria-label') ||
              el.innerText ||
              el.getAttribute('placeholder') ||
              el.getAttribute('title') ||
              el.getAttribute('name') ||
              el.value ||
              ''
            ).replace(/\\s+/g, ' ').trim();
            results.push({
              id,
              tag: el.tagName.toLowerCase(),
              role: el.getAttribute('role') || el.tagName.toLowerCase(),
              label: rawLabel.slice(0, 80),
              inputType: el.tagName.toLowerCase() === 'input' ? (el.getAttribute('type') || 'text') : null,
              href: el.getAttribute('href') || null,
              rect: { x: rect.x, y: rect.y, width: rect.width, height: rect.height }
            });
            if (results.length >= 40) break;
          }
          return JSON.stringify(results);
        })();
        """
        do {
            guard let jsonString = try await webView.evaluateJavaScript(js) as? String,
                  let data = jsonString.data(using: .utf8) else {
                return []
            }
            let decoded = try JSONDecoder().decode([WebElement].self, from: data)
            self.elements = decoded
            return decoded
        } catch {
            return []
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

    func execute(_ step: BrowserAction) async throws -> String {
        guard let webView else {
            throw BrowserPlanError.invalidAction("browser_unavailable")
        }
        switch step {
        case .navigate(let url):
            load(urlString: url)
            try await Task.sleep(nanoseconds: 900_000_000)
            return "Navigated to \(url)"
        case .tap(let id, let label):
            let escaped = escapeJS(id)
            let js = """
            (() => {
              const el = document.querySelector(`[data-blinkdive-id="${\(escaped)}"]`);
              if (!el) return false;
              el.scrollIntoView({ behavior: 'instant', block: 'center' });
              el.focus();
              el.click();
              return true;
            })();
            """
            let ok = (try await webView.evaluateJavaScript(js) as? Bool) ?? false
            guard ok else { throw BrowserPlanError.unknownElement(id) }
            try await Task.sleep(nanoseconds: 450_000_000)
            return "Tapped \"\(label)\""
        case .fill(let id, let label, let text):
            let escapedID = escapeJS(id)
            let escapedText = escapeJS(text)
            let js = """
            (() => {
              const el = document.querySelector(`[data-blinkdive-id="${\(escapedID)}"]`);
              if (!el) return false;
              el.scrollIntoView({ behavior: 'instant', block: 'center' });
              el.focus();
              const proto = Object.getPrototypeOf(el);
              const setter = Object.getOwnPropertyDescriptor(proto, 'value')?.set;
              if (setter) { setter.call(el, \(escapedText)); } else { el.value = \(escapedText); }
              el.dispatchEvent(new Event('input', { bubbles: true }));
              el.dispatchEvent(new Event('change', { bubbles: true }));
              return true;
            })();
            """
            let ok = (try await webView.evaluateJavaScript(js) as? Bool) ?? false
            guard ok else { throw BrowserPlanError.unknownElement(id) }
            try await Task.sleep(nanoseconds: 350_000_000)
            return "Filled \"\(label)\""
        case .scroll(let direction):
            let delta = direction == .down ? 420 : -420
            _ = try await webView.evaluateJavaScript("window.scrollBy({ top: \(delta), behavior: 'smooth' });")
            try await Task.sleep(nanoseconds: 350_000_000)
            return direction == .down ? "Scrolled down" : "Scrolled up"
        case .back:
            webView.goBack()
            try await Task.sleep(nanoseconds: 500_000_000)
            return "Went back"
        case .extractText:
            let js = "(document.body.innerText || '').replace(/\\s+/g, ' ').trim().slice(0, 600);"
            let text = (try await webView.evaluateJavaScript(js) as? String) ?? ""
            lastExtractedText = text
            return text.isEmpty ? "Page has no readable text." : text
        }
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
        Task { _ = await inspectDOM() }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        isLoading = false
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
