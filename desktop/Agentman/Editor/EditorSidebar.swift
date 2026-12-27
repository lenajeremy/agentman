import AppKit
import SwiftUI

/// What the editor's sidebar shows.
enum EditorSide: String, CaseIterable {
    case files, search, changes

    /// Kept between launches.
    static let key = "editorLeftTab"
}

/// The column at the editor's left: the folder's files, a search through
/// them, and what changed, each an icon along its top as Cursor has them,
/// with what can be done in the one showing at the end of the row.
struct EditorSidebar: View {
    @Bindable var store: EditorStore
    @AppStorage(EditorSide.key) private var shown = EditorSide.files.rawValue
    @AppStorage(EditorChangedFiles.flatKey) private var flat = false

    var body: some View {
        let side = EditorSide(rawValue: shown) ?? .files
        VStack(spacing: 0) {
            HStack(spacing: 2) {
                SideButton(.folder, help: "Files (⌃⇧E)", on: side == .files, width: 28) { shown = EditorSide.files.rawValue }
                SideButton(.search, help: "Search (⇧⌘F)", on: side == .search, width: 28) { store.showSearch() }
                SideButton(.gitBranch, help: "Changes (⌃⇧G)", on: side == .changes, width: 28, count: store.changedPaths.count) {
                    shown = EditorSide.changes.rawValue
                }
                Spacer(minLength: 4)
                switch side {
                case .files:
                    SideButton(.filePlus, help: "New file") { store.startCreating(in: store.targetFolder, isFolder: false) }
                    SideButton(.folderPlus, help: "New folder") { store.startCreating(in: store.targetFolder, isFolder: true) }
                    SideButton(.chevronsDownUp, help: "Collapse all folders") { store.collapseAll() }
                case .search:
                    let files = store.searchResults?.files.map(\.path) ?? []
                    let folded = !files.isEmpty && files.allSatisfy(store.searchFolded.contains)
                    SideButton(folded ? .chevronsUpDown : .chevronsDownUp, help: folded ? "Expand all results" : "Collapse all results") {
                        store.searchFolded = folded ? [] : Set(files)
                    }
                    .disabled(files.isEmpty)
                case .changes:
                    SideButton(.listTree, help: flat ? "Group by folder" : "Show as a list", on: !flat) { flat.toggle() }
                    Menu {
                        Button("Mark All as Reviewed") { store.setAllLooked(true) }
                        Button("Mark None as Reviewed") { store.setAllLooked(false) }
                    } label: {
                        VectorIcon(glyph: .moreHorizontal, size: 16, weight: .regular)
                    }
                    .menuStyle(.button)
                    .buttonStyle(SideButtonStyle(width: 24))
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help("More")
                    .disabled(store.changedPaths.isEmpty)
                }
            }
            .padding(.leading, 8)
            .padding(.trailing, 6)
            .frame(height: 36)
            .overlay(alignment: .bottom) { Rectangle().fill(EditorInk.line).frame(height: 1) }
            switch side {
            case .files: FileTree(store: store)
            case .search: SearchList(store: store)
            case .changes: EditorChangedFiles(store: store)
            }
        }
        .background(EditorInk.side)
    }
}

/// An icon in the sidebar's top row or the title bar.
struct SideButton: View {
    let glyph: VectorGlyph
    let help: String
    var on = false
    var width: CGFloat = 24
    var count = 0
    let action: () -> Void

    init(_ glyph: VectorGlyph, help: String, on: Bool = false, width: CGFloat = 24, count: Int = 0, action: @escaping () -> Void) {
        self.glyph = glyph
        self.help = help
        self.on = on
        self.width = width
        self.count = count
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                VectorIcon(glyph: glyph, size: width > 24 ? 16 : 15, weight: .regular)
                if count > 0 {
                    Text(count > 999 ? "999+" : String(count))
                        .font(Fonts.sans(11, .medium))
                        .monospacedDigit()
                        .fixedSize()
                }
            }
            .padding(.horizontal, count > 0 ? 7 : 0)
        }
        .buttonStyle(SideButtonStyle(width: count > 0 ? nil : width, on: on))
        .help(help)
        .accessibilityLabel(count > 0 ? "\(help), \(count)" : help)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// Muted until the pointer is over it; filled while what it shows is open.
struct SideButtonStyle: ButtonStyle {
    var width: CGFloat?
    var on = false

    func makeBody(configuration: Configuration) -> some View {
        Face(configuration: configuration, width: width, on: on)
    }

    private struct Face: View {
        let configuration: Configuration
        let width: CGFloat?
        let on: Bool
        @Environment(\.isEnabled) private var enabled
        @State private var hovering = false

        var body: some View {
            configuration.label
                .foregroundStyle(on || (hovering && enabled) ? Palette.text : Palette.muted)
                .frame(width: width, height: 24)
                .background {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(on ? EditorInk.row : hovering && enabled ? EditorInk.hover : .clear)
                }
                .opacity(enabled ? 1 : 0.4)
                .contentShape(Rectangle())
                .onHover { hovering = $0 }
        }
    }
}

// MARK: - Files

/// The folder's files. Rows are drawn here rather than by the system's list,
/// so a folder's arrow and a file's icon share one column and the names
/// beside them line up; the view behind them takes the keyboard.
private struct FileTree: View {
    @Bindable var store: EditorStore

    /// A row of the tree, or the field asking a new one's name.
    private enum Line: Identifiable {
        case entry(FileEntry, depth: Int)
        case new(depth: Int)

        var id: String {
            switch self {
            case .entry(let entry, _): entry.path
            // No path has an empty part.
            case .new: "//new"
            }
        }
    }

    private var lines: [Line] {
        var lines: [Line] = []
        func add(_ folder: String, depth: Int) {
            if store.creatingIn == folder { lines.append(.new(depth: depth)) }
            for entry in store.entries(in: folder) {
                lines.append(.entry(entry, depth: depth))
                if entry.isDirectory, store.isExpanded(entry.path) { add(entry.path, depth: depth + 1) }
            }
        }
        add("", depth: 0)
        return lines
    }

    /// The folder whose line is drawn brighter: the one selected, while it's
    /// open, or the one the selected row is in.
    private var inside: String? {
        guard let path = store.selection else { return nil }
        if store.isExpanded(path) { return path }
        let folder = (path as NSString).deletingLastPathComponent
        return folder.isEmpty ? nil : folder
    }

    var body: some View {
        let filter = store.treeFilter?.trimmingCharacters(in: .whitespaces) ?? ""
        VStack(spacing: 0) {
            if store.treeFilter != nil {
                TreeFilterBar(store: store)
                    .task { await store.loadAllFiles() }
            }
            GeometryReader { room in
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            if filter.isEmpty {
                                let inside = inside
                                let lines = lines
                                if lines.isEmpty {
                                    VStack(alignment: .leading, spacing: 10) {
                                        Text("This folder is empty.")
                                            .font(Fonts.sans(12.5))
                                            .foregroundStyle(Palette.muted)
                                        Button { store.startCreating(in: "", isFolder: false) } label: { EditorButtonLabel(title: "New file", icon: "plus") }
                                            .buttonStyle(EditorButtonStyle())
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.horizontal, 14)
                                    .padding(.top, 8)
                                }
                                ForEach(lines) { line in
                                    switch line {
                                    case .entry(let entry, let depth):
                                        TreeRow(store: store, entry: entry, depth: depth, inside: inside)
                                            .contextMenu { TreeMenu(store: store, entry: entry) }
                                    case .new(let depth):
                                        TreeNewRow(store: store, depth: depth)
                                    }
                                }
                            } else {
                                let found = store.treeMatches(filter)
                                ForEach(found, id: \.self) { path in
                                    let entry = FileEntry(path: path, name: (path as NSString).lastPathComponent, isDirectory: false)
                                    TreeRow(store: store, entry: entry, depth: 0, inside: nil, showsFolder: true)
                                        .contextMenu { TreeMenu(store: store, entry: entry) }
                                }
                                if found.isEmpty {
                                    Text("No files match “\(filter)”.")
                                        .font(Fonts.sans(12.5))
                                        .foregroundStyle(Palette.muted)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .padding(.horizontal, 14)
                                        .padding(.top, 6)
                                }
                            }
                        }
                        .padding(.vertical, 4)
                        // Past the last row: the keyboard, and the folder's
                        // own menu.
                        .frame(maxWidth: .infinity, minHeight: room.size.height, alignment: .top)
                        .contentShape(Rectangle())
                        .onTapGesture { store.focusTree() }
                        .contextMenu { TreeMenu(store: store, entry: nil) }
                    }
                    .scrollIndicators(.automatic)
                    .background(TreeKeyboard(store: store))
                    .onAppear { if let path = store.selection { proxy.scrollTo(path, anchor: .center) } }
                    .onChange(of: store.selection) { _, path in if let path { proxy.scrollTo(path) } }
                    .onChange(of: store.creatingIn) { _, folder in if folder != nil { proxy.scrollTo("//new") } }
                }
            }
            if !store.trashing.isEmpty { TreeTrashBar(store: store) }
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
    }
}

/// The measures every row in the tree shares.
private enum TreeMetrics {
    static let inset: CGFloat = 12
    static let step: CGFloat = 14
    static let icon: CGFloat = 16
}

/// The lines down the left of a row, one for each folder it is inside.
private struct TreeGuides: View {
    let path: String
    let depth: Int
    let inside: String?

    var body: some View {
        let bright = inside.flatMap { folder -> Int? in
            path.hasPrefix(folder + "/") ? folder.split(separator: "/").count - 1 : nil
        }
        ZStack(alignment: .topLeading) {
            ForEach(0..<depth, id: \.self) { level in
                Rectangle()
                    .fill(level == bright ? EditorInk.guideInside : EditorInk.guide)
                    .frame(width: 1)
                    .offset(x: TreeMetrics.inset + 7 + CGFloat(level) * TreeMetrics.step)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .accessibilityHidden(true)
    }
}

private struct TreeRow: View {
    let store: EditorStore
    let entry: FileEntry
    let depth: Int
    let inside: String?
    /// In what / found: the folder the file is in, after its name.
    var showsFolder = false
    @State private var hovering = false

    var body: some View {
        let mark = entry.isDirectory ? nil : store.mark(for: entry.path)
        let quiet = entry.name.hasPrefix(".") || EditorStore.quietFolders.contains(entry.name)
        let open = entry.isDirectory && store.isExpanded(entry.path)
        let selected = store.selection == entry.path
        let marked = store.marked.contains(entry.path)
        let folder = (entry.path as NSString).deletingLastPathComponent
        HStack(spacing: 6) {
            if entry.isDirectory {
                TreeArrow(open: open)
            } else {
                FileTypeIcon(name: entry.name, size: TreeMetrics.icon)
            }
            if store.renamingInTree == entry.path {
                TreeRenameField(store: store, entry: entry)
            } else {
                FileNameText(name: entry.name)
                    .foregroundStyle(marked ? Palette.workingText : mark?.tint
                        ?? (quiet ? Palette.muted : selected ? Palette.text : Palette.textSecondary))
                    .strikethrough(mark == .deleted)
                    .layoutPriority(1)
                if showsFolder, !folder.isEmpty {
                    Text(folder)
                        .font(Fonts.sans(11.5))
                        .foregroundStyle(Palette.faint)
                        .lineLimit(1)
                        .truncationMode(.head)
                }
            }
            Spacer(minLength: 4)
            if marked {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.working)
                    .help("Marked: y, x and d act on every marked row")
            }
            if !entry.isDirectory, store.documents.first(where: { $0.path == entry.path })?.staysUnsaved == true {
                Circle().fill(Palette.textSecondary).frame(width: 6, height: 6)
                    .help("Unsaved changes")
            }
            if let mark {
                Text(mark.letter)
                    .font(Fonts.sans(11, .medium))
                    .foregroundStyle(mark.tint)
                    .frame(width: 12)
                    .help(mark.word)
            } else if entry.isDirectory, store.changedFolders.contains(entry.path) {
                Circle().fill(Palette.gitModified.opacity(0.75)).frame(width: 5, height: 5)
                    .frame(width: 12)
                    .help("Contains modified files")
            }
        }
        .font(Fonts.sans(13))
        .padding(.leading, TreeMetrics.inset + CGFloat(depth) * TreeMetrics.step)
        .padding(.trailing, TreeMetrics.inset)
        .frame(height: SideRow.height)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background { TreeGuides(path: entry.path, depth: depth, inside: inside) }
        .background {
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(selected ? EditorInk.row : hovering ? EditorInk.hover : .clear)
                .overlay {
                    // Where the keys act, while the tree has them.
                    if selected, store.treeFocused {
                        RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(EditorInk.guideInside)
                    }
                }
                .padding(.horizontal, 6)
                .padding(.vertical, SideRow.gap)
        }
        // Cut with x: faded until p puts it somewhere.
        .opacity(store.treeClipboard.map { $0.cut && $0.paths.contains(entry.path) } == true ? 0.45 : 1)
        .contentShape(Rectangle())
        // Not while it is being renamed, when clicks are the name's.
        .modifier(TreeRowButton(on: store.renamingInTree != entry.path, action: clicked))
        .onHover { hovering = $0 }
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityValue(entry.isDirectory ? (open ? "Expanded" : "Collapsed") : mark?.word ?? "")
    }

    /// A click opens a file, or opens or closes a folder; a second click on
    /// a file goes on into the code.
    private func clicked() {
        let twice = (NSApp.currentEvent?.clickCount ?? 1) > 1
        if store.renamingInTree != nil { store.renamingInTree = nil }
        store.selectInTree(entry.path)
        if entry.isDirectory {
            store.focusTree()
            store.setExpanded(entry.path, !store.isExpanded(entry.path))
        } else {
            store.open(entry.path)
            if twice { store.focusEditor() } else { store.focusTree() }
        }
    }
}

private struct TreeRowButton: ViewModifier {
    let on: Bool
    let action: () -> Void

    func body(content: Content) -> some View {
        if on {
            Button(action: action) { content }
                .buttonStyle(AsDrawnButtonStyle())
                // The tree takes the keyboard, not its rows one by one.
                .focusable(false)
        } else {
            content
        }
    }
}

/// A folder's arrow, in the column files have their icons in.
struct TreeArrow: View {
    let open: Bool

    var body: some View {
        Image(systemName: "chevron.right")
            .font(.system(size: 9, weight: .semibold))
            .foregroundStyle(Palette.muted)
            .rotationEffect(.degrees(open ? 90 : 0))
            .frame(width: TreeMetrics.icon, height: TreeMetrics.icon)
            .accessibilityHidden(true)
    }
}

/// The name of a new file or folder, typed where it will be. A name with /
/// in it makes the folders on the way, and one ending in / is a folder.
private struct TreeNewRow: View {
    @Bindable var store: EditorStore
    let depth: Int
    @State private var name = ""
    @FocusState private var focused: Bool

    var body: some View {
        let folder = store.creatingIn ?? ""
        let isFolder = store.creatingFolder || name.hasSuffix("/")
        HStack(spacing: 6) {
            if isFolder {
                TreeArrow(open: false)
            } else {
                FileTypeIcon(name: name.isEmpty ? "file" : name, size: TreeMetrics.icon)
            }
            TextField("", text: $name, prompt: Text(store.creatingFolder ? "Folder name" : "File name").foregroundStyle(Palette.faint))
                .textFieldStyle(.plain)
                .font(Fonts.sans(13))
                .focused($focused)
                .modifier(TreeFieldEdge())
                .onSubmit { finish(making: true) }
                .onKeyPress(.escape) {
                    finish(making: false)
                    return .handled
                }
                .accessibilityLabel(store.creatingFolder ? "New folder's name" : "New file's name")
        }
        .padding(.leading, TreeMetrics.inset + CGFloat(depth) * TreeMetrics.step)
        .padding(.trailing, TreeMetrics.inset)
        .frame(height: SideRow.height)
        .background { TreeGuides(path: folder + "/", depth: depth, inside: folder.isEmpty ? nil : folder) }
        .onAppear { DispatchQueue.main.async { focused = true } }
        // Clicked away: as Escape, when nothing was typed; made, as VS Code
        // does, when something was.
        .onChange(of: focused) { was, now in
            if was, !now, store.creatingIn != nil { finish(making: !name.trimmingCharacters(in: .whitespaces).isEmpty, refocus: false) }
        }
    }

    private func finish(making: Bool, refocus: Bool = true) {
        guard let folder = store.creatingIn else { return }
        store.creatingIn = nil
        var typed = name.trimmingCharacters(in: .whitespaces)
        guard making, !typed.isEmpty else {
            if refocus { store.focusTree() }
            return
        }
        if store.creatingFolder, !typed.hasSuffix("/") { typed += "/" }
        if let problem = store.createInTree(typed, in: folder) {
            store.problem = problem
        } else if typed.hasSuffix("/") {
            store.focusTree()
        } else {
            DispatchQueue.main.async { store.focusEditor() }
        }
    }
}

/// The edge of a name being typed in the tree.
struct TreeFieldEdge: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 4)
            .frame(height: 20)
            .background(EditorInk.code, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(EditorInk.accent))
            .padding(.leading, -5)
    }
}

/// A row's menu, or, past the last row, the folder's own.
private struct TreeMenu: View {
    let store: EditorStore
    let entry: FileEntry?

    var body: some View {
        let folder = entry.map { $0.isDirectory ? $0.path : ($0.path as NSString).deletingLastPathComponent } ?? ""
        if let entry {
            if !entry.isDirectory {
                Button("Open to the Side") { store.openToSide(entry.path) }
                    .disabled(store.panes.count >= EditorStore.maxPanes)
            }
            Button("Ask an Agent About This") { store.askAgent(about: entry.path) }
            if store.marks[entry.path] != nil {
                Button("See Changes") { store.review(entry.path) }
            }
            Divider()
        }
        Button("New File…") { store.startCreating(in: folder, isFolder: false) }
        Button("New Folder…") { store.startCreating(in: folder, isFolder: true) }
        Divider()
        if let entry {
            Button("Rename…") {
                store.selectInTree(entry.path)
                store.renamingInTree = entry.path
            }
            PathButtons(store: store, path: entry.path)
            Divider()
            Button("Move to Trash…", role: .destructive) {
                store.selectInTree(entry.path)
                store.trashing = [entry]
                store.focusTree()
            }
        } else {
            Button("Filter Files…") { store.treeFilter = "" }
            Button("Collapse All Folders") { store.collapseAll() }
            Divider()
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([store.root]) }
            Button("Copy Path") { store.copy(store.root.path, "path") }
        }
    }
}

/// Copying a file's path and showing it in Finder, in the sidebar's menus.
struct PathButtons: View {
    let store: EditorStore
    let path: String

    var body: some View {
        Button("Copy Path") { store.copy(store.root.appendingPathComponent(path).path, "path") }
        Button("Copy Relative Path") { store.copy(path, "relative path") }
        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([store.root.appendingPathComponent(path)]) }
    }
}

/// The tree's place for the keyboard, behind its rows.
private struct TreeKeyboard: NSViewRepresentable {
    let store: EditorStore

    func makeNSView(context: Context) -> TreeKeyView {
        let view = TreeKeyView()
        view.store = store
        store.treeView = view
        return view
    }

    func updateNSView(_ view: TreeKeyView, context: Context) {
        view.store = store
        store.treeView = view
    }
}

final class TreeKeyView: NSView {
    weak var store: EditorStore?

    override var acceptsFirstResponder: Bool { true }

    override func becomeFirstResponder() -> Bool {
        store?.treeFocused = true
        return true
    }

    override func resignFirstResponder() -> Bool {
        store?.treeFocused = false
        return true
    }

    /// Taken off the screen with the keyboard, it isn't asked to give it up.
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil, window?.firstResponder === self { store?.treeFocused = false }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window, store?.treeWantsKeys == true else { return }
        store?.treeWantsKeys = false
        DispatchQueue.main.async { [weak self] in
            if let self, self.window === window { window.makeFirstResponder(self) }
        }
    }

    override func keyDown(with event: NSEvent) {
        if store?.handleTreeArrow(event) == true { return }
        super.keyDown(with: event)
    }
}

// MARK: - The sidebar's edge

/// The sidebar's right edge: drag it to make the sidebar wider or narrower,
/// double-click for its usual width. The strip that takes the mouse is over
/// the sidebar, beside the code's page, which would otherwise take it.
struct SideDivider: View {
    @Binding var width: Double
    /// The width it has now, after the window's limits.
    let now: CGFloat
    let limit: (Double) -> CGFloat
    @State private var start: Double?
    @State private var hovering = false
    @State private var dragging = false

    var body: some View {
        ZStack(alignment: .trailing) {
            Color.clear
            Rectangle()
                .fill(dragging ? EditorInk.accent.opacity(0.6) : hovering ? Palette.muted.opacity(0.45) : EditorInk.line)
                .frame(width: dragging || hovering ? 2 : 1)
            ResizeDragHandle(
                axis: .horizontal,
                onStart: { start = Double(now) },
                // The handle counts toward the left, for the column at the
                // window's other side.
                onDelta: { width = Double(limit((start ?? Double(now)) - Double($0))) },
                onEnd: { start = nil },
                onDoubleClick: { width = EditorWindow.sideDefault },
                onHover: { hovering = $0 },
                onDragging: { dragging = $0 }
            )
        }
        .frame(width: 5)
        .accessibilityHidden(true)
    }
}
