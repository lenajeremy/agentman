import AppKit
import os
import SwiftUI
import WebKit

/// The editor's text: Monaco, in a web view, one per editor window, with a
/// model for each file open in a tab (desktop/editor-web).
///
/// Swift keeps the files: it opens them, saves them and follows the disk as
/// agents change it. The page holds the live text and reports every edit,
/// so `EditorDocument.text` is always what a save writes.
struct MonacoView: NSViewRepresentable {
    let store: EditorStore
    /// The text files open in tabs, as the page needs them.
    var tabs: [Tab]
    /// The splits, left to right, the file each shows, and the one with the
    /// keyboard.
    var panes: [UUID?]
    var focusedPane: Int
    var fontSize: Double
    /// Vim's keys in the editor, as the setting says.
    var vim = false
    /// Types and argument names shown in the code, as the setting says.
    var hints = false

    struct Tab: Equatable {
        let id: UUID
        let path: String
        let revision: Int
        let indent: String
        let readOnly: Bool
        let saves: Int
        let base: Int

        @MainActor
        init(_ document: EditorDocument) {
            id = document.id
            path = document.path
            revision = document.revision
            indent = document.indent
            readOnly = document.readOnly
            saves = document.saves
            base = document.gitBaseVersion
        }
    }

    /// `-legacyEditor YES` brings back the text view the editor had before
    /// Monaco, for a release, in case something about it gets in the way.
    static var legacy: Bool { UserDefaults.standard.bool(forKey: "legacyEditor") }

    func makeNSView(context: Context) -> MonacoHost {
        let controller = store.monaco ?? MonacoController(store: store)
        store.monaco = controller
        let host = MonacoHost(controller: controller)
        controller.add(host)
        return host
    }

    func updateNSView(_ host: MonacoHost, context: Context) {
        host.controller?.sync(tabs: tabs, panes: panes, focused: focusedPane, fontSize: fontSize, vim: vim, hints: hints)
    }

    static func dismantleNSView(_ host: MonacoHost, coordinator: ()) {
        host.controller?.remove(host)
    }
}

/// A place in a window for the page. The page belongs to the folder's
/// editor, not to one window, so it moves to wherever the editor is shown.
final class MonacoHost: NSView {
    private(set) weak var controller: MonacoController?

    init(controller: MonacoController) {
        self.controller = controller
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func hold(_ webView: WKWebView) {
        webView.removeFromSuperview()
        webView.frame = bounds
        webView.autoresizingMask = [.width, .height]
        addSubview(webView)
    }

    /// In a window on screen, or one in the Dock.
    var isOpen: Bool {
        guard let window else { return false }
        return window.isVisible || window.isMiniaturized
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        controller?.place()
    }
}

/// The page, and the conversation with it.
@MainActor
final class MonacoController: NSObject, WKScriptMessageHandler, WKScriptMessageHandlerWithReply, WKNavigationDelegate, WKUIDelegate {
    let webView: EditorWebView
    private weak var store: EditorStore?
    private var ready = false
    /// What the page has open, as it was last sent.
    private var opened: [UUID: MonacoView.Tab] = [:]
    /// The files whose tests the page has marks for, or had.
    private var marked: Set<UUID> = []
    /// The splits as the page last laid them out, and the one in front.
    private var layout: [UUID?] = []
    private var layoutFront = 0
    private var shown: UUID? { layout.indices.contains(layoutFront) ? layout[layoutFront] : nil }
    /// A place to go once its file is in front: a search's match.
    private var pendingReveal: (id: UUID, line: Int, column: Int, length: Int)?
    private var fontSize = 0.0
    private var vim: Bool?
    private var hints: Bool?
    private var wanted: (tabs: [MonacoView.Tab], panes: [UUID?], focused: Int, fontSize: Double, vim: Bool, hints: Bool) = ([], [nil], 0, 13, false, false)
    private var release: Task<Void, Never>?
    /// Finding am serve's language servers, until it answers.
    private var languages: Task<Void, Never>?
    private var watcher: FolderWatcher?

    /// How long the page stays after its window closes.
    static let keep: Duration = .seconds(600)
    private static let log = Logger(subsystem: "dev.agentman.mac", category: "editor")

    init(store: EditorStore) {
        self.store = store
        let configuration = WKWebViewConfiguration()
        configuration.setURLSchemeHandler(EditorScheme(), forURLScheme: EditorScheme.scheme)
        let content = WKUserContentController()
        configuration.userContentController = content
        webView = EditorWebView(frame: .zero, configuration: configuration)
        super.init()
        content.add(WeakMessageHandler(self), name: "editor")
        content.addScriptMessageHandler(WeakMessageHandler(self), contentWorld: .page, name: "editorAsk")
        webView.navigationDelegate = self
        webView.uiDelegate = self
        // The window's surface shows until the page has its colours.
        webView.setValue(false, forKey: "drawsBackground")
        webView.allowsMagnification = false
        webView.onAppearance = { [weak self] in self?.sendTheme() }
        for name in [NSWindow.willCloseNotification, NSWindow.didBecomeMainNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(windowsChanged), name: name, object: nil)
        }
        #if DEBUG
        webView.isInspectable = true
        #endif
        load()
    }

    private func load() {
        ready = false
        webView.load(URLRequest(url: URL(string: "\(EditorScheme.scheme)://app/index.html")!))
    }

    deinit {
        languages?.cancel()
    }

    // MARK: - Language servers

    /// Asks am serve where the language servers are, and keeps asking while
    /// it isn't running: the editor works without them, and picks them up
    /// when it starts.
    private func connectLanguages(after delay: Duration = .zero) {
        languages?.cancel()
        languages = Task { [weak self] in
            try? await Task.sleep(for: delay)
            while !Task.isCancelled {
                guard let self, let client = self.store?.client, let root = self.store?.root else { return }
                if let reply = try? await client.request(DaemonRequest(.lspEndpoint), timeout: 10), let endpoint = reply.lsp {
                    guard !Task.isCancelled, self.ready else { return }
                    self.connect(url: endpoint.url, token: endpoint.token, root: root)
                    return
                }
                try? await Task.sleep(for: .seconds(10))
            }
        }
    }

    /// Gives the page the language servers, and tells them of files that
    /// change on disk.
    func connect(url: String, token: String, root: URL) {
        call("agentman.connect(url, token, folder)", ["url": url, "token": token, "folder": root.path])
        watch(root)
    }

    private func watch(_ folder: URL) {
        guard watcher == nil else { return }
        watcher = FolderWatcher(folder: folder) { [weak self] changes in
            guard let self, self.ready else { return }
            self.call("agentman.filesChanged(changes)", ["changes": changes.map { ["path": $0.path, "type": $0.type] }])
        }
    }

    /// Starts a language server that stopped, for the status bar.
    func restartLanguage(for document: EditorDocument) {
        guard ready else { return }
        call("agentman.restartLanguage(id)", ["id": document.id.uuidString])
    }

    /// Has a file's language server put it in order: its imports sorted, its
    /// code formatted. Says whether that changed it, once the change is in
    /// its text here too.
    func tidy(_ document: EditorDocument, imports: Bool, format: Bool, patience: TimeInterval, then done: @escaping (Bool) -> Void) {
        guard ready, opened[document.id] != nil, document.language?.state == "ready" else { return done(false) }
        call("return await agentman.tidy(id, imports, format, patience)",
             ["id": document.id.uuidString, "imports": imports, "format": format, "patience": patience * 1000]) { length in
            guard let length = length as? Int else { return done(false) }
            // Its edits come first, and the answer after them. Should one
            // have been lost, the next look at its text puts that right.
            done(length == document.text.utf16.count)
        }
    }

    // MARK: - Where the page sits

    private struct WeakHost {
        weak var host: MonacoHost?
    }

    /// Every place made for the page, newest last.
    private var hosts: [WeakHost] = []

    func add(_ host: MonacoHost) {
        hosts.append(WeakHost(host: host))
        place()
    }

    func remove(_ host: MonacoHost) {
        hosts.removeAll { $0.host == nil || $0.host === host }
        place()
    }

    /// The page sits in the folder's own window when it has one (a second
    /// window macOS restores for the folder is about to close, and a web
    /// view moved out of a closed window may not draw again), else in the
    /// newest place whose window is open. With none left, its window has
    /// closed: the page goes after a while, unless the window opens again.
    /// Every tab's text is in Swift, so nothing unsaved goes with it; only
    /// undo does.
    func place() {
        hosts.removeAll { $0.host == nil }
        let own = store?.window
        let candidates = hosts.compactMap(\.host).filter(\.isOpen)
        guard let host = candidates.last(where: { own != nil && $0.window === own }) ?? candidates.last else {
            if release == nil { releaseLater() }
            return
        }
        release?.cancel()
        release = nil
        if webView.superview !== host { host.hold(webView) }
    }

    private func releaseLater() {
        release = Task { [weak self] in
            try? await Task.sleep(for: Self.keep)
            guard !Task.isCancelled, let self, !self.hosts.contains(where: { $0.host?.isOpen == true }) else { return }
            self.store?.monaco = nil
        }
    }

    /// A window closed or came to the front: a closed one keeps its views,
    /// so the page may have to move.
    @objc private func windowsChanged(_ notification: Notification) {
        DispatchQueue.main.async { [weak self] in self?.place() }
    }

    // MARK: - Keeping the page in step

    func sync(tabs: [MonacoView.Tab], panes: [UUID?], focused: Int, fontSize: Double, vim: Bool, hints: Bool) {
        wanted = (tabs, panes, focused, fontSize, vim, hints)
        guard ready, let store else { return }
        if fontSize != self.fontSize {
            self.fontSize = fontSize
            call("agentman.configure({ fontSize })", ["fontSize": fontSize])
        }
        if vim != self.vim {
            self.vim = vim
            call("agentman.configure({ vim })", ["vim": vim])
        }
        if hints != self.hints {
            self.hints = hints
            call("agentman.configure({ hints })", ["hints": hints])
        }
        let ids = Set(tabs.map(\.id))
        for id in opened.keys where !ids.contains(id) {
            call("agentman.close(id)", ["id": id.uuidString])
            opened[id] = nil
            marked.remove(id)
            layout = layout.map { $0 == id ? nil : $0 }
        }
        for tab in tabs {
            guard let document = store.documents.first(where: { $0.id == tab.id }) else { continue }
            if let was = opened[tab.id] {
                if was.path != tab.path {
                    call("agentman.rename(id, uri)", ["id": tab.id.uuidString, "uri": document.url.absoluteString])
                }
                if was.revision != tab.revision {
                    call("return agentman.setText(id, text, gen)",
                         ["id": tab.id.uuidString, "text": document.text, "gen": tab.revision]) { [weak self] length in
                        self?.check(document, length: length, revision: tab.revision)
                    }
                }
                if was.indent != tab.indent {
                    call("agentman.setOptions(id, tabSize, insertSpaces)",
                         ["id": tab.id.uuidString, "tabSize": Self.tabSize(tab.indent), "insertSpaces": tab.indent != "\t"])
                }
                if was.saves != tab.saves {
                    call("agentman.saved(id)", ["id": tab.id.uuidString])
                }
                if was.base != tab.base { sendBase(document) }
                if was.path != tab.path {
                    opened[tab.id] = tab
                    showRun(of: document)
                    showTests(of: document)
                }
            } else {
                let doc: [String: Any] = [
                    "id": tab.id.uuidString, "uri": document.url.absoluteString, "text": document.text,
                    "tabSize": Self.tabSize(tab.indent), "insertSpaces": tab.indent != "\t", "gen": tab.revision,
                    "readOnly": tab.readOnly,
                ]
                call("return agentman.open(doc)", ["doc": doc]) { [weak self] length in
                    self?.check(document, length: length, revision: tab.revision)
                }
                if tab.base > 0 { sendBase(document) }
            }
            let isNew = opened[tab.id] == nil
            opened[tab.id] = tab
            if isNew {
                showRun(of: document)
                showTests(of: document)
            }
        }
        defer { revealPending() }
        let wantedLayout = panes.map { pane in pane.flatMap { id in tabs.contains { $0.id == id } ? id : nil } }
        let front = min(max(focused, 0), max(wantedLayout.count - 1, 0))
        if wantedLayout != layout || front != layoutFront {
            let moved = (wantedLayout.indices.contains(front) ? wantedLayout[front] : nil) != shown || front != layoutFront
            layout = wantedLayout
            layoutFront = front
            call("agentman.layout(ids, front)", ["ids": wantedLayout.map { $0?.uuidString ?? NSNull() as Any }, "front": front])
            if moved, shown != nil {
                // A tab brought to the front takes the keyboard.
                DispatchQueue.main.async { [weak self] in
                    guard let self, let window = self.webView.window else { return }
                    window.makeFirstResponder(self.webView)
                }
            }
        }
    }

    /// The file as git has it, which the page marks changes against.
    private func sendBase(_ document: EditorDocument) {
        call("agentman.setBase(id, text)", ["id": document.id.uuidString, "text": document.gitBase ?? NSNull()])
    }

    /// A file's ▶ in the margin, and what its last run printed, below its
    /// code.
    func showRun(of document: EditorDocument) {
        guard ready, opened[document.id] != nil, let store else { return }
        let run = store.run(of: document)
        let line = document.runnable?.line
        call("agentman.setRun(id, line, running, output)", [
            "id": document.id.uuidString, "line": line ?? NSNull() as Any,
            "running": run?.isRunning == true, "output": run.flatMap(Self.output) ?? NSNull() as Any,
        ])
    }

    /// The tests in a file: a mark beside each, and why one failed.
    func showTests(of document: EditorDocument) {
        guard ready, opened[document.id] != nil, let store else { return }
        let tests = document.tests
        if tests.found.isEmpty, tests.problem == nil, !marked.contains(document.id) { return }
        marked.insert(document.id)
        call("agentman.setTests(id, shown)", ["id": document.id.uuidString, "shown": Self.shown(tests, agent: store.agentHere, dark: webView.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua)])
    }

    static func shown(_ tests: FileTests, agent: String?, dark: Bool) -> [String: Any] {
        let list = tests.found.map { test -> [String: Any] in
            let result = tests.results[test.name], waits = tests.waiting.contains(test.name)
            return ["name": test.name, "line": test.line, "outdated": result?.outdated == true && !waits,
                    "state": waits ? "waiting" : result.map { $0.passed ? "passed" : "failed" } ?? "new",
                    "time": waits ? "" : result.map { FileTests.time($0.seconds) } ?? ""]
        }
        func place(_ place: TestResult.Place?) -> Any {
            place.map { ["path": $0.path, "line": $0.line, "column": $0.column] as [String: Any] } ?? NSNull()
        }
        var failures = tests.failed.compactMap { test -> [String: Any]? in
            guard let result = tests.results[test.name], !tests.closed.contains(result.id) else { return nil }
            let line = tests.line(of: result) ?? test.line, first = result.places.first
            // Its own line is the one above the card.
            let isHere = first?.path == tests.path && result.places.count == 1
            return ["id": result.id.uuidString, "key": test.name, "line": line, "washes": first != nil, "outdated": result.outdated,
                    "message": result.message, "place": place(isHere ? nil : first), "output": result.output]
        }
        if let problem = tests.problem, !tests.closed.contains(problem.id) {
            let isHere = problem.place?.path == tests.path
            let line = isHere ? problem.place?.line : tests.found.first { $0.name == problem.name }?.line ?? tests.found.first?.line
            failures.append(["id": problem.id.uuidString, "key": "", "line": line ?? 1, "washes": isHere, "outdated": problem.outdated,
                             "message": problem.message, "place": place(isHere ? nil : problem.place), "output": problem.output])
        }
        return ["tests": list, "failures": failures, "stopping": tests.run?.stopping == true,
                "agent": agent.map { ["name": AgentName.of($0), "icon": agentIcon($0, dark: dark)] } ?? NSNull() as Any]
    }

    private static var agentIcons: [String: String] = [:]

    /// An agent's mark as the page can show it.
    private static func agentIcon(_ kind: String, dark: Bool) -> String {
        let key = "\(kind) \(dark)"
        if let made = agentIcons[key] { return made }
        var data: Data?
        NSAppearance(named: dark ? .darkAqua : .aqua)?.performAsCurrentDrawingAppearance {
            let renderer = ImageRenderer(content: AgentMark(kind: kind, size: 13).environment(\.colorScheme, dark ? .dark : .light))
            renderer.scale = 3
            data = renderer.cgImage.flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) }
        }
        let made = data.map { "data:image/png;base64," + $0.base64EncodedString() } ?? ""
        agentIcons[key] = made
        return made
    }

    /// A run as the page shows it; nil once its output was cleared.
    static func output(_ run: CommandRun) -> [String: Any]? {
        guard !run.cleared else { return nil }
        let printed = run.printed()
        var output: [String: Any] = [
            "run": run.id.uuidString, "name": run.command.title, "cut": printed.isCut, "elapsed": run.elapsed, "stopping": run.stopping,
            "asks": printed.endsMidLine,
            "lines": printed.lines.suffix(RunOutput.most).map { line in
                line.map { span -> [String: Any] in
                    var part: [String: Any] = ["t": span.text]
                    switch span.style.ink {
                    case .named(let index): part["c"] = index
                    case .own(let rgb): part["c"] = String(format: "#%06X", rgb)
                    case nil: break
                    }
                    if span.style.bold { part["b"] = true }
                    if span.style.faint { part["f"] = true }
                    return part
                }
            },
        ]
        switch run.state {
        case .running: output["state"] = "running"
        case .passed: output["state"] = "passed"
        case .stopped: output["state"] = "stopped"
        case .failed(let code):
            output["state"] = "failed"
            output["code"] = Int(code)
            // The shell's own words for this are "command not found".
            if code == 127, let program = run.command.command.split(separator: " ").first {
                output["note"] = "\(program) isn’t installed, or your shell can’t find it."
            }
        }
        return output
    }

    private static func tabSize(_ indent: String) -> Int {
        indent == "\t" ? 4 : max(indent.count, 1)
    }

    /// The page answers an opened or replaced text with its length; a
    /// different one means it evened out mixed line endings, and its text is
    /// the one to keep.
    private func check(_ document: EditorDocument, length: Any?, revision: Int) {
        guard let length = length as? Int, length >= 0, length != document.text.utf16.count else { return }
        refetch(document, revision: revision)
    }

    private func refetch(_ document: EditorDocument, revision: Int) {
        call("return agentman.text(id)", ["id": document.id.uuidString]) { text in
            guard let text = text as? String, document.revision == revision else { return }
            document.adopt(text)
        }
    }

    // MARK: - Commands

    /// Selects a range in a file once it is in front, which a file just
    /// opened is not yet, and gives it the keyboard.
    func reveal(_ id: UUID, line: Int, column: Int, length: Int) {
        pendingReveal = (id, line, column, length)
        revealPending()
    }

    private func revealPending() {
        guard ready, let pending = pendingReveal, shown == pending.id, opened[pending.id] != nil else { return }
        pendingReveal = nil
        call("agentman.reveal(id, line, column, length)",
             ["id": pending.id.uuidString, "line": pending.line, "column": pending.column, "length": pending.length])
        focus()
    }

    /// Gives the editor the keyboard, as Vim's Ctrl-W l does.
    func focus() {
        guard ready else { return }
        webView.window?.makeFirstResponder(webView)
        call("agentman.focus()")
    }

    /// Runs one of Monaco's actions in the file in front.
    func run(_ action: String) {
        guard ready else { return }
        webView.window?.makeFirstResponder(webView)
        call("agentman.run(action)", ["action": action])
    }

    @objc private func runMenuAction(_ item: NSMenuItem) {
        guard let action = item.representedObject as? String else { return }
        if action == "agentman.fixProblems" { Task { await store?.fixProblems() } } else { run(action) }
    }

    // MARK: - The page's messages

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let type = body["type"] as? String else { return }
        switch type {
        case "ready":
            ready = true
            opened = [:]
            marked = []
            layout = []
            layoutFront = 0
            fontSize = 0
            vim = nil
            hints = nil
            sendTheme()
            sync(tabs: wanted.tabs, panes: wanted.panes, focused: wanted.focused, fontSize: wanted.fontSize, vim: wanted.vim, hints: wanted.hints)
            connectLanguages()
        case "changes":
            guard let document = document(body["id"]), let gen = body["gen"] as? Int,
                  let raw = body["changes"] as? [[String: Any]], let length = body["length"] as? Int
            else { return }
            // Edits made before the text was replaced from outside are gone
            // from the page too.
            guard gen == document.revision else { return }
            let changes = raw.compactMap { change -> EditorDocument.Change? in
                guard let offset = change["offset"] as? Int, let count = change["length"] as? Int,
                      let text = change["text"] as? String else { return nil }
                return EditorDocument.Change(offset: offset, length: count, text: text)
            }
            if changes.count != raw.count || !document.apply(changes, expecting: length) {
                refetch(document, revision: gen)
            }
            store?.codeChanged()
        case "pane":
            // A split clicked into: its file is the one in front.
            guard let index = body["index"] as? Int else { return }
            layoutFront = index
            store?.focusPane(index)
        case "closePane":
            guard let index = body["index"] as? Int else { return }
            store?.closePane(index)
        case "panes":
            guard let frames = body["frames"] as? [[String: Any]] else { return }
            let next: [ClosedRange<CGFloat>] = frames.compactMap { frame in
                guard let x = (frame["x"] as? NSNumber)?.doubleValue, let width = (frame["width"] as? NSNumber)?.doubleValue else { return nil }
                return CGFloat(x)...CGFloat(x + width)
            }
            if store?.paneFrames != next { store?.paneFrames = next }
        case "cursor":
            guard let document = document(body["id"]), let line = body["line"] as? Int, let column = body["column"] as? Int
            else { return }
            if document.line != line { document.line = line }
            if document.column != column { document.column = column }
            let start = body["selStart"] as? Int ?? 0, end = body["selEnd"] as? Int ?? 0
            let picked: ClosedRange<Int>? = start > 0 && end >= start ? start...end : nil
            if document.selectedLines != picked { document.selectedLines = picked }
        case "menu":
            guard let x = body["x"] as? Double, let y = body["y"] as? Double, let items = body["items"] as? [[String: Any]]
            else { return }
            // After this message returns: the menu tracks the mouse until it closes.
            DispatchQueue.main.async { [weak self] in self?.showMenu(items, at: NSPoint(x: x, y: y)) }
        case "language":
            guard let document = document(body["id"]), let name = body["name"] as? String,
                  let state = body["state"] as? String else { return }
            let status = LanguageStatus(name: name, language: body["language"] as? String ?? "", state: state,
                                        detail: body["detail"] as? String ?? "")
            if document.language != status { document.language = status }
        case "problems":
            guard let document = document(body["id"]) else { return }
            let problems = Problems(errors: body["errors"] as? Int ?? 0, warnings: body["warnings"] as? Int ?? 0)
            if document.problems != problems { document.problems = problems }
        case "open":
            // Go to Definition, into another file.
            guard let path = body["path"] as? String else { return }
            store?.open(fileAt: URL(fileURLWithPath: path))
        case "vim":
            // The mode, or none once Vim is off.
            store?.vimMode = body["mode"] as? String
            store?.vimKeys = ""
        case "vimKeys":
            store?.vimKeys = body["keys"] as? String ?? ""
        case "command":
            guard let name = body["name"] as? String else { return }
            store?.vimCommand(name, path: body["path"] as? String)
        case "clipboard":
            // A Vim yank, on the Mac's clipboard too.
            guard let text = body["text"] as? String else { return }
            Clipboard.copy(text)
        case "lspClosed":
            // am serve went away, or restarted: find it again.
            connectLanguages(after: .seconds(2))
        case "run":
            // ▶ in the margin, or a button on the output below the code.
            guard let document = document(body["id"]), let store else { return }
            switch body["action"] as? String {
            case "run": Task { await store.runFile(document) }
            case "stop": store.stopFile(document)
            case "clear": store.clearOutput(of: document)
            case "terminal": store.showRunInTerminal(document)
            case "open":
                if let page = body["url"] as? String {
                    guard let url = URL(string: page), ["http", "https"].contains(url.scheme) else { return }
                    return LocalPage.open(url)
                }
                guard let path = body["path"] as? String, let line = body["line"] as? Int else { return }
                store.open(place: path, line: line, column: body["column"] as? Int ?? 1, from: document)
            default: break
            }
        case "tests":
            // A mark beside a test, or a button on a failure's card.
            guard let document = document(body["id"]), let store else { return }
            let card = (body["card"] as? String).flatMap(UUID.init(uuidString:))
            switch body["action"] as? String {
            case "run": store.runTests(document, only: body["name"] as? String)
            case "stop": store.stopTests(document)
            case "fix": if let card { store.fixTest(card, in: document) }
            case "close":
                guard let card else { return }
                document.tests.close(card: card)
                showTests(of: document)
            case "open":
                guard let path = body["path"] as? String, let line = body["line"] as? Int else { return }
                store.open(place: path, line: line, column: body["column"] as? Int ?? 1, from: document, folder: document.tests.folder)
            default: break
            }
        case "log":
            Self.log.error("page: \(String(describing: body["message"] ?? ""), privacy: .public)")
        default:
            break
        }
    }

    /// What the page asks and waits for: a file's text to preview, or edits
    /// to files that aren't open.
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage,
                               replyHandler: @escaping @MainActor @Sendable (Any?, String?) -> Void) {
        guard let body = message.body as? [String: Any], let type = body["type"] as? String else {
            return replyHandler(nil, nil)
        }
        switch type {
        case "read":
            guard let path = body["path"] as? String else { return replyHandler(nil, nil) }
            replyHandler(read(path), nil)
        case "edit":
            guard let files = body["files"] as? [[String: Any]] else { return replyHandler(false, nil) }
            replyHandler(edit(files), nil)
        default:
            replyHandler(nil, nil)
        }
    }

    /// A file's text, as the editor has it when it's open, else from disk.
    private func read(_ path: String) -> String? {
        let url = URL(fileURLWithPath: path).standardizedFileURL
        if let open = store?.documents.first(where: { $0.url.standardizedFileURL == url && $0.kind == .text }) {
            return open.text
        }
        guard let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int,
              size <= EditorDocument.maxBytes, let data = try? Data(contentsOf: url)
        else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Edits from a language server to files in the folder that aren't open,
    /// a rename's say: they open in tabs behind, unsaved, for the user to save.
    private func edit(_ files: [[String: Any]]) -> Bool {
        guard let store else { return false }
        var targets: [(EditorDocument, [EditorDocument.LineEdit])] = []
        for file in files {
            guard let path = file["path"] as? String, let inside = store.relativePath(of: URL(fileURLWithPath: path)),
                  let raw = file["edits"] as? [[String: Any]]
            else { return false }
            let edits = raw.compactMap { edit -> EditorDocument.LineEdit? in
                guard let range = edit["range"] as? [String: Any], let start = range["start"] as? [String: Any],
                      let end = range["end"] as? [String: Any], let text = edit["newText"] as? String,
                      let startLine = start["line"] as? Int, let startCharacter = start["character"] as? Int,
                      let endLine = end["line"] as? Int, let endCharacter = end["character"] as? Int
                else { return nil }
                return EditorDocument.LineEdit(startLine: startLine, startCharacter: startCharacter,
                                               endLine: endLine, endCharacter: endCharacter, text: text)
            }
            guard edits.count == raw.count else { return false }
            targets.append((store.openInBackground(inside), edits))
        }
        return targets.allSatisfy { $0.0.apply($0.1) }
    }

    private func document(_ id: Any?) -> EditorDocument? {
        guard let id = id as? String, let uuid = UUID(uuidString: id) else { return nil }
        return store?.documents.first { $0.id == uuid }
    }

    /// The right-click menu, native, from what the page says applies.
    private func showMenu(_ items: [[String: Any]], at point: NSPoint) {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for item in items {
            let id = item["id"] as? String ?? "-"
            if id == "-" {
                menu.addItem(.separator())
                continue
            }
            let title = item["title"] as? String ?? id
            let entry: NSMenuItem
            switch id {
            // The web view's own, as from the Edit menu.
            case "cut": entry = NSMenuItem(title: title, action: #selector(NSText.cut(_:)), keyEquivalent: "x")
            case "copy": entry = NSMenuItem(title: title, action: #selector(NSText.copy(_:)), keyEquivalent: "c")
            case "paste": entry = NSMenuItem(title: title, action: #selector(NSText.paste(_:)), keyEquivalent: "v")
            default:
                entry = NSMenuItem(title: title, action: #selector(runMenuAction(_:)), keyEquivalent: "")
                entry.target = self
                entry.representedObject = id
            }
            entry.isEnabled = item["enabled"] as? Bool ?? true
            menu.addItem(entry)
        }
        guard !menu.items.isEmpty else { return }
        let location = NSPoint(x: point.x, y: webView.isFlipped ? point.y : webView.bounds.height - point.y)
        menu.popUp(positioning: nil, at: location, in: webView)
    }

    // MARK: - Look

    private func sendTheme() {
        guard ready else { return }
        call("agentman.configure({ theme })", ["theme": EditorTheme.make(for: webView.effectiveAppearance)])
        // An agent's mark is drawn in the theme's colours.
        for document in store?.documents ?? [] where marked.contains(document.id) { showTests(of: document) }
    }

    // MARK: - The web view

    /// Picks whole lines in the file in front.
    func selectLines(_ id: UUID, _ lines: ClosedRange<Int>) {
        call("agentman.selectLines(id, first, last)", ["id": id.uuidString, "first": lines.lowerBound, "last": lines.upperBound])
    }

    /// The names in the project that match, best first as each language's
    /// server has them; nil with no server to ask.
    func symbols(_ query: String) async -> [ProjectSymbol]? {
        guard ready else { return nil }
        return await withCheckedContinuation { done in
            call("return await agentman.symbols(query)", ["query": query]) { answer in
                done.resume(returning: (answer as? [[String: Any]])?.compactMap(ProjectSymbol.init))
            }
        }
    }

    /// The text picked in the file in front.
    func selectionText(then done: @escaping (String) -> Void) {
        call("return agentman.selection()") { done($0 as? String ?? "") }
    }

    private func call(_ body: String, _ arguments: [String: Any] = [:], then done: ((Any?) -> Void)? = nil) {
        webView.callAsyncJavaScript(body, arguments: arguments, in: nil, in: .page) { result in
            switch result {
            case .success(let value): done?(value)
            case .failure(let error):
                Self.log.error("\(body, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
                done?(nil)
            }
        }
    }

    /// The page is the editor's alone: links in it open in the browser.
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        guard let url = action.request.url, url.scheme != EditorScheme.scheme else { return decisionHandler(.allow) }
        if ["http", "https"].contains(url.scheme) { NSWorkspace.shared.open(url) }
        decisionHandler(.cancel)
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = action.request.url, ["http", "https"].contains(url.scheme) { NSWorkspace.shared.open(url) }
        return nil
    }

    /// WebKit ended the page's process (memory pressure, a crash): load it
    /// again and reopen every tab from Swift's text.
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        load()
    }
}

/// The web view, telling its controller when light and dark change.
final class EditorWebView: WKWebView {
    var onAppearance: (() -> Void)?

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        onAppearance?()
    }
}

/// WebKit keeps its message handlers; this keeps the controller free to go.
private final class WeakMessageHandler: NSObject, WKScriptMessageHandler, WKScriptMessageHandlerWithReply {
    private weak var target: MonacoController?

    init(_ target: MonacoController) {
        self.target = target
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(controller, didReceive: message)
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage,
                               replyHandler: @escaping @MainActor @Sendable (Any?, String?) -> Void) {
        guard let target else { return replyHandler(nil, nil) }
        target.userContentController(controller, didReceive: message, replyHandler: replyHandler)
    }
}

/// agentman-editor://app/…: the page from Resources/EditorWeb, and the
/// app's own code font under fonts/.
final class EditorScheme: NSObject, WKURLSchemeHandler {
    static let scheme = "agentman-editor"

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        guard let url = task.request.url, let file = Self.file(for: url), let data = try? Data(contentsOf: file) else {
            task.didFailWithError(URLError(.fileDoesNotExist))
            return
        }
        let headers = ["Content-Type": Self.type(of: file), "Content-Length": String(data.count), "Cache-Control": "no-cache"]
        task.didReceive(HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers)!)
        task.didReceive(data)
        task.didFinish()
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {}

    static func file(for url: URL) -> URL? {
        let path = url.path
        if path.hasPrefix("/fonts/") {
            let name = (path as NSString).lastPathComponent
            return Bundle.main.url(forResource: (name as NSString).deletingPathExtension, withExtension: "ttf")
        }
        guard let root = Bundle.main.resourceURL?.appendingPathComponent("EditorWeb", isDirectory: true).standardizedFileURL
        else { return nil }
        let file = root.appendingPathComponent(String(path.drop { $0 == "/" })).standardizedFileURL
        // Nothing outside the page's folder.
        guard file.path.hasPrefix(root.path + "/") else { return nil }
        return file
    }

    static func type(of file: URL) -> String {
        switch file.pathExtension.lowercased() {
        case "html": "text/html; charset=utf-8"
        case "js", "mjs": "text/javascript; charset=utf-8"
        case "css": "text/css; charset=utf-8"
        case "ttf": "font/ttf"
        case "json", "map": "application/json"
        case "svg": "image/svg+xml"
        case "png": "image/png"
        default: "application/octet-stream"
        }
    }
}

/// Monaco's colours, from the app's palette, for one appearance.
enum EditorTheme {
    static func make(for appearance: NSAppearance) -> [String: Any] {
        var theme: [String: Any] = [:]
        appearance.performAsCurrentDrawingAppearance {
            let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let clear = "#00000000"
            let colors: [String: String] = [
                "editor.background": hex(EditorInk.code),
                "editor.foreground": hex(Palette.text),
                "editorGutter.background": hex(EditorInk.code),
                "editorLineNumber.foreground": hex(Palette.faint),
                "editorLineNumber.activeForeground": hex(Palette.textSecondary),
                "editor.lineHighlightBackground": hex(Palette.text, 0.045),
                "editor.lineHighlightBorder": clear,
                "editorCursor.foreground": hex(Palette.text),
                "editor.selectionBackground": Look.site ? hex(EditorInk.selection) : hex(Palette.working, 0.25),
                "editor.inactiveSelectionBackground": Look.site ? hex(EditorInk.selection) : hex(Palette.working, 0.14),
                "editor.selectionHighlightBackground": hex(Palette.working, 0.1),
                "editor.wordHighlightBackground": hex(Palette.working, 0.1),
                "editor.wordHighlightStrongBackground": hex(Palette.working, 0.16),
                "editor.findMatchBackground": hex(Palette.needsYou, 0.4),
                "editor.findMatchHighlightBackground": hex(Palette.needsYou, 0.18),
                "editorBracketMatch.background": hex(Palette.working, 0.12),
                "editorBracketMatch.border": clear,
                "editorIndentGuide.background1": hex(Palette.line),
                "editorIndentGuide.activeBackground1": hex(Palette.faint, 0.6),
                "editorWhitespace.foreground": hex(Palette.faint, 0.5),
                "editorOverviewRuler.border": clear,
                // What changed since git last had the file, as the tree marks files.
                "editorGutter.addedBackground": hex(Palette.ok),
                "editorGutter.modifiedBackground": hex(Palette.gitModified),
                "editorGutter.deletedBackground": hex(Palette.error),
                "editorError.foreground": hex(Palette.error),
                "editorWarning.foreground": hex(Palette.needsYou),
                "editorInfo.foreground": hex(Palette.working),
                "editorLink.activeForeground": hex(Palette.workingText),
                "editorCodeLens.foreground": hex(Palette.muted),
                "editorWidget.background": hex(Palette.surface),
                "editorWidget.foreground": hex(Palette.text),
                "editorWidget.border": hex(Palette.line),
                "editorHoverWidget.background": hex(Palette.surface),
                "editorHoverWidget.border": hex(Palette.line),
                "editorSuggestWidget.background": hex(Palette.surface),
                "editorSuggestWidget.border": hex(Palette.line),
                "editorSuggestWidget.selectedBackground": hex(Palette.working, 0.12),
                "editorSuggestWidget.highlightForeground": hex(Palette.workingText),
                // Go to Line and Go to Symbol, as the app's own palette.
                "quickInput.background": hex(Palette.surface),
                "quickInput.foreground": hex(Palette.text),
                "quickInputTitle.background": hex(Palette.surface),
                "quickInputList.focusBackground": hex(EditorInk.row),
                "quickInputList.focusForeground": hex(Palette.text),
                "quickInputList.focusIconForeground": hex(Palette.text),
                "pickerGroup.border": hex(Palette.line),
                "pickerGroup.foreground": hex(Palette.muted),
                "input.foreground": hex(Palette.text),
                "input.placeholderForeground": hex(Palette.faint),
                "list.hoverBackground": hex(Palette.fill),
                "list.highlightForeground": hex(Palette.workingText),
                "input.background": hex(Palette.paper),
                "input.border": hex(Palette.line),
                "inputOption.activeBorder": hex(Palette.working),
                "focusBorder": hex(Palette.working, 0.6),
                "widget.shadow": dark ? "#00000066" : "#0000001F",
                "scrollbarSlider.background": hex(Palette.text, 0.12),
                "scrollbarSlider.hoverBackground": hex(Palette.text, 0.2),
                "scrollbarSlider.activeBackground": hex(Palette.text, 0.28),
                "peekView.border": hex(Palette.working, 0.6),
                "peekViewTitle.background": hex(EditorInk.side),
                "peekViewEditor.background": hex(EditorInk.code),
                "peekViewEditorGutter.background": hex(EditorInk.code),
                "peekViewResult.background": hex(EditorInk.side),
                "peekViewEditor.matchHighlightBackground": hex(Palette.needsYou, 0.3),
                "peekViewResult.matchHighlightBackground": hex(Palette.needsYou, 0.3),
                "peekViewResult.selectionBackground": hex(Palette.working, 0.14),
            ]
            // What each piece of code is, by role (editor-web/src/roles.ts):
            // keywords and built-in types violet, types blue, functions gold,
            // properties and keys cyan, strings green, numbers orange.
            let syntax: [String: String] = [
                "text": hex(Palette.text),
                "comment": hex(Palette.codeComment),
                "string": hex(Palette.codeString),
                "string.escape": hex(Palette.codeNumber),
                "regexp": hex(Palette.codeString),
                "number": hex(Palette.codeNumber),
                "constant": hex(Palette.codeKeyword),
                "keyword": hex(Palette.codeKeyword),
                "operator": hex(Palette.text),
                "type": hex(Palette.codeType),
                "type.primitive": hex(Palette.codeKeyword),
                "function": hex(Palette.codeFunction),
                "property": hex(Palette.codeProperty),
                "tag": hex(Palette.codeKeyword),
                "delimiter.tag": hex(Palette.faint),
                "heading": hex(Palette.codeKeyword),
                "markup.bold": hex(Palette.text),
                "markup.italic": hex(Palette.text),
                "markup.strike": hex(Palette.muted),
                "link": hex(Palette.codeType),
                "diff.inserted": hex(Palette.codeString),
                "diff.deleted": hex(Palette.errorText),
                "diff.changed": hex(Palette.codeNumber),
                "invalid": hex(Palette.errorText),
            ]
            // What a run printed, below the code (editor-web/src/output.ts).
            let run: [String: String] = [
                "background": hex(Look.site ? EditorInk.side : Color(light: 0xF8F8F8, dark: 0x161616)),
                "border": hex(Look.site ? EditorInk.edge : Color(light: 0xE4E4E4, dark: 0x282828)),
                "hover": hex(Look.site ? EditorInk.row : Color(light: 0xECECEC, dark: 0x262626)),
                "bar": hex(Look.site ? EditorInk.edge : Color(light: 0xC6C6C6, dark: 0x4A4A4A)),
                "text": hex(Color(light: 0x2A2A2A, dark: 0xE2E2E2)),
                "label": hex(Color(light: 0x3C3C3C, dark: 0xCFCFCF)),
                "icon": hex(Color(light: 0x737373, dark: 0x949494)),
                "muted": hex(Color(light: 0x6E6E6E, dark: 0x8A8A8A)),
                "error": hex(Palette.error),
                "errorText": hex(Palette.errorText),
                "passed": hex(Palette.ok),
            ]
            let ansi = (dark ? AgentmanTerminalView.dark : AgentmanTerminalView.light).map { String(format: "#%06X", $0) }
            theme = ["dark": dark, "colors": colors, "syntax": syntax, "run": run, "ansi": ansi]
        }
        return theme
    }

    /// #RRGGBBAA, as the appearance in use draws the colour.
    private static func hex(_ color: Color, _ alpha: Double = 1) -> String {
        guard let rgb = NSColor(color).usingColorSpace(.sRGB) else { return "#000000" }
        let channels = [rgb.redComponent, rgb.greenComponent, rgb.blueComponent, rgb.alphaComponent * alpha]
        return "#" + channels.map { String(format: "%02X", Int(($0 * 255).rounded())) }.joined()
    }
}

