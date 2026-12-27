import AppKit
import SwiftUI

extension FocusedValues {
    /// The editor of the window in front, for the menu's Save and Go to File.
    @Entry var editorStore: EditorStore?
}

/// Opens a folder in the editor, at a file when one is given.
enum EditorOpener {
    /// Opens a folder's editor, with a file in front; showingAgent puts the
    /// agent working on the folder in the panel, as `am open` asks.
    @MainActor
    static func open(folder: String, file: String? = nil, showingAgent: Bool = false, with openWindow: OpenWindowAction) {
        let store = EditorRegistry.shared.store(for: folder)
        if let file, !file.isEmpty { store.open(file) }
        if showingAgent { store.showsFolderAgent = true }
        openWindow(id: "editor", value: store.root.path)
    }

    /// The links an editor opens, as their starts: a folder (`am open`,
    /// `am .`) and a folder's terminal.
    static let links: Set<String> = ["agentman://edit", "agentman://terminal"]
    /// What an editor window takes itself: those links, and files from
    /// Finder.
    static let opens = links.union(["file://"])

    /// Opens a file from Finder (FileOpener.swift), or what an editor link
    /// asks for:
    /// agentman://edit?folder=…&file=…&agent=here, as `am open` sends, or
    /// agentman://terminal?folder=…. False for any other link.
    @MainActor
    @discardableResult
    static func open(link url: URL, with openWindow: OpenWindowAction) -> Bool {
        if url.isFileURL {
            open(file: url, with: openWindow)
            return true
        }
        guard let link = EditorLink(url) else { return false }
        guard let folder = link.folder else { return true }
        if link.terminal {
            openTerminal(folder: folder, with: openWindow)
        } else {
            open(folder: folder, file: link.file, showingAgent: link.showingAgent, with: openWindow)
        }
        return true
    }

    /// Opens the folder's editor with its terminal showing.
    @MainActor
    static func openTerminal(folder: String, with openWindow: OpenWindowAction) {
        let store = EditorRegistry.shared.store(for: folder)
        store.showTerminal = true
        openWindow(id: "editor", value: store.root.path)
    }

    @MainActor
    static func chooseFolder() -> String? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.directoryURL = URL(fileURLWithPath: NSHomeDirectory())
        panel.message = "Choose a folder to open in the editor"
        panel.prompt = "Open"
        return panel.runModal() == .OK ? panel.url?.path : nil
    }
}

/// What one of the editor's links asks for (EditorOpener.links): a folder,
/// a file in it, the agent working there, or the folder's terminal.
struct EditorLink: Equatable {
    var folder: String?
    var file: String?
    var showingAgent = false
    var terminal = false

    /// Nil for a link that isn't the editor's.
    init?(_ url: URL) {
        guard url.scheme == "agentman", let host = url.host(), EditorOpener.links.contains("agentman://" + host) else { return nil }
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { items.first(where: { $0.name == name })?.value }
        folder = value("folder")
        file = value("file").flatMap { $0.isEmpty ? nil : $0 }
        showingAgent = value("agent") == "here"
        terminal = host == "terminal"
    }

    init(folder: String?, file: String? = nil, showingAgent: Bool = false, terminal: Bool = false) {
        self.folder = folder
        self.file = file
        self.showingAgent = showingAgent
        self.terminal = terminal
    }
}

/// A small editor for one folder: its files in a tree with what git says
/// changed, the files open in tabs, and a status bar, in the manner of VS
/// Code, Zed and the code views in v0 and AI Studio.
struct EditorWindow: View {
    @State private var headerLeading: CGFloat = 82
    @Environment(AgentsStore.self) private var agents
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openWindow) private var openWindow
    @State private var store: EditorStore
    @State private var keyMonitor: Any?
    @AppStorage("terminalHeight") private var terminalHeight = 260.0
    @AppStorage("agentPanelWidth") private var panelWidth = 400.0
    /// The sidebar, shown or folded away (⌘B), and as wide as it was dragged.
    @AppStorage(EditorWindow.filesKey) private var showFiles = true
    static let filesKey = "editorFilesOpen"
    @AppStorage("editorSideWidth") private var sideWidth = EditorWindow.sideDefault
    /// The window's size, kept as it changes, for what is sized by it.
    @State private var size = CGSize(width: 1200, height: 800)

    /// The least the window is: the tree (240) and room for the code (320),
    /// with the status bar's room; and with the agent's panel (300) open.
    static let minimumWidth: CGFloat = 640
    static let minimumWithPanel: CGFloat = 880
    static let minimumHeight: CGFloat = 420
    /// The most of the window the agent's panel takes, so the code keeps
    /// room beside it.
    static let panelShare = 0.4

    /// The agent's panel as dragged, but no more than its share of the
    /// window, nor than leaves the tree and the code their room; never under
    /// its own least.
    static func panelWidth(dragged: Double, window: CGFloat) -> CGFloat {
        let room = window - 240 - 320 - 2
        return max(CGFloat(ColumnDivider.minimum), min(CGFloat(dragged), window * panelShare, room))
    }

    static let sideDefault = 264.0
    static let sideMinimum: CGFloat = 200

    /// The sidebar as dragged, but no wider than leaves the code its room
    /// beside the agent's panel; never under its own least.
    static func sideWidth(dragged: Double, window: CGFloat, panel: CGFloat) -> CGFloat {
        max(sideMinimum, min(CGFloat(dragged), 480, window - panel - 320 - 2))
    }

    /// The least and default heights for the editor's bottom terminal.
    static let minimumTerminalHeight: CGFloat = 120
    static let defaultTerminalHeight: Double = 260

    /// The tallest the terminal may grow in a window this tall: up to 75% of
    /// the window, while leaving room above for the header, tabs, code, and
    /// status bar.
    static func maxTerminalHeight(window: CGFloat) -> CGFloat {
        max(minimumTerminalHeight, min(window * 0.75, window - 220))
    }

    /// The terminal as dragged, kept between its minimum and `maxTerminalHeight`.
    static func terminalHeight(dragged: Double, window: CGFloat) -> CGFloat {
        min(max(CGFloat(dragged), minimumTerminalHeight), maxTerminalHeight(window: window))
    }

    init(folder: String, client: DaemonClient) {
        let store = EditorRegistry.shared.store(for: folder)
        store.client = client
        _store = State(initialValue: store)
    }

    var body: some View {
        VStack(spacing: 0) {
            editorHeader
            HStack(spacing: 0) {
            if showFiles {
                let panel = store.showAgentPanel ? Self.panelWidth(dragged: panelWidth, window: size.width) : 0
                let side = Self.sideWidth(dragged: sideWidth, window: size.width, panel: panel)
                EditorSidebar(store: store)
                    .frame(width: side)
                    .overlay(alignment: .trailing) {
                        SideDivider(width: $sideWidth, now: side) { Self.sideWidth(dragged: $0, window: size.width, panel: panel) }
                    }
                    .zIndex(1)
            }

            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    VStack(spacing: 0) {
                        if !store.documents.isEmpty || store.changesSession != nil {
                            TabStrip(store: store)
                        }
                        if let document = store.active, !store.showingChanges, store.reviewPath == nil {
                            PathBar(store: store, document: document)
                            DiskBanner(document: document, close: { store.close(document) })
                        }
                        ZStack {
                            EditorPanes(store: store)
                                .opacity(store.reviewPath == nil ? 1 : 0)
                                .allowsHitTesting(store.reviewPath == nil)
                            if let document = store.active, document.kind != .text {
                                NonTextView(document: document)
                                    .modifier(InFrontPane(store: store))
                            }
                            if let document = store.active, document.isMarkdown, document.previewing {
                                MarkdownPreview(store: store, document: document)
                                    .modifier(InFrontPane(store: store))
                            }
                            if store.active == nil, store.panes.count == 1 {
                                EditorEmpty(store: store)
                            }
                            if let tab = store.workspaceTab, let id = store.changesSession {
                                EditorChanges(session: agents.session(id), tab: tab)
                            }
                            // Reviewing what changed, in place of the code.
                            if let path = store.reviewPath {
                                ReviewDiff(store: store, path: path).id(path)
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        if store.showTerminal {
                            let tallest = Self.maxTerminalHeight(window: size.height)
                            PanelDivider(
                                height: $terminalHeight,
                                maximum: Double(tallest),
                                minimum: Double(Self.minimumTerminalHeight),
                                defaultHeight: Self.defaultTerminalHeight,
                                under: EditorInk.code
                            )
                            .transition(.opacity)
                            TerminalPanel(store: store, hide: { store.showTerminal = false }, topLine: false, inEditor: true)
                                .frame(height: Self.terminalHeight(dragged: terminalHeight, window: size.height))
                                .transition(.move(edge: .bottom))
                        }
                    }
                    .frame(minWidth: 320)
                    .clipped()
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: store.showTerminal)
                    .overlay {
                        if store.quickOpen { GoToFile(store: store) }
                        if let begun = store.quickSymbols { FindName(store: store, begun: begun) }
                    }
                    // Agentman beside the code: the folder's agent, or any
                    // other, and Agentman itself.
                    if store.showAgentPanel {
                        AgentPanel(editor: store)
                            .frame(width: Self.panelWidth(dragged: panelWidth, window: size.width))
                            .overlay(alignment: .leading) {
                                ColumnDivider(width: $panelWidth, maximum: Self.panelWidth(dragged: .infinity, window: size.width))
                            }
                            .transition(.move(edge: .trailing).combined(with: .opacity))
                    }
                }
            }
            .background(EditorInk.code)
            .animation(.easeOut(duration: 0.18), value: store.showAgentPanel)
            }
            // Across the whole window, under the tree too, so what it says
            // has room at any width.
            StatusBar(store: store)
        }
        // Never narrower than what it shows: the tree, room for the code,
        // and the agent's panel when it is open. Opening the panel in a
        // narrow window widens the window.
        .frame(minWidth: store.showAgentPanel ? Self.minimumWithPanel : Self.minimumWidth, minHeight: Self.minimumHeight)
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
        .background(EditorInk.side)
        .ignoresSafeArea(.container, edges: .top)
        // ⌘K, over this editor: agents open in its panel.
        .overlay {
            if agents.showPalette, agents.paletteEditor == store.root.path {
                CommandPalette(editor: store)
            }
        }
        // An image from the agent panel, full size over the editor.
        .overlay {
            if let box = agents.lightbox, box.place == store.root.path {
                LightboxView(box: box)
            }
        }
        .animation(.easeOut(duration: 0.15), value: agents.lightbox?.id)
        .navigationTitle(store.name)
        .focusedSceneValue(\.editorStore, store)
        .background(WindowReader { window in
            WindowChrome.configure(window)
            headerLeading = WindowChrome.leading(window)
            // One window per folder. macOS can restore a second one beside
            // the first; it gives way, since both would show the same tabs
            // and only one can hold the editor's page.
            if let first = store.window, first !== window, first.isVisible {
                window.close()
            } else if store.window !== window {
                store.window = window
                store.monaco?.place()
            }
        })
        // Agents change files while the editor is open: the tree, git's
        // marks and the open files follow them.
        .task {
            while !Task.isCancelled {
                await store.refresh()
                try? await Task.sleep(for: .seconds(2))
            }
        }
        .onAppear(perform: installKeys)
        // A folder opened (`am .`) or a file from Finder while an editor is
        // open: the editor takes it, so a main window that was closed stays
        // closed. With no editor open, the main window takes it, as it takes
        // every other link.
        .onOpenURL { EditorOpener.open(link: $0, with: openWindow) }
        .handlesExternalEvents(preferring: EditorOpener.opens, allowing: EditorOpener.opens)
        .onChange(of: FolderAgentWait(asked: store.showsFolderAgent, loaded: agents.sessionsLoaded, sessions: agents.sessions.map(\.id)),
                  initial: true) {
            store.showFolderAgent(in: agents.sessions, loaded: agents.sessionsLoaded)
        }
        .onAppear {
            // For screenshots and tests: the tree's keys, a filter, marks or
            // the box for a new file.
            guard let tree = ProcessInfo.processInfo.environment["AGENTMAN_TREE"] else { return }
            for part in tree.split(separator: ";").map(String.init) {
                if part == "keys" { store.showTreeKeys = true }
                if part == "create" { store.creatingIn = "" }
                if part.hasPrefix("filter:") { store.treeFilter = String(part.dropFirst(7)) }
                if part.hasPrefix("mark:") { store.marked = Set(part.dropFirst(5).split(separator: ",").map(String.init)) }
            }
        }
        #if DEBUG
        .onAppear {
            // For comparisons with the cross-platform app (Debug builds):
            // the Markdown file in front rendered, Go to File, or a search.
            guard let editor = ProcessInfo.processInfo.environment["AGENTMAN_EDITOR"] else { return }
            for part in editor.split(separator: ";").map(String.init) {
                if part == "preview" { DispatchQueue.main.asyncAfter(deadline: .now() + 1) { store.togglePreview() } }
                if part == "goto" { store.quickOpen = true }
                if part.hasPrefix("search:") {
                    store.searchQuery = String(part.dropFirst(7))
                    store.showSearch()
                }
                if part == "changes" { store.showSide(.changes) }
            }
        }
        #endif
        .onDisappear {
            if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
            keyMonitor = nil
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { note in
            if let window = store.window, note.object as? NSWindow === window { store.saveThemselves() }
        }
        .confirmationDialog(
            store.closing.map { "Save the changes to \($0.name)?" } ?? "",
            isPresented: Binding(get: { store.closing != nil }, set: { if !$0 { store.closing = nil } })
        ) {
            if let document = store.closing {
                Button("Save") {
                    store.save(document) { store.close(document) }
                    store.closing = nil
                }
                Button("Don't Save", role: .destructive) { store.close(document) }
                Button("Cancel", role: .cancel) { store.closing = nil }
            }
        } message: {
            Text("Your unsaved changes will be lost if you don't save.")
        }
        .alert(store.problem ?? "", isPresented: Binding(get: { store.problem != nil }, set: { if !$0 { store.problem = nil } })) {
            Button("OK", role: .cancel) { store.problem = nil }
        }
    }

    /// The sidebar's button, the project and its branch, then the terminal's
    /// and the agent's buttons.
    private var editorHeader: some View {
        let place = ProjectGroups.project(of: store.root.path)
        return HStack(spacing: 8) {
            SideButton(.panelLeft, help: showFiles ? "Hide sidebar (⌘B)" : "Show sidebar (⌘B)", width: 28) { showFiles.toggle() }
                .padding(.trailing, 4)
            EditorHeaderTile(place: place, rootPath: store.root.path)
            HStack(spacing: 2) {
                Menu {
                    Button("Go to File…") { store.quickOpen = true }
                    Button("Open Another Folder…") {
                        if let folder = EditorOpener.chooseFolder() { EditorOpener.open(folder: folder, with: openWindow) }
                    }
                    Divider()
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([store.root]) }
                    Button("Copy Path") { store.copy(store.root.path, "path") }
                } label: {
                    HStack(spacing: 5) {
                        Text(place.name)
                            .font(Fonts.sans(13, .semibold))
                            .foregroundStyle(Palette.text)
                            .lineLimit(1)
                        Image(systemName: "chevron.down").font(.system(size: 8.5, weight: .semibold))
                    }
                    .padding(.horizontal, 6)
                }
                .menuStyle(.button)
                .buttonStyle(SideButtonStyle(width: nil))
                .menuIndicator(.hidden)
                .fixedSize()
                .layoutPriority(1)
                .help((store.root.path as NSString).abbreviatingWithTildeInPath)
                if let branch = store.branch {
                    Button { store.showSide(.changes) } label: {
                        HStack(spacing: 5) {
                            VectorIcon(glyph: .gitBranch, size: 14, weight: .regular)
                            Text(branch)
                                .font(Fonts.sans(13))
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        .padding(.horizontal, 6)
                    }
                    .buttonStyle(SideButtonStyle(width: nil))
                    .help("On branch \(branch). Click to see what changed.")
                    .contextMenu { Button("Copy Branch Name") { store.copy(branch, "branch name") } }
                }
            }
            .padding(.leading, -4)
            Spacer(minLength: 8)
            CommandBox(store: store)
                .padding(.trailing, 2)
            HStack(spacing: 2) {
                SideButton(.panelBottom, help: store.showTerminal ? "Hide terminal (⌃`)" : "Show terminal (⌃`)", width: 28) {
                    store.showTerminal.toggle()
                }
                SideButton(.panelRight, help: store.showAgentPanel ? "Hide agent (⌘L)" : "Show agent (⌘L)", width: 28) {
                    store.showAgentPanel.toggle()
                }
            }
        }
        .padding(.leading, headerLeading)
        .padding(.trailing, 8)
        .frame(height: 38)
        .background(EditorInk.side)
        .overlay(alignment: .bottom) { Rectangle().fill(EditorInk.line).frame(height: 1) }
        .zIndex(2)
    }

    /// ⌘W closes the tab in front, and the window once no tab is left; a
    /// review in front closes first, and not the file behind it. The middle
    /// button closes the tab under the pointer.
    private func installKeys() {
        guard keyMonitor == nil else { return }
        let store = self.store
        let agents = self.agents
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .otherMouseDown]) { event in
            if event.type == .otherMouseDown {
                guard event.window === store.window, event.buttonNumber == 2,
                      let document = store.documents.first(where: { $0.id == store.tabUnderPointer }) else { return event }
                store.requestClose(document)
                return nil
            }
            // ⌘Z and ⇧⌘Z in the tree undo and redo its file changes, as in
            // Finder, with Vim or without.
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.capsLock, .numericPad, .function])
            if event.window === store.window, let tree = store.treeView, store.window?.firstResponder === tree,
               flags == .command || flags == [.command, .shift], event.charactersIgnoringModifiers?.lowercased() == "z" {
                if flags.contains(.shift) { store.redoTreeChange() } else { store.undoTreeChange() }
                return nil
            }
            // Vim's keys in the tree, while it has the keyboard.
            if event.window === store.window, UserDefaults.standard.bool(forKey: "editorVim"),
               let tree = store.treeView, store.window?.firstResponder === tree,
               store.handleTreeKey(event) {
                return nil
            }
            guard event.window === store.window else { return event }
            // The user's own keys for a command.
            if event.type == .keyDown, let keys = CommandShortcut(event), let command = store.commands.command(for: keys) {
                if !event.isARepeat { store.run(command) }
                return nil
            }
            // ⌃Tab and ⌃⇧Tab go through the tabs, as in a browser.
            if event.keyCode == 48, flags == .control || flags == [.control, .shift] {
                store.showTab(flags.contains(.shift) ? -1 : 1)
                return nil
            }
            // Escape leaves a review, unless it's for something else.
            if event.keyCode == 53, flags.isEmpty, store.reviewPath != nil, !store.quickOpen, store.quickSymbols == nil, !agents.showPalette,
               agents.lightbox == nil, !store.escapeIsElsewhere {
                store.endReview()
                return nil
            }
            // In a review: F7 and ⇧F7 go from change to change, ⌘] and ⌘[
            // from file to file.
            if store.reviewPath != nil, !store.quickOpen, store.quickSymbols == nil, !agents.showPalette {
                if event.keyCode == 98, flags.isEmpty || flags == .shift {
                    store.stepInReview(flags == .shift ? -1 : 1)
                    return nil
                }
                if flags == .command, let key = event.charactersIgnoringModifiers, key == "]" || key == "[" {
                    if let path = store.reviewNeighbour(key == "]" ? 1 : -1) { store.review(path) }
                    return nil
                }
            }
            guard flags == .command, event.charactersIgnoringModifiers == "w" else { return event }
            if store.reviewPath != nil {
                store.endReview()
                return nil
            }
            if let tab = store.workspaceTab {
                store.closeWorkspace(tab)
                return nil
            }
            guard let document = store.active else { return event }
            store.requestClose(document)
            return nil
        }
    }
}

/// What showing the folder's agent waits on: being asked, and the agents.
private struct FolderAgentWait: Equatable {
    let asked: Bool
    let loaded: Bool
    let sessions: [String]
}

// MARK: - Title bar

private struct EditorHeaderTile: View {
    @Environment(AgentsStore.self) private var agents
    let place: (id: String, name: String)
    let rootPath: String

    var body: some View {
        let group = ProjectGroups.make(agents.sessions).first { $0.id == place.id }
            ?? ProjectGroup(id: place.id, name: place.name, folder: rootPath, sessions: [])
        ProjectTile(group: group, size: 18)
    }
}

/// A view of the file in front over its own split, below the split's title,
/// when the window is split; over the whole editor otherwise.
private struct InFrontPane: ViewModifier {
    let store: EditorStore

    func body(content: Content) -> some View {
        if store.panes.count > 1, store.paneFrames.indices.contains(store.focusedPane) {
            let frame = store.paneFrames[store.focusedPane]
            content
                .frame(width: frame.upperBound - frame.lowerBound)
                .padding(.top, 26)
                .offset(x: frame.lowerBound)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else {
            content
        }
    }
}

// MARK: - Tabs

private struct TabStrip: View {
    @Environment(AgentsStore.self) private var agents
    let store: EditorStore

    /// The agent the tabs are for: the one they're open on, or the one in
    /// the panel, or the one working on this folder.
    private var agent: String? {
        if let open = store.changesSession { return open }
        if case .agent(let id)? = store.panelRoute { return id }
        return AgentPanel.agent(for: store.root.path, in: agents.sessions)?.id
    }

    /// The file whose tab is the open one: while a review is in front, the
    /// file it's of.
    private var front: UUID? {
        if store.showingChanges { return nil }
        guard let path = store.reviewPath else { return store.activeID }
        return store.documents.first { $0.path == path }?.id
    }

    var body: some View {
        // Two tabs with one name show their folders too.
        let names = Dictionary(grouping: store.documents, by: \.name)
        HStack(spacing: 0) {
        ScrollViewReader { proxy in
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 0) {
                if !store.workspaceTabs.isEmpty, let agent {
                    HStack(spacing: 4) {
                        ForEach(store.workspaceTabs) { item in
                            PanelTab(tab: item, selected: item == store.workspaceTab,
                                     select: { store.showWorkspace(item, of: agent) },
                                     close: { store.closeWorkspace(item) })
                        }
                    }
                    .padding(.leading, 10)
                    .padding(.trailing, 8)
                    if !store.documents.isEmpty {
                        Rectangle().fill(EditorInk.line).frame(width: 1, height: 18)
                    }
                }
                ForEach(store.documents) { document in
                    EditorTab(store: store, document: document, active: document.id == front,
                              folder: (names[document.name]?.count ?? 0) > 1 ? (document.path as NSString).deletingLastPathComponent : nil)
                        .id(document.id)
                }
            }
        }
        // The open tab in view, once a new one has its place in the row.
        .onChange(of: front, initial: true) { _, front in
            guard let front else { return }
            DispatchQueue.main.async { proxy.scrollTo(front) }
        }
        }
            Spacer(minLength: 0)
            if let file = store.runnableFile { RunFileButton(store: store, document: file) }
            if store.active != nil {
                SideButton(.columns, help: "Split editor (⌘\\)", width: 28) { store.split() }
                    .disabled(store.panes.count >= EditorStore.maxPanes)
                    .padding(.trailing, 8)
            }
        }
        .padding(.leading, 8)
        .frame(height: 36)
        .background {
            EditorInk.side.overlay(alignment: .bottom) { Rectangle().fill(EditorInk.line).frame(height: 1) }
        }
        // Right-click past the tabs: all of them at once.
        .contextMenu {
            Button("Close All") { store.closeAll() }
            Button("Close Saved") { store.closeSaved() }
            if let active = store.active {
                Button("Close Others") { store.closeOthers(than: active) }
            }
        }
    }
}

/// ▶ at the end of the tabs: runs the file in front, and stops it while it
/// runs.
private struct RunFileButton: View {
    let store: EditorStore
    let document: EditorDocument
    /// Running for long enough to stop: most are over in a blink.
    @State private var stops: UUID?

    var body: some View {
        // With no `main`, it runs the tests.
        let tests = document.runnable == nil
        let run = tests ? document.tests.run : store.run(of: document)
        let running = run?.isRunning == true ? run?.id : nil
        Group {
            if let running, stops == running {
                Button { if tests { store.stopTests(document) } else { store.stopFile(document) } } label: { StopSquare(size: 10).opacity(run?.stopping == false ? 1 : 0.45) }
                    .buttonStyle(SideButtonStyle(width: 28))
                    .help("Stop \(document.name)")
                    .accessibilityLabel("Stop \(document.name)")
            } else {
                SideButton(.play, help: tests ? "Run the tests in \(document.name) (⌘R)" : "Run \(document.name) (⌘R)", width: 28) { Task { await store.runFile(document) } }
            }
        }
        .task(id: running) {
            guard let running, stops != running else { return }
            if (run?.elapsed ?? 0) < 0.3 { try? await Task.sleep(for: .milliseconds(300)) }
            if !Task.isCancelled { stops = running }
        }
    }
}

/// Keeps up with whether each file showing can be run, a moment after the
/// last edit. Apart from the views, so typing redraws none of them.
private struct RunnableWatch: View {
    let store: EditorStore
    let document: EditorDocument

    private struct Key: Equatable {
        let path: String
        let edits: Int
    }

    var body: some View {
        Color.clear.frame(width: 0, height: 0)
            .task(id: Key(path: document.path, edits: document.edits)) {
                if document.runnable != nil || document.edits > 1 { try? await Task.sleep(for: .milliseconds(300)) }
                if !Task.isCancelled { await store.updateRunnable(document) }
            }
    }
}

/// An agent's Diff or History, in place of the code. The code stays open
/// behind it, with its scroll and undo, for when this closes.
private struct EditorChanges: View {
    @Environment(AgentsStore.self) private var agents
    let session: Session?
    let tab: RightPanelTab

    var body: some View {
        Group {
            if let session {
                switch tab {
                case .history:
                    HistoryPanel(sessionID: session.id, cwd: session.cwd, state: session.state, activity: agents.activity(session.id).at)
                        .equatable()
                        .id(session.id)
                default:
                    DiffPanel(sessionID: session.id, cwd: session.cwd, state: session.state, activity: agents.activity(session.id).at)
                        .equatable()
                        .id(session.id)
                }
            } else {
                Text("This agent's changes are no longer available.")
                    .font(TextStyle.caption)
                    .foregroundStyle(Palette.muted)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Palette.surface)
    }
}

private struct EditorTab: View {
    let store: EditorStore
    let document: EditorDocument
    let active: Bool
    let folder: String?
    @State private var hovering = false

    var body: some View {
        Button { store.activate(document) } label: { face }
            .buttonStyle(AsDrawnButtonStyle())
            .focusable(false)
            .accessibilityLabel(document.staysUnsaved ? "\(document.name), unsaved" : document.name)
            .accessibilityAddTraits(active ? .isSelected : [])
            .overlay(alignment: .trailing) {
                ZStack {
                    if document.staysUnsaved && !hovering {
                        Circle().fill(Palette.textSecondary).frame(width: 7, height: 7)
                            .allowsHitTesting(false)
                    } else if hovering || active {
                        CrossButton(help: "Close \(document.name) (⌘W)", size: 18) { store.requestClose(document) }
                    }
                }
                .frame(width: 18, height: 18)
                .padding(.trailing, 7)
            }
        .padding(.top, 4)
        .zIndex(active ? 1 : 0)
        .onHover { over in
            hovering = over
            // The middle button closes the tab it's over.
            if over { store.tabUnderPointer = document.id } else if store.tabUnderPointer == document.id { store.tabUnderPointer = nil }
        }
        .help(document.path)
        .contextMenu {
            Button("Close") { store.requestClose(document) }
            Button("Close Others") { store.closeOthers(than: document) }
            Button("Close Saved") { store.closeSaved() }
            Button("Close All") { store.closeAll() }
            Button("Reopen Closed Tab") { store.reopenClosed() }
                .disabled(store.closedTabs.isEmpty)
            Divider()
            Button("Open to the Side") { store.openToSide(document) }
                .disabled(store.panes.count >= EditorStore.maxPanes)
            Divider()
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([document.url]) }
            Button("Copy Path") { store.copy(document.url.path, "path") }
            Button("Copy Relative Path") { store.copy(document.path, "relative path") }
        }
    }

    private var face: some View {
        HStack(spacing: 7) {
            FileTypeIcon(name: document.name, size: 15)
            Text(document.name)
                .font(Fonts.sans(13))
                .foregroundStyle(active || hovering ? Palette.text : Palette.muted)
                .strikethrough(document.deletedOnDisk)
                .lineLimit(1)
                .fixedSize()
            if let folder, !folder.isEmpty {
                Text(folder)
                    .font(Fonts.sans(11.5))
                    .foregroundStyle(Palette.faint)
                    .lineLimit(1)
                    .truncationMode(.head)
            }
        }
        .padding(.leading, 11)
        // Room for the cross.
        .padding(.trailing, 7 + 18 + 7)
        .frame(height: 32)
        // The open tab is the code's own colour and runs into it, its edge
        // the line that divides the tabs from the code.
        .background {
            if active {
                UnevenRoundedRectangle(topLeadingRadius: 8, topTrailingRadius: 8, style: .continuous).fill(EditorInk.code)
                    .overlay { OpenTabEdge(radius: 8).stroke(EditorInk.line, lineWidth: 1) }
                    // Over the line along the bottom of the strip.
                    .padding(.bottom, -1)
            } else if hovering {
                RoundedRectangle(cornerRadius: 6, style: .continuous).fill(EditorInk.hover)
                    .padding(.horizontal, 3)
                    .padding(.top, 1)
                    .padding(.bottom, 4)
            }
        }
    }
}

/// The line around the open tab: up one side, over the top and down the
/// other, open where the tab runs into the code.
private struct OpenTabEdge: Shape {
    let radius: CGFloat

    func path(in rect: CGRect) -> Path {
        let box = rect.insetBy(dx: 0.5, dy: 0.5)
        var path = Path()
        path.move(to: CGPoint(x: box.minX, y: rect.maxY))
        path.addLine(to: CGPoint(x: box.minX, y: box.minY + radius))
        path.addArc(tangent1End: CGPoint(x: box.minX, y: box.minY), tangent2End: CGPoint(x: box.minX + radius, y: box.minY), radius: radius)
        path.addLine(to: CGPoint(x: box.maxX - radius, y: box.minY))
        path.addArc(tangent1End: CGPoint(x: box.maxX, y: box.minY), tangent2End: CGPoint(x: box.maxX, y: box.minY + radius), radius: radius)
        path.addLine(to: CGPoint(x: box.maxX, y: rect.maxY))
        return path
    }
}

/// How the tests in a file stand, and the button that runs them all.
struct TestsBar: View {
    let store: EditorStore
    let document: EditorDocument
    let tight: Bool

    var body: some View {
        let tests = document.tests, failed = tests.failed.count, passed = tests.passed
        HStack(spacing: 10) {
            if tests.isRunning {
                let count = tests.waiting.count
                Text(tests.run?.stopping == true ? "Stopping…" : count == 1 ? "Running 1 test…" : "Running \(count) tests…")
                    .foregroundStyle(Palette.muted)
                    .monospacedDigit()
            } else {
                if failed > 0 {
                    Button("\(failed) failed") { store.showFailure(in: document) }
                        .buttonStyle(.plain)
                        .foregroundStyle(Palette.errorText)
                        .help("Go to the test that failed")
                }
                if passed > 0, failed == 0 || !tight { Text("\(passed) passed").foregroundStyle(failed > 0 ? Palette.muted : Palette.textSecondary) }
            }
            if tests.isRunning {
                Button("Stop") { store.stopTests(document) }
                    .buttonStyle(EditorButtonStyle())
                    .disabled(tests.run?.stopping == true)
                    .help("Stop the tests")
            } else {
                Button("Run Tests") { store.runTests(document) }
                    .buttonStyle(EditorButtonStyle())
                    .help("Run the tests in \(document.name) (⌘U)")
            }
        }
        .font(Fonts.sans(12))
        .padding(.leading, 4)
    }
}

/// Keeps up with which agent a failed test would go to, apart from the views
/// so that an agent at work redraws none of them.
private struct AgentHereWatch: View {
    @Environment(AgentsStore.self) private var agents
    let store: EditorStore

    var body: some View {
        var here: Session?
        if store.showAgentPanel, case .agent(let id) = store.panelRoute { here = agents.session(id) }
        let kind = (here ?? AgentPanel.agent(for: store.root.path, in: agents.sessions))?.kind
        return Color.clear.frame(width: 0, height: 0)
            .onChange(of: kind, initial: true) { _, kind in store.agentHere = kind }
    }
}

/// The bar above the code: who changed the file last, a Markdown file's
/// preview, and Save and Revert while it has edits.
private struct PathBar: View {
    @Environment(AgentsStore.self) private var agents
    let store: EditorStore
    let document: EditorDocument

    var body: some View {
        EditorFileBar(
            store: store,
            path: document.readOnly ? document.name : document.path,
            outside: document.readOnly
                ? (document.url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath : nil
        ) { tight in
            if !document.readOnly, !document.staysUnsaved, store.mark(for: document.path) != nil,
               let change = EditorChanger.find(path: document.path, root: store.root.path, sessions: agents.sessions,
                                               briefs: agents.manager.briefs, now: Date()) {
                let who = "Changed by \(AgentName.of(change.session.kind)), \(change.when)"
                if !tight {
                    HStack(spacing: 6) {
                        AgentMark(kind: change.session.kind, size: 12)
                        Text("Changed \(change.when)")
                            .font(Fonts.sans(12))
                            .foregroundStyle(Palette.muted)
                    }
                    .padding(.trailing, 4)
                    .help(who)
                }
                Button { store.review(document.path) } label: { EditorButtonLabel(title: "See changes", icon: "plus.forwardslash.minus") }
                    .buttonStyle(EditorButtonStyle())
                    .help(who)
            }
            if !document.tests.found.isEmpty { TestsBar(store: store, document: document, tight: tight) }
            if document.readOnly {
                Text("Read only")
                    .font(Fonts.sans(12))
                    .foregroundStyle(Palette.muted)
                    .padding(.trailing, 4)
                    .help("Read-only file outside this folder")
            }
            if document.isMarkdown {
                Button { store.togglePreview() } label: {
                    // As wide either way, so a second click in the same
                    // place goes back.
                    ZStack {
                        EditorButtonLabel(title: "Preview", icon: "eye").opacity(document.previewing ? 0 : 1)
                        if document.previewing { EditorButtonLabel(title: "Edit", icon: "pencil") }
                    }
                    .accessibilityElement()
                    .accessibilityLabel(document.previewing ? "Edit" : "Preview")
                }
                .buttonStyle(EditorButtonStyle())
                .help(document.previewing ? "Show Markdown source (⇧⌘V)" : "Preview Markdown (⇧⌘V)")
            }
            if document.staysUnsaved {
                Button("Revert") { document.revert() }
                    .buttonStyle(EditorButtonStyle())
                    .help("Revert to saved version")
                Button("Save") { store.save(document) }
                    .buttonStyle(EditorButtonStyle(kind: .main))
                    .help("Save (⌘S)")
            }
        }
        .alert(document.problem ?? "", isPresented: Binding(get: { document.problem != nil }, set: { if !$0 { document.problem = nil } })) {
            Button("OK", role: .cancel) { document.problem = nil }
        }
    }
}

/// Says when an agent, or anything else, changed or deleted the file while
/// it had unsaved edits, and what can be done about it.
private struct DiskBanner: View {
    let document: EditorDocument
    let close: () -> Void

    var body: some View {
        if document.changedOnDisk || document.deletedOnDisk {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(Palette.needsYou)
                Text(document.deletedOnDisk
                     ? "This file was deleted on disk. Save to recreate it."
                     : "This file changed on disk while you were editing it.")
                    .font(TextStyle.caption)
                    .foregroundStyle(Palette.text)
                Spacer()
                if document.deletedOnDisk {
                    Button("Close", action: close)
                        .buttonStyle(.brandSecondary)
                } else {
                    Button("Keep My Changes") { document.keepMine() }
                        .buttonStyle(.brandSecondary)
                        .help("Keep your unsaved changes; saving will overwrite disk")
                    Button("Reload from Disk") { document.reloadFromDisk() }
                        .buttonStyle(.brand)
                }
            }
            .controlSize(.small)
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(Palette.needsYouWash)
            .overlay(alignment: .bottom) { Rectangle().fill(Palette.needsYouEdge).frame(height: 1) }
        }
    }
}

// MARK: - The text

/// The open files' text: Monaco, with a model for each tab, or with
/// `-legacyEditor YES` the text views from before it.
private struct EditorPanes: View {
    let store: EditorStore
    @AppStorage("editorFontSize") private var fontSize = 14.0
    @AppStorage("editorVim") private var vim = false
    @AppStorage("editorHints") private var hints = false

    var body: some View {
        if MonacoView.legacy {
            LegacyPanes(store: store, fontSize: fontSize)
        } else {
            MonacoView(
                store: store,
                tabs: store.documents.filter { $0.kind == .text }.map(MonacoView.Tab.init),
                panes: store.panes,
                focusedPane: store.focusedPane,
                fontSize: fontSize,
                vim: vim,
                hints: hints
            )
            .background {
                ForEach(store.documents.filter { document in store.panes.contains { $0 == document.id } }) {
                    RunnableWatch(store: store, document: $0)
                }
                AgentHereWatch(store: store)
            }
        }
    }
}

/// Every open file's text view at once, only the one in front shown, so
/// each keeps its scroll, selection and undo while another is in front.
private struct LegacyPanes: View {
    let store: EditorStore
    let fontSize: Double

    var body: some View {
        ZStack {
            ForEach(store.documents.filter { $0.kind == .text }) { document in
                CodeTextView(
                    text: document.text,
                    path: document.path,
                    editable: true,
                    revision: document.revision,
                    fontSize: fontSize,
                    visible: document.id == store.activeID,
                    indentUnit: document.indent,
                    undoManager: document.undo,
                    onChange: { document.text = $0 },
                    onCursor: { line, column in
                        document.line = line
                        document.column = column
                    }
                )
            }
        }
    }
}

/// A Markdown file as it reads: headings, lists, tables, code and pictures,
/// rendered as the conversation renders an agent's reply, and kept up with
/// the text as it is edited.
private struct MarkdownPreview: View {
    let store: EditorStore
    let document: EditorDocument

    var body: some View {
        ScrollView {
            MarkdownView(document.text)
                .environment(\.markdownFolder, document.url.deletingLastPathComponent())
                // A diagram opened larger covers this window.
                .environment(\.lightboxPlace, store.root.path)
                // Links to the folder's files open them here.
                .environment(\.openURL, OpenURLAction { store.followLink($0, from: document) })
                .frame(maxWidth: 760, alignment: .leading)
                .padding(.horizontal, 40)
                .padding(.vertical, 32)
                .frame(maxWidth: .infinity)
        }
        .background(EditorInk.code)
        // Back on this file after another tab, the text under the preview
        // took the keyboard again.
        .onAppear { DispatchQueue.main.async { store.window?.makeFirstResponder(nil) } }
    }
}

/// A file the editor shows but doesn't edit: an image, or one it can't.
private struct NonTextView: View {
    let document: EditorDocument
    @State private var zoom: CGFloat = 1

    var body: some View {
        Group {
            if document.kind == .image, let image = document.image {
                // Fitted to the pane, never past its own size; it zooms.
                ZoomableImage(image: image, zoom: $zoom)
                    .padding(24)
            } else {
                VStack(spacing: 10) {
                    Image(systemName: document.kind == .missing ? "questionmark.folder" : "doc.badge.ellipsis")
                        .font(.system(size: 28))
                        .foregroundStyle(Palette.faint)
                    Text(message)
                        .font(TextStyle.body)
                        .foregroundStyle(Palette.textSecondary)
                    if document.kind != .missing {
                        Button("Open in Default App") { NSWorkspace.shared.open(document.url) }
                            .buttonStyle(EditorButtonStyle())
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(EditorInk.code)
    }

    private var message: String {
        switch document.kind {
        case .binary: "Binary file cannot be edited here."
        case .tooLarge: "This file is too large to edit here."
        case .missing: "This file no longer exists."
        default: ""
        }
    }
}

/// No file open: where you are, the few things worth doing from here, and
/// what agents changed. Laid out as T3 Code lays out an empty page: a small
/// stacked mark, a title and one line under it, then lists in rounded cards
/// with quiet key caps. It appears after ⌘W closes the last tab, a key
/// pressed many times a day, so it arrives without animation.
struct EditorEmpty: View {
    let store: EditorStore

    var body: some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(spacing: 28) {
                    header
                    EmptyList {
                        EmptyAction(symbol: "doc.text", title: "Go to File…", keys: ["⌘", "P"]) {
                            store.quickOpen = true
                        }
                        EmptyAction(symbol: "magnifyingglass", title: "Search in Folder…", keys: ["⇧", "⌘", "F"]) {
                            store.showSearch()
                        }
                        EmptyAction(symbol: "terminal", title: store.showTerminal ? "Hide Terminal" : "Open Terminal", keys: ["⌃", "`"]) {
                            store.showTerminal.toggle()
                        }
                        EmptyAction(symbol: "sidebar.right", title: store.showAgentPanel ? "Hide Agent Panel" : "Show Agent Panel", keys: ["⌘", "L"]) {
                            store.showAgentPanel.toggle()
                        }
                        if let last = store.closedTabs.last {
                            EmptyAction(symbol: "clock.arrow.circlepath", title: "Reopen \((last as NSString).lastPathComponent)", keys: ["⇧", "⌘", "T"]) {
                                store.reopenClosed()
                            }
                        }
                    }
                    if !changed.isEmpty {
                        changes
                    }
                }
                .frame(maxWidth: 440)
                .padding(.horizontal, 32)
                .padding(.vertical, 48)
                // Centred while it fits; scrolls from the top once it doesn't.
                .frame(maxWidth: .infinity, minHeight: proxy.size.height)
            }
            .scrollIndicators(.automatic)
        }
        .background(EditorInk.code)
    }

    /// Where you are: the folder, by name, and where it is.
    private var header: some View {
        VStack(spacing: 0) {
            EmptyMark(symbol: "chevron.left.forwardslash.chevron.right")
                .padding(.bottom, 18)
            Text(store.name)
                .font(Fonts.display(24, classic: Fonts.sans(20, .semibold)))
                .tracking(-0.3)
                .foregroundStyle(Palette.text)
                .lineLimit(1)
            Text((store.root.path as NSString).abbreviatingWithTildeInPath)
                .font(Fonts.mono(11.5))
                .foregroundStyle(Palette.faint)
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
                .padding(.top, 5)
        }
        .frame(maxWidth: .infinity)
    }

    /// Files changed and not yet committed, by path.
    private var changed: [String] {
        store.marks.filter { $0.value != .deleted }.keys.sorted()
    }

    private var changes: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "arrow.triangle.branch")
                    .font(.system(size: 11, weight: .medium))
                Text("Changed")
                    .font(Fonts.sans(12, .medium))
                Spacer(minLength: 4)
                Text(String(changed.count))
                    .font(Fonts.sans(11.5))
                    .monospacedDigit()
                    .foregroundStyle(Palette.faint)
            }
            .foregroundStyle(Palette.muted)
            .padding(.horizontal, 4)
            EmptyList {
                ForEach(changed.prefix(8), id: \.self) { path in
                    EmptyFile(path: path, mark: store.marks[path]) { store.open(path) }
                }
                if changed.count > 8 {
                    EmptyAction(symbol: "arrow.triangle.branch", title: "See all \(changed.count) changes", keys: ["⌃", "⇧", "G"]) {
                        store.showSide(.changes)
                    }
                }
            }
        }
    }
}

/// The empty page's mark: an icon on a small raised tile, with two ghost
/// tiles fanned out behind it.
private struct EmptyMark: View {
    let symbol: String

    var body: some View {
        ZStack(alignment: .bottom) {
            tile.scaleEffect(0.84, anchor: .bottomLeading).rotationEffect(.degrees(-10), anchor: .bottomLeading).offset(x: -2)
            tile.scaleEffect(0.84, anchor: .bottomTrailing).rotationEffect(.degrees(10), anchor: .bottomTrailing).offset(x: 2)
            tile
                .overlay {
                    AppIcon(symbol: symbol, size: 16.5)
                        .foregroundStyle(Palette.muted)
                }
        }
        .frame(width: 44, height: 40)
        .accessibilityHidden(true)
    }

    private var tile: some View {
        RoundedRectangle(cornerRadius: 9, style: .continuous)
            .hardShadowFill(Look.site ? Palette.cream : Palette.surface, shadow: Palette.edge, depth: 2)
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Palette.edge, lineWidth: Palette.edgeWidth))
            .frame(width: 38, height: 38)
            .classicShadow(color: .black.opacity(0.06), radius: 1.5, y: 1)
    }
}

/// Rows in one rounded card, a hairline between each.
private struct EmptyList<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: 0) {
            Group(subviews: content) { rows in
                ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                    if index > 0 {
                        Rectangle().fill(Palette.line.opacity(0.7)).frame(height: 1)
                    }
                    row
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .edged(12, depth: 3)
    }
}

/// A command in the list: what it does, and its keys.
private struct EmptyAction: View {
    let symbol: String
    let title: String
    let keys: [String]
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                AppIcon(symbol: symbol, size: 14)
                    .foregroundStyle(Palette.muted)
                    .frame(width: 16)
                Text(title)
                    .font(Fonts.sans(13, .medium))
                    .foregroundStyle(Palette.text)
                    .lineLimit(1)
                Spacer(minLength: 8)
                if !keys.isEmpty { KeyCaps(keys: keys) }
            }
            .padding(.horizontal, 12)
            .frame(height: 38)
        }
        .buttonStyle(EmptyRowStyle())
    }
}

/// A changed file: its icon, its name over its folder, and what git says.
private struct EmptyFile: View {
    let path: String
    let mark: GitMark?
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(spacing: 10) {
                FileTypeIcon(name: (path as NSString).lastPathComponent, size: 16)
                VStack(alignment: .leading, spacing: 1) {
                    Text((path as NSString).lastPathComponent)
                        .font(Fonts.sans(13, .medium))
                        .foregroundStyle(Palette.text)
                        .lineLimit(1)
                    let folder = (path as NSString).deletingLastPathComponent
                    Text(folder.isEmpty ? "Project root" : folder)
                        .font(Fonts.sans(11.5))
                        .foregroundStyle(Palette.faint)
                        .lineLimit(1)
                        .truncationMode(.head)
                }
                Spacer(minLength: 8)
                if let mark {
                    Text(mark.letter)
                        .font(Fonts.mono(10.5, .medium))
                        .foregroundStyle(mark.tint)
                        .help(mark.word)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .buttonStyle(EmptyRowStyle())
        .accessibilityLabel("\(path), \(mark?.word ?? "changed")")
    }
}

/// A row in an empty page's list: tinted under the pointer, a step deeper
/// while pressed. Instant both ways, as a list row is on the Mac.
private struct EmptyRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Row(configuration: configuration)
    }

    private struct Row: View {
        let configuration: Configuration
        @State private var hovering = false

        var body: some View {
            configuration.label
                .contentShape(Rectangle())
                .background(Palette.fill.opacity(configuration.isPressed ? 0.85 : hovering ? 0.45 : 0))
                .onHover { hovering = $0 }
        }
    }
}

/// A shortcut as key caps, one per key, as T3 Code draws them.
struct KeyCaps: View {
    let keys: [String]

    var body: some View {
        HStack(spacing: 3) {
            ForEach(Array(keys.enumerated()), id: \.offset) { _, key in
                Text(key)
                    .font(Fonts.sans(11, .medium))
                    .foregroundStyle(Palette.muted)
                    .frame(minWidth: 20, minHeight: 20)
                    .padding(.horizontal, key.count > 1 ? 4 : 0)
                    .background(Palette.text.opacity(0.07), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
            }
        }
        .accessibilityLabel(keys.joined(separator: " "))
    }
}

/// Vim's mode and the file's problems on the left; the cursor and the file's
/// settings on the right. The branch is in the title bar, and how much
/// changed is beside its icon in the sidebar.
private struct StatusBar: View {
    let store: EditorStore

    /// The file whose text shows: not a picture, a preview or a review.
    private var code: EditorDocument? {
        guard store.reviewPath == nil, !store.showingChanges, let document = store.active,
              document.kind == .text, !document.previewing else { return nil }
        return document
    }

    var body: some View {
        HStack(spacing: 6) {
            if let mode = store.vimMode, code != nil || !store.vimKeys.isEmpty {
                VimModeLabel(store: store, mode: mode, keys: store.vimKeys)
            }
            if let code {
                ProblemCount(store: store, problems: code.problems)
                if Kraken.isCode(code.path), !code.readOnly, code.problems.warnings > 0 || store.fixing {
                    Button(store.fixing ? "Fixing…" : "Fix") { Task { await store.fixProblems() } }
                        .buttonStyle(StatusButtonStyle(filled: true))
                        .disabled(store.fixing)
                        .help("Fix the warnings Kraken can repair safely (kraken lint --fix)")
                }
            }
            if let notice = store.notice {
                Text(notice)
                    .foregroundStyle(Palette.textSecondary)
                    .transition(.opacity)
            }
            Spacer()
            if store.reviewPath != nil {
                Text(store.reviewChangeCount == 1 ? "1 change" : "\(store.reviewChangeCount) changes")
                    .padding(.horizontal, 5)
            } else if let document = store.active, !store.showingChanges {
                if let code {
                    Button { store.monaco?.run("editor.action.gotoLine") } label: {
                        Text(verbatim: "Ln \(code.line), Col \(code.column)" + (code.selectedLines.map {
                            $0.count == 1 ? " (1 line selected)" : " (\($0.count) lines selected)"
                        } ?? ""))
                    }
                    .buttonStyle(StatusButtonStyle())
                    .help("Go to a line (⌃G)")
                    Menu {
                        Picker("Indent With", selection: Binding(get: { code.indent }, set: { code.indentWith($0) })) {
                            Text("2 Spaces").tag("  ")
                            Text("4 Spaces").tag("    ")
                            Text("Tabs").tag("\t")
                        }
                        .pickerStyle(.inline)
                    } label: {
                        Text(code.indent == "\t" ? "Tabs" : "Spaces: \(code.indent.count)")
                    }
                    .menuStyle(.button)
                    .buttonStyle(StatusButtonStyle())
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help("What Tab types in this file")
                    Text(code.crlf ? "UTF-8, CRLF" : "UTF-8").padding(.horizontal, 5)
                }
                LanguageLabel(store: store, document: document)
                    .padding(.horizontal, 5)
            }
        }
        .font(Fonts.sans(11.5))
        .foregroundStyle(Palette.muted)
        .padding(.horizontal, 7)
        .frame(height: 24)
        .background(EditorInk.side)
        .overlay(alignment: .top) { Rectangle().fill(EditorInk.line).frame(height: 1) }
    }
}

/// Something in the status bar that can be clicked: lit under the pointer.
private struct StatusButtonStyle: ButtonStyle {
    /// Something to do, rather than something to know: seen as a button.
    var filled = false

    func makeBody(configuration: Configuration) -> some View { Face(configuration: configuration, filled: filled) }

    private struct Face: View {
        let configuration: Configuration
        let filled: Bool
        @Environment(\.isEnabled) private var enabled
        @State private var hovering = false

        var body: some View {
            configuration.label
                .foregroundStyle((hovering || filled) && enabled ? Palette.text : Palette.muted)
                .lineLimit(1)
                .padding(.horizontal, filled ? 8 : 5)
                .frame(height: 18)
                .background(hovering && enabled || filled ? EditorInk.row : .clear, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                .overlay {
                    if filled {
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .strokeBorder(hovering && enabled ? Palette.muted.opacity(0.5) : EditorInk.line, lineWidth: 1)
                    }
                }
                .contentShape(Rectangle())
                .onHover { hovering = $0 }
        }
    }
}

/// A file's name cut at its end where it doesn't fit, keeping its
/// extension: "ApplePayBu….tsx", not "ApplePa…utton.tsx". The whole name
/// shows on hover.
struct FileNameText: View {
    let name: String

    var body: some View {
        let parts = Self.split(name)
        HStack(spacing: 0) {
            Text(parts.stem).lineLimit(1).truncationMode(.tail)
            if !parts.ext.isEmpty { Text(parts.ext).lineLimit(1).fixedSize() }
        }
        .help(name)
    }

    /// The name before its extension, and the extension with its dot; a
    /// name that starts with a dot (.env) is all stem.
    nonisolated static func split(_ name: String) -> (stem: String, ext: String) {
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return (name, "") }
        let ext = String(name[dot...])
        guard ext.count <= 8 else { return (name, "") }
        return (String(name[..<dot]), ext)
    }
}

/// Usage, in the status bar: opens what the agents spent and what is left
/// of each plan, over the editor.
private struct UsageItem: View {
    @Bindable var store: EditorStore
    @State private var hovering = false

    var body: some View {
        Button { store.showUsage.toggle() } label: {
            Label("Usage", systemImage: "chart.xyaxis.line")
                .labelStyle(.titleAndIcon)
                .foregroundStyle(hovering || store.showUsage ? Palette.text : Palette.muted)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("View usage and remaining plan limits")
        .popover(isPresented: $store.showUsage, arrowEdge: .top) {
            UsagePopover { store.showUsage = false }
        }
    }
}

/// Vim's mode, as Vim shows it, tinted by kind: normal quiet, insert in the
/// brand colour, visual in orange; then the keys of a command being typed.
private struct VimModeLabel: View {
    let store: EditorStore
    let mode: String
    let keys: String
    @AppStorage("editorVim") private var vim = false

    var body: some View {
        HStack(spacing: 8) {
            Menu {
                Button("Keys for the File List") {
                    store.focusTree()
                    store.showTreeKeys = true
                }
                Divider()
                Button("Turn Off Vim Mode") { vim = false }
            } label: {
                Text(mode.uppercased())
                    .font(Fonts.mono(10, .semibold))
                    .tracking(0.6)
                    .foregroundStyle(tint)
                    .padding(.horizontal, 6)
                    .frame(height: 16)
                    .background(tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                    .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .padding(.horizontal, 5)
            if !keys.isEmpty {
                Text(keys)
                    .font(Fonts.mono(11))
                    .foregroundStyle(Palette.textSecondary)
            }
        }
        .help("Vim mode: click for its keys, or to turn it off")
        .accessibilityLabel("Vim \(mode) mode")
    }

    private var tint: Color {
        switch mode {
        case "insert": Palette.workingText
        case "replace": Palette.errorText
        case _ where mode.hasPrefix("visual"): Palette.needsYouText
        default: Palette.textSecondary
        }
    }
}

/// The language server's errors and warnings in the file; a click goes to
/// the next one.
private struct ProblemCount: View {
    let store: EditorStore
    let problems: Problems

    var body: some View {
        Button {
            store.monaco?.run("editor.action.marker.next")
        } label: {
            HStack(spacing: 10) {
                count(problems.errors, .xCircle, Palette.errorText)
                count(problems.warnings, .alertTriangle, Palette.needsYouText)
            }
        }
        .buttonStyle(StatusButtonStyle())
        .disabled(problems.errors + problems.warnings == 0)
        .help(problems.errors + problems.warnings == 0 ? "No problems in this file" : "Next problem (F8)")
        .accessibilityLabel("\(problems.errors) errors, \(problems.warnings) warnings")
    }

    private func count(_ number: Int, _ glyph: VectorGlyph, _ tint: Color) -> some View {
        HStack(spacing: 4) {
            VectorIcon(glyph: glyph, size: 13, weight: .regular)
            Text(String(number)).monospacedDigit()
        }
        .foregroundStyle(number > 0 ? tint : Palette.muted)
    }
}

/// The file's language, and how its language server is doing: starting,
/// working, or why it isn't there, with a way to start it again.
private struct LanguageLabel: View {
    let store: EditorStore
    let document: EditorDocument

    var body: some View {
        HStack(spacing: 6) {
            if let status = document.language {
                switch status.state {
                case "installing", "starting", "restarting":
                    ProgressView().controlSize(.mini)
                    Text(status.detail.isEmpty ? "Starting \(status.name)…" : status.detail)
                        .lineLimit(1)
                case "failed":
                    Button {
                        store.monaco?.restartLanguage(for: document)
                    } label: {
                        Label(status.detail, systemImage: "exclamationmark.triangle")
                            .labelStyle(.titleAndIcon)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .frame(maxWidth: 360)
                            .foregroundStyle(Palette.needsYouText)
                    }
                    .buttonStyle(.plain)
                    .help("\(status.detail)\nClick to try again.")
                default:
                    if !status.detail.isEmpty {
                        // A server's warning can run longer than the bar.
                        Text(status.detail).lineLimit(1).frame(maxWidth: 280).help(status.detail)
                    }
                }
            }
            Text(document.languageName)
                .help(document.language?.state == "ready" ? "\(document.language?.name ?? "") is running" : "")
            if document.language?.state == "ready" {
                Circle().fill(Palette.ok).frame(width: 5, height: 5)
            }
        }
    }
}

/// ⌘P: any file in the folder by a few of its letters.
struct GoToFile: View {
    let store: EditorStore

    var body: some View {
        PaletteView(
            placeholder: "Go to file, or file:line",
            results: results,
            choose: { item in
                store.quickOpen = false
                let (path, line) = Self.place(item.id)
                if let line { store.open(path, line: line) } else { store.open(path) }
            },
            dismiss: { store.quickOpen = false },
            typed: { typed in
                // As in VS Code: # looks for names.
                guard typed.hasPrefix("#") else { return }
                store.quickOpen = false
                store.quickSymbols = String(typed.dropFirst())
            }
        )
        .task { await store.loadAllFiles() }
    }

    /// The words for the file, and the line after them: "app.ts:12", or
    /// ":12" for the file in front.
    nonisolated static func place(_ typed: String) -> (file: String, line: Int?) {
        guard let colon = typed.lastIndex(of: ":"), let line = Int(typed[typed.index(after: colon)...]), line > 0 else { return (typed, nil) }
        return (String(typed[..<colon]), line)
    }

    private func results(_ typed: String) -> [PaletteItem] {
        let (query, line) = Self.place(typed)
        let paths: [String]
        var open: [String] = [], changed: [String] = []
        if query.trimmingCharacters(in: .whitespaces).isEmpty {
            if line != nil {
                paths = store.active.flatMap { $0.readOnly ? nil : [$0.path] } ?? []
            } else {
                // Open files first, then what changed; any, with neither.
                open = store.documents.filter { !$0.readOnly }.map(\.path)
                changed = store.changedPaths.filter { !open.contains($0) && store.marks[$0] != .deleted }
                paths = open.isEmpty && changed.isEmpty ? Array(store.allFiles.prefix(60)) : open + changed
            }
        } else {
            paths = store.allFiles
                .compactMap { path in Fuzzy.score(query, path).map { (path, $0) } }
                .sorted { $0.1 > $1.1 }
                .prefix(60)
                .map(\.0)
        }
        return paths.prefix(60).map { path in
            let folder = (path as NSString).deletingLastPathComponent
            let section = open.contains(path) ? "Open" : changed.contains(path) ? "Changed" : nil
            return PaletteItem(id: line.map { "\(path):\($0)" } ?? path, title: (path as NSString).lastPathComponent,
                               detail: folder.isEmpty ? nil : folder,
                               icon: FileIcon.symbol(path), tint: FileIcon.tint(path),
                               fileIcon: FileIcon.asset(path), section: section,
                               status: line.map { "line \($0)" })
        }
    }
}

/// A name in the project's code: a function, a type.
struct ProjectSymbol: Equatable {
    var name: String
    /// As the Language Server Protocol numbers them.
    var kind: Int
    var container: String
    var path: String
    var line: Int
    var column: Int

    var id: String { "\(path):\(line):\(column):\(name)" }

    /// What it is, for its row's end.
    var word: String {
        switch kind {
        case 2, 3, 4: "module"
        case 5: "class"
        case 6, 9: "method"
        case 7, 8: "field"
        case 10: "enum"
        case 11: "interface"
        case 12: "function"
        case 13: "variable"
        case 14: "constant"
        case 22: "case"
        case 23: "struct"
        case 26: "type"
        default: ""
        }
    }
}

extension ProjectSymbol {
    init?(_ part: [String: Any]) {
        guard let name = part["name"] as? String, let path = part["path"] as? String, let line = part["line"] as? Int else { return nil }
        self.init(name: name, kind: part["kind"] as? Int ?? 0, container: part["container"] as? String ?? "", path: path, line: line,
                  column: part["column"] as? Int ?? 1)
    }
}

/// ⌘T, or # in Go to File: any function, type or constant in the project by
/// a few of its letters, from the servers of the languages that are open.
struct FindName: View {
    let store: EditorStore
    let begun: String
    @State private var found: [ProjectSymbol] = []
    @State private var status: String?
    @State private var search: Task<Void, Never>?
    /// What the names found are for.
    @State private var answered = ""

    var body: some View {
        PaletteView(
            placeholder: "Find a function, type or constant in the project",
            results: { _ in found.map(row) },
            choose: { item in
                store.quickSymbols = nil
                if let symbol = found.first(where: { $0.id == item.id }) { store.open(symbol) }
            },
            dismiss: { store.quickSymbols = nil },
            typed: look,
            status: found.isEmpty ? status : nil,
            found: { Self.words($0) == answered },
            query: begun
        )
        .onDisappear { search?.cancel() }
    }

    private func row(_ symbol: ProjectSymbol) -> PaletteItem {
        let inside = store.relativePath(of: URL(fileURLWithPath: symbol.path)) ?? (symbol.path as NSString).abbreviatingWithTildeInPath
        return PaletteItem(id: symbol.id, title: symbol.name, detail: "\(inside):\(symbol.line)", icon: FileIcon.symbol(inside), tint: FileIcon.tint(inside),
                           fileIcon: FileIcon.asset(inside), status: symbol.word)
    }

    private static func words(_ typed: String) -> String { typed.trimmingCharacters(in: .whitespaces) }

    private func look(_ typed: String) {
        search?.cancel()
        let query = Self.words(typed)
        guard !query.isEmpty else {
            found = []
            answered = ""
            status = nil
            return
        }
        if found.isEmpty { status = "Searching…" }
        search = Task {
            // Typing on, only the last is asked for.
            try? await Task.sleep(for: .milliseconds(90))
            guard !Task.isCancelled else { return }
            let answer = await store.monaco?.symbols(query)
            guard !Task.isCancelled else { return }
            found = Self.ranked(answer ?? [], query)
            answered = query
            status = answer == nil ? "Open a code file first: its language server finds the names" : "No name like “\(query)”"
        }
    }

    /// The closest first, then as the servers have them.
    static func ranked(_ symbols: [ProjectSymbol], _ query: String) -> [ProjectSymbol] {
        symbols.enumerated()
            .map { ($0.offset, $0.element, Fuzzy.score(query, $0.element.name)) }
            .sorted { a, b in (a.2 ?? .init(Int.min / 2), -a.0) > (b.2 ?? .init(Int.min / 2), -b.0) }
            .prefix(80).map(\.1)
    }
}

/// Finds the AppKit view a SwiftUI view beside it is drawn with, such as a
/// List's outline view.
struct SiblingReader<Found: NSView>: NSViewRepresentable {
    let found: (Found) -> Void

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ view: NSView, context: Context) {
        DispatchQueue.main.async {
            var container = view.superview
            while let current = container {
                if let match = current.firstDescendant(Found.self) { return found(match) }
                container = current.superview
            }
        }
    }
}

extension NSView {
    /// The first view of a kind inside this one, depth first.
    func firstDescendant<T: NSView>(_ type: T.Type) -> T? {
        for view in subviews {
            if let match = view as? T ?? view.firstDescendant(type) { return match }
        }
        return nil
    }
}

/// Hands the hosting window to a view that needs it.
struct WindowReader: NSViewRepresentable {
    let found: (NSWindow) -> Void

    func makeNSView(context: Context) -> Probe { Probe() }

    func updateNSView(_ view: Probe, context: Context) {
        view.found = found
        if view.window !== view.reportedWindow, view.window != nil {
            DispatchQueue.main.async { [weak view] in view?.report() }
        }
    }

    final class Probe: NSView {
        var found: ((NSWindow) -> Void)?
        weak var reportedWindow: NSWindow?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self)
            if let window {
                for name in [NSWindow.didEnterFullScreenNotification, NSWindow.didExitFullScreenNotification,
                             NSWindow.didResizeNotification] {
                    NotificationCenter.default.addObserver(self, selector: #selector(changed), name: name, object: window)
                }
            }
            // After this layout pass: what it reports changes SwiftUI state.
            DispatchQueue.main.async { [weak self] in self?.report() }
        }

        @objc private func changed(_ notification: Notification) { report() }

        func report() {
            if let window {
                reportedWindow = window
                found?(window)
            }
        }

        deinit { NotificationCenter.default.removeObserver(self) }
    }
}

private extension NSEvent {
    var isRepeat: Bool { type == .keyDown && isARepeat }
}

/// The editor's menu commands.
struct EditorCommands: Commands {
    @FocusedValue(\.editorStore) private var editor
    @Environment(\.openWindow) private var openWindow
    @AppStorage("editorVim") private var vim = false

    var body: some Commands {
        CommandGroup(replacing: .saveItem) {
            Button("Save") { editor?.saveActive() }
                .keyboardShortcut("s", modifiers: .command)
                .disabled(editor == nil)
            Button("Save All") { editor?.saveAll() }
                .keyboardShortcut("s", modifiers: [.command, .option])
                .disabled(editor == nil)
            Button("Revert to Saved") { editor?.active?.revert() }
                .disabled(editor == nil)
        }
        CommandGroup(replacing: .printItem) {}
        CommandGroup(after: .newItem) {
            Button("Open Folder in Editor…") {
                if let folder = EditorOpener.chooseFolder() {
                    EditorOpener.open(folder: folder, with: openWindow)
                }
            }
            .keyboardShortcut("o", modifiers: .command)
            Button("Go to File…") {
                editor?.quickOpen = true
            }
            .keyboardShortcut("p", modifiers: .command)
            .disabled(editor == nil)
            Button("Search in Folder…") { editor?.showSearch() }
                .keyboardShortcut("f", modifiers: [.command, .shift])
                .disabled(editor == nil)
            // With lines picked, ⌘L asks the agent about them.
            Button("Ask Agent / Toggle Agent Panel") { editor?.askOrTogglePanel() }
                .keyboardShortcut("l", modifiers: .command)
                .disabled(editor == nil)
            Button("Ask Agent to Edit Selection") { editor?.sendSelectionToAgent(edit: true) }
                .keyboardShortcut("i", modifiers: .command)
                .disabled(editor?.active?.selectedLines == nil)
            Button("Show Files") { editor?.focusTree() }
                .keyboardShortcut("e", modifiers: [.control, .shift])
                .disabled(editor == nil)
            Button("Show Changes") { editor?.showSide(.changes) }
                .keyboardShortcut("g", modifiers: [.control, .shift])
                .disabled(editor == nil)
            Button("Toggle Sidebar") {
                let key = EditorWindow.filesKey
                UserDefaults.standard.set(!(UserDefaults.standard.object(forKey: key) as? Bool ?? true), forKey: key)
            }
            .keyboardShortcut("b", modifiers: .command)
            .disabled(editor == nil)
        }
        CommandMenu("Terminal") {
            // Titles here don't follow the editor's state, so they never
            // depend on it: one toggle, and commands that do nothing when
            // there is nothing to act on.
            Button("Toggle Terminal") { editor?.showTerminal.toggle() }
                .keyboardShortcut("`", modifiers: .control)
                .disabled(editor == nil)
            Button("New Terminal") { editor?.newTerminal() }
                .keyboardShortcut("`", modifiers: [.control, .shift])
                .disabled(editor == nil)
            // Cmd-K clears from inside the terminal, as in Terminal; the
            // shortcut in menus is the command palette's.
            Button("Clear Terminal") { editor?.activeTerminal?.clear() }
                .disabled(editor == nil)
            Divider()
            Button("Stop and Close Terminal") {
                if let session = editor?.activeTerminal { editor?.closeTerminal(session) }
            }
            .disabled(editor == nil)
        }
        CommandMenu("Editor") {
            Button("Run This File") {
                // Held down, it runs once.
                guard let editor, NSApp.currentEvent?.isRepeat != true else { return }
                Task {
                    guard let file = editor.active, editor.reviewPath == nil, editor.workspaceTab == nil, await editor.runFile(file) else {
                        return NSSound.beep()
                    }
                }
            }
            .keyboardShortcut("r", modifiers: .command)
            .disabled(editor == nil)
            Button("Run Tests in This File") {
                guard let editor, NSApp.currentEvent?.isRepeat != true else { return }
                guard let file = editor.runnableFile, editor.runTests(file) else { return NSSound.beep() }
            }
            .keyboardShortcut("u", modifiers: .command)
            .disabled(editor == nil)
            Button("Run Test at Cursor") {
                guard let editor, NSApp.currentEvent?.isRepeat != true else { return }
                guard let file = editor.runnableFile, let test = editor.testAtCursor(file), editor.runTests(file, only: test.name) else { return NSSound.beep() }
            }
            .keyboardShortcut("u", modifiers: [.command, .option])
            .disabled(editor == nil)
            Divider()
            Button("Toggle Markdown Preview") { editor?.togglePreview() }
                .keyboardShortcut("v", modifiers: [.command, .shift])
                .disabled(editor?.active?.isMarkdown != true)
            Divider()
            Button("Next Tab") { editor?.showTab(1) }
                .keyboardShortcut("]", modifiers: [.command, .shift])
                .disabled((editor?.documents.count ?? 0) < 2)
            Button("Previous Tab") { editor?.showTab(-1) }
                .keyboardShortcut("[", modifiers: [.command, .shift])
                .disabled((editor?.documents.count ?? 0) < 2)
            Button("Reopen Closed Tab") { editor?.reopenClosed() }
                .keyboardShortcut("t", modifiers: [.command, .shift])
                .disabled(editor?.closedTabs.isEmpty != false)
            Divider()
            Button("Split Editor Right") { editor?.split() }
                .keyboardShortcut("\\", modifiers: .command)
                .disabled(editor == nil || (editor?.panes.count ?? 0) >= EditorStore.maxPanes)
            Button("Close Split") { if let editor { editor.closePane(editor.focusedPane) } }
                .disabled((editor?.panes.count ?? 0) < 2)
            Divider()
            // The language server's; Monaco has the same keys, so these work
            // from the menu and from the keyboard alike.
            Button("Go to Definition") { perform("editor.action.revealDefinition") { _ in } }
                .keyboardShortcut(KeyEquivalent(Character(UnicodeScalar(NSF12FunctionKey)!)), modifiers: [])
                .disabled(editor == nil)
            Button("Go to Type") { perform("editor.action.goToTypeDefinition") { _ in } }
                .disabled(editor == nil)
            Button("Find References") { perform("editor.action.goToReferences") { _ in } }
                .keyboardShortcut(KeyEquivalent(Character(UnicodeScalar(NSF12FunctionKey)!)), modifiers: .shift)
                .disabled(editor == nil)
            Button("Find Callers") { perform("agentman.callers") { _ in } }
                .disabled(editor == nil)
            Button("Rename Symbol…") { perform("editor.action.rename") { _ in } }
                .keyboardShortcut(KeyEquivalent(Character(UnicodeScalar(NSF2FunctionKey)!)), modifiers: [])
                .disabled(editor == nil)
            Button("Format Document") { perform("editor.action.formatDocument") { _ in } }
                .keyboardShortcut("f", modifiers: [.option, .shift])
                .disabled(editor == nil)
            Button("Sort Imports") { perform("editor.action.organizeImports") { _ in } }
                .disabled(editor == nil)
            Button("Fix Lint Warnings") { Task { await editor?.fixProblems() } }
                .disabled(editor?.active.map { Kraken.isCode($0.path) && !$0.readOnly } != true)
            Button("Expand Selection") { perform("editor.action.smartSelect.expand") { _ in } }
                .keyboardShortcut(.rightArrow, modifiers: [.control, .shift, .command])
                .disabled(editor == nil)
            Button("Shrink Selection") { perform("editor.action.smartSelect.shrink") { _ in } }
                .keyboardShortcut(.leftArrow, modifiers: [.control, .shift, .command])
                .disabled(editor == nil)
            Button("Find a Name in the Project…") { if let editor { editor.quickOpen = false; editor.quickSymbols = "" } }
                .keyboardShortcut("t", modifiers: .command)
                .disabled(editor == nil)
            Button("Go to Symbol…") { perform("editor.action.quickOutline") { _ in } }
                .keyboardShortcut("o", modifiers: [.command, .shift])
                .disabled(editor == nil)
            Button("Go to Line…") { perform("editor.action.gotoLine") { _ in } }
                .keyboardShortcut("g", modifiers: .control)
                .disabled(editor == nil)
            Button("Next Problem") { perform("editor.action.marker.next") { _ in } }
                .keyboardShortcut(KeyEquivalent(Character(UnicodeScalar(NSF8FunctionKey)!)), modifiers: [])
                .disabled(editor == nil)
            Divider()
            Button("Comment Lines") { perform("editor.action.commentLine") { $0.toggleComment() } }
                .disabled(editor == nil)
            Button("Indent Lines") { perform("editor.action.indentLines") { $0.shiftLines(by: 1) } }
                .disabled(editor == nil)
            Button("Outdent Lines") { perform("editor.action.outdentLines") { $0.shiftLines(by: -1) } }
                .disabled(editor == nil)
            Divider()
            Toggle("Vim Mode", isOn: $vim)
            Divider()
            Button("Bigger Text") { adjustFont(1) }
                .keyboardShortcut("+", modifiers: .command)
                .disabled(editor == nil)
            Button("Smaller Text") { adjustFont(-1) }
                .keyboardShortcut("-", modifiers: .command)
                .disabled(editor == nil)
            Button("Actual Size") { UserDefaults.standard.set(14.0, forKey: "editorFontSize") }
                .keyboardShortcut("0", modifiers: .command)
                .disabled(editor == nil)
        }
    }

    /// Runs a Monaco action in the editor in front, or with the text view
    /// from before Monaco, what that does instead.
    @MainActor private func perform(_ action: String, legacy: (EditorTextView) -> Void) {
        if let monaco = editor?.monaco, !MonacoView.legacy {
            monaco.run(action)
        } else if let textView = editor?.window?.firstResponder as? EditorTextView {
            legacy(textView)
        }
    }

    @MainActor private func adjustFont(_ step: Double) {
        let now = UserDefaults.standard.object(forKey: "editorFontSize") as? Double ?? 14
        UserDefaults.standard.set(min(max(now + step, 9), 28), forKey: "editorFontSize")
    }
}

/// A single title row: the content fills the frame behind native controls.
@MainActor
extension View {
    /// A window's top bar: drawn over what is below it, and given its
    /// clicks first. In a normal window the title bar is a strip of the
    /// window's own content, and a scroller or the editor's panes below a
    /// bar reach up under that strip; without this they draw over the bar
    /// and take the clicks meant for its buttons. Full screen has no title
    /// bar, which is why the bars only worked there.
    func windowTopBar() -> some View {
        background(Palette.paper).zIndex(1)
    }
}

enum WindowChrome {
    static func leading(_ window: NSWindow) -> CGFloat {
        window.styleMask.contains(.fullScreen) ? 16 : 82
    }

    static func configure(_ window: NSWindow) {
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        if !window.styleMask.contains(.fullSizeContentView) {
            window.styleMask.insert(.fullSizeContentView)
        }
    }
}

/// Which agent changed a file in the folder, and when, by Agentman's word
/// on each agent's work (the files it names); with one agent in the folder,
/// that one.
enum EditorChanger {
    struct Change { let session: Session; let when: String }

    private final class PathCache: @unchecked Sendable {
        private var resolved: [String: String] = [:]
        private let lock = NSLock()
        func get(_ path: String) -> String {
            lock.lock()
            if let hit = resolved[path] {
                lock.unlock()
                return hit
            }
            lock.unlock()
            let value = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
            lock.lock()
            if resolved.count > 512 { resolved.removeAll(keepingCapacity: true) }
            resolved[path] = value
            lock.unlock()
            return value
        }
    }
    private static let cache = PathCache()

    static func find(path: String, root: String, sessions: [Session], briefs: [String: Brief], now: Date) -> Change? {
        let root = cache.get(root)
        let here = sessions.filter { cache.get($0.cwd) == root }
            .sorted { ($0.lastActivityAt ?? 0) > ($1.lastActivityAt ?? 0) }
        func names(_ file: String) -> Bool {
            file == path || file.hasSuffix("/" + path) || path.hasSuffix("/" + file)
        }
        for session in here {
            if let brief = briefs[session.id], brief.files?.contains(where: names) == true {
                return Change(session: session, when: ago(brief.updatedAt, now: now))
            }
        }
        if here.count == 1, let only = here.first {
            return Change(session: only, when: ago(only.lastActivityAt ?? 0, now: now))
        }
        return nil
    }

    /// "just now", "4m ago", "3h ago", "2d ago".
    static func ago(_ ms: Int64, now: Date) -> String {
        let seconds = max(0, now.timeIntervalSince1970 - Double(ms) / 1000)
        if seconds < 60 { return "just now" }
        if seconds < 3600 { return "\(Int(seconds / 60))m ago" }
        if seconds < 86_400 { return "\(Int(seconds / 3600))h ago" }
        return "\(Int(seconds / 86_400))d ago"
    }
}
