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
    @State private var naming: Naming?
    @State private var keyMonitor: Any?
    @AppStorage("terminalHeight") private var terminalHeight = 260.0
    @AppStorage("agentPanelWidth") private var panelWidth = 400.0
    /// The files column, shown or folded away (⌘B).
    @AppStorage(EditorWindow.filesKey) private var showFiles = true
    static let filesKey = "editorFilesOpen"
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
            HSplitView {
            // Dragged wider or narrower at its edge, within reason.
            if showFiles {
                FileColumn(store: store, naming: $naming)
                    .frame(minWidth: 180, idealWidth: 236, maxWidth: 420)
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
                                defaultHeight: Self.defaultTerminalHeight
                            )
                            .transition(.opacity)
                            TerminalPanel(store: store, hide: { store.showTerminal = false }, topLine: false)
                                .frame(height: Self.terminalHeight(dragged: terminalHeight, window: size.height))
                                .transition(.move(edge: .bottom))
                        }
                    }
                    .frame(minWidth: 320)
                    .clipped()
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: store.showTerminal)
                    .overlay {
                        if store.quickOpen {
                            GoToFile(store: store)
                        } else if store.searchOpen {
                            GoToText(store: store)
                        }
                    }
                    // Agentman beside the code: the folder's agent, or any
                    // other, and Agentman itself.
                    if store.showAgentPanel {
                        ColumnDivider(width: $panelWidth, maximum: Self.panelWidth(dragged: .infinity, window: size.width))
                            .zIndex(1)
                        AgentPanel(editor: store)
                            .frame(width: Self.panelWidth(dragged: panelWidth, window: size.width))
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
            }
        }
        #endif
        .onDisappear {
            if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
            keyMonitor = nil
        }
        .confirmationDialog(
            store.closing.map { "Save the changes to \($0.name)?" } ?? "",
            isPresented: Binding(get: { store.closing != nil }, set: { if !$0 { store.closing = nil } })
        ) {
            if let document = store.closing {
                Button("Save") {
                    if document.save() { store.close(document) }
                    store.closing = nil
                }
                Button("Don't Save", role: .destructive) { store.close(document) }
                Button("Cancel", role: .cancel) { store.closing = nil }
            }
        } message: {
            Text("Your unsaved changes will be lost if you don't save.")
        }
        .alert(naming?.title ?? "", isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } })) {
            TextField("Name", text: Binding(get: { naming?.name ?? "" }, set: { naming?.name = $0 }))
            Button(naming?.action ?? "OK") {
                if let naming { store.problem = naming.apply(store) }
                naming = nil
            }
            Button("Cancel", role: .cancel) { naming = nil }
        }
        .alert(store.problem ?? "", isPresented: Binding(get: { store.problem != nil }, set: { if !$0 { store.problem = nil } })) {
            Button("OK", role: .cancel) { store.problem = nil }
        }
    }

    /// The project and its branch, then search and the three parts that
    /// show and hide: the files, the terminal, the agent.
    private var editorHeader: some View {
        let place = ProjectGroups.project(of: store.root.path)
        return HStack(spacing: 8) {
            EditorHeaderTile(place: place, rootPath: store.root.path)
                .padding(.leading, headerLeading - 14)
            Text(place.name)
                .font(Fonts.sans(13, .semibold))
                .foregroundStyle(Palette.text)
                .lineLimit(1)
                .help((store.root.path as NSString).abbreviatingWithTildeInPath)
            if let branch = store.branch {
                Text("/").foregroundStyle(Palette.faint)
                Label(branch, systemImage: "arrow.triangle.branch")
                    .labelStyle(.titleAndIcon)
                    .font(Fonts.sans(13))
                    .foregroundStyle(Palette.muted)
                    .lineLimit(1)
                    .help("Current Git branch in \(store.name)")
            }
            Spacer(minLength: 8)
            // The Mac's own symbols, all at one weight.
            EditorBarButton(help: "Search in folder (⇧⌘F)") { store.showSearch() } label: {
                VectorIcon(glyph: .search, size: 14.5)
            }
            EditorBarButton(help: showFiles ? "Hide files (⌘B)" : "Show files (⌘B)", on: showFiles) { showFiles.toggle() } label: {
                VectorIcon(glyph: .panelLeft, size: 14.5)
            }
            EditorBarButton(help: "Terminal (⌃`)", on: store.showTerminal) { store.showTerminal.toggle() } label: {
                VectorIcon(glyph: .panelBottom, size: 14.5)
            }
            EditorBarButton(help: "Agent panel (⌘L)", on: store.showAgentPanel) { store.showAgentPanel.toggle() } label: {
                VectorIcon(glyph: .panelRight, size: 14.5)
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, 10)
        .frame(height: 40)
        .background(EditorInk.side)
        .overlay(alignment: .bottom) { Rectangle().fill(EditorInk.line).frame(height: 1) }
        .zIndex(1)
    }

    /// ⌘W closes the tab in front, and the window once no tab is left.
    private func installKeys() {
        guard keyMonitor == nil else { return }
        let store = self.store
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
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
            guard event.window === store.window,
                  event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
                  event.charactersIgnoringModifiers == "w" else { return event }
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

/// Asking for a name: a new file or folder, or a new name for one.
struct Naming {
    enum Kind { case file, folder, rename(FileEntry) }
    let kind: Kind
    let folder: String
    var name = ""

    var title: String {
        switch kind {
        case .file: "New File"
        case .folder: "New Folder"
        case .rename(let entry): "Rename \(entry.name)"
        }
    }

    var action: String {
        if case .rename = kind { return "Rename" }
        return "Create"
    }

    @MainActor
    func apply(_ store: EditorStore) -> String? {
        switch kind {
        case .file: store.newFile(in: folder, named: name)
        case .folder: store.newFolder(in: folder, named: name)
        case .rename(let entry): store.rename(entry, to: name)
        }
    }
}

/// What showing the folder's agent waits on: being asked, and the agents.
private struct FolderAgentWait: Equatable {
    let asked: Bool
    let loaded: Bool
    let sessions: [String]
}

// MARK: - Tree

private struct FileTree: View {
    @Bindable var store: EditorStore
    @Binding var naming: Naming?

    var body: some View {
        let filter = store.treeFilter?.trimmingCharacters(in: .whitespaces) ?? ""
        List(selection: $store.selection) {
            if filter.isEmpty {
                // The folder's name is the header above the tree.
                FileTreeLevel(store: store, folder: "")
            } else {
                // What / found, as paths, best first.
                Section {
                    ForEach(store.treeMatches(filter), id: \.self) { path in
                        FilterRow(store: store, path: path)
                            .tag(path)
                    }
                } header: {
                    Text("MATCHING “\(filter)”")
                        .font(TextStyle.label)
                        .foregroundStyle(Palette.faint)
                        .lineLimit(1)
                }
            }
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
        .background(EditorInk.side)
        .tint(Palette.muted)
        // The chosen row draws its own soft fill (FileRow): the system's
        // was a black bar the name all but vanished in.
        // Small rows, as the board's: 24 points, whatever size the Mac's
        // own sidebars are set to.
        .environment(\.sidebarRowSize, .small)
        .background(SiblingReader<NSOutlineView> {
            store.treeView = $0
            if $0.selectionHighlightStyle != .none { $0.selectionHighlightStyle = .none }
        })
        .safeAreaInset(edge: .top, spacing: 0) {
            if store.treeFilter != nil {
                TreeFilterBar(store: store)
                    .task { await store.loadAllFiles() }
                    .background(EditorInk.side)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !store.trashing.isEmpty {
                TreeTrashBar(store: store)
            } else if let folder = store.creatingIn {
                TreeCreateBar(store: store, folder: folder)
                    .id(folder)
            }
        }
        .overlay(alignment: .bottom) {
            if store.showTreeKeys {
                TreeKeysSheet { store.showTreeKeys = false }
                    .padding(.horizontal, 8)
                    .padding(.bottom, 10)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
        }
        .animation(.easeOut(duration: 0.15), value: store.showTreeKeys)
        .onChange(of: store.selection) { _, path in
            // Moved to with the keys, a file is only pointed at.
            if store.movingInTree {
                store.movingInTree = false
                return
            }
            guard let path, let entry = store.treeEntry(path), !entry.isDirectory else { return }
            if store.active?.path != path { store.open(path) }
        }
        .contextMenu(forSelectionType: String.self) { paths in
            menu(for: paths.first.flatMap(entry))
        } primaryAction: { paths in
            guard let path = paths.first, let entry = entry(path) else { return }
            if entry.isDirectory {
                store.setExpanded(path, !store.isExpanded(path))
            } else {
                store.open(path)
            }
        }
    }

    private func entry(_ path: String) -> FileEntry? {
        store.entries(in: (path as NSString).deletingLastPathComponent).first { $0.path == path }
    }

    @ViewBuilder private func menu(for entry: FileEntry?) -> some View {
        let folder = entry.map { $0.isDirectory ? $0.path : ($0.path as NSString).deletingLastPathComponent } ?? ""
        Button("New File…") { naming = Naming(kind: .file, folder: folder) }
        Button("New Folder…") { naming = Naming(kind: .folder, folder: folder) }
        if let entry {
            Divider()
            Button("Rename…") { naming = Naming(kind: .rename(entry), folder: folder, name: entry.name) }
            Button("Show in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([store.root.appendingPathComponent(entry.path)])
            }
            Button("Copy Path") { Clipboard.copy(store.root.appendingPathComponent(entry.path).path) }
            Button("Copy Relative Path") { Clipboard.copy(entry.path) }
            Divider()
            Button("Move to Trash…", role: .destructive) {
                store.trashing = [entry]
                store.focusTree()
            }
        }
    }
}

private struct FileTreeLevel: View {
    let store: EditorStore
    let folder: String

    var body: some View {
        ForEach(store.entries(in: folder)) { entry in
            if entry.isDirectory {
                DisclosureGroup(isExpanded: Binding(
                    get: { store.isExpanded(entry.path) },
                    set: { store.setExpanded(entry.path, $0) }
                )) {
                    FileTreeLevel(store: store, folder: entry.path)
                } label: {
                    FileRow(store: store, entry: entry)
                }
                .tag(entry.path)
            } else {
                FileRow(store: store, entry: entry)
                    .tag(entry.path)
            }
        }
    }
}

private struct FileRow: View {
    let store: EditorStore
    let entry: FileEntry

    var body: some View {
        let mark = entry.isDirectory ? nil : store.mark(for: entry.path)
        let quiet = entry.name.hasPrefix(".") || EditorStore.quietFolders.contains(entry.name)
        let open = store.documents.first { $0.path == entry.path }
        HStack(spacing: 6) {
            if !entry.isDirectory {
                FileBadge(name: entry.name)
            }
            if store.renamingInTree == entry.path {
                TreeRenameField(store: store, entry: entry)
            } else {
                FileNameText(name: entry.name)
                    .font(Fonts.sans(13))
                    .foregroundStyle(store.marked.contains(entry.path) ? Palette.workingText : mark?.tint ?? (quiet ? Palette.faint : Palette.text))
                    .strikethrough(mark == .deleted)
            }
            Spacer(minLength: 4)
            if store.marked.contains(entry.path) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.working)
                    .help("Marked: y, x and d act on every marked row")
            }
            if open?.isDirty == true {
                Circle().fill(Palette.textSecondary).frame(width: 6, height: 6)
                    .help("Unsaved changes")
            }
            if let mark {
                Text(mark.letter)
                    .font(Fonts.mono(10.5, .medium))
                    .foregroundStyle(mark.tint)
            } else if entry.isDirectory, store.changedFolders.contains(entry.path) {
                Circle().fill(Palette.gitModified.opacity(0.8)).frame(width: 5, height: 5)
                    .help("Contains modified files")
            }
        }
        .padding(.vertical, 1)
        .background {
            if store.selection == entry.path {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(EditorInk.row)
                    .padding(.horizontal, -8)
                    .padding(.vertical, -2)
            }
        }
        // Cut with x: faded until p puts it somewhere.
        .opacity(store.treeClipboard.map { $0.cut && $0.paths.contains(entry.path) } == true ? 0.45 : 1)
    }
}

/// The left column: the folder's files, or what changed in it, with a new
/// file at the end of their tabs.
private struct FileColumn: View {
    @Bindable var store: EditorStore
    @Binding var naming: Naming?
    @AppStorage("editorLeftTab") private var tab = "files"

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .bottom, spacing: 16) {
                columnTab("Files", "files")
                columnTab("Changes", "changes", count: store.marks.count)
                Spacer(minLength: 4)
                EditorBarButton(help: "New file") { naming = Naming(kind: .file, folder: "") } label: {
                    Image(systemName: "doc.badge.plus").font(.system(size: 12))
                }
                .padding(.bottom, 4)
            }
            .padding(.leading, 14)
            .padding(.trailing, 6)
            .frame(height: 34, alignment: .bottom)
            .overlay(alignment: .bottom) { Rectangle().fill(EditorInk.line).frame(height: 1) }
            if tab == "changes" {
                ChangedFiles(store: store)
            } else {
                FileTree(store: store, naming: $naming)
            }
        }
        .background(EditorInk.side)
    }

    private func columnTab(_ title: String, _ id: String, count: Int = 0) -> some View {
        let selected = tab == id
        return Button { tab = id } label: {
            HStack(spacing: 5) {
                Text(title)
                    .font(Fonts.sans(12.5, selected ? .semibold : .regular))
                    .foregroundStyle(selected ? Palette.text : Palette.muted)
                if count > 0 {
                    Text(String(count))
                        .font(Fonts.sans(10, .semibold))
                        .foregroundStyle(Palette.needsYouText)
                        .padding(.horizontal, 5)
                        .frame(height: 15)
                        .background(Palette.needsYou.opacity(0.14), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                }
            }
            .padding(.bottom, 8)
            .overlay(alignment: .bottom) {
                if selected { Rectangle().fill(Palette.text).frame(height: 2) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// What changed in the folder, as a list to go through: who changed it,
/// each file with a box to tick once looked at, and how many are.
private struct ChangedFiles: View {
    let store: EditorStore
    @State private var counts: [String: FileLineCounts] = [:]

    var body: some View {
        let paths = store.marks.keys.sorted()
        if paths.isEmpty {
            Text("Nothing has changed since the last commit.")
                .font(Fonts.sans(12.5))
                .foregroundStyle(Palette.muted)
                .padding(14)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else {
            let _ = store.changeRevision
            let lookedFlags = paths.map { store.isLookedCached($0) }
            let lookedCount = lookedFlags.reduce(0) { $0 + ($1 ? 1 : 0) }
            let selectedPath = store.reviewPath
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    ChangedFilesHeading(firstPath: paths[0], rootPath: store.root.path, count: paths.count)
                    ForEach(Array(paths.indices), id: \.self) { index in
                        let path = paths[index]
                        // The tick worked out here from background-refreshed
                        // stamps, avoiding per-row stat() calls on the main thread.
                        ChangedFileRow(store: store, path: path, mark: store.marks[path], counts: counts[path],
                                       looked: lookedFlags[index], selected: selectedPath == path)
                            .equatable()
                            .id(path)
                    }
                    Text("\(lookedCount) of \(paths.count) reviewed")
                        .font(Fonts.sans(12))
                        .foregroundStyle(Palette.faint)
                        .padding(.horizontal, 8)
                        .padding(.top, 10)
                }
                .padding(.vertical, 10)
                .padding(.horizontal, 6)
            }
            .onAppear { store.loadLooked() }
            .task(id: paths) { counts = await Self.counts(in: store, paths: paths) }
        }
    }

    nonisolated private static let maxUntrackedBytes = 4 * 1024 * 1024

    /// Lines added and taken out of each file since the last commit; a new
    /// file's lines, all added. Read off the main thread with a size/binary cap.
    static func counts(in store: EditorStore, paths: [String]) async -> [String: FileLineCounts] {
        let root = store.root
        let marks = store.marks
        let numstat = await Git.run(["diff", "--numstat", "HEAD"], in: root) ?? ""
        return await Task.detached(priority: .utility) {
            var counts: [String: FileLineCounts] = [:]
            for line in numstat.split(separator: "\n") {
                let parts = line.split(separator: "\t", maxSplits: 2)
                guard parts.count == 3 else { continue }
                counts[String(parts[2])] = FileLineCounts(added: Int(parts[0]) ?? 0, removed: Int(parts[1]) ?? 0)
            }
            for path in paths where counts[path] == nil && (marks[path] == .untracked || marks[path] == .added) {
                let url = root.appendingPathComponent(path)
                guard let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue,
                      size <= maxUntrackedBytes,
                      let data = try? Data(contentsOf: url, options: .mappedIfSafe),
                      !data.prefix(8192).contains(0) else { continue }
                var newlines = 0
                for byte in data where byte == 0x0A { newlines += 1 }
                counts[path] = FileLineCounts(added: newlines, removed: 0)
            }
            return counts
        }.value
    }
}

private struct FileLineCounts: Equatable, Sendable {
    let added: Int
    let removed: Int
}

/// Isolated so `agents.sessions` / `briefs` ticks only update the 1-line
/// heading instead of re-evaluating every file row below it.
private struct ChangedFilesHeading: View {
    @Environment(AgentsStore.self) private var agents
    let firstPath: String
    let rootPath: String
    let count: Int

    var body: some View {
        let who = EditorChanger.find(path: firstPath, root: rootPath, sessions: agents.sessions,
                                     briefs: agents.manager.briefs, now: Date()).map { AgentName.of($0.session.kind) }
        Text("\(who ?? "Agents") changed \(count == 1 ? "1 file" : "\(count) files"). Check off each file as you review it.")
            .font(Fonts.sans(12))
            .foregroundStyle(Palette.muted)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 8)
            .padding(.bottom, 8)
    }
}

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

private struct ChangedFileRow: View, Equatable {
    let store: EditorStore
    let path: String
    let mark: GitMark?
    var counts: FileLineCounts?
    let looked: Bool
    let selected: Bool
    @State private var hovering = false

    nonisolated static func == (lhs: ChangedFileRow, rhs: ChangedFileRow) -> Bool {
        lhs.path == rhs.path && lhs.mark == rhs.mark && lhs.counts == rhs.counts &&
            lhs.looked == rhs.looked && lhs.selected == rhs.selected
    }

    var body: some View {
        let name = (path as NSString).lastPathComponent
        let folder = (path as NSString).deletingLastPathComponent
        Button { store.review(path) } label: {
            HStack(spacing: 8) {
                Button {
                    store.setLooked(path, !looked)
                } label: { LookedBox(on: looked) }
                .buttonStyle(.plain)
                .help("Mark as reviewed")
                VStack(alignment: .leading, spacing: 1) {
                    Text(name)
                        .font(Fonts.sans(13))
                        .foregroundStyle(mark?.tint ?? Palette.text)
                        .strikethrough(mark == .deleted)
                        .lineLimit(1)
                    if !folder.isEmpty {
                        Text(folder).font(Fonts.sans(11)).foregroundStyle(Palette.faint).lineLimit(1).truncationMode(.head)
                    }
                }
                Spacer(minLength: 4)
                if let counts {
                    Text("+\(counts.added)").font(Fonts.mono(11)).foregroundStyle(Palette.ok)
                    if counts.removed > 0 { Text("−\(counts.removed)").font(Fonts.mono(11)).foregroundStyle(Palette.errorText) }
                } else if let mark {
                    Text(mark.letter).font(Fonts.mono(10.5, .medium)).foregroundStyle(mark.tint)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(selected ? EditorInk.row : hovering ? EditorInk.row.opacity(0.5) : .clear)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(path)
    }
}

/// A file / found: its name, and the folder it is in.
private struct FilterRow: View {
    let store: EditorStore
    let path: String

    private var name: some View {
        Text((path as NSString).lastPathComponent)
            .font(Fonts.sans(12.5))
            .foregroundStyle(store.marked.contains(path) ? Palette.workingText : Palette.text)
            .lineLimit(1)
    }

    var body: some View {
        let folder = (path as NSString).deletingLastPathComponent
        HStack(spacing: 6) {
            FileTypeIcon(name: (path as NSString).lastPathComponent, size: 15)
                .frame(width: 16)
            // The folder too when there is room for it, else the name alone.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) {
                    name.fixedSize()
                    if !folder.isEmpty {
                        Text(folder)
                            .font(Fonts.sans(11))
                            .foregroundStyle(Palette.faint)
                            .lineLimit(1)
                            .truncationMode(.head)
                            .frame(minWidth: 48, alignment: .leading)
                    }
                }
                name
            }
            Spacer(minLength: 0)
        }
        .help(path)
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

    var body: some View {
        // Two tabs with one name show their folders too.
        let names = Dictionary(grouping: store.documents, by: \.name)
        HStack(spacing: 0) {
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
                        Rectangle().fill(Palette.line).frame(width: 1, height: 18)
                    }
                }
                ForEach(store.documents) { document in
                    EditorTab(store: store, document: document,
                              active: !store.showingChanges && document.id == store.activeID,
                              folder: (names[document.name]?.count ?? 0) > 1 ? (document.path as NSString).deletingLastPathComponent : nil)
                }
            }
        }
            Spacer(minLength: 0)
            if store.active != nil {
                EditorBarButton(help: "Split editor (⌘\\)") { store.split() } label: {
                    Image(systemName: "square.split.2x1").font(.system(size: 12.5))
                }
                .disabled(store.panes.count >= EditorStore.maxPanes)
                .padding(.trailing, 6)
            }
        }
        .frame(height: 36)
        .background(EditorInk.side)
        .overlay(alignment: .bottom) { Rectangle().fill(EditorInk.line).frame(height: 1) }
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
        HStack(spacing: 7) {
            FileBadge(name: document.name).frame(width: 18)
            Text(document.name)
                .font(Fonts.sans(13, active ? .medium : .regular))
                .foregroundStyle(active ? Palette.text : Palette.muted)
                .strikethrough(document.deletedOnDisk)
            if let folder, !folder.isEmpty {
                Text(folder)
                    .font(TextStyle.caption)
                    .foregroundStyle(Palette.faint)
                    .lineLimit(1)
                    .truncationMode(.head)
            }
            ZStack {
                if document.isDirty && !hovering {
                    Circle().fill(Palette.textSecondary).frame(width: 7, height: 7)
                } else {
                    Button {
                        store.requestClose(document)
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 8.5, weight: .bold))
                            .foregroundStyle(Palette.muted)
                            .frame(width: 16, height: 16)
                            .background(hovering ? Palette.fill : .clear, in: RoundedRectangle(cornerRadius: 4))
                    }
                    .buttonStyle(.plain)
                    .opacity(hovering || active ? 1 : 0)
                    .help("Close (⌘W)")
                }
            }
            .frame(width: 16, height: 16)
        }
        .padding(.leading, 12)
        .padding(.trailing, 8)
        .frame(height: 36)
        // Flat, as the board has them: the open tab the code's own colour,
        // with the accent along its top and joined to the code below it.
        .background(active ? EditorInk.code : hovering ? EditorInk.row.opacity(0.5) : .clear)
        .overlay(alignment: .top) {
            if active { Rectangle().fill(EditorInk.accent).frame(height: 2) }
        }
        .overlay(alignment: .bottom) {
            if active { Rectangle().fill(EditorInk.code).frame(height: 1).offset(y: 1) }
        }
        .overlay(alignment: .trailing) { Rectangle().fill(EditorInk.line).frame(width: 1) }
        .contentShape(Rectangle())
        .onTapGesture { store.activate(document) }
        .onHover { hovering = $0 }
        .help(document.path)
        .contextMenu {
            Button("Close") { store.requestClose(document) }
            Button("Close Others") { store.closeOthers(than: document) }
            Button("Close Saved") { store.closeSaved() }
            Button("Close All") { store.closeAll() }
            Divider()
            Button("Open to the Side") { store.openToSide(document) }
                .disabled(store.panes.count >= EditorStore.maxPanes)
            Divider()
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([document.url]) }
            Button("Copy Path") { Clipboard.copy(document.url.path) }
            Button("Copy Relative Path") { Clipboard.copy(document.path) }
        }
    }
}

/// Where the file sits, and Save and Revert while it has changes.
private struct PathBar: View {
    @Environment(AgentsStore.self) private var agents
    let store: EditorStore
    let document: EditorDocument

    var body: some View {
        HStack(spacing: 4) {
            let parts = document.readOnly
                ? [(document.url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath, document.name]
                : document.path.split(separator: "/").map(String.init)
            ForEach(Array(parts.enumerated()), id: \.offset) { index, part in
                if index > 0 {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 7.5, weight: .semibold))
                        .foregroundStyle(Palette.faint)
                }
                Text(part)
                    .font(Fonts.sans(12))
                    .foregroundStyle(index == parts.count - 1 ? Palette.text : Palette.muted)
                    .lineLimit(1)
            }
            Spacer(minLength: 12)
            if !document.readOnly, !document.isDirty, store.mark(for: document.path) != nil,
               let change = EditorChanger.find(path: document.path, root: store.root.path, sessions: agents.sessions,
                                               briefs: agents.manager.briefs, now: Date()) {
                HStack(spacing: 6) {
                    AgentMark(kind: change.session.kind, size: 11)
                    Text("Changed by \(AgentName.of(change.session.kind)), \(change.when) ·")
                        .font(Fonts.sans(12))
                        .foregroundStyle(Palette.muted)
                        .lineLimit(1)
                    Button("See changes") { store.review(document.path) }
                        .buttonStyle(.plain)
                        .font(Fonts.sans(12, .medium))
                        .foregroundStyle(Palette.needsYouText)
                }
            }
            if document.isMarkdown {
                Button { store.togglePreview() } label: {
                    Label(document.previewing ? "Edit" : "Preview", systemImage: document.previewing ? "pencil" : "eye")
                        .font(TextStyle.caption)
                        .foregroundStyle(Palette.muted)
                }
                .buttonStyle(.plain)
                .help(document.previewing ? "Show Markdown source (⇧⌘V)" : "Preview Markdown (⇧⌘V)")
            }
            if document.readOnly {
                Text("Read only")
                    .font(TextStyle.caption)
                    .foregroundStyle(Palette.faint)
                    .help("Read-only file outside this folder")
            }
            if document.isDirty {
                Button("Revert") { document.revert() }
                    .buttonStyle(.plain)
                    .font(TextStyle.caption)
                    .foregroundStyle(Palette.muted)
                    .help("Revert to saved version")
                Button {
                    document.save()
                } label: {
                    Text("Save")
                        .font(TextStyle.captionMedium)
                        .foregroundStyle(Palette.onInverse)
                        .padding(.horizontal, 10)
                        .frame(height: 20)
                        .background(Capsule().hardShadowFill(Palette.inverse, shadow: Palette.inverseShadow, depth: 2))
                }
                .buttonStyle(.plain)
                .help("Save (⌘S)")
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 28)
        .background(EditorInk.code)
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
                vim: vim
            )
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
                        EmptyAction(symbol: "magnifyingglass", title: "Go to File…", keys: ["⌘", "P"]) {
                            store.searchOpen = false
                            store.quickOpen = true
                        }
                        EmptyAction(symbol: "text.magnifyingglass", title: "Search in Folder…", keys: ["⇧", "⌘", "F"]) {
                            store.showSearch()
                        }
                        EmptyAction(symbol: "terminal", title: store.showTerminal ? "Hide Terminal" : "Open Terminal", keys: ["⌃", "`"]) {
                            store.showTerminal.toggle()
                        }
                        EmptyAction(symbol: "sidebar.right", title: store.showAgentPanel ? "Hide Agent Panel" : "Show Agent Panel", keys: ["⌘", "L"]) {
                            store.showAgentPanel.toggle()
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
                    EmptyAction(symbol: "ellipsis", title: "\(changed.count - 8) more in Go to File", keys: []) {
                        store.searchOpen = false
                        store.quickOpen = true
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
                FileBadge(name: (path as NSString).lastPathComponent)
                    .frame(width: 16)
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

/// Branch and changes on the left; the cursor and the file's settings on
/// the right.
private struct StatusBar: View {
    let store: EditorStore

    var body: some View {
        HStack(spacing: 14) {
            if let mode = store.vimMode {
                VimModeLabel(mode: mode, keys: store.vimKeys)
            }
            if let notice = store.notice {
                Text(notice)
                    .foregroundStyle(Palette.textSecondary)
                    .transition(.opacity)
            }
            if let branch = store.branch {
                Label(branch, systemImage: "arrow.triangle.branch").labelStyle(.titleAndIcon)
            }
            if !store.marks.isEmpty {
                Text("\(store.marks.count) changed")
            }
            Spacer()
            if store.reviewPath != nil {
                Text(store.reviewChangeCount == 1 ? "1 change" : "\(store.reviewChangeCount) changes")
            } else if let document = store.active {
                if document.kind == .text {
                    ProblemCount(store: store, problems: document.problems)
                    Text(verbatim: "Ln \(document.line), Col \(document.column)" + (document.selectedLines.map {
                        $0.count == 1 ? " (1 line selected)" : " (\($0.count) lines selected)"
                    } ?? ""))
                    Text(document.indent == "\t" ? "Tabs" : "Spaces: \(document.indent.count)")
                    Text("UTF-8")
                    if document.crlf { Text("CRLF") }
                }
                LanguageLabel(store: store, document: document)
            }
        }
        .font(Fonts.sans(11.5))
        .foregroundStyle(Palette.muted)
        .padding(.horizontal, 12)
        .frame(height: 24)
        .background(EditorInk.side)
        .overlay(alignment: .top) { Rectangle().fill(EditorInk.line).frame(height: 1) }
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
    let mode: String
    let keys: String

    var body: some View {
        HStack(spacing: 8) {
            Text(mode.uppercased())
                .font(Fonts.mono(10, .semibold))
                .tracking(0.6)
                .foregroundStyle(tint)
                .padding(.horizontal, 6)
                .frame(height: 16)
                .background(tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
            if !keys.isEmpty {
                Text(keys)
                    .font(Fonts.mono(11))
                    .foregroundStyle(Palette.textSecondary)
            }
        }
        .help("Vim mode. Turn Vim off in the Editor menu.")
        .accessibilityElement(children: .combine)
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
        if problems.errors + problems.warnings > 0 {
            Button {
                store.monaco?.run("editor.action.marker.next")
            } label: {
                HStack(spacing: 8) {
                    if problems.errors > 0 {
                        Label("\(problems.errors)", systemImage: "xmark.circle")
                            .foregroundStyle(Palette.errorText)
                    }
                    if problems.warnings > 0 {
                        Label("\(problems.warnings)", systemImage: "exclamationmark.triangle")
                            .foregroundStyle(Palette.needsYouText)
                    }
                }
                .labelStyle(.titleAndIcon)
            }
            .buttonStyle(.plain)
            .help("Next problem (F8)")
        }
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
private struct GoToFile: View {
    let store: EditorStore

    var body: some View {
        PaletteView(
            placeholder: "Go to file",
            results: results,
            choose: { item in
                store.quickOpen = false
                store.open(item.id)
            },
            dismiss: { store.quickOpen = false }
        )
        .task { await store.loadAllFiles() }
    }

    private func results(_ query: String) -> [PaletteItem] {
        let paths: [String]
        if query.trimmingCharacters(in: .whitespaces).isEmpty {
            // Open files first, then what changed.
            let open = store.documents.map(\.path)
            paths = open + store.marks.keys.sorted().filter { !open.contains($0) }
        } else {
            paths = store.allFiles
                .compactMap { path in Fuzzy.score(query, path).map { (path, $0) } }
                .sorted { $0.1 > $1.1 }
                .prefix(60)
                .map(\.0)
        }
        return paths.prefix(60).map { path in
            let folder = (path as NSString).deletingLastPathComponent
            return PaletteItem(id: path, title: (path as NSString).lastPathComponent,
                               detail: folder.isEmpty ? nil : folder,
                               icon: FileIcon.symbol(path), tint: FileIcon.tint(path),
                               fileIcon: FileIcon.asset(path))
        }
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
                editor?.searchOpen = false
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
            Button("Toggle Files") {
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
            Button("Toggle Markdown Preview") { editor?.togglePreview() }
                .keyboardShortcut("v", modifiers: [.command, .shift])
                .disabled(editor?.active?.isMarkdown != true)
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
            Button("Find References") { perform("editor.action.goToReferences") { _ in } }
                .keyboardShortcut(KeyEquivalent(Character(UnicodeScalar(NSF12FunctionKey)!)), modifiers: .shift)
                .disabled(editor == nil)
            Button("Rename Symbol…") { perform("editor.action.rename") { _ in } }
                .keyboardShortcut(KeyEquivalent(Character(UnicodeScalar(NSF2FunctionKey)!)), modifiers: [])
                .disabled(editor == nil)
            Button("Format Document") { perform("editor.action.formatDocument") { _ in } }
                .keyboardShortcut("f", modifiers: [.option, .shift])
                .disabled(editor == nil)
            Button("Go to Symbol…") { perform("editor.action.quickOutline") { _ in } }
                .keyboardShortcut("o", modifiers: [.command, .shift])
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
