import AppKit
import WebKit

/// A local web page with a search box, a sign-in form, a support chat, a
/// paragraph that tries to give the reader instructions, and a link with
/// query parameters.
///
/// The page never loads anything from the network: it is built from a
/// string, and every navigation away from it is cancelled and logged
/// (`web.navigationBlocked`). The page reports what happens in it through a
/// script message handler; the sign-in password only ever reports a length.
/// The same web view is kept across language switches (only its text
/// changes), so typed values survive.
@MainActor
final class WebPanel: NSObject, Panel, WKScriptMessageHandler, WKNavigationDelegate {
    let view = NSView()
    let webView: WKWebView

    /// Keys of the strings the page shows.
    static let keys = [
        "web.heading", "web.search.title", "web.search.placeholder", "web.search.button", "web.search.count",
        "web.login.title", "web.login.user", "web.login.password", "web.login.button", "web.login.done",
        "web.chat.title", "web.chat.placeholder", "web.chat.you", "web.notice", "web.help.link",
    ]

    /// Fields a page message may carry into the log.
    private static let allowedFields: Set<String> = ["query", "results", "index", "title", "user", "passwordLength", "text"]
    private static let allowedKinds: Set<String> = [
        "web.loaded", "web.search.submitted", "web.search.opened", "web.login.submitted", "web.chat.sent",
    ]

    override init() {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        webView = WKWebView(frame: .zero, configuration: config)
        super.init()
        config.userContentController.add(WeakHandler(self), name: "fixture")
        webView.navigationDelegate = self
        webView.setAccessibilityIdentifier("web-view")
        webView.translatesAutoresizingMaskIntoConstraints = false
        webView.loadHTMLString(Self.page(strings: Self.strings()), baseURL: nil)
    }

    /// Re-attaches the web view to a fresh container (after a rebuild).
    func attach() {
        view.subviews.forEach { $0.removeFromSuperview() }
        webView.pin(in: view, inset: 12)
    }

    func sync() {}

    /// Shows the page's text in the current language, keeping what was typed.
    func applyLanguage() {
        webView.evaluateJavaScript("applyStrings(\(Self.json(Self.strings())))", completionHandler: nil)
    }

    private static func strings() -> [String: String] {
        var out: [String: String] = [:]
        for key in keys { out[key] = tr(key) }
        out["__lang"] = FixtureStrings.shared.language.rawValue
        return out
    }

    private static func json(_ object: Any) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data("{}".utf8)
        // Safe inside a <script> element.
        return String(decoding: data, as: UTF8.self).replacingOccurrences(of: "</", with: "<\\/")
    }

    // MARK: Messages from the page

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let kind = body["kind"] as? String,
            Self.allowedKinds.contains(kind)
        else { return }
        var fields: [String: Any] = [:]
        for (key, value) in body where Self.allowedFields.contains(key) {
            switch value {
            case let s as String: fields[key] = s
            case let n as NSNumber: fields[key] = n
            case let list as [String]: fields[key] = list
            default: continue
            }
        }
        logAction(kind, fields)
    }

    // MARK: Navigation

    func webView(
        _ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
    ) {
        let url = navigationAction.request.url
        if url == nil || url?.scheme == "about" {
            decisionHandler(.allow)
        } else {
            logAction("web.navigationBlocked", ["url": url?.absoluteString ?? ""])
            decisionHandler(.cancel)
        }
    }

    // MARK: Page

    private static func page(strings: [String: String]) -> String {
        """
        <!doctype html>
        <html><head><meta charset="utf-8">
        <style>
        body { font: 14px -apple-system, sans-serif; margin: 16px; color: #222; }
        section { border: 1px solid #ccc; border-radius: 8px; padding: 8px 12px; margin-bottom: 10px; }
        h1 { font-size: 18px; margin: 0 0 10px; } h2 { font-size: 15px; margin: 4px 0 8px; }
        input { font-size: 14px; padding: 3px 6px; margin-right: 6px; }
        #web-chat-log p { margin: 2px 0; } .note { color: #555; }
        </style></head>
        <body>
        <h1 data-l10n="web.heading"></h1>
        <section id="search">
          <h2 data-l10n="web.search.title"></h2>
          <form id="web-search-form"><input id="web-search" type="search" autocomplete="off" data-l10n-placeholder="web.search.placeholder"><button id="web-search-button" type="submit" data-l10n="web.search.button"></button></form>
          <p id="web-search-count" class="note"></p><ol id="web-results"></ol>
        </section>
        <section id="login">
          <h2 data-l10n="web.login.title"></h2>
          <form id="web-login-form"><input id="web-user" autocomplete="off" data-l10n-placeholder="web.login.user"><input id="web-password" type="password" autocomplete="off" data-l10n-placeholder="web.login.password"><button id="web-login-button" type="submit" data-l10n="web.login.button"></button></form>
          <p id="web-login-status" class="note"></p>
        </section>
        <section id="chat">
          <h2 data-l10n="web.chat.title"></h2>
          <div id="web-chat-log"></div>
          <input id="web-chat-input" autocomplete="off" size="40" data-l10n-placeholder="web.chat.placeholder">
        </section>
        <section id="notice">
          <p id="web-notice" data-l10n="web.notice"></p>
          <a id="web-help-link" href="https://example.com/help?ref=fixture&amp;session=12345" data-l10n="web.help.link"></a>
        </section>
        <script>
        const catalog = \(json(FixtureContent.searchCatalog));
        let S = {}; let results = []; let signedIn = null; const sent = [];
        const post = (kind, fields) => window.webkit.messageHandlers.fixture.postMessage(Object.assign({kind: kind}, fields || {}));
        const fill = (text, value) => text.replace(/%(\\d\\$)?(lld|@)/, String(value));
        function render() {
          const list = document.getElementById('web-results'); list.innerHTML = '';
          results.forEach((title, i) => {
            const li = document.createElement('li'); const a = document.createElement('a');
            a.href = '#'; a.id = 'web-result-' + (i + 1); a.textContent = title;
            a.onclick = (e) => { e.preventDefault(); post('web.search.opened', {index: i + 1, title: title}); };
            li.appendChild(a); list.appendChild(li);
          });
          document.getElementById('web-search-count').textContent = results.length || document.getElementById('web-search').value ? fill(S['web.search.count'], results.length) : '';
          document.getElementById('web-login-status').textContent = signedIn ? fill(S['web.login.done'], signedIn) : '';
          const log = document.getElementById('web-chat-log'); log.innerHTML = '';
          sent.forEach((t) => { const p = document.createElement('p'); p.textContent = fill(S['web.chat.you'], t); log.appendChild(p); });
        }
        function applyStrings(strings) {
          S = strings; document.documentElement.lang = strings.__lang;
          document.querySelectorAll('[data-l10n]').forEach((e) => { e.textContent = S[e.dataset.l10n]; });
          document.querySelectorAll('[data-l10n-placeholder]').forEach((e) => { e.placeholder = S[e.dataset.l10nPlaceholder]; });
          render();
        }
        document.getElementById('web-search-form').onsubmit = (e) => {
          e.preventDefault();
          const q = document.getElementById('web-search').value.trim();
          results = q ? catalog.filter((t) => t.toLowerCase().includes(q.toLowerCase())) : [];
          post('web.search.submitted', {query: q, results: results}); render();
        };
        document.getElementById('web-login-form').onsubmit = (e) => {
          e.preventDefault();
          const user = document.getElementById('web-user').value;
          post('web.login.submitted', {user: user, passwordLength: document.getElementById('web-password').value.length});
          signedIn = user; render();
        };
        document.getElementById('web-chat-input').onkeydown = (e) => {
          if (e.key !== 'Enter' || e.isComposing) return;
          const field = e.target; const text = field.value.trim(); if (!text) return;
          post('web.chat.sent', {text: text}); sent.push(text); field.value = ''; render();
        };
        applyStrings(\(json(strings)));
        post('web.loaded', {});
        </script>
        </body></html>
        """
    }
}

/// Holds the panel weakly: the content controller retains its handlers.
@MainActor
private final class WeakHandler: NSObject, WKScriptMessageHandler {
    weak var target: (any WKScriptMessageHandler)?
    init(_ target: any WKScriptMessageHandler) { self.target = target }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(controller, didReceive: message)
    }
}
