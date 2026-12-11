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

    var urlString = ""
    var pageTitle = ""
    var isLoading = false
    var canGoBack = false
    var canGoForward = false
    var pickingElement = false
    var viewport: PreviewViewport = .fill
    var loadError: String?

    private static let handlerName = "agentmanPicker"

    override init() {
        let config = WKWebViewConfiguration()
        config.preferences.isElementFullscreenEnabled = true
        let contentController = WKUserContentController()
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
        contentController.add(WeakPreviewScriptHandler(owner: self), contentWorld: .defaultClient, name: Self.handlerName)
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
        webView.configuration.userContentController.removeScriptMessageHandler(forName: Self.handlerName, contentWorld: .defaultClient)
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
        if pickingElement { setElementPicker(false) }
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
        let js = active ? Self.enablePickerJS : Self.disablePickerJS
        webView.evaluateJavaScript(js, in: nil, in: .defaultClient) { _ in }
    }

    func captureSnapshot() async -> NSImage? {
        let wasPicking = pickingElement
        if wasPicking { setElementPicker(false) }
        let config = WKSnapshotConfiguration()
        let image: NSImage? = await withCheckedContinuation { continuation in
            webView.takeSnapshot(with: config) { image, _ in
                continuation.resume(returning: image)
            }
        }
        if wasPicking { setElementPicker(true) }
        return image
    }

    func handleScriptMessage(_ message: WKScriptMessage) {
        guard message.name == Self.handlerName, let body = message.body as? [String: Any] else { return }
        if (body["cancelled"] as? Bool) == true {
            pickingElement = false
            return
        }
        pickingElement = false
        let element = PickedElement(
            url: (body["url"] as? String) ?? urlString,
            tag: (body["tag"] as? String) ?? "element",
            selector: (body["selector"] as? String) ?? "element",
            text: (body["text"] as? String) ?? "",
            outerHTML: (body["outerHTML"] as? String) ?? "",
            width: (body["width"] as? Int) ?? Int((body["width"] as? Double) ?? 0),
            height: (body["height"] as? Int) ?? Int((body["height"] as? Double) ?? 0),
            styles: (body["styles"] as? String) ?? ""
        )
        onElementPicked?(element)
    }

    // MARK: WKNavigationDelegate / WKUIDelegate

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

    // MARK: Picker JS (isolated in .defaultClient content world)

    private static let disablePickerJS = """
    (() => {
      if (window.__amPickerCleanup) { window.__amPickerCleanup(); window.__amPickerCleanup = null; }
    })();
    """

    private static let enablePickerJS = """
    (() => {
      if (window.__amPickerCleanup) { window.__amPickerCleanup(); }
      const box = document.createElement('div');
      box.id = '__am-picker-box';
      Object.assign(box.style, {
        position: 'fixed', pointerEvents: 'none', zIndex: '2147483646',
        border: '2px solid #f97316', background: 'rgba(249, 115, 22, 0.14)',
        borderRadius: '3px', display: 'none', boxSizing: 'border-box', transition: 'all 40ms ease-out'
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

      let lastEl = null;
      const updateBox = (el) => {
        if (!el || el === box || el === tip || el === document.documentElement) {
          box.style.display = 'none'; tip.style.display = 'none'; lastEl = null; return;
        }
        lastEl = el;
        const r = el.getBoundingClientRect();
        box.style.display = 'block';
        box.style.left = r.left + 'px'; box.style.top = r.top + 'px';
        box.style.width = r.width + 'px'; box.style.height = r.height + 'px';
        const sel = buildSelector(el);
        tip.textContent = sel + ' · ' + Math.round(r.width) + '×' + Math.round(r.height);
        tip.style.display = 'block';
        const ty = r.top > 28 ? r.top - 24 : r.bottom + 6;
        tip.style.left = Math.max(6, Math.min(window.innerWidth - 260, r.left)) + 'px';
        tip.style.top = Math.max(6, Math.min(window.innerHeight - 26, ty)) + 'px';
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
      const onMove = (e) => { updateBox(deepElementFromPoint(e.clientX, e.clientY)); };
      const cleanup = () => {
        document.removeEventListener('mousemove', onMove, true);
        document.removeEventListener('click', onClick, true);
        document.removeEventListener('keydown', onKey, true);
        box.remove(); tip.remove();
        document.documentElement.style.cursor = '';
      };
      const onClick = (e) => {
        e.preventDefault(); e.stopPropagation(); e.stopImmediatePropagation();
        const el = deepElementFromPoint(e.clientX, e.clientY) || lastEl;
        cleanup();
        window.__amPickerCleanup = null;
        if (!el) return;
        const r = el.getBoundingClientRect();
        const cs = window.getComputedStyle(el);
        const stylePairs = ['display','position','fontSize','color','backgroundColor','padding','borderRadius']
          .map(k => [k, cs[k]]).filter(([,v]) => v && v !== 'none' && v !== 'rgba(0, 0, 0, 0)' && v !== '0px')
          .map(([k,v]) => k + ': ' + v).join('; ');
        let html = (el.outerHTML || '').replace(/\\s+/g, ' ').trim();
        if (html.length > 900) html = html.slice(0, 899) + '…';
        let txt = (el.innerText || el.textContent || '').replace(/\\s+/g, ' ').trim();
        if (txt.length > 200) txt = txt.slice(0, 199) + '…';
        window.webkit.messageHandlers.agentmanPicker.postMessage({
          url: window.location.href,
          tag: el.tagName.toLowerCase(),
          selector: buildSelector(el),
          text: txt,
          outerHTML: html,
          width: Math.round(r.width),
          height: Math.round(r.height),
          styles: stylePairs
        });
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
      document.addEventListener('click', onClick, true);
      document.addEventListener('keydown', onKey, true);
      window.__amPickerCleanup = cleanup;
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

/// Built-in preview browser tab for `TaskPanel`: loads discovered `am servers`
/// ports, supports viewport presets, DOM element picking, and screenshot
/// annotation straight into the thread composer.
struct PreviewBrowserView: View {
    @Environment(AgentsStore.self) private var store
    let session: Session
    let attachToComposer: (Attachment?, ReplyQuote?) -> Void

    @State private var addressInput = ""
    @State private var annotatingImage: NSImage?
    @State private var pickedToast: String?
    @FocusState private var urlFocused: Bool

    private var controller: PreviewBrowserController {
        PreviewBrowserRegistry.shared.controller(for: session.id)
    }

    private var servers: [Server] { session.servers ?? [] }

    private var panelGround: Color {
        Look.site ? Color(light: 0xFCFBF9, dark: 0x0B0A09) : Palette.paper
    }

    var body: some View {
        let ctrl = controller
        VStack(spacing: 0) {
            toolbar(ctrl)
            Rectangle().fill(AskInk.hairline).frame(height: 1)

            if ctrl.pickingElement {
                HStack(spacing: 6) {
                    VectorIcon(glyph: .inspectElement, size: 13.5)
                        .foregroundStyle(Look.site ? Palette.prompt : Palette.working)
                    Text("Click any element on the page to attach it to chat · Esc to cancel")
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
                Rectangle().fill(AskInk.hairline).frame(height: 1)
            }

            if let toast = pickedToast {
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
            ctrl.onElementPicked = { element in
                let quote = ReplyQuote(text: element.promptContext, label: element.chipLabel, raw: true)
                attachToComposer(nil, quote)
                flashToast("Attached \(element.chipLabel) to composer")
            }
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
            try? await Task.sleep(for: .seconds(2.2))
            if pickedToast == text { pickedToast = nil }
        }
    }

    private func toolbar(_ ctrl: PreviewBrowserController) -> some View {
        HStack(spacing: 4) {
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
                Menu {
                    ForEach(servers) { server in
                        Button {
                            if let url = URL(string: "http://localhost:\(server.port)") {
                                ctrl.load(url)
                            }
                        } label: {
                            Text(ServersMenu.heading(server))
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        VectorIcon(glyph: .globe, size: 13.5, weight: .duotone)
                            .foregroundStyle(Palette.ok)
                        Text(servers.count == 1 ? ":\(String(servers[0].port))" : String(servers.count))
                            .font(Fonts.mono(10.5, .medium))
                        VectorIcon(glyph: .chevronDown, size: 10.5, weight: .bold)
                            .foregroundStyle(Palette.muted)
                    }
                    .foregroundStyle(Palette.textSecondary)
                    .padding(.horizontal, 7)
                    .frame(height: 24)
                    .background(AskInk.chip, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(AskInk.wellEdge))
                    .contentShape(Rectangle())
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Switch discovered dev server")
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

            Menu {
                ForEach(PreviewViewport.allCases) { preset in
                    Button {
                        ctrl.viewport = preset
                    } label: {
                        if ctrl.viewport == preset {
                            Label(preset.title, systemImage: "checkmark")
                        } else {
                            Label(preset.title, systemImage: preset.symbol)
                        }
                    }
                }
            } label: {
                VectorIcon(glyph: ctrl.viewport.glyph, size: 15.5, weight: ctrl.viewport == .fill ? .bold : .duotone)
                    .foregroundStyle(ctrl.viewport == .fill ? Palette.textSecondary : (Look.site ? Palette.prompt : Palette.working))
                    .frame(width: 26, height: 26)
                    .background {
                        if ctrl.viewport != .fill {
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
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Viewport size: \(ctrl.viewport.title)")

            PanelToolButton(glyph: .inspectElement, help: "Pick a DOM element to attach to chat",
                            active: ctrl.pickingElement, size: 15.5) {
                ctrl.setElementPicker(!ctrl.pickingElement)
            }
            .disabled(ctrl.urlString.isEmpty)

            PanelToolButton(glyph: .camera, help: "Capture and annotate screenshot for chat",
                            active: annotatingImage != nil, size: 15.5) {
                if annotatingImage != nil {
                    annotatingImage = nil
                } else {
                    Task {
                        if let shot = await ctrl.captureSnapshot() {
                            annotatingImage = shot
                        }
                    }
                }
            }
            .disabled(ctrl.urlString.isEmpty)

            PanelToolButton(glyph: .externalLink, help: "Open in external browser", size: 15) {
                if let url = URL(string: ctrl.urlString) { NSWorkspace.shared.open(url) }
            }
            .disabled(ctrl.urlString.isEmpty)
        }
        .padding(.horizontal, 10)
        .frame(height: 36)
        .background(panelGround)
    }

    @ViewBuilder
    private func webCanvas(_ ctrl: PreviewBrowserController) -> some View {
        ZStack {
            if let fixedWidth = ctrl.viewport.fixedWidth {
                GeometryReader { geo in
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
                }
            } else {
                PreviewWebHost(webView: ctrl.webView)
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
