import AppKit
import SwiftUI
import WebKit

/// Payload sent from the preview page's DOM element picker back to Swift.
struct PickedElement: Sendable, Equatable {
    let url: String
    let tag: String
    let selector: String
    let text: String
    let outerHTML: String
    let width: Int
    let height: Int
    let styles: String

    var chipLabel: String {
        let short = selector.count > 28 ? String(selector.prefix(27)) + "…" : selector
        return "\(short) · \(width)×\(height)"
    }

    /// Structured markdown block attached as a raw `ReplyQuote` chip in the composer.
    var promptContext: String {
        var lines: [String] = [
            "Picked DOM element on \(url):",
            "- Selector: `\(selector)` (`<\(tag)>`, \(width)×\(height)px)",
        ]
        if !text.isEmpty {
            lines.append("- Text: \"\(text)\"")
        }
        if !styles.isEmpty {
            lines.append("- Styles: \(styles)")
        }
        if !outerHTML.isEmpty {
            lines.append("```html\n\(outerHTML)\n```")
        }
        return lines.joined(separator: "\n")
    }
}

/// Viewport-relative bounding box for a clicked element or dragged marquee region.
struct PreviewSelectionRect: Sendable, Equatable {
    let x: Double
    let y: Double
    let width: Double
    let height: Double
    let viewportWidth: Double
    let viewportHeight: Double

    /// Normalized 0...1 rectangle in top-left image/viewport coordinates.
    var normalizedRect: CGRect {
        let vw = max(viewportWidth, 1)
        let vh = max(viewportHeight, 1)
        let nx = min(max(x / vw, 0), 1)
        let ny = min(max(y / vh, 0), 1)
        let nw = min(max(width / vw, 0), 1 - nx)
        let nh = min(max(height / vh, 0), 1 - ny)
        return CGRect(x: nx, y: ny, width: nw, height: nh)
    }
}

/// A live-page selection captured by the unified "Ask for changes" overlay —
/// either a single clicked DOM element or a click-and-drag bounding box across
/// a region of the page.
struct PreviewSelection: Sendable, Equatable {
    enum Mode: String, Sendable, Equatable { case element, region }

    let mode: Mode
    let url: String
    let rect: PreviewSelectionRect
    let elements: [PickedElement]

    var primaryElement: PickedElement? { elements.first }

    var badgeLabel: String {
        if mode == .element, let first = elements.first {
            return first.chipLabel
        }
        let dims = "\(Int(rect.width.rounded()))×\(Int(rect.height.rounded()))"
        if elements.isEmpty {
            return "Region · \(dims)"
        }
        let noun = elements.count == 1 ? "element" : "elements"
        return "Region · \(dims) · \(elements.count) \(noun)"
    }

    var quoteLabel: String {
        if mode == .element, let first = elements.first {
            return first.chipLabel
        }
        return badgeLabel
    }

    /// Structured DOM/CSS + bounding box context delivered alongside the
    /// highlighted live screenshot.
    var promptContext: String {
        if mode == .element, let first = elements.first {
            return first.promptContext
        }
        var lines: [String] = [
            "Selected region on \(url) (\(Int(rect.width.rounded()))×\(Int(rect.height.rounded()))px at x:\(Int(rect.x.rounded())), y:\(Int(rect.y.rounded()))):",
        ]
        if elements.isEmpty {
            lines.append("- Highlighted region marked in the attached screenshot.")
        } else {
            lines.append("Intersecting DOM elements (\(elements.count)):")
            for el in elements.prefix(8) {
                var desc = "- `\(el.selector)` (`<\(el.tag)>`, \(el.width)×\(el.height)px)"
                if !el.text.isEmpty {
                    let snippet = el.text.count > 80 ? String(el.text.prefix(79)) + "…" : el.text
                    desc += " — \"\(snippet)\""
                }
                lines.append(desc)
                if !el.styles.isEmpty {
                    lines.append("  Styles: \(el.styles)")
                }
            }
            if let first = elements.first, !first.outerHTML.isEmpty {
                lines.append("```html\n\(first.outerHTML)\n```")
            }
        }
        return lines.joined(separator: "\n")
    }
}

/// A JavaScript console.error, window error, or unhandled promise rejection
/// captured from the live preview page.
struct PreviewConsoleError: Identifiable, Equatable, Sendable {
    let id: UUID
    let kind: String
    let message: String
    let source: String
    let timestamp: Date

    init(id: UUID = UUID(), kind: String, message: String, source: String = "", timestamp: Date = .now) {
        self.id = id
        self.kind = kind
        self.message = message
        self.source = source
        self.timestamp = timestamp
    }

    static func formatForChat(_ errors: [PreviewConsoleError], url: String) -> String {
        var lines: [String] = ["Browser console errors on \(url.isEmpty ? "preview page" : url):"]
        for err in errors.suffix(15) {
            var line = "- [\(err.kind)] \(err.message)"
            if !err.source.isEmpty {
                line += " (\(err.source))"
            }
            lines.append(line)
        }
        return lines.joined(separator: "\n")
    }
}

enum PreviewViewport: String, CaseIterable, Identifiable {
    case fill, desktop, tablet, mobile

    var id: String { rawValue }
    var title: String {
        switch self {
        case .fill: "Fill"
        case .desktop: "Desktop (1280)"
        case .tablet: "Tablet (768)"
        case .mobile: "Mobile (390)"
        }
    }

    var glyph: VectorGlyph {
        switch self {
        case .fill: .viewportFill
        case .desktop: .viewportDesktop
        case .tablet: .viewportTablet
        case .mobile: .viewportMobile
        }
    }

    var symbol: String {
        switch self {
        case .fill: "macwindow"
        case .desktop: "desktopcomputer"
        case .tablet: "ipad"
        case .mobile: "iphone"
        }
    }

    var fixedWidth: CGFloat? {
        switch self {
        case .fill: nil
        case .desktop: 1280
        case .tablet: 768
        case .mobile: 390
        }
    }
}

/// Keeps one live `WKWebView` controller per session so switching right-panel
/// tabs preserves page state, cookies, scroll position, and HMR sockets.
@MainActor
final class PreviewBrowserRegistry {
    static let shared = PreviewBrowserRegistry()
    private var controllers: [String: PreviewBrowserController] = [:]
    private var order: [String] = []
    private let limit = 16

    func controller(for key: String) -> PreviewBrowserController {
        if let existing = controllers[key] {
            order.removeAll { $0 == key }
            order.append(key)
            return existing
        }
        let created = PreviewBrowserController()
        controllers[key] = created
        order.append(key)
        while order.count > limit, let oldest = order.first {
            order.removeFirst()
            controllers.removeValue(forKey: oldest)?.teardown()
        }
        return created
    }

    func remove(for key: String) {
        order.removeAll { $0 == key }
        controllers.removeValue(forKey: key)?.teardown()
    }
}

/// Breaks the `WKUserContentController` strong reference cycle.
private final class WeakPreviewScriptHandler: NSObject, WKScriptMessageHandler {
    weak var owner: PreviewBrowserController?
    init(owner: PreviewBrowserController) { self.owner = owner }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        MainActor.assumeIsolated {
            owner?.handleScriptMessage(message)
        }
    }
}

@MainActor @Observable
final class PreviewBrowserController: NSObject, WKNavigationDelegate, WKUIDelegate {
    @ObservationIgnored let webView: WKWebView
    @ObservationIgnored private var observations: [NSKeyValueObservation] = []
    @ObservationIgnored var onElementPicked: ((PickedElement) -> Void)?
    @ObservationIgnored var onSelectionPicked: ((PreviewSelection) -> Void)?

    var urlString = ""
    var pageTitle = ""
    var isLoading = false
    var canGoBack = false
    var canGoForward = false
    var pickingElement = false
    var pendingSelection: PreviewSelection?
    var consoleErrors: [PreviewConsoleError] = []
    var viewport: PreviewViewport = .fill
    var loadError: String?

    private static let handlerName = "agentmanPicker"
    private static let consoleHandlerName = "agentmanConsole"
    private static let maxConsoleErrors = 50
    /// Dedicated persistent website data store ID so localhost auth cookies,
    /// sessions, and localStorage persist across reloads and app restarts.
    static let persistentStoreID = UUID(uuidString: "A6E47A10-9F52-4B28-9E15-217A0E0B7B01")!

    override init() {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = WKWebsiteDataStore(forIdentifier: Self.persistentStoreID)
        config.preferences.isElementFullscreenEnabled = true
        let contentController = WKUserContentController()
        let consoleScript = WKUserScript(
            source: Self.consoleHookJS,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: false,
            in: .page
        )
        contentController.addUserScript(consoleScript)
        config.userContentController = contentController
        let view = WKWebView(frame: NSRect(x: 0, y: 0, width: 640, height: 480), configuration: config)
        view.setValue(false, forKey: "drawsBackground")
        #if DEBUG
        view.isInspectable = true
        #endif
        self.webView = view
        super.init()
        view.navigationDelegate = self
        view.uiDelegate = self
        let handler = WeakPreviewScriptHandler(owner: self)
        contentController.add(handler, contentWorld: .defaultClient, name: Self.handlerName)
        contentController.add(handler, contentWorld: .page, name: Self.consoleHandlerName)
        observations = [
            view.observe(\.url, options: [.new]) { [weak self] wv, _ in
                MainActor.assumeIsolated {
                    if let url = wv.url?.absoluteString, url != "about:blank" {
                        self?.urlString = url
                    }
                }
            },
            view.observe(\.title, options: [.new]) { [weak self] wv, _ in
                MainActor.assumeIsolated { self?.pageTitle = wv.title ?? "" }
            },
            view.observe(\.isLoading, options: [.new]) { [weak self] wv, _ in
                MainActor.assumeIsolated { self?.isLoading = wv.isLoading }
            },
            view.observe(\.canGoBack, options: [.new]) { [weak self] wv, _ in
                MainActor.assumeIsolated { self?.canGoBack = wv.canGoBack }
            },
            view.observe(\.canGoForward, options: [.new]) { [weak self] wv, _ in
                MainActor.assumeIsolated { self?.canGoForward = wv.canGoForward }
            },
        ]
    }

    func teardown() {
        observations.removeAll()
        let ucc = webView.configuration.userContentController
        ucc.removeScriptMessageHandler(forName: Self.handlerName, contentWorld: .defaultClient)
        ucc.removeScriptMessageHandler(forName: Self.consoleHandlerName, contentWorld: .page)
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
    }

    func load(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let candidate: String
        if trimmed.contains("://") {
            candidate = trimmed
        } else if trimmed.hasPrefix(":") {
            candidate = "http://localhost\(trimmed)"
        } else if trimmed.allSatisfy(\.isNumber), trimmed.count >= 2, trimmed.count <= 5 {
            candidate = "http://localhost:\(trimmed)"
        } else if trimmed.hasPrefix("localhost") || trimmed.hasPrefix("127.0.0.1") || trimmed.hasPrefix("[::1]") {
            candidate = "http://\(trimmed)"
        } else {
            candidate = "https://\(trimmed)"
        }
        guard let url = URL(string: candidate) else { return }
        load(url)
    }

    func load(_ url: URL) {
        loadError = nil
        urlString = url.absoluteString
        if pickingElement || pendingSelection != nil { setElementPicker(false) }
        webView.load(URLRequest(url: url))
    }

    func reloadOrStop() {
        if isLoading {
            webView.stopLoading()
        } else if webView.url != nil {
            loadError = nil
            webView.reload()
        } else if !urlString.isEmpty {
            load(urlString)
        }
    }

    func setElementPicker(_ active: Bool) {
        pickingElement = active
        if !active { pendingSelection = nil }
        let js = active ? Self.enablePickerJS : Self.disablePickerJS
        webView.evaluateJavaScript(js, in: nil, in: .defaultClient) { _ in }
    }

    func clearSelection(keepAsking: Bool = false) {
        pendingSelection = nil
        if keepAsking {
            webView.evaluateJavaScript(Self.unfreezePickerJS, in: nil, in: .defaultClient) { _ in }
        } else {
            setElementPicker(false)
        }
    }

    func clearConsoleErrors() {
        consoleErrors.removeAll()
    }

    func captureSnapshot(hideOverlay: Bool = true) async -> NSImage? {
        let shouldHide = hideOverlay && (pickingElement || pendingSelection != nil)
        if shouldHide {
            _ = try? await webView.callAsyncJavaScript("if (window.__amPickerSetVisible) { window.__amPickerSetVisible(false); }",
                                                       arguments: [:], in: nil, contentWorld: .defaultClient)
        }
        let config = WKSnapshotConfiguration()
        let image: NSImage? = await withCheckedContinuation { continuation in
            webView.takeSnapshot(with: config) { image, _ in
                continuation.resume(returning: image)
            }
        }
        if shouldHide && (pickingElement || pendingSelection != nil) {
            _ = try? await webView.callAsyncJavaScript("if (window.__amPickerSetVisible) { window.__amPickerSetVisible(true); }",
                                                       arguments: [:], in: nil, contentWorld: .defaultClient)
        }
        return image
    }

    func handleScriptMessage(_ message: WKScriptMessage) {
        if message.name == Self.consoleHandlerName {
            handleConsoleMessage(message.body)
            return
        }
        guard message.name == Self.handlerName, let body = message.body as? [String: Any] else { return }
        if (body["cancelled"] as? Bool) == true {
            pickingElement = false
            pendingSelection = nil
            return
        }

        let pageURL = (body["url"] as? String) ?? urlString
        let rectDict = body["rect"] as? [String: Any]
        let vw = max(Self.doubleVal(rectDict?["viewportWidth"]) ?? Double(webView.bounds.width), 1)
        let vh = max(Self.doubleVal(rectDict?["viewportHeight"]) ?? Double(webView.bounds.height), 1)
        let rect = PreviewSelectionRect(
            x: Self.doubleVal(rectDict?["x"]) ?? 0,
            y: Self.doubleVal(rectDict?["y"]) ?? 0,
            width: Self.doubleVal(rectDict?["width"]) ?? Double(Self.intVal(body["width"]) ?? 0),
            height: Self.doubleVal(rectDict?["height"]) ?? Double(Self.intVal(body["height"]) ?? 0),
            viewportWidth: vw,
            viewportHeight: vh
        )

        let modeRaw = (body["mode"] as? String) ?? "element"
        if modeRaw == "region" {
            let rawElements = (body["elements"] as? [[String: Any]]) ?? []
            let elements = rawElements.map { Self.parseElement($0, fallbackURL: pageURL) }
            let selection = PreviewSelection(mode: .region, url: pageURL, rect: rect, elements: elements)
            pendingSelection = selection
            onSelectionPicked?(selection)
            return
        }

        let element = Self.parseElement(body, fallbackURL: pageURL)
        let selection = PreviewSelection(mode: .element, url: pageURL, rect: rect, elements: [element])
        pendingSelection = selection
        onElementPicked?(element)
        onSelectionPicked?(selection)
    }

    private func handleConsoleMessage(_ rawBody: Any) {
        guard let body = rawBody as? [String: Any] else { return }
        let kind = (body["kind"] as? String) ?? "error"
        let msg = ((body["message"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !msg.isEmpty else { return }
        let clipped = msg.count > 1200 ? String(msg.prefix(1199)) + "…" : msg
        let source = ((body["source"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        consoleErrors.append(PreviewConsoleError(kind: kind, message: clipped, source: source))
        if consoleErrors.count > Self.maxConsoleErrors {
            consoleErrors.removeFirst(consoleErrors.count - Self.maxConsoleErrors)
        }
    }

    private static func parseElement(_ dict: [String: Any], fallbackURL: String) -> PickedElement {
        PickedElement(
            url: (dict["url"] as? String) ?? fallbackURL,
            tag: (dict["tag"] as? String) ?? "element",
            selector: (dict["selector"] as? String) ?? "element",
            text: (dict["text"] as? String) ?? "",
            outerHTML: (dict["outerHTML"] as? String) ?? "",
            width: intVal(dict["width"]) ?? 0,
            height: intVal(dict["height"]) ?? 0,
            styles: (dict["styles"] as? String) ?? ""
        )
    }

    private static func intVal(_ raw: Any?) -> Int? {
        if let i = raw as? Int { return i }
        if let d = raw as? Double { return Int(d.rounded()) }
        if let n = raw as? NSNumber { return n.intValue }
        return nil
    }

    private static func doubleVal(_ raw: Any?) -> Double? {
        if let d = raw as? Double { return d }
        if let i = raw as? Int { return Double(i) }
        if let n = raw as? NSNumber { return n.doubleValue }
        return nil
    }

    // MARK: WKNavigationDelegate / WKUIDelegate

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        consoleErrors.removeAll()
        pendingSelection = nil
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        loadError = nil
        if pickingElement {
            webView.evaluateJavaScript(Self.enablePickerJS, in: nil, in: .defaultClient) { _ in }
        }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain, ns.code == NSURLErrorCancelled { return }
        loadError = error.localizedDescription
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain, ns.code == NSURLErrorCancelled { return }
        loadError = error.localizedDescription
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        webView.reload()
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if navigationAction.targetFrame == nil, let url = navigationAction.request.url {
            webView.load(URLRequest(url: url))
        }
        return nil
    }

    // MARK: Console / Runtime Error Hook (runs in .page content world)

    private static let consoleHookJS = """
    (() => {
      if (window.__amConsoleHooked) return;
      window.__amConsoleHooked = true;
      const send = (kind, message, source) => {
        try {
          if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.agentmanConsole) {
            window.webkit.messageHandlers.agentmanConsole.postMessage({
              kind: String(kind || 'error'),
              message: String(message || '').slice(0, 1200),
              source: String(source || '').slice(0, 300)
            });
          }
        } catch (_) {}
      };
      const fmtError = (e) => {
        const msg = e && e.message ? String(e.message) : '';
        const head = ((e && e.name) ? (e.name + (msg ? ': ' : '')) : '') + (msg || String(e));
        if (e && e.stack) {
          const st = String(e.stack);
          return (msg && st.includes(msg)) ? st : (head + '\\n' + st);
        }
        return head;
      };
      const fmtArg = (v) => {
        if (v instanceof Error) return fmtError(v);
        if (typeof v === 'string') return v;
        if (v === null || v === undefined) return String(v);
        try { return JSON.stringify(v); } catch (_) { return String(v); }
      };
      const origError = console.error;
      console.error = function(...args) {
        try { send('console.error', args.map(fmtArg).join(' '), ''); } catch (_) {}
        return origError.apply(this, args);
      };
      window.addEventListener('error', (e) => {
        const msg = (e && e.error instanceof Error) ? fmtError(e.error) : ((e && e.message) || 'Runtime error');
        const src = e && e.filename ? (e.filename + ':' + (e.lineno || 0) + ':' + (e.colno || 0)) : '';
        send('error', msg, src);
      });
      window.addEventListener('unhandledrejection', (e) => {
        const r = e ? e.reason : null;
        const msg = r instanceof Error ? fmtError(r) : fmtArg(r);
        send('unhandledrejection', msg || 'Unhandled promise rejection', '');
      });
    })();
    """

    // MARK: Unified Ask-for-Changes Overlay JS (Click element OR Drag bounding box)

    private static let disablePickerJS = """
    (() => {
      if (window.__amPickerCleanup) { window.__amPickerCleanup(); window.__amPickerCleanup = null; }
    })();
    """

    private static let unfreezePickerJS = """
    (() => {
      if (window.__amPickerUnfreeze) { window.__amPickerUnfreeze(); }
    })();
    """

    private static let enablePickerJS = """
    (() => {
      if (window.__amPickerCleanup) { window.__amPickerCleanup(); }
      const box = document.createElement('div');
      box.id = '__am-picker-box';
      Object.assign(box.style, {
        position: 'fixed', pointerEvents: 'none', zIndex: '2147483646',
        border: '2px solid #f97316', background: 'rgba(249, 115, 22, 0.13)',
        borderRadius: '4px', display: 'none', boxSizing: 'border-box'
      });
      const tip = document.createElement('div');
      tip.id = '__am-picker-tip';
      Object.assign(tip.style, {
        position: 'fixed', pointerEvents: 'none', zIndex: '2147483647',
        background: '#18181b', color: '#fafafa', font: '500 11px/1.3 -apple-system, ui-monospace, monospace',
        padding: '3px 7px', borderRadius: '5px', boxShadow: '0 2px 8px rgba(0,0,0,0.28)',
        display: 'none', whiteSpace: 'nowrap', maxWidth: '320px', overflow: 'hidden', textOverflow: 'ellipsis'
      });
      document.documentElement.appendChild(box);
      document.documentElement.appendChild(tip);

      const cssEscape = (s) => (window.CSS && CSS.escape ? CSS.escape(s) : s.replace(/[^a-zA-Z0-9_-]/g, '\\\\$&'));
      const buildSelector = (el) => {
        if (!el || el.nodeType !== 1) return '';
        if (el.id) return '#' + cssEscape(el.id);
        const testId = el.getAttribute('data-testid') || el.getAttribute('data-test');
        if (testId) return '[data-testid="' + testId.replace(/"/g, '\\\\"') + '"]';
        const parts = [];
        let cur = el;
        while (cur && cur.nodeType === 1 && parts.length < 4) {
          let seg = cur.tagName.toLowerCase();
          if (cur.id) { parts.unshift('#' + cssEscape(cur.id)); break; }
          const cls = Array.from(cur.classList || []).filter(c => c && !c.startsWith('__am-')).slice(0, 2);
          if (cls.length) seg += '.' + cls.map(cssEscape).join('.');
          parts.unshift(seg);
          if (cls.length && document.querySelectorAll(parts.join(' > ')).length === 1) break;
          cur = cur.parentElement;
        }
        return parts.join(' > ');
      };

      const describeElement = (el) => {
        const r = el.getBoundingClientRect();
        const cs = window.getComputedStyle(el);
        const stylePairs = ['display','position','fontSize','color','backgroundColor','padding','borderRadius']
          .map(k => [k, cs[k]]).filter(([,v]) => v && v !== 'none' && v !== 'rgba(0, 0, 0, 0)' && v !== '0px')
          .map(([k,v]) => k + ': ' + v).join('; ');
        let html = (el.outerHTML || '').replace(/\\s+/g, ' ').trim();
        if (html.length > 900) html = html.slice(0, 899) + '…';
        let txt = (el.innerText || el.textContent || '').replace(/\\s+/g, ' ').trim();
        if (txt.length > 200) txt = txt.slice(0, 199) + '…';
        return {
          url: window.location.href,
          tag: el.tagName.toLowerCase(),
          selector: buildSelector(el),
          text: txt,
          outerHTML: html,
          width: Math.round(r.width),
          height: Math.round(r.height),
          styles: stylePairs
        };
      };

      const deepElementFromPoint = (x, y) => {
        let el = document.elementFromPoint(x, y);
        while (el && el.shadowRoot) {
          const inner = el.shadowRoot.elementFromPoint(x, y);
          if (!inner || inner === el) break;
          el = inner;
        }
        return el;
      };

      const showRect = (x, y, w, h, label, dashed) => {
        box.style.display = 'block';
        box.style.borderStyle = dashed ? 'dashed' : 'solid';
        box.style.left = x + 'px';
        box.style.top = y + 'px';
        box.style.width = w + 'px';
        box.style.height = h + 'px';
        if (label) {
          tip.textContent = label;
          tip.style.display = 'block';
          const ty = y > 28 ? y - 24 : y + h + 6;
          tip.style.left = Math.max(6, Math.min(window.innerWidth - 260, x)) + 'px';
          tip.style.top = Math.max(6, Math.min(window.innerHeight - 26, ty)) + 'px';
        } else {
          tip.style.display = 'none';
        }
      };

      let lastEl = null;
      let frozen = false;
      let mouseDown = false;
      let isDragging = false;
      let justHandledUp = 0;
      let startX = 0, startY = 0;

      const updateHover = (el) => {
        if (!el || el === box || el === tip || el === document.documentElement) {
          box.style.display = 'none'; tip.style.display = 'none'; lastEl = null; return;
        }
        lastEl = el;
        const r = el.getBoundingClientRect();
        showRect(r.left, r.top, r.width, r.height, buildSelector(el) + ' · ' + Math.round(r.width) + '×' + Math.round(r.height), false);
      };

      const findElementsInRect = (rx, ry, rw, rh) => {
        const right = rx + rw, bottom = ry + rh;
        const skip = new Set(['HTML','BODY','SCRIPT','STYLE','LINK','META','HEAD','NOSCRIPT']);
        const hits = [];
        const all = document.querySelectorAll('*');
        for (const el of all) {
          if (el === box || el === tip || skip.has(el.tagName)) continue;
          const r = el.getBoundingClientRect();
          if (r.width < 4 || r.height < 4) continue;
          if (r.right < rx || r.left > right || r.bottom < ry || r.top > bottom) continue;
          // Skip giant full-page containers much larger than the dragged region.
          if (r.width > rw * 2.4 && r.height > rh * 2.4) continue;
          const cs = window.getComputedStyle(el);
          if (cs.visibility === 'hidden' || cs.display === 'none' || cs.opacity === '0') continue;
          hits.push({ el, area: r.width * r.height });
        }
        // Keep compact meaningful elements without duplicating ancestors when children match, capped at 8.
        const filtered = hits.filter(h => !hits.some(other => other.el !== h.el && h.el.contains(other.el) && other.area > h.area * 0.35));
        filtered.sort((a, b) => b.area - a.area);
        return filtered.slice(0, 8).map(h => describeElement(h.el));
      };

      const onMove = (e) => {
        if (mouseDown) {
          const dx = e.clientX - startX;
          const dy = e.clientY - startY;
          if (!isDragging && Math.hypot(dx, dy) >= 8) {
            isDragging = true;
            frozen = false;
          }
          if (isDragging) {
            const rx = Math.min(startX, e.clientX);
            const ry = Math.min(startY, e.clientY);
            const rw = Math.abs(dx);
            const rh = Math.abs(dy);
            showRect(rx, ry, rw, rh, 'Region · ' + Math.round(rw) + '×' + Math.round(rh), true);
          }
          return;
        }
        if (frozen) return;
        updateHover(deepElementFromPoint(e.clientX, e.clientY));
      };

      const onDown = (e) => {
        if (e.button !== 0) return;
        e.preventDefault(); e.stopPropagation(); e.stopImmediatePropagation();
        mouseDown = true;
        isDragging = false;
        startX = e.clientX;
        startY = e.clientY;
      };

      const selectSingleElement = (el) => {
        if (!el) return;
        const vw = window.innerWidth || 1;
        const vh = window.innerHeight || 1;
        const r = el.getBoundingClientRect();
        frozen = true;
        showRect(r.left, r.top, r.width, r.height, buildSelector(el) + ' · ' + Math.round(r.width) + '×' + Math.round(r.height), false);
        const info = describeElement(el);
        info.mode = 'element';
        info.rect = { x: r.left, y: r.top, width: r.width, height: r.height, viewportWidth: vw, viewportHeight: vh };
        window.webkit.messageHandlers.agentmanPicker.postMessage(info);
      };

      const onUp = (e) => {
        if (!mouseDown) return;
        e.preventDefault(); e.stopPropagation(); e.stopImmediatePropagation();
        mouseDown = false;
        justHandledUp = Date.now();
        const vw = window.innerWidth || 1;
        const vh = window.innerHeight || 1;
        if (isDragging) {
          isDragging = false;
          const rx = Math.min(startX, e.clientX);
          const ry = Math.min(startY, e.clientY);
          const rw = Math.max(8, Math.abs(e.clientX - startX));
          const rh = Math.max(8, Math.abs(e.clientY - startY));
          frozen = true;
          showRect(rx, ry, rw, rh, 'Region · ' + Math.round(rw) + '×' + Math.round(rh), false);
          const elements = findElementsInRect(rx, ry, rw, rh);
          window.webkit.messageHandlers.agentmanPicker.postMessage({
            mode: 'region',
            url: window.location.href,
            rect: { x: rx, y: ry, width: rw, height: rh, viewportWidth: vw, viewportHeight: vh },
            elements
          });
          return;
        }
        selectSingleElement(deepElementFromPoint(e.clientX, e.clientY) || lastEl);
      };

      const onClick = (e) => {
        e.preventDefault(); e.stopPropagation(); e.stopImmediatePropagation();
        if (Date.now() - justHandledUp < 350) return;
        selectSingleElement(deepElementFromPoint(e.clientX, e.clientY) || lastEl);
      };

      const cleanup = () => {
        document.removeEventListener('mousemove', onMove, true);
        document.removeEventListener('mousedown', onDown, true);
        document.removeEventListener('mouseup', onUp, true);
        document.removeEventListener('click', onClick, true);
        document.removeEventListener('keydown', onKey, true);
        box.remove(); tip.remove();
        document.documentElement.style.cursor = '';
        window.__amPickerSetVisible = null;
        window.__amPickerUnfreeze = null;
      };

      const onKey = (e) => {
        if (e.key === 'Escape') {
          e.preventDefault(); e.stopPropagation();
          cleanup();
          window.__amPickerCleanup = null;
          window.webkit.messageHandlers.agentmanPicker.postMessage({ cancelled: true });
        }
      };

      document.documentElement.style.cursor = 'crosshair';
      document.addEventListener('mousemove', onMove, true);
      document.addEventListener('mousedown', onDown, true);
      document.addEventListener('mouseup', onUp, true);
      document.addEventListener('click', onClick, true);
      document.addEventListener('keydown', onKey, true);
      window.__amPickerCleanup = cleanup;
      window.__amPickerUnfreeze = () => { frozen = false; box.style.display = 'none'; tip.style.display = 'none'; };
      window.__amPickerSetVisible = (v) => {
        const vis = v ? 'visible' : 'hidden';
        box.style.visibility = vis;
        tip.style.visibility = vis;
      };
    })();
    """
}

/// Reparenting NSView host mirroring `MonacoHost` so the live `WKWebView`
/// survives SwiftUI tab switches without reloading.
private struct PreviewWebHost: NSViewRepresentable {
    let webView: WKWebView

    func makeNSView(context: Context) -> PreviewHostContainer {
        let host = PreviewHostContainer()
        host.hold(webView)
        return host
    }

    func updateNSView(_ host: PreviewHostContainer, context: Context) {
        host.hold(webView)
    }

    final class PreviewHostContainer: NSView {
        func hold(_ view: WKWebView) {
            if view.superview !== self {
                view.removeFromSuperview()
                view.frame = bounds
                view.autoresizingMask = [.width, .height]
                addSubview(view)
            }
        }
    }
}

/// Built-in preview browser tab for `TaskPanel` and `RightPanel`:
/// - Loads discovered `am servers` ports with persistent cookies & localStorage
/// - Unified live-page "Ask for changes" overlay (click element OR drag box)
///   with a floating inline prompt card that bundles DOM/CSS + highlighted
///   screenshot + instruction straight into chat
/// - Captures JS console & runtime errors with a toolbar badge and one-click attach
struct PreviewBrowserView: View {
    @Environment(AgentsStore.self) private var store
    let session: Session
    let attachToComposer: (Attachment?, ReplyQuote?) -> Void

    @State private var addressInput = ""
    @State private var annotatingImage: NSImage?
    @State private var pickedToast: String?
    @State private var showConsolePopover = false
    @State private var serversMenuOpen = false
    @State private var viewportMenuOpen = false
    @State private var inlineSending = false
    @FocusState private var urlFocused: Bool

    private var controller: PreviewBrowserController {
        PreviewBrowserRegistry.shared.controller(for: session.id)
    }

    private var servers: [Server] { session.servers ?? [] }

    private var panelGround: Color {
        Look.site ? Color(light: 0xFCFBF9, dark: 0x0B0A09) : Palette.paper
    }

    private var accentColor: Color {
        Look.site ? Palette.prompt : Palette.working
    }

    var body: some View {
        let ctrl = controller
        VStack(spacing: 0) {
            toolbar(ctrl)
            Rectangle().fill(AskInk.hairline).frame(height: 1)

            if ctrl.pickingElement && ctrl.pendingSelection == nil {
                askModeBanner(ctrl)
                Rectangle().fill(AskInk.hairline).frame(height: 1)
            }

            if let toast = pickedToast {
                toastBanner(toast)
                Rectangle().fill(AskInk.hairline).frame(height: 1)
            }

            ZStack {
                if let image = annotatingImage {
                    PreviewAnnotationView(
                        image: image,
                        pageURL: ctrl.urlString,
                        attach: { annotated, note in
                            let att = Attachments.make(annotated)
                            let quote: ReplyQuote?
                            let trimmedNote = note.trimmingCharacters(in: .whitespacesAndNewlines)
                            if !trimmedNote.isEmpty || !ctrl.urlString.isEmpty {
                                let label = trimmedNote.isEmpty ? "Preview screenshot" : trimmedNote
                                let body = trimmedNote.isEmpty
                                    ? "Annotated screenshot from \(ctrl.urlString)"
                                    : "Annotated screenshot from \(ctrl.urlString): \(trimmedNote)"
                                quote = ReplyQuote(text: body, label: label, raw: true)
                            } else {
                                quote = nil
                            }
                            attachToComposer(att, quote)
                            annotatingImage = nil
                            flashToast("Attached annotated screenshot to composer")
                        },
                        cancel: { annotatingImage = nil }
                    )
                } else if ctrl.urlString.isEmpty && ctrl.webView.url == nil {
                    emptyState(ctrl)
                } else {
                    webCanvas(ctrl)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(panelGround)
        .onAppear {
            addressInput = ctrl.urlString
            consumePendingOrDefault(ctrl)
        }
        .onChange(of: ctrl.urlString) { _, now in
            if !urlFocused { addressInput = now }
        }
        .onChange(of: store.pendingPreviewURL[session.id]) { _, _ in
            consumePendingOrDefault(ctrl)
        }
        .onChange(of: session.servers) { _, _ in
            if ctrl.urlString.isEmpty, let first = servers.first,
               let url = URL(string: "http://localhost:\(first.port)") {
                ctrl.load(url)
            }
        }
    }

    private func askModeBanner(_ ctrl: PreviewBrowserController) -> some View {
        HStack(spacing: 6) {
            VectorIcon(glyph: .inspectElement, size: 13.5)
                .foregroundStyle(accentColor)
            Text("Click an element or drag a box to ask for changes · Esc to cancel")
                .font(Fonts.sans(11.5))
                .foregroundStyle(Palette.textSecondary)
                .lineLimit(1)
            Spacer()
            Button("Cancel") { ctrl.setElementPicker(false) }
                .buttonStyle(.plain)
                .font(Fonts.sans(11.5, .medium))
                .foregroundStyle(Palette.muted)
        }
        .padding(.horizontal, 12)
        .frame(height: 28)
        .background(Look.site ? Palette.cream : Palette.workingWash)
    }

    private func toastBanner(_ toast: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 11))
                .foregroundStyle(Palette.ok)
            Text(toast)
                .font(Fonts.sans(11.5))
                .foregroundStyle(Palette.text)
                .lineLimit(1)
            Spacer()
        }
        .padding(.horizontal, 12)
        .frame(height: 26)
        .background(Palette.surface)
    }

    private func consumePendingOrDefault(_ ctrl: PreviewBrowserController) {
        if let pending = store.pendingPreviewURL.removeValue(forKey: session.id) {
            annotatingImage = nil
            ctrl.load(pending)
            addressInput = pending.absoluteString
        } else if ctrl.urlString.isEmpty, let first = servers.first,
                  let url = URL(string: "http://localhost:\(first.port)") {
            ctrl.load(url)
            addressInput = url.absoluteString
        }
    }

    private func flashToast(_ text: String) {
        pickedToast = text
        Task {
            try? await Task.sleep(for: .seconds(2.4))
            if pickedToast == text { pickedToast = nil }
        }
    }

    private func toolbar(_ ctrl: PreviewBrowserController) -> some View {
        let askActive = ctrl.pickingElement || ctrl.pendingSelection != nil
        return HStack(spacing: 4) {
            PanelToolButton(glyph: .back, help: "Back", size: 13.5) {
                ctrl.webView.goBack()
            }
            .disabled(!ctrl.canGoBack)
            .opacity(ctrl.canGoBack ? 1 : 0.35)

            PanelToolButton(glyph: .forward, help: "Forward", size: 13.5) {
                ctrl.webView.goForward()
            }
            .disabled(!ctrl.canGoForward)
            .opacity(ctrl.canGoForward ? 1 : 0.35)

            PanelToolButton(glyph: ctrl.isLoading ? .close : .reload,
                            help: ctrl.isLoading ? "Stop loading" : "Reload", size: 13.5) {
                ctrl.reloadOrStop()
            }

            if !servers.isEmpty {
                serversMenu(ctrl)
            }

            TextField("http://localhost:3000", text: $addressInput)
                .textFieldStyle(.plain)
                .font(Fonts.mono(11.5))
                .foregroundStyle(Palette.text)
                .focused($urlFocused)
                .onSubmit {
                    ctrl.load(addressInput)
                    urlFocused = false
                }
                .padding(.horizontal, 8)
                .frame(height: 25)
                .background(Palette.surface, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(urlFocused ? Palette.edge : AskInk.wellEdge,
                                      lineWidth: urlFocused && Look.site ? 1.5 : 1)
                )

            if !ctrl.consoleErrors.isEmpty {
                consoleErrorButton(ctrl)
            }

            viewportMenu(ctrl)

            // Unified ChatGPT/Codex-style "Ask for changes" live selection toggle.
            Button {
                if askActive {
                    ctrl.setElementPicker(false)
                } else {
                    annotatingImage = nil
                    ctrl.setElementPicker(true)
                }
            } label: {
                HStack(spacing: 5) {
                    VectorIcon(glyph: .inspectElement, size: 13.5, weight: askActive ? .duotone : .bold)
                        .foregroundStyle(askActive ? accentColor : Palette.textSecondary)
                    Text("Ask")
                        .font(Fonts.sans(11.5, .medium))
                        .foregroundStyle(askActive ? Palette.text : Palette.textSecondary)
                }
                .padding(.horizontal, 8)
                .frame(height: 25)
                .background(
                    askActive ? (Look.site ? Palette.cream : Palette.workingWash) : AskInk.chip,
                    in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(askActive ? (Look.site ? Palette.edge : Palette.working.opacity(0.55)) : AskInk.wellEdge,
                                      lineWidth: askActive && Look.site ? 1.2 : 1)
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(ctrl.urlString.isEmpty)
            .help("Ask for changes — click an element or drag a box on the live page")

            PanelToolButton(glyph: .camera, help: "Capture and annotate full screenshot",
                            active: annotatingImage != nil, size: 15) {
                if annotatingImage != nil {
                    annotatingImage = nil
                } else {
                    ctrl.setElementPicker(false)
                    Task {
                        if let shot = await ctrl.captureSnapshot() {
                            annotatingImage = shot
                        }
                    }
                }
            }
            .disabled(ctrl.urlString.isEmpty)

            PanelToolButton(glyph: .externalLink, help: "Open in external browser", size: 14.5) {
                if let url = URL(string: ctrl.urlString) { NSWorkspace.shared.open(url) }
            }
            .disabled(ctrl.urlString.isEmpty)
        }
        .padding(.horizontal, 10)
        .frame(height: 36)
        .background(panelGround)
    }

    private func serversMenu(_ ctrl: PreviewBrowserController) -> some View {
        DropMenu(open: $serversMenuOpen, edge: .trailing, width: 248) {
            HStack(spacing: 4) {
                VectorIcon(glyph: .globe, size: 13.5, weight: .bold)
                    .foregroundStyle(Palette.ok)
                Text(servers.count == 1 ? ":\(String(servers[0].port))" : String(servers.count))
                    .font(Fonts.mono(10.5, .medium))
                VectorIcon(glyph: .chevronDown, size: 10.5, weight: .bold)
                    .foregroundStyle(serversMenuOpen ? (Look.site ? Palette.prompt : Palette.text) : Palette.muted)
                    .rotationEffect(.degrees(serversMenuOpen ? 180 : 0))
                    .animation(.spring(response: 0.2, dampingFraction: 0.85), value: serversMenuOpen)
            }
            .foregroundStyle(Palette.textSecondary)
            .padding(.horizontal, 7)
            .frame(height: 24)
            .background(serversMenuOpen && Look.site ? Palette.cream : AskInk.chip, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(serversMenuOpen && Look.site ? Palette.edge : AskInk.wellEdge))
            .contentShape(Rectangle())
        } header: {
            DropMenuHeader(eyebrow: "Dev Servers", title: "Preview localhost")
        } content: {
            ForEach(servers) { server in
                let urlString = "http://localhost:\(server.port)"
                DropMenuRow(
                    ServersMenu.heading(server),
                    glyph: .globe,
                    checked: ctrl.urlString.hasPrefix(urlString)
                ) {
                    if let url = URL(string: urlString) {
                        ctrl.load(url)
                    }
                }
            }
        }
        .fixedSize()
        .help("Switch discovered dev server")
    }

    private func consoleErrorButton(_ ctrl: PreviewBrowserController) -> some View {
        Button {
            showConsolePopover.toggle()
        } label: {
            HStack(spacing: 4) {
                VectorIcon(glyph: .alertTriangle, size: 12.5)
                    .foregroundStyle(Palette.errorText)
                Text("\(ctrl.consoleErrors.count)")
                    .font(Fonts.mono(10.5, .semibold))
                    .foregroundStyle(Palette.errorText)
            }
            .padding(.horizontal, 7)
            .frame(height: 24)
            .background(Palette.errorWash, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(Palette.errorText.opacity(0.35), lineWidth: 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("\(ctrl.consoleErrors.count) console error\(ctrl.consoleErrors.count == 1 ? "" : "s") captured")
        .popover(isPresented: $showConsolePopover, arrowEdge: .bottom) {
            PreviewConsolePopover(
                errors: ctrl.consoleErrors,
                attach: {
                    let body = PreviewConsoleError.formatForChat(ctrl.consoleErrors, url: ctrl.urlString)
                    let label = "\(ctrl.consoleErrors.count) console error\(ctrl.consoleErrors.count == 1 ? "" : "s")"
                    attachToComposer(nil, ReplyQuote(text: body, label: label, raw: true))
                    showConsolePopover = false
                    flashToast("Attached \(label) to composer")
                },
                clear: {
                    ctrl.clearConsoleErrors()
                    showConsolePopover = false
                }
            )
        }
    }

    private func viewportMenu(_ ctrl: PreviewBrowserController) -> some View {
        DropMenu(open: $viewportMenuOpen, edge: .trailing, width: 224) {
            VectorIcon(glyph: ctrl.viewport.glyph, size: 15.5, weight: .bold)
                .foregroundStyle(ctrl.viewport == .fill && !viewportMenuOpen ? Palette.textSecondary : accentColor)
                .frame(width: 26, height: 26)
                .background {
                    if ctrl.viewport != .fill || viewportMenuOpen {
                        if Look.site {
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(Palette.cream)
                                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .strokeBorder(Palette.edge, lineWidth: 1.2))
                        } else {
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(Palette.fill.opacity(0.65))
                        }
                    }
                }
                .contentShape(Rectangle())
        } header: {
            DropMenuHeader(eyebrow: "Viewport", title: ctrl.viewport.title)
        } content: {
            ForEach(PreviewViewport.allCases) { preset in
                DropMenuRow(preset.title, glyph: preset.glyph, checked: ctrl.viewport == preset) {
                    ctrl.viewport = preset
                }
            }
        }
        .fixedSize()
        .help("Viewport size: \(ctrl.viewport.title)")
    }

    @ViewBuilder
    private func webCanvas(_ ctrl: PreviewBrowserController) -> some View {
        GeometryReader { geo in
            ZStack {
                if let fixedWidth = ctrl.viewport.fixedWidth {
                    ScrollView([.horizontal, .vertical]) {
                        PreviewWebHost(webView: ctrl.webView)
                            .frame(width: fixedWidth, height: max(geo.size.height - 24, 520))
                            .background(Color.white)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(Palette.edge, lineWidth: Palette.edgeWidth))
                            .classicShadow(color: .black.opacity(0.08), radius: 10, y: 2)
                            .padding(12)
                            .frame(minWidth: geo.size.width, minHeight: geo.size.height)
                    }
                    .background(AskInk.well)
                } else {
                    PreviewWebHost(webView: ctrl.webView)
                }

                if let selection = ctrl.pendingSelection {
                    floatingPromptOverlay(ctrl: ctrl, selection: selection, canvasSize: geo.size)
                }

                if let err = ctrl.loadError {
                    VStack(spacing: 10) {
                        Text("Couldn't load \(ctrl.urlString)")
                            .font(Fonts.heading(14, classic: Fonts.sans(13.5, .medium)))
                            .foregroundStyle(Palette.text)
                        Text(err)
                            .font(TextStyle.caption)
                            .foregroundStyle(Palette.muted)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 320)
                        Button("Try again") { ctrl.reloadOrStop() }
                            .buttonStyle(.brandSecondary)
                    }
                    .padding(18)
                    .edged(12, fill: Palette.surface, depth: 3)
                    .classicShadow(color: .black.opacity(0.1), radius: 12, y: 4)
                }
            }
        }
    }

    private func floatingPromptOverlay(ctrl: PreviewBrowserController, selection: PreviewSelection, canvasSize: CGSize) -> some View {
        let cardWidth: CGFloat = min(360, max(260, canvasSize.width - 28))
        let cardHeight: CGFloat = 136
        let norm = selection.rect.normalizedRect
        let anchorX = norm.midX * canvasSize.width
        let belowY = norm.maxY * canvasSize.height + 12
        let aboveY = norm.minY * canvasSize.height - cardHeight - 12
        let yPos: CGFloat
        if belowY + cardHeight + 12 <= canvasSize.height {
            yPos = belowY + cardHeight / 2
        } else if aboveY >= 12 {
            yPos = aboveY + cardHeight / 2
        } else {
            yPos = max(cardHeight / 2 + 12, canvasSize.height - cardHeight / 2 - 14)
        }
        let xPos = min(max(anchorX, cardWidth / 2 + 14), max(cardWidth / 2 + 14, canvasSize.width - cardWidth / 2 - 14))

        return PreviewInlinePromptCard(
            selection: selection,
            canSendDirect: session.canReceive && store.status == .connected,
            sending: inlineSending,
            sendDirect: { instruction in
                submitSelection(ctrl: ctrl, selection: selection, instruction: instruction, sendNow: true)
            },
            addToComposer: { instruction in
                submitSelection(ctrl: ctrl, selection: selection, instruction: instruction, sendNow: false)
            },
            repick: {
                ctrl.clearSelection(keepAsking: true)
            },
            cancel: {
                ctrl.clearSelection(keepAsking: false)
            }
        )
        .frame(width: cardWidth)
        .position(x: xPos, y: yPos)
        .transition(.opacity.combined(with: .scale(scale: 0.96)))
    }

    private func submitSelection(ctrl: PreviewBrowserController, selection: PreviewSelection, instruction: String, sendNow: Bool) {
        guard !inlineSending else { return }
        inlineSending = true
        let trimmed = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        Task {
            let shot = await ctrl.captureSnapshot(hideOverlay: true)
            let highlighted = shot.map { PreviewAnnotationView.renderSelectionHighlight(image: $0, selection: selection) }
            let attachment = highlighted.flatMap { Attachments.make($0) }
            let quote = ReplyQuote(text: selection.promptContext, label: selection.quoteLabel, raw: true)

            if sendNow {
                let images = attachment.map { Attachments.encoded([$0]) } ?? []
                let words = ReplyQuotes.message(quotes: [quote], words: trimmed)
                var ok = false
                if let staged = store.pendingProviderSwitch[session.id], staged.kind != session.kind {
                    let err = await store.switchAgent(from: session.id, to: staged.kind, model: staged.model, prompt: words, images: images)
                    if let err { store.actionError[session.id] = err } else { ok = true }
                } else {
                    ok = await store.send(words, images: images, to: session.id)
                }
                inlineSending = false
                if ok {
                    ctrl.setElementPicker(false)
                    flashToast("Sent changes for \(selection.badgeLabel)")
                }
            } else {
                attachToComposer(attachment, quote)
                if !trimmed.isEmpty {
                    store.composerPrefill[session.id] = trimmed + " "
                }
                inlineSending = false
                ctrl.setElementPicker(false)
                flashToast("Added \(selection.badgeLabel) to composer")
            }
        }
    }

    private func emptyState(_ ctrl: PreviewBrowserController) -> some View {
        VStack(spacing: 12) {
            VectorIcon(glyph: .globe, size: 28, lineWidth: 1.4)
                .foregroundStyle(Palette.faint)
            Text("Preview your running app")
                .font(Fonts.heading(15, classic: Fonts.sans(14.5, .semibold)))
                .foregroundStyle(Palette.text)
            Text("Enter a localhost URL above, or start a dev server in Terminal — Agentman detects listening ports automatically.")
                .font(TextStyle.caption)
                .foregroundStyle(Palette.muted)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 300)
            Text("Toggle anytime with ⇧⌘B")
                .font(Fonts.mono(11))
                .foregroundStyle(Palette.faint)
            if !servers.isEmpty {
                HStack(spacing: 8) {
                    ForEach(servers) { server in
                        Button(ServersMenu.heading(server)) {
                            if let url = URL(string: "http://localhost:\(server.port)") { ctrl.load(url) }
                        }
                        .buttonStyle(.brandSecondary)
                    }
                }
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Inline "Ask for changes" Floating Prompt Card

struct PreviewInlinePromptCard: View {
    let selection: PreviewSelection
    let canSendDirect: Bool
    let sending: Bool
    let sendDirect: (String) -> Void
    let addToComposer: (String) -> Void
    let repick: () -> Void
    let cancel: () -> Void

    @State private var instruction = ""
    @FocusState private var fieldFocused: Bool

    private var accentColor: Color { Look.site ? Palette.prompt : Palette.working }
    private var trimmed: String { instruction.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 6) {
                VectorIcon(glyph: .inspectElement, size: 12.5, weight: .duotone)
                    .foregroundStyle(accentColor)
                Text(selection.badgeLabel)
                    .font(Fonts.mono(11, .medium))
                    .foregroundStyle(Palette.text)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                Text("DOM + screenshot")
                    .font(Fonts.sans(10.5))
                    .foregroundStyle(Palette.faint)
                    .lineLimit(1)
                Button(action: repick) {
                    VectorIcon(glyph: .reload, size: 11)
                        .foregroundStyle(Palette.muted)
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Pick a different element or region")
                Button(action: cancel) {
                    VectorIcon(glyph: .close, size: 11)
                        .foregroundStyle(Palette.muted)
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Cancel (Esc)")
            }

            TextField("Describe what to change…", text: $instruction, axis: .vertical)
                .textFieldStyle(.plain)
                .font(Fonts.sans(13))
                .foregroundStyle(Palette.text)
                .lineLimit(1...4)
                .focused($fieldFocused)
                .onSubmit {
                    if canSendDirect && !trimmed.isEmpty {
                        sendDirect(trimmed)
                    } else {
                        addToComposer(trimmed)
                    }
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 7)
                .background(Palette.paper, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(fieldFocused ? Palette.edge : AskInk.wellEdge, lineWidth: 1)
                )

            HStack(spacing: 8) {
                if sending {
                    Loader(size: 10)
                    Text("Capturing…")
                        .font(Fonts.sans(11))
                        .foregroundStyle(Palette.muted)
                }
                Spacer(minLength: 4)
                Button("Add to composer") {
                    addToComposer(trimmed)
                }
                .buttonStyle(.brandSecondary)
                .controlSize(.small)
                .disabled(sending)

                Button("Send") {
                    sendDirect(trimmed)
                }
                .buttonStyle(.brand)
                .controlSize(.small)
                .disabled(sending || !canSendDirect || trimmed.isEmpty)
            }
        }
        .padding(12)
        .edged(12, fill: Palette.surface, depth: 4)
        .classicShadow(color: .black.opacity(0.18), radius: 16, y: 6)
        .onAppear { fieldFocused = true }
        .onExitCommand(perform: cancel)
    }
}

// MARK: - Console Errors Popover

struct PreviewConsolePopover: View {
    let errors: [PreviewConsoleError]
    let attach: () -> Void
    let clear: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                VectorIcon(glyph: .alertTriangle, size: 13)
                    .foregroundStyle(Palette.errorText)
                Text("Console errors (\(errors.count))")
                    .font(Fonts.sans(13, .semibold))
                    .foregroundStyle(Palette.text)
                Spacer()
                Button("Clear", action: clear)
                    .buttonStyle(.plain)
                    .font(Fonts.sans(11.5))
                    .foregroundStyle(Palette.muted)
            }
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(errors.reversed()) { err in
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text(err.kind)
                                    .font(Fonts.mono(10.5, .semibold))
                                    .foregroundStyle(Palette.errorText)
                                if !err.source.isEmpty {
                                    Text(err.source)
                                        .font(Fonts.mono(10.5))
                                        .foregroundStyle(Palette.faint)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }
                            }
                            Text(err.message)
                                .font(Fonts.mono(11.5))
                                .foregroundStyle(Palette.text)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .padding(8)
                        .background(Palette.toolCard, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    }
                }
            }
            .frame(maxHeight: 240)
            HStack {
                Spacer()
                Button("Attach errors to chat", action: attach)
                    .buttonStyle(.brand)
                    .controlSize(.small)
            }
        }
        .padding(12)
        .frame(width: 400)
    }
}

// MARK: - Screenshot Annotation Overlay

enum AnnotationTool: String, CaseIterable, Identifiable {
    case rect, arrow, pen
    var id: String { rawValue }
    var glyph: VectorGlyph {
        switch self {
        case .rect: .annotateRect
        case .arrow: .annotateArrow
        case .pen: .annotatePen
        }
    }
    var help: String {
        switch self {
        case .rect: "Rectangle highlight"
        case .arrow: "Arrow pointer"
        case .pen: "Freehand pen"
        }
    }
}

struct AnnotationStroke: Identifiable {
    let id = UUID()
    let tool: AnnotationTool
    let color: NSColor
    var points: [CGPoint] // normalized 0...1 in image coordinates
}

struct PreviewAnnotationView: View {
    let image: NSImage
    let pageURL: String
    let attach: (NSImage, String) -> Void
    let cancel: () -> Void

    @State private var tool: AnnotationTool = .rect
    @State private var colorIndex = 0
    @State private var strokes: [AnnotationStroke]
    @State private var current: AnnotationStroke?
    @State private var note: String

    init(image: NSImage, pageURL: String, initialStrokes: [AnnotationStroke] = [], initialNote: String = "",
         attach: @escaping (NSImage, String) -> Void, cancel: @escaping () -> Void) {
        self.image = image
        self.pageURL = pageURL
        _strokes = State(initialValue: initialStrokes)
        _note = State(initialValue: initialNote)
        self.attach = attach
        self.cancel = cancel
    }

    private static let palette: [(String, NSColor)] = [
        ("Red", NSColor(rgb: 0xEF4444)),
        ("Orange", NSColor(rgb: 0xF97316)),
        ("Blue", NSColor(rgb: 0x3B82F6)),
        ("Green", NSColor(rgb: 0x22C55E)),
    ]

    private var panelGround: Color {
        Look.site ? Color(light: 0xFCFBF9, dark: 0x0B0A09) : Palette.paper
    }

    var body: some View {
        VStack(spacing: 0) {
            // Annotation tools bar
            HStack(spacing: 6) {
                ForEach(AnnotationTool.allCases) { item in
                    PanelToolButton(glyph: item.glyph, help: item.help, active: tool == item, size: 14.5) {
                        tool = item
                    }
                }
                Rectangle().fill(AskInk.hairline).frame(width: 1, height: 14).padding(.horizontal, 2)
                ForEach(Array(Self.palette.enumerated()), id: \.offset) { idx, swatch in
                    Button {
                        colorIndex = idx
                    } label: {
                        Circle()
                            .fill(Color(nsColor: swatch.1))
                            .frame(width: 14, height: 14)
                            .overlay(
                                Circle().strokeBorder(Color.white, lineWidth: colorIndex == idx ? 2 : 0)
                            )
                            .overlay(
                                Circle().strokeBorder(colorIndex == idx ? Palette.edge : Color.black.opacity(0.25),
                                                      lineWidth: colorIndex == idx ? 1 : 0.75)
                            )
                    }
                    .buttonStyle(.plain)
                    .help(swatch.0)
                }
                Spacer()
                PanelToolButton(glyph: .undo, help: "Undo last mark", size: 14) {
                    if !strokes.isEmpty { strokes.removeLast() }
                }
                .disabled(strokes.isEmpty)
                .opacity(strokes.isEmpty ? 0.35 : 1)
                PanelToolButton(glyph: .trash, help: "Clear annotations", size: 14) {
                    strokes.removeAll()
                }
                .disabled(strokes.isEmpty)
                .opacity(strokes.isEmpty ? 0.35 : 1)
            }
            .padding(.horizontal, 12)
            .frame(height: 36)
            .background(panelGround)
            Rectangle().fill(AskInk.hairline).frame(height: 1)

            // Interactive image canvas
            GeometryReader { geo in
                let fitted = aspectFitRect(imageSize: image.size, in: geo.size.insetBy(dx: 12, dy: 12))
                ZStack(alignment: .topLeading) {
                    AskInk.well
                    Image(nsImage: image)
                        .resizable()
                        .frame(width: fitted.width, height: fitted.height)
                        .overlay {
                            Canvas { ctx, size in
                                for stroke in strokes + (current.map { [$0] } ?? []) {
                                    draw(stroke, in: &ctx, size: size)
                                }
                            }
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(Palette.edge, lineWidth: Palette.edgeWidth))
                        .classicShadow(color: .black.opacity(0.08), radius: 8, y: 2)
                        .contentShape(Rectangle())
                        .gesture(
                            DragGesture(minimumDistance: 0, coordinateSpace: .local)
                                .onChanged { drag in
                                    let p = CGPoint(
                                        x: min(max(drag.location.x / max(fitted.width, 1), 0), 1),
                                        y: min(max(drag.location.y / max(fitted.height, 1), 0), 1)
                                    )
                                    if current == nil {
                                        current = AnnotationStroke(tool: tool, color: Self.palette[colorIndex].1, points: [p])
                                    } else if tool == .pen {
                                        current?.points.append(p)
                                    } else {
                                        if current?.points.count == 1 {
                                            current?.points.append(p)
                                        } else {
                                            current?.points[1] = p
                                        }
                                    }
                                }
                                .onEnded { _ in
                                    if let finished = current, finished.points.count >= 2 {
                                        strokes.append(finished)
                                    }
                                    current = nil
                                }
                        )
                        .position(x: fitted.midX, y: fitted.midY)
                }
            }

            Rectangle().fill(AskInk.hairline).frame(height: 1)
            HStack(spacing: 8) {
                TextField("Optional note about this screenshot…", text: $note)
                    .textFieldStyle(.plain)
                    .font(Fonts.sans(12.5))
                    .foregroundStyle(Palette.text)
                    .padding(.horizontal, 9)
                    .frame(height: 28)
                    .background(Palette.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Palette.edge, lineWidth: Palette.edgeWidth))
                    .padding(.bottom, Look.site ? 2 : 0)
                    .onSubmit { commit() }
                Button("Cancel", action: cancel)
                    .buttonStyle(.brandSecondary)
                Button("Attach to chat", action: commit)
                    .buttonStyle(.brand)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(panelGround)
        }
        .background(panelGround)
        .onExitCommand(perform: cancel)
    }

    private func commit() {
        let rendered = renderAnnotatedImage()
        attach(rendered, note)
    }

    private func aspectFitRect(imageSize: NSSize, in container: CGSize) -> CGRect {
        let w = max(container.width, 40)
        let h = max(container.height, 40)
        let iw = max(imageSize.width, 1)
        let ih = max(imageSize.height, 1)
        let scale = min(w / iw, h / ih)
        let rw = iw * scale
        let rh = ih * scale
        return CGRect(x: 12 + (w - rw) / 2, y: 12 + (h - rh) / 2, width: rw, height: rh)
    }

    private func draw(_ stroke: AnnotationStroke, in ctx: inout GraphicsContext, size: CGSize) {
        guard stroke.points.count >= 2 else { return }
        let color = Color(nsColor: stroke.color)
        let style = StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round)
        let pts = stroke.points.map { CGPoint(x: $0.x * size.width, y: $0.y * size.height) }
        switch stroke.tool {
        case .rect:
            let a = pts[0], b = pts[1]
            let rect = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
            ctx.fill(Path(roundedRect: rect, cornerRadius: 3), with: .color(color.opacity(0.14)))
            ctx.stroke(Path(roundedRect: rect, cornerRadius: 3), with: .color(color), style: style)
        case .arrow:
            let a = pts[0], b = pts[1]
            var path = Path()
            path.move(to: a)
            path.addLine(to: b)
            let angle = atan2(b.y - a.y, b.x - a.x)
            let head: CGFloat = 12
            path.move(to: b)
            path.addLine(to: CGPoint(x: b.x - head * cos(angle - .pi / 6), y: b.y - head * sin(angle - .pi / 6)))
            path.move(to: b)
            path.addLine(to: CGPoint(x: b.x - head * cos(angle + .pi / 6), y: b.y - head * sin(angle + .pi / 6)))
            ctx.stroke(path, with: .color(color), style: style)
        case .pen:
            var path = Path()
            path.move(to: pts[0])
            for p in pts.dropFirst() { path.addLine(to: p) }
            ctx.stroke(path, with: .color(color), style: style)
        }
    }

    private func renderAnnotatedImage() -> NSImage {
        Self.renderAnnotated(image: image, strokes: strokes)
    }

    /// Draws a crisp selection highlight frame directly onto a live snapshot
    /// for the element or region chosen in "Ask for changes" mode.
    static func renderSelectionHighlight(image: NSImage, selection: PreviewSelection) -> NSImage {
        let norm = selection.rect.normalizedRect
        guard norm.width > 0.001, norm.height > 0.001 else { return image }
        let stroke = AnnotationStroke(
            tool: .rect,
            color: NSColor(rgb: 0xF97316),
            points: [CGPoint(x: norm.minX, y: norm.minY), CGPoint(x: norm.maxX, y: norm.maxY)]
        )
        return renderAnnotated(image: image, strokes: [stroke])
    }

    static func renderAnnotated(image: NSImage, strokes: [AnnotationStroke]) -> NSImage {
        guard !strokes.isEmpty,
              let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return image }
        let w = cg.width, h = cg.height
        guard let ctx = CGContext(
            data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return image }

        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        // Flip coordinate system to top-left to match SwiftUI Canvas normalized points.
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: 1, y: -1)

        let lineWidth = max(3, CGFloat(max(w, h)) / 360.0)
        ctx.setLineWidth(lineWidth)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)

        for stroke in strokes where stroke.points.count >= 2 {
            let pts = stroke.points.map { CGPoint(x: $0.x * CGFloat(w), y: $0.y * CGFloat(h)) }
            ctx.setStrokeColor(stroke.color.cgColor)
            switch stroke.tool {
            case .rect:
                let a = pts[0], b = pts[1]
                let rect = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
                ctx.setFillColor(stroke.color.withAlphaComponent(0.14).cgColor)
                ctx.fill(rect)
                ctx.stroke(rect)
            case .arrow:
                let a = pts[0], b = pts[1]
                ctx.move(to: a)
                ctx.addLine(to: b)
                let angle = atan2(b.y - a.y, b.x - a.x)
                let head = lineWidth * 4.2
                ctx.move(to: b)
                ctx.addLine(to: CGPoint(x: b.x - head * cos(angle - .pi / 6), y: b.y - head * sin(angle - .pi / 6)))
                ctx.move(to: b)
                ctx.addLine(to: CGPoint(x: b.x - head * cos(angle + .pi / 6), y: b.y - head * sin(angle + .pi / 6)))
                ctx.strokePath()
            case .pen:
                ctx.move(to: pts[0])
                for p in pts.dropFirst() { ctx.addLine(to: p) }
                ctx.strokePath()
            }
        }
        guard let out = ctx.makeImage() else { return image }
        return NSImage(cgImage: out, size: NSSize(width: w, height: h))
    }
}

private extension CGSize {
    func insetBy(dx: CGFloat, dy: CGFloat) -> CGSize {
        CGSize(width: max(width - dx * 2, 0), height: max(height - dy * 2, 0))
    }
}
