import AppKit
import Observation
import SwiftUI

/// A file or folder in the editor's tree.
struct FileEntry: Identifiable, Hashable, Sendable {
    /// Its path inside the folder.
    let path: String
    let name: String
    let isDirectory: Bool
    var id: String { path }
}

/// What git says about a file.
enum GitMark: Sendable, Equatable {
    case modified, added, untracked, deleted, renamed, conflicted

    var letter: String {
        switch self {
        case .modified: "M"
        case .added: "A"
        case .untracked: "U"
        case .deleted: "D"
        case .renamed: "R"
        case .conflicted: "!"
        }
    }

    /// What the letter means, for a tooltip and VoiceOver.
    var word: String {
        switch self {
        case .modified: "Modified"
        case .added: "Added"
        case .untracked: "Untracked"
        case .deleted: "Deleted"
        case .renamed: "Renamed"
        case .conflicted: "Conflicted"
        }
    }

    var tint: Color {
        switch self {
        case .modified, .renamed: Palette.gitModified
        case .added, .untracked: Palette.ok
        case .deleted, .conflicted: Palette.errorText
        }
    }
}

/// The editor for each folder, kept for the app's life, so closing an
/// editor window loses nothing: its tabs and unsaved edits are there when
/// it opens again.
@MainActor
final class EditorRegistry {
    static let shared = EditorRegistry()
    private(set) var stores: [String: EditorStore] = [:]

    func store(for folder: String) -> EditorStore {
        let key = URL(fileURLWithPath: folder).standardizedFileURL.path
        if let store = stores[key] { return store }
        let store = EditorStore(root: URL(fileURLWithPath: key, isDirectory: true))
        stores[key] = store
        return store
    }

    /// The editor whose window is in front, if an editor's is.
    var keyEditor: EditorStore? {
        stores.values.first { $0.window?.isKeyWindow == true }
    }

    /// Every file with unsaved edits, in any folder.
    var unsaved: [EditorDocument] {
        stores.values.flatMap { $0.documents.filter(\.isDirty) }
    }
}

/// One folder in the editor: its tree, its files open in tabs, which one is
/// in front, and what git says has changed.
@MainActor @Observable
final class EditorStore {
    let root: URL
    private(set) var documents: [EditorDocument] = []
    /// The splits, left to right, and the file each shows: one, unless the
    /// window is split (⌘\\). See Splits below.
    var panes: [UUID?] = [nil] {
        didSet {
            for id in Set(oldValue.compactMap(\.self)).subtracting(panes.compactMap(\.self)) {
                if let document = documents.first(where: { $0.id == id }) { left(document) }
            }
        }
    }
    /// The split with the keyboard.
    var focusedPane = 0
    /// Where the splits are across the editor, as the page measured them,
    /// for the views a split shows over its text (a Markdown preview).
    var paneFrames: [ClosedRange<CGFloat>] = []
    /// The file in the split with the keyboard: the one in front.
    var activeID: UUID? {
        get { panes.indices.contains(focusedPane) ? panes[focusedPane] : nil }
        set {
            if !panes.indices.contains(focusedPane) { focusedPane = max(panes.count - 1, 0) }
            if panes.isEmpty { panes = [nil] }
            panes[focusedPane] = newValue
            workspaceTab = nil
        }
    }
    /// The agent whose Diff and History tabs are open, those tabs in order,
    /// and the one in front, in place of the code; nil with the code in front.
    var changesSession: String?
    var workspaceTabs: [RightPanelTab] = []
    var workspaceTab: RightPanelTab?
    var showingChanges: Bool { workspaceTab != nil }

    /// Fills the editor with everything an agent changed, file after file.
    func showChanges(of session: String) { showWorkspace(.diff, of: session) }

    /// One of an agent's tabs, in front of the code. The first to open brings
    /// the other beside it, as the main window has them.
    func showWorkspace(_ tab: RightPanelTab, of session: String) {
        changesSession = session
        if workspaceTabs.isEmpty { workspaceTabs = [.history, .diff] }
        if !workspaceTabs.contains(tab) { workspaceTabs.append(tab) }
        workspaceTab = tab
        // The code is still there behind it: keys mustn't type into it.
        window?.makeFirstResponder(nil)
    }

    /// Closes one of those tabs, and with the last goes back to the code.
    func closeWorkspace(_ tab: RightPanelTab) {
        workspaceTabs.removeAll { $0 == tab }
        if workspaceTabs.isEmpty {
            closeChanges()
        } else if workspaceTab == tab {
            workspaceTab = workspaceTabs.last
        }
    }

    /// Back to the code the tabs were in front of.
    func closeChanges() {
        changesSession = nil
        workspaceTabs = []
        workspaceTab = nil
    }
    /// The tree's selected row.
    var selection: String?
    private(set) var expanded: Set<String> = []
    private(set) var children: [String: [FileEntry]] = [:]
    private(set) var marks: [String: GitMark] = [:] {
        didSet { changedPaths = Self.byFolder(Array(marks.keys)) }
    }
    /// The changed files in the order Changes lists them and a review goes
    /// through them: folder by folder, then by name.
    private(set) var changedPaths: [String] = []
    /// Where each renamed file came from: a commit takes both names.
    private(set) var renamedFrom: [String: String] = [:]
    private(set) var untrackedFolders: [String] = []
    private(set) var changedFolders: Set<String> = []
    private(set) var branch: String?
    private(set) var isRepository = false
    var quickOpen = false
    /// Find a Name is open, begun with this.
    var quickSymbols: String?
    /// The sidebar's search: kept while it shows something else, as VS Code
    /// keeps it. See EditorSearch.swift.
    var searchQuery = ""
    var searchOptions = SearchOptions()
    var searchResults: SearchResults?
    var searchRunning = false
    /// Goes up to put the keyboard in the search field (⇧⌘F).
    var searchFocus = 0
    /// The files whose matches are folded away, and the match picked.
    var searchFolded: Set<String> = []
    var searchSelection: String?
    @ObservationIgnored var searching: SearchKey?
    @ObservationIgnored var searchWork: Task<SearchResults, Never>?
    /// Vim's mode in the editor while Vim is on ("normal", "insert",
    /// "visual", "visual line", "visual block", "replace"), and the keys of
    /// a command not finished yet.
    var vimMode: String?
    var vimKeys = ""
    /// The agent panel at the window's right, open as it was last left.
    var showAgentPanel = UserDefaults.standard.bool(forKey: "agentPanelOpen") {
        didSet { UserDefaults.standard.set(showAgentPanel, forKey: "agentPanelOpen") }
    }

    /// Lines picked in the code, on their way to the agent beside it (⌘L to
    /// ask about them, ⌘I to have them changed): the panel takes them.
    struct LinesForAgent: Equatable {
        let id = UUID()
        /// "CheckoutSheet.tsx:15–22", on the chip in the message box.
        let label: String
        /// What the agent reads: where the lines are, and the lines.
        let text: String
        let edit: Bool
        /// The start of the message, when it isn't the usual one.
        var ask: String?
    }
    var linesForAgent: LinesForAgent?
    /// The kind of agent they would go to: the one shown beside the code, or
    /// the one working in the folder.
    var agentHere: String? {
        didSet { if agentHere != oldValue { for document in documents where !document.tests.found.isEmpty { monaco?.showTests(of: document) } } }
    }
    /// A file to ask the agent beside the code about, on its way there.
    var fileForAgent: String?

    /// The tab under the pointer, which the middle button closes.
    @ObservationIgnored var tabUnderPointer: UUID?

    // MARK: - The sidebar

    /// The commit message being written in Changes.
    var commitMessage = ""

    /// Shows one of the sidebar's views, the sidebar itself too if it was
    /// hidden.
    func showSide(_ side: EditorSide) {
        let defaults = UserDefaults.standard
        if defaults.string(forKey: EditorSide.key) != side.rawValue { defaults.set(side.rawValue, forKey: EditorSide.key) }
        if defaults.object(forKey: EditorWindow.filesKey) as? Bool == false { defaults.set(true, forKey: EditorWindow.filesKey) }
    }

    /// Every folder in the tree closed; a selected file's goes to the
    /// folder at the top that holds it.
    func collapseAll() {
        expanded = []
        if let top = selection?.split(separator: "/").first.map(String.init), top != selection { selection = top }
    }

    /// Asks the name of a new file or folder, in the tree where it will be.
    func startCreating(in folder: String, isFolder: Bool) {
        showSide(.files)
        treeFilter = nil
        renamingInTree = nil
        if !folder.isEmpty { setExpanded(folder, true) }
        creatingFolder = isFolder
        creatingIn = folder
    }

    /// A file in a split beside the one in front.
    func openToSide(_ path: String) {
        guard active != nil else { return open(path) }
        openToSide(openInBackground(path))
        reveal(path)
    }

    /// Puts a file or folder in the agent's message box, the panel open.
    func askAgent(about path: String) {
        fileForAgent = path
        showAgentPanel = true
    }

    /// What a commit of everything takes, and how many files it leaves out
    /// because they may hold secrets.
    var commitFiles: (paths: [String], hidden: Int) { Self.commitFiles(changedPaths, renamedFrom: renamedFrom) }

    /// Which changed files a commit leaves out, said in full: their names,
    /// or how many past two.
    var leftOut: String? { Self.leftOut(changedPaths.filter(PrivatePaths.isPrivate)) }

    nonisolated static func leftOut(_ paths: [String]) -> String? {
        let names = paths.map { ($0 as NSString).lastPathComponent }
        switch names.count {
        case 0: return nil
        case 1: return "\(names[0]) may hold secrets, so it’s left out."
        case 2: return "\(names[0]) and \(names[1]) may hold secrets, so they’re left out."
        default: return "\(names.count) files may hold secrets, so they’re left out."
        }
    }

    /// Every changed file and the old names of renamed ones, less those that
    /// may hold secrets, which the daemon refuses.
    nonisolated static func commitFiles(_ changed: [String], renamedFrom: [String: String]) -> (paths: [String], hidden: Int) {
        let all = changed + changed.compactMap { renamedFrom[$0] }
        return (all.filter { !PrivatePaths.isPrivate($0) }, changed.filter(PrivatePaths.isPrivate).count)
    }

    /// Paths folder by folder, the project's own files first, then by name,
    /// as Finder sorts them.
    nonisolated static func byFolder(_ paths: [String]) -> [String] {
        paths.map { (path: $0, folder: ($0 as NSString).deletingLastPathComponent, name: ($0 as NSString).lastPathComponent) }
            .sorted {
                if $0.folder != $1.folder { return $0.folder.localizedStandardCompare($1.folder) == .orderedAscending }
                return $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
            .map(\.path)
    }

    // MARK: - Reviewing what changed

    /// Goes up when a changed file changes on disk again: views showing
    /// whether one was looked at read it.
    private(set) var changeRevision = 0
    @ObservationIgnored private var changeStamps: [String: String] = [:]

    /// The changed file being reviewed, in place of the code; nil while not.
    var reviewPath: String?
    /// The change in the review its buttons last went to, until the next
    /// scroll by hand.
    var reviewChange: Int?
    /// A step asked for with the keys: to the next change, or the one before.
    struct ReviewStep: Equatable {
        let by: Int
        let count: Int
    }
    private(set) var reviewStep: ReviewStep?

    func stepInReview(_ by: Int) {
        reviewStep = ReviewStep(by: by, count: (reviewStep?.count ?? 0) + 1)
    }

    /// The changed file after the one reviewed, or before it; nil at the end.
    func reviewNeighbour(_ by: Int) -> String? {
        let paths = changedPaths
        guard let path = reviewPath, let at = paths.firstIndex(of: path) else { return nil }
        return paths.indices.contains(at + by) ? paths[at + by] : nil
    }
    /// How many changes the file being reviewed has, for the status bar.
    var reviewChangeCount = 0
    /// The files looked at, each with the diff it had then: changed again,
    /// it's to look at again.
    private(set) var looked: [String: String] = [:]
    private var lookedKey: String { "editorLooked:" + root.path }

    /// Starts reviewing a file, or the first changed one not looked at yet.
    func review(_ path: String? = nil) {
        let paths = changedPaths
        guard let path = path ?? paths.first(where: { !isLooked($0) }) ?? paths.first else { return }
        showSide(.changes)
        window?.makeFirstResponder(nil)
        reviewPath = path
    }

    /// Back to the code: the file reviewed, open.
    func endReview() {
        guard let path = reviewPath else { return }
        reviewPath = nil
        if marks[path] != .deleted, entryExists(path) { open(path) }
    }

    /// Whether the file was looked at as it is now: its size and time on
    /// disk then, still. Changed again since, it's to look at again.
    func isLooked(_ path: String) -> Bool {
        guard let seen = looked[path] else { return false }
        return seen == stamp(path)
    }

    /// Like `isLooked`, reading the stamp refreshed off the main thread by
    /// `refresh()` so SwiftUI list bodies avoid per-row `stat()` syscalls.
    func isLookedCached(_ path: String) -> Bool {
        guard let seen = looked[path] else { return false }
        let current = changeStamps[path] ?? {
            let value = stamp(path)
            changeStamps[path] = value
            return value
        }()
        return seen == current
    }

    /// The last background-refreshed stamp for `path`, if known.
    func cachedStamp(_ path: String) -> String? {
        changeStamps[path]
    }

    func setLooked(_ path: String, _ on: Bool) {
        if looked.isEmpty, let saved = UserDefaults.standard.dictionary(forKey: lookedKey) as? [String: String] { looked = saved }
        if on {
            let current = stamp(path)
            changeStamps[path] = current
            looked[path] = current
        } else {
            looked[path] = nil
        }
        UserDefaults.standard.set(looked, forKey: lookedKey)
    }

    /// Every changed file ticked, or none of them.
    func setAllLooked(_ on: Bool) {
        for path in changedPaths { setLooked(path, on) }
    }

    func loadLooked() {
        if let saved = UserDefaults.standard.dictionary(forKey: lookedKey) as? [String: String], looked != saved {
            looked = saved
        }
    }

    /// The file's size and when it last changed; "gone" once deleted.
    func stamp(_ path: String) -> String {
        Self.fileStamp(path, in: root)
    }

    nonisolated static func fileStamp(_ path: String, in root: URL) -> String {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: root.appendingPathComponent(path).path) else { return "gone" }
        let size = (attributes[.size] as? NSNumber)?.int64Value ?? 0
        let time = (attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        return "\(size):\(Int64(time * 1000))"
    }

    /// A file's changes since the last commit, as a unified diff: a new file
    /// whole, as added lines.
    func diff(of path: String) async -> String {
        if marks[path] == .untracked || marks[path] == .added {
            if let text = await Git.run(["diff", "--no-color", "-U3", "--no-index", "--", "/dev/null", path], in: root, accept: [0, 1]),
               !text.isEmpty { return text }
        }
        return await Git.run(["diff", "--no-color", "-U3", "HEAD", "--", path], in: root) ?? ""
    }

    /// Puts one change back as it was: the lines it made become the lines it
    /// replaced. Refused while the file has unsaved edits, or once its lines
    /// are no longer the change's.
    func undo(_ change: ReviewChange, in path: String) -> String? {
        if let document = documents.first(where: { $0.path == path && !$0.readOnly }), !saveByItself(document) {
            return "Save or revert your edits to \((path as NSString).lastPathComponent) first."
        }
        let url = root.appendingPathComponent(path)
        guard let data = try? Data(contentsOf: url) else { return "Couldn't read file." }
        let text = String(decoding: data, as: UTF8.self)
        let ending = text.hasSuffix("\n")
        var lines = text.components(separatedBy: "\n")
        if ending { lines.removeLast() }
        let start = max(change.newStart - 1, 0)
        let now = change.newLines
        guard start + now.count <= lines.count, Array(lines[start..<(start + now.count)]) == now else {
            return "This section has changed since; open the file to revert manually."
        }
        lines.replaceSubrange(start..<(start + now.count), with: change.oldLines)
        let written = lines.joined(separator: "\n") + (ending && !lines.isEmpty ? "\n" : "")
        do {
            try Data(written.utf8).write(to: url, options: .atomic)
        } catch {
            return "Couldn't save file."
        }
        return nil
    }

    /// ⌘L: with lines picked, asks the agent about them; without, shows or
    /// hides the agent.
    func askOrTogglePanel() {
        if active?.selectedLines != nil {
            sendSelectionToAgent(edit: false)
        } else {
            showAgentPanel.toggle()
        }
    }

    /// The picked lines into the agent's message box, the panel open.
    func sendSelectionToAgent(edit: Bool) {
        guard let document = active, let lines = document.selectedLines, let monaco else { return }
        monaco.selectionText { [weak self] text in
            guard let self, !text.isEmpty else { return }
            let message = Self.linesMessage(path: document.path, lines: lines, text: text)
            self.showAgentPanel = true
            self.linesForAgent = LinesForAgent(label: message.label, text: message.text, edit: edit)
        }
    }

    /// "CheckoutSheet.tsx:15–22", and the lines as the agent reads them: the
    /// file and its lines named, the code fenced in its language.
    nonisolated static func linesMessage(path: String, lines: ClosedRange<Int>, text: String) -> (label: String, text: String) {
        let name = (path as NSString).lastPathComponent
        let span = lines.count == 1 ? "\(lines.lowerBound)" : "\(lines.lowerBound)–\(lines.upperBound)"
        let words = lines.count == 1 ? "line \(lines.lowerBound)" : "lines \(lines.lowerBound)–\(lines.upperBound)"
        let fence = text.contains("```") ? "````" : "```"
        let language = (path as NSString).pathExtension
        return ("\(name):\(span)", "In `\(path)`, \(words):\n\(fence)\(language)\n\(text)\n\(fence)")
    }
    /// What the panel shows: nil until it first opens, when it picks the
    /// agent working on the folder.
    var panelRoute: PanelRoute?
    /// The status bar's Usage popover is open.
    var showUsage = false
    /// Asked to show the agent working on the folder, as `am open` asks:
    /// done once the agents are known.
    var showsFolderAgent = false

    /// Opens the panel on the agent working on the folder, when asked and
    /// the agents are known; with none there, the panel stays as it was.
    func showFolderAgent(in sessions: [Session], loaded: Bool) {
        guard showsFolderAgent, loaded else { return }
        showsFolderAgent = false
        guard let session = AgentPanel.agent(for: root.path, in: sessions) else { return }
        panelRoute = .agent(session.id)
        showAgentPanel = true
    }
    /// The folder's files for `@` in the panel's message box.
    @ObservationIgnored private(set) var mentions: FileMentions!

    // The tree's Vim keys (TreeVim.swift).
    /// Files and folders marked with Space or v, for one action on all.
    var marked: Set<String> = []
    /// What y, c or x took, for p to put somewhere.
    var treeClipboard: TreeClipboard?
    /// The folder a new file or folder goes in, while its name is asked in
    /// the tree, and whether it is a folder.
    var creatingIn: String?
    var creatingFolder = false
    /// The row being renamed in place, after r.
    var renamingInTree: String?
    /// What / filters the tree to; nil when not filtering.
    var treeFilter: String?
    /// The tree's keys, after ?.
    var showTreeKeys = false
    /// What a key just did, said for a moment in the status bar.
    private(set) var notice: String?
    /// Files and folders waiting for the user to confirm the Trash.
    var trashing: [FileEntry] = []
    /// Keys typed toward a command of more than one: g, then g or y.
    @ObservationIgnored var treeKeys = ""
    /// The tree has the keyboard: its row is outlined.
    var treeFocused = false
    /// The tree should take the keyboard once it is on screen.
    @ObservationIgnored var treeWantsKeys = false
    /// Letters typed to find a row by its name, and when the last was.
    @ObservationIgnored var treeTyped: (text: String, at: Date) = ("", .distantPast)
    /// The tree's file changes, newest last, for undo and redo.
    @ObservationIgnored var treeUndo: [TreeChange] = []
    @ObservationIgnored var treeRedo: [TreeChange] = []
    @ObservationIgnored private var noticeTask: Task<Void, Never>?
    /// The shells in the terminal panel; they run on while the panel is
    /// hidden or the window closed, until the app quits.
    private(set) var terminals: [TerminalSession] = []
    /// The shell in front: a tab's, the left half when it is split.
    var activeTerminalID: UUID?
    /// Tabs split in two: each split shell's left half, and the shell beside
    /// it, which has no tab of its own.
    private(set) var splits: [UUID: UUID] = [:]
    var showTerminal = false {
        didSet { if showTerminal && terminals.isEmpty { newTerminal() } }
    }
    /// A tab asking whether to save its edits before it closes.
    var closing: EditorDocument?
    var problem: String?
    private(set) var allFiles: [String] = []
    @ObservationIgnored private var allFilesAt: Date?
    @ObservationIgnored weak var window: NSWindow?
    /// The tree's own view, for giving it the keyboard.
    @ObservationIgnored weak var treeView: NSView?
    /// The page the files are edited in, kept while the window is closed,
    /// for a while, so each tab's undo and scroll are there when it opens.
    @ObservationIgnored var monaco: MonacoController?
    /// am serve, where the language servers are.
    @ObservationIgnored var client: DaemonClient?

    init(root: URL) {
        self.root = root
        children[""] = Self.list("", in: root)
        mentions = FileMentions(
            root: root,
            files: { [weak self] in self?.allFiles ?? [] },
            suggested: { [weak self] in
                guard let self else { return [] }
                let open = documents.filter { !$0.readOnly && $0.kind == .text }
                let front = active.flatMap { $0.readOnly ? nil : $0.path }
                return (front.map { [$0] } ?? []) + open.map(\.path) + marks.filter { $0.value != .deleted }.keys.sorted()
            },
            load: { [weak self] in await self?.loadAllFiles() }
        )
    }

    var name: String { root.lastPathComponent }
    var active: EditorDocument? { documents.first { $0.id == activeID } }

    func entries(in folder: String) -> [FileEntry] { children[folder] ?? [] }

    func isExpanded(_ folder: String) -> Bool { expanded.contains(folder) }

    func setExpanded(_ folder: String, _ open: Bool) {
        if open {
            if children[folder] == nil { children[folder] = Self.list(folder, in: root) }
            expanded.insert(folder)
        } else {
            expanded.remove(folder)
        }
    }

    /// Git's mark for a file, or for one inside a folder git hasn't seen.
    func mark(for path: String) -> GitMark? {
        if let mark = marks[path] { return mark }
        return untrackedFolders.contains(where: { path.hasPrefix($0 + "/") }) ? .untracked : nil
    }

    // MARK: - Tabs

    /// Opens a file in a tab, or brings its tab to the front, in place of
    /// the changes being reviewed, if any were.
    func open(_ path: String) {
        if reviewPath != nil { reviewPath = nil }
        activeID = openInBackground(path).id
        reveal(path)
    }

    /// Opens a file at a line: its code, where its preview was showing.
    func open(_ path: String, line: Int, column: Int = 1, length: Int = 0) {
        open(path)
        guard let document = active else { return }
        if document.previewing { document.previewing = false }
        monaco?.reveal(document.id, line: line, column: column, length: length)
    }

    /// Opens a file in a tab behind the one in front, or finds its tab.
    @discardableResult
    func openInBackground(_ path: String) -> EditorDocument {
        if let document = documents.first(where: { $0.path == path && !$0.readOnly }) { return document }
        let document = EditorDocument(root: root, path: path)
        document.onEdit = { [weak self, weak document] in if let document { self?.edited(document) } }
        documents.append(document)
        if activeID == nil {
            // Opened behind whatever is showing, an agent's diff included.
            let showing = workspaceTab
            activeID = document.id
            workspaceTab = showing
        }
        Task { await updateGitBases() }
        return document
    }

    /// Opens any file, as Go to Definition does: one in the folder as usual,
    /// one from outside it (a dependency, the standard library) read-only.
    func open(fileAt url: URL) {
        let path = url.standardizedFileURL.path
        if reviewPath != nil { reviewPath = nil }
        if let inside = relativePath(of: url) {
            open(inside)
        } else if let document = documents.first(where: { $0.readOnly && $0.url.standardizedFileURL.path == path }) {
            activeID = document.id
        } else {
            let document = EditorDocument(root: URL(fileURLWithPath: "/"), path: String(path.drop { $0 == "/" }), readOnly: true)
            documents.append(document)
            activeID = document.id
        }
    }

    /// A file's path inside the folder, or nil for one outside it.
    func relativePath(of url: URL) -> String? {
        let path = url.standardizedFileURL.path
        let base = root.standardizedFileURL.path
        guard path.hasPrefix(base + "/") else { return nil }
        return String(path.dropFirst(base.count + 1))
    }

    func activate(_ document: EditorDocument) {
        if reviewPath != nil { reviewPath = nil }
        activeID = document.id
        if !document.readOnly { reveal(document.path) }
    }

    /// Shows a file in the tree: its folders open, its row selected.
    func reveal(_ path: String) {
        var folder = (path as NSString).deletingLastPathComponent
        while !folder.isEmpty {
            setExpanded(folder, true)
            folder = (folder as NSString).deletingLastPathComponent
        }
        selection = path
    }

    /// Opens the sidebar's files at a file or a folder, the folder open.
    func showInTree(_ path: String) {
        guard entryExists(path) else { return }
        showSide(.files)
        treeFilter = nil
        reveal(path)
        if entries(in: (path as NSString).deletingLastPathComponent).contains(where: { $0.path == path && $0.isDirectory }) { setExpanded(path, true) }
    }

    /// Closes a tab, asking first when it has unsaved edits.
    func requestClose(_ document: EditorDocument) {
        guard saveByItself(document) else {
            closing = document
            return
        }
        guard Autosave.isOn, document.touched else { return close(document) }
        // Left for good: put in order first, unless that keeps the user
        // waiting.
        putInOrder(document, patience: 0.4) { [weak self] in
            if document.isDirty { self?.closing = document } else { self?.close(document) }
        }
    }

    /// The files whose tabs were closed, the last at the end, for ⇧⌘T.
    private(set) var closedTabs: [String] = []

    /// Opens the tab closed last, passing over files that are gone.
    func reopenClosed() {
        while let path = closedTabs.popLast() {
            guard FileManager.default.fileExists(atPath: root.appendingPathComponent(path).path),
                  !documents.contains(where: { $0.path == path }) else { continue }
            return open(path)
        }
    }

    /// Whether Escape is another's: typed in a field or a terminal, or with
    /// something in the file list to put away first.
    var escapeIsElsewhere: Bool {
        guard let responder = window?.firstResponder else { return false }
        if responder is NSTextView { return true }
        if let view = responder as? NSView {
            if terminals.contains(where: { view.isDescendant(of: $0.view) }) { return true }
            if view === treeView {
                return !trashing.isEmpty || showTreeKeys || treeFilter != nil || !marked.isEmpty || treeClipboard != nil
            }
        }
        return false
    }

    /// The tab so many to the right of the open one, round from the last to
    /// the first.
    func showTab(_ step: Int) {
        guard !documents.isEmpty else { return }
        let shown = reviewPath.flatMap { path in documents.firstIndex { $0.path == path } } ?? documents.firstIndex { $0.id == activeID }
        guard let shown else { return activate(documents[step > 0 ? 0 : documents.count - 1]) }
        activate(documents[(shown + step + documents.count) % documents.count])
    }

    func close(_ document: EditorDocument) {
        guard let index = documents.firstIndex(where: { $0.id == document.id }) else { return }
        documents.remove(at: index)
        // Its edits were saved, or dropped by the user.
        document.onEdit = nil
        document.autosave?.cancel()
        document.tests.end()
        if !document.readOnly {
            closedTabs.removeAll { $0 == document.path }
            closedTabs.append(document.path)
            if closedTabs.count > 30 { closedTabs.removeFirst() }
            if fileRuns[FileRun.id(document.path)] != nil { endRun(FileRun.id(document.path)) }
        }
        // A split that showed it shows another file, one no split shows,
        // or, with none left to show, closes.
        for pane in panes.indices.reversed() where panes[pane] == document.id {
            let near = documents.indices.sorted { abs($0 - index) < abs($1 - index) }
                .map { documents[$0].id }.first { !panes.contains($0) }
            if let near {
                panes[pane] = near
            } else if panes.count > 1 {
                closePane(pane)
            } else {
                panes[pane] = documents.isEmpty ? nil : documents[min(index, documents.count - 1)].id
            }
        }
        if closing?.id == document.id { closing = nil }
    }

    // MARK: - Splits

    /// At most this many splits side by side.
    static let maxPanes = 4

    /// ⌘\\: a split to the right of the one in front, showing its file, as
    /// VS Code's Split Editor does; the same file in two splits is the same
    /// text, edited in either.
    func split() {
        guard panes.count < Self.maxPanes else { return }
        panes.insert(activeID, at: focusedPane + 1)
        focusedPane += 1
    }

    /// Closes a split; its files stay open in their tabs.
    func closePane(_ index: Int) {
        guard panes.count > 1, panes.indices.contains(index) else { return }
        panes.remove(at: index)
        // The one on its left takes the keyboard, as going back does.
        if focusedPane >= index { focusedPane = max(min(focusedPane - 1, panes.count - 1), 0) }
    }

    /// The split clicked into, or moved to with Vim's Ctrl-W.
    func focusPane(_ index: Int) {
        guard panes.indices.contains(index), index != focusedPane else { return }
        focusedPane = index
    }

    func closeOthers(than document: EditorDocument) {
        saveThemselves()
        for other in documents where other.id != document.id && !other.isDirty { close(other) }
        activeID = document.id
    }

    func closeSaved() {
        saveThemselves()
        for document in documents where !document.isDirty { close(document) }
    }

    /// Every tab: the saved ones at once, then each with unsaved edits asks.
    func closeAll() {
        closeSaved()
        if let dirty = documents.first(where: \.isDirty) {
            activeID = dirty.id
            requestClose(dirty)
        }
    }

    /// A file in a new split to the right of the one in front.
    func openToSide(_ document: EditorDocument) {
        guard panes.count < Self.maxPanes else {
            activate(document)
            return
        }
        split()
        activeID = document.id
    }

    func saveActive() {
        if let active { save(active) }
    }

    func saveAll() {
        for document in documents where document.isDirty { save(document) }
    }

    /// Saves a file as the user asked. A Kraken one is put in order as well,
    /// as Settings says: it is on disk at once, and written again if that
    /// changed it, so nothing waits for its language server.
    func save(_ document: EditorDocument, then done: (() -> Void)? = nil) {
        guard document.save() else { return }
        putInOrder(document, then: done)
    }

    /// Has a file just saved put in order, and saves it again if that
    /// changed it. Not over what an agent wrote to it meanwhile, or
    /// deleted: that is asked about.
    func putInOrder(_ document: EditorDocument, patience: TimeInterval = 3, then done: (() -> Void)? = nil) {
        let (imports, format) = (Kraken.sortsImports, Kraken.formats)
        guard Kraken.isCode(document.path), imports || format, let monaco else {
            document.touched = false
            done?()
            return
        }
        monaco.tidy(document, imports: imports, format: format, patience: patience) { changed in
            if changed {
                document.checkDisk()
                if document.isDirty, !document.changedOnDisk, !document.deletedOnDisk { document.save() }
            }
            document.touched = false
            done?()
        }
    }

    /// Repairs what Kraken's linter can repair safely in the file in front:
    /// saved first, as the compiler reads it from disk.
    func fixProblems() async {
        guard let document = active, Kraken.isCode(document.path), !document.readOnly, !fixing else { return }
        guard !document.changedOnDisk, !document.deletedOnDisk, document.save() else {
            document.sayNotFixed()
            return
        }
        fixing = true
        defer { fixing = false }
        let root = root
        let environment = await UserEnvironment.values(in: root, shell: TerminalSession.shell)
        let outcome = await Kraken.fix(document.url, in: root, environment: environment)
        document.checkDisk()
        flash(outcome.words)
    }

    /// Vim's `:` commands that are the editor's: `:w`, `:q`, `:wq`, `:q!`,
    /// `:wa`, `:qa`, `:e path` and `:Ex`.
    func vimCommand(_ name: String, path: String? = nil) {
        switch name {
        case "save":
            saveActive()
        case "close":
            if let active { requestClose(active) }
        case "discard":
            if let active { close(active) }
        case "saveClose":
            guard let active else { return }
            guard active.isDirty else { return close(active) }
            save(active) { [weak self] in
                // Typed in meanwhile, it is asked about like any other.
                if active.isDirty { self?.requestClose(active) } else { self?.close(active) }
            }
        case "saveAll":
            saveAll()
        case "closeAll":
            closeAll()
        case "split":
            split()
        case "saveCloseAll":
            saveAll()
            closeSaved()
        case "open":
            guard let path, !path.isEmpty else { quickOpen = true; return }
            let url = path.hasPrefix("/") ? URL(fileURLWithPath: path)
                : path.hasPrefix("~") ? URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
                : root.appendingPathComponent(path)
            if FileManager.default.fileExists(atPath: url.path) {
                open(fileAt: url)
            } else {
                problem = "File not found: \(path)."
            }
        case "goToFile":
            quickOpen = true
        case "tree":
            focusTree()
        default:
            break
        }
    }

    // MARK: - Focus

    /// Puts the keyboard in the file tree, at the file in front, as Vim's
    /// Ctrl-W h does.
    func focusTree() {
        guard let window else { return }
        showSide(.files)
        if selection == nil || !(entryExists(selection!)) {
            selection = active.flatMap { $0.readOnly ? nil : $0.path } ?? entries(in: "").first?.path
        }
        if let tree = treeView, tree.window === window {
            window.makeFirstResponder(tree)
        } else {
            // The sidebar was hidden, or on another view: once it's there.
            treeWantsKeys = true
        }
    }

    /// Puts the keyboard back in the editor.
    func focusEditor() {
        monaco?.focus()
    }

    /// A link followed in a Markdown file's preview: one to a file in the
    /// folder opens it in its tab (a Markdown file rendered, as the link was
    /// read), one to a folder shows it in the tree, as GitHub links a
    /// README's files; a path from / starts at the folder, as on GitHub.
    /// Anything else, the web, mail, opens as it would anywhere.
    func followLink(_ url: URL, from document: EditorDocument) -> OpenURLAction.Result {
        if let scheme = url.scheme, scheme != "file" { return .systemAction }
        let path = url.path(percentEncoded: false)
        // An anchor in the same file: the preview has no headings to go to.
        guard !path.isEmpty else { return .handled }
        let target: URL
        if url.scheme == "file" {
            target = URL(fileURLWithPath: path)
        } else if path.hasPrefix("/") {
            target = root.appendingPathComponent(String(path.dropFirst()))
        } else {
            target = document.url.deletingLastPathComponent().appendingPathComponent(path)
        }
        var isDirectory: ObjCBool = false
        guard let relative = relativePath(of: target),
              FileManager.default.fileExists(atPath: target.standardizedFileURL.path, isDirectory: &isDirectory) else {
            if !AgentmanApp.underTests { NSSound.beep() }
            return .handled
        }
        if isDirectory.boolValue {
            reveal(relative)
            setExpanded(relative, true)
            focusTree()
            return .handled
        }
        open(relative)
        if let opened = active, opened.isMarkdown, !opened.previewing {
            togglePreview()
        }
        return .handled
    }

    /// A link followed in an agent's reply in the panel: a file opens here,
    /// at the line the link names (one outside the folder read-only, as Go
    /// to Definition opens it), a folder in the folder shows in the tree, and
    /// one outside it in Finder. The web opens as it would anywhere.
    func followReplyLink(_ url: URL, folder: String?) -> OpenURLAction.Result {
        let target: ReplyLinks.Target
        switch ReplyLinks.decide(url, folder: folder ?? root.path) {
        case .file(let found): target = found
        case .missing: return ReplyLinks.missing()
        case .elsewhere: return .systemAction
        }
        if target.isDirectory {
            guard let relative = relativePath(of: target.url) else {
                ReplyLinks.showInFinder(target)
                return .handled
            }
            reveal(relative)
            setExpanded(relative, true)
            focusTree()
            return .handled
        }
        open(fileAt: target.url)
        if let line = target.line, let document = active {
            monaco?.reveal(document.id, line: line, column: 1, length: 0)
        }
        return .handled
    }

    /// Shows the Markdown file in front rendered, or its text again. The
    /// text hidden under the preview gives up the keyboard, so nothing typed
    /// edits what can't be seen.
    func togglePreview() {
        guard let document = active, document.isMarkdown else { return }
        document.previewing.toggle()
        if document.previewing {
            window?.makeFirstResponder(nil)
        } else {
            focusEditor()
        }
    }

    private func entryExists(_ path: String) -> Bool {
        entries(in: (path as NSString).deletingLastPathComponent).contains { $0.path == path }
    }

    // MARK: - Terminal

    var activeTerminal: TerminalSession? { terminals.first { $0.id == activeTerminalID } }

    /// The shell to the right of one, when its tab is split.
    func splitPartner(of id: UUID?) -> TerminalSession? {
        guard let id, let right = splits[id] else { return nil }
        return terminals.first { $0.id == right }
    }

    /// Whether a shell is the right half of a split tab.
    func isSplitHalf(_ id: UUID) -> Bool { splits.values.contains(id) }

    /// Closes the terminal tab automatically when its shell exits (e.g. `exit` or Ctrl+D).
    private func bindExit(_ session: TerminalSession) {
        if session.exited {
            DispatchQueue.main.async { [weak self, weak session] in
                guard let self, let session else { return }
                self.closeTerminal(session)
            }
            return
        }
        session.onExit = { [weak self, weak session] in
            guard let self, let session else { return }
            self.closeTerminal(session)
        }
    }

    /// A new shell beside the one in front, in the same tab.
    func splitTerminal() {
        guard let active = activeTerminal, splits[active.id] == nil else { return }
        let session = TerminalSession(folder: root, number: terminals.count + 1, command: TerminalSession.testCommand)
        bindExit(session)
        terminals.append(session)
        splits[active.id] = session.id
    }

    /// Closes the shell beside the one in front: the tab whole again.
    func unsplitTerminal() {
        if let right = splitPartner(of: activeTerminalID) { closeTerminal(right) }
    }

    /// A new shell in the folder, in front.
    func newTerminal() {
        let session = TerminalSession(folder: root, number: terminals.count + 1, command: TerminalSession.testCommand)
        bindExit(session)
        terminals.append(session)
        activeTerminalID = session.id
        if !showTerminal { showTerminal = true }
    }

    /// Shows an agent's live terminal in the panel, in its own tab, or
    /// brings the tab back if it is already there.
    func showAgentTerminal(_ terminal: SessionTerminal, title: String) {
        if let open = terminals.first(where: { $0.command == terminal.argv && !$0.exited }) {
            activeTerminalID = open.id
        } else {
            let session = TerminalSession(folder: root, number: terminals.count + 1, command: terminal.argv, title: title)
            bindExit(session)
            terminals.append(session)
            activeTerminalID = session.id
        }
        if !showTerminal { showTerminal = true }
    }

    // MARK: - Commands

    /// The commands the project has, and the ones the user added.
    @ObservationIgnored private(set) lazy var commands = ProjectCommands(root: root)

    /// The commands whose last run is on its way out, to start again after.
    private(set) var startingAgain: Set<String> = []

    /// A command's tab, there from its first run until it is closed.
    func tab(of command: String) -> TerminalSession? { terminals.first { $0.run?.command.id == command } ?? fileRuns[command] }

    /// Runs one of the project's commands in its own tab, with every open
    /// file saved first. One that is running is stopped, and starts again
    /// once all of it is gone: a server's port is free by then.
    func run(_ command: ProjectCommand) {
        guard !startingAgain.contains(command.id) else { return }
        saveForRunning()
        if command.isFile, let document = documents.first(where: { FileRun.id($0.path) == command.id && !$0.readOnly }),
           document.isDirty || document.deletedOnDisk {
            // What is on disk is not what is on screen: running it would
            // answer for other code. A failed save has said why itself.
            document.sayNotRun()
            return
        }
        guard let old = tab(of: command.id), let run = old.run, run.isRunning || run.group != nil else {
            return start(command, in: tab(of: command.id))
        }
        if !command.isFile { show(old) }
        startingAgain.insert(command.id)
        Task {
            await run.stopped()
            // Stopped or closed meanwhile: not wanted after all.
            guard startingAgain.remove(command.id) != nil, tab(of: command.id)?.id == old.id else { return }
            start(command, in: old)
        }
    }

    func stop(_ command: ProjectCommand) { stop(command.id) }

    /// Stops a run, and the one waiting to take its place.
    private func stop(_ id: String) {
        startingAgain.remove(id)
        tab(of: id)?.run?.stop()
    }

    /// Starts a command in a new tab, or in place of its last run.
    private func start(_ command: ProjectCommand, in old: TerminalSession?) {
        let run = CommandRun(command)
        if command.opensPage {
            run.onPage = { [weak run] page in
                Task {
                    guard await LocalPage.answers(page, while: { run?.isRunning == true }), let page = run?.page else { return }
                    LocalPage.open(page)
                }
            }
        }
        // The text view from before Monaco has nowhere to show it.
        let underCode = command.isFile && !MonacoView.legacy
        if underCode { run.onOutput = { [weak self, weak run] in if let run { self?.showOutput(of: run) } } }
        let session = TerminalSession(project: root, run: run)
        if underCode, !terminals.contains(where: { $0.id == old?.id }) {
            fileRuns[command.id] = session
            old?.terminate()
            return showOutput(of: run)
        }
        if let old, let index = terminals.firstIndex(where: { $0.id == old.id }) {
            terminals[index] = session
            // A shell beside it stays there.
            if let right = splits.removeValue(forKey: old.id) { splits[session.id] = right }
            if let left = splits.first(where: { $0.value == old.id })?.key { splits[left] = session.id }
            old.terminate()
        } else {
            terminals.append(session)
        }
        guard underCode else { return show(session, replacing: old) }
        // In front in the terminal panel, it stays in front there.
        if let old, activeTerminalID == old.id { select(session, replacing: old) }
        showOutput(of: run)
    }

    // MARK: - Running a file

    /// The tests that wait for the last ones to be gone, by their file.
    @ObservationIgnored var startingTests: [UUID: UUID] = [:]

    /// The runs of files, whose output shows under their code. The terminal
    /// panel has one only once it is asked for there.
    private(set) var fileRuns: [String: TerminalSession] = [:]

    /// A file's last run, while its output is still there.
    func run(of document: EditorDocument) -> CommandRun? { tab(of: FileRun.id(document.path))?.run }

    /// The file ▶ and ⌘R run: the one in front, while its code is.
    var runnableFile: EditorDocument? {
        guard reviewPath == nil, workspaceTab == nil, let active, active.kind == .text,
              active.runnable != nil || !active.tests.found.isEmpty else { return nil }
        return active
    }

    /// Runs a file by itself, saved first, or runs it again. False when there
    /// is nothing in it to run.
    @discardableResult
    func runFile(_ document: EditorDocument) async -> Bool {
        // As it is now: `main` may have been typed a moment ago.
        await updateRunnable(document)
        guard documents.contains(where: { $0.id == document.id }) else { return false }
        // With no `main`, its tests are what there is to run.
        guard let found = document.runnable else { return runTests(document) }
        if document.previewing { document.previewing = false }
        run(found.command)
        return true
    }

    func stopFile(_ document: EditorDocument) { stop(FileRun.id(document.path)) }

    /// Takes a run's output away from under the code.
    func clearOutput(of document: EditorDocument) {
        endRun(FileRun.id(document.path))
        monaco?.showRun(of: document)
    }

    /// Moves a run to the terminal panel, to type in or to read all of.
    func showRunInTerminal(_ document: EditorDocument) {
        guard let session = tab(of: FileRun.id(document.path)) else { return }
        if fileRuns.removeValue(forKey: FileRun.id(document.path)) != nil { terminals.append(session) }
        showTab(of: session)
    }

    private func endRun(_ id: String) {
        if let session = fileRuns.removeValue(forKey: id) {
            session.run?.onOutput = nil
            session.terminate()
        } else {
            // Its tab in the terminal panel stays, for the user to close.
            tab(of: id)?.run?.cleared = true
        }
    }

    private func showOutput(of run: CommandRun) {
        guard let document = documents.first(where: { FileRun.id($0.path) == run.command.id && !$0.readOnly }) else { return }
        monaco?.showRun(of: document)
    }

    /// Looks again at whether a file can be run, and how.
    func updateRunnable(_ document: EditorDocument) async {
        let (path, text, root) = (document.path, document.text, root)
        let can = document.kind == .text && !document.readOnly
        let (found, tests) = can ? await Task.detached(priority: .userInitiated) {
            (FileRunner.find(path, text: text, in: root), Kraken.isCode(path) ? KrakenTestFinder.find(in: text) : [])
        }.value : (nil, [])
        guard document.path == path else { return }
        if document.text == text, document.tests.look(at: tests) { monaco?.showTests(of: document) }
        let changed = document.runnable != found
        if changed { document.runnable = found }
        // One whose file was closed or renamed has nowhere to show.
        for id in fileRuns.keys where !documents.contains(where: { FileRun.id($0.path) == id }) { endRun(id) }
        if changed { monaco?.showRun(of: document) }
    }

    /// Opens the file a name is in, at the name.
    func open(_ symbol: ProjectSymbol) {
        open(fileAt: URL(fileURLWithPath: symbol.path))
        if let active, active.previewing { active.previewing = false }
        if let active { monaco?.reveal(active.id, line: symbol.line, column: symbol.column, length: symbol.name.utf16.count) }
    }

    /// Opens a place a program named in its output: "main.go:12:3".
    func open(place path: String, line: Int, column: Int, from document: EditorDocument, folder: String? = nil) {
        let folder = folder ?? run(of: document)?.command.folder ?? ""
        let places = path.hasPrefix("/") ? [URL(fileURLWithPath: path)] : [
            root.appendingPathComponent(folder), root, document.url.deletingLastPathComponent(),
        ].map { $0.appendingPathComponent(path).standardizedFileURL }
        guard let url = places.first(where: { FileManager.default.fileExists(atPath: $0.path) }) else { return NSSound.beep() }
        open(fileAt: url)
        if let active, active.url.standardizedFileURL.path == url.standardizedFileURL.path {
            monaco?.reveal(active.id, line: line, column: column, length: 0)
        }
    }

    /// Brings a command's tab to the front, to be typed in.
    func showTab(of session: TerminalSession) {
        session.staysOutOfTheWay = false
        activeTerminalID = splits.first { $0.value == session.id }?.key ?? session.id
        if !showTerminal { showTerminal = true }
    }

    /// Brings a command's tab to the front, leaving the keyboard where it is
    /// unless that is in a terminal.
    private func show(_ session: TerminalSession, replacing old: TerminalSession? = nil) {
        select(session, replacing: old)
        if !showTerminal { showTerminal = true }
    }

    private func select(_ session: TerminalSession, replacing old: TerminalSession?) {
        let hadKeyboard = (terminals + [old].compactMap { $0 }).contains { $0.view.window?.firstResponder === $0.view }
        session.staysOutOfTheWay = !hadKeyboard
        activeTerminalID = splits.first { $0.value == session.id }?.key ?? session.id
    }

    /// Saves what a command is about to read. A file that also changed on
    /// disk is left for the user to settle: saving would lose the other's.
    func saveForRunning() {
        for document in documents where document.isDirty && !document.readOnly && !document.changedOnDisk && !document.deletedOnDisk {
            document.save()
        }
    }

    /// The code is not as it was when these ended, so their ticks and
    /// crosses go.
    func codeChanged() {
        for session in terminals + Array(fileRuns.values) { session.run?.codeChanged() }
        for document in documents where document.tests.codeChanged() { monaco?.showTests(of: document) }
    }

    func closeTerminal(_ session: TerminalSession) {
        session.onExit = nil
        session.terminate()
        // The right half of a split goes back to being the tab's only shell;
        // a left half leaves its right one the tab.
        if let left = splits.first(where: { $0.value == session.id })?.key {
            splits[left] = nil
        } else if let right = splits.removeValue(forKey: session.id), activeTerminalID == session.id {
            activeTerminalID = right
        }
        guard let index = terminals.firstIndex(where: { $0.id == session.id }) else { return }
        terminals.remove(at: index)
        if activeTerminalID == session.id {
            let tabs = terminals.filter { !isSplitHalf($0.id) }
            activeTerminalID = tabs.isEmpty ? nil : tabs[min(index, tabs.count - 1)].id
        }
        if terminals.isEmpty { showTerminal = false }
    }

    // MARK: - Files

    func rename(_ entry: FileEntry, to name: String) -> String? {
        let folder = (entry.path as NSString).deletingLastPathComponent
        guard let path = childPath(folder, name) else { return "Invalid name." }
        guard path != entry.path else { return nil }
        do {
            try FileManager.default.moveItem(at: root.appendingPathComponent(entry.path), to: root.appendingPathComponent(path))
        } catch {
            return error.localizedDescription
        }
        record(TreeChange(steps: [.moved(from: root.appendingPathComponent(entry.path), to: root.appendingPathComponent(path))],
                          label: "rename \(entry.name)"))
        for document in documents where document.path == entry.path || document.path.hasPrefix(entry.path + "/") {
            document.moved(to: path + document.path.dropFirst(entry.path.count), root: root)
        }
        if entry.isDirectory, expanded.remove(entry.path) != nil { expanded.insert(path) }
        relist(folder)
        selection = path
        return nil
    }

    /// Moves a file or folder to the Trash, closing what was open from it.
    func trash(_ entry: FileEntry) -> String? {
        do {
            let step = try moveToTrash(entry)
            record(TreeChange(steps: [step], label: "trash \(entry.name)"))
        } catch {
            return error.localizedDescription
        }
        return nil
    }

    /// Moves one to the Trash, and says where it went, so undo can bring
    /// it back.
    func moveToTrash(_ entry: FileEntry) throws -> TreeStep {
        let url = root.appendingPathComponent(entry.path)
        var trashed: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &trashed)
        for document in documents where document.path == entry.path || document.path.hasPrefix(entry.path + "/") {
            close(document)
        }
        relist((entry.path as NSString).deletingLastPathComponent)
        return .moved(from: url, to: (trashed as URL?) ?? url)
    }

    /// Says what just happened in the status bar, for a moment.
    /// Copies text, and says in the status bar what was copied.
    func copy(_ text: String, _ what: String) {
        Clipboard.copy(text)
        flash("Copied \(what)")
    }

    /// While Kraken's linter is repairing a file.
    private(set) var fixing = false

    func flash(_ text: String) {
        notice = text
        noticeTask?.cancel()
        noticeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2.5))
            guard !Task.isCancelled else { return }
            self?.notice = nil
        }
    }

    func childPath(_ folder: String, _ name: String) -> String? {
        let name = name.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/"), !name.contains(":") else { return nil }
        return folder.isEmpty ? name : folder + "/" + name
    }

    func relist(_ folder: String) {
        children[folder] = Self.list(folder, in: root)
    }

    // MARK: - Keeping up with the disk

    /// Lists open folders again, asks git what changed, and checks each
    /// open file against the disk: agents change all three while the editor
    /// is open.
    func refresh() async {
        let folders = [""] + expanded.sorted()
        let root = self.root
        let listed = await Task.detached(priority: .utility) {
            folders.reduce(into: [String: [FileEntry]]()) { $0[$1] = EditorStore.list($1, in: root) }
        }.value
        for (folder, entries) in listed where children[folder] != entries {
            children[folder] = entries
        }

        if let prefix = await Git.run(["rev-parse", "--show-prefix"], in: root) {
            isRepository = true
            // Every file in a new folder, not the folder alone: Changes lists
            // them and a commit names them. A folder with thousands of files
            // git doesn't know goes back to being named whole.
            let status = await Git.run(["status", "--porcelain=v1", "-z", "--untracked-files=" + (listsEveryNewFile ? "all" : "normal")], in: root) ?? ""
            let parsed = GitStatus.parse(status, prefix: prefix.trimmingCharacters(in: .whitespacesAndNewlines))
            if parsed.marks.count > Self.maxNewFiles { listsEveryNewFile = false }
            if parsed.renamedFrom != renamedFrom { renamedFrom = parsed.renamedFrom }
            if parsed.marks != marks { marks = parsed.marks }
            // A changed file changed again (an agent editing it): stat off the
            // main thread so periodic polling never hitches scrolling.
            let markKeys = Array(marks.keys)
            let ended = terminals.compactMap(\.run).filter { !$0.isRunning }
            let stamps = await Task.detached(priority: .utility) {
                Dictionary(uniqueKeysWithValues: markKeys.map { ($0, EditorStore.fileStamp($0, in: root)) })
            }.value
            if stamps != changeStamps {
                // A commit takes files off the list, and changes none.
                let edited = stamps.contains { changeStamps[$0.key] != $0.value }
                let names = Set(stamps.keys).union(changeStamps.keys).filter { stamps[$0] != changeStamps[$0] }
                if names.contains(where: CommandFinder.reads) { Task { await commands.refresh() } }
                changeStamps = stamps
                changeRevision += 1
                if edited {
                    ended.filter(\.settled).forEach { $0.codeChanged() }
                    for document in documents where document.tests.run?.settled == true {
                        if document.tests.codeChanged() { monaco?.showTests(of: document) }
                    }
                }
            }
            ended.forEach { $0.settled = true }
            for document in documents where !document.tests.isRunning { document.tests.run?.settled = true }
            if parsed.untrackedFolders != untrackedFolders { untrackedFolders = parsed.untrackedFolders }
            let folders = parsed.changedFolders
            if folders != changedFolders { changedFolders = folders }
            // Before the first commit the branch has a name but nothing to read.
            var named = await Git.run(["rev-parse", "--abbrev-ref", "HEAD"], in: root)
            if named == nil { named = await Git.run(["symbolic-ref", "--quiet", "--short", "HEAD"], in: root) }
            let head = named?.trimmingCharacters(in: .whitespacesAndNewlines)
            if head != branch { branch = head }
        } else if isRepository {
            isRepository = false
            marks = [:]
            renamedFrom = [:]
            changedFolders = []
            untrackedFolders = []
            branch = nil
        }

        for document in documents { document.checkDisk() }
        window?.isDocumentEdited = documents.contains(where: \.staysUnsaved)
        await updateGitBases()
    }

    private static let maxNewFiles = 5000
    @ObservationIgnored private var listsEveryNewFile = true

    /// The repository's index, whose change means git's version of a file
    /// may have changed: a commit, a file staged, a branch checked out.
    @ObservationIgnored private var indexFile: URL?

    /// Reads each open file as git's index has it, for the bars beside the
    /// line numbers, when it hasn't been read since the index, the file's
    /// name or its git mark changed.
    func updateGitBases() async {
        let open = documents.filter { $0.kind == .text && !$0.readOnly }
        guard !open.isEmpty else { return }
        guard isRepository else {
            for document in open {
                document.gitBaseKey = "none"
                document.setGitBase(nil)
            }
            return
        }
        if indexFile == nil, let path = await Git.run(["rev-parse", "--git-path", "index"], in: root)?
            .trimmingCharacters(in: .whitespacesAndNewlines), !path.isEmpty {
            indexFile = URL(fileURLWithPath: path, relativeTo: root).standardizedFileURL
        }
        let changed = indexFile.flatMap { try? FileManager.default.attributesOfItem(atPath: $0.path)[.modificationDate] as? Date }
        for document in open {
            let mark = mark(for: document.path)
            let key = "\(changed?.timeIntervalSince1970 ?? 0)|\(document.path)|\(mark?.letter ?? "")"
            let read: Task<String?, Never>
            if document.gitBaseKey == key {
                // Read already, or being read: wait for that.
                guard let reading = document.gitBaseRead else { continue }
                read = reading
            } else {
                document.gitBaseKey = key
                // A file git hasn't seen is all new; one it ignores, or one
                // outside the repository, has nothing to compare with.
                let root = root, path = document.path
                read = Task { mark == .untracked ? "" : await Git.run(["show", ":./" + path], in: root) }
                document.gitBaseRead = read
            }
            let base = await read.value
            guard document.gitBaseKey == key else { continue }
            document.setGitBase(base)
            if document.gitBaseRead == read { document.gitBaseRead = nil }
        }
    }

    /// Every file in the folder, for Go to File: git's list when it is a
    /// repository, so ignored files stay out, or a walk of the folder.
    func loadAllFiles() async {
        if let at = allFilesAt, Date().timeIntervalSince(at) < 10, !allFiles.isEmpty { return }
        let root = self.root
        var files: [String] = []
        if let listed = await Git.run(["ls-files", "-co", "--exclude-standard", "-z"], in: root) {
            files = listed.split(separator: "\0").map(String.init)
        } else {
            files = await Task.detached(priority: .utility) { EditorStore.walk(root) }.value
        }
        allFiles = files
        allFilesAt = Date()
    }

    /// Folders that are heavy and rarely read, shown dimmed.
    nonisolated static let quietFolders: Set<String> = [
        "node_modules", ".build", "build", "dist", ".next", "DerivedData", "Pods", "target", "__pycache__", ".venv", "venv", ".expo",
    ]

    nonisolated static func list(_ folder: String, in root: URL) -> [FileEntry] {
        let url = folder.isEmpty ? root : root.appendingPathComponent(folder)
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: url, includingPropertiesForKeys: [.isDirectoryKey], options: []
        ) else { return [] }
        return urls.compactMap { item -> FileEntry? in
            let name = item.lastPathComponent
            guard name != ".git", name != ".DS_Store" else { return nil }
            let isDirectory = (try? item.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
            return FileEntry(path: folder.isEmpty ? name : folder + "/" + name, name: name, isDirectory: isDirectory)
        }
        .sorted {
            if $0.isDirectory != $1.isDirectory { return $0.isDirectory }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    nonisolated static func walk(_ root: URL, limit: Int = 20000) -> [String] {
        guard let enumerator = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]
        ) else { return [] }
        var files: [String] = []
        let base = root.standardizedFileURL.path.count + 1
        for case let url as URL in enumerator {
            if quietFolders.contains(url.lastPathComponent) {
                enumerator.skipDescendants()
                continue
            }
            if (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true { continue }
            files.append(String(url.standardizedFileURL.path.dropFirst(base)))
            if files.count >= limit { break }
        }
        return files
    }
}

/// `git status --porcelain=v1 -z`, read.
enum GitStatus {
    struct Parsed: Equatable {
        var marks: [String: GitMark] = [:]
        var untrackedFolders: [String] = []
        /// The old name of each file git knows was renamed.
        var renamedFrom: [String: String] = [:]
        /// Every folder with a changed file somewhere inside it.
        var changedFolders: Set<String> {
            var folders = Set<String>()
            for path in Array(marks.keys) + untrackedFolders {
                var folder = (path as NSString).deletingLastPathComponent
                while !folder.isEmpty {
                    folders.insert(folder)
                    folder = (folder as NSString).deletingLastPathComponent
                }
            }
            return folders.union(untrackedFolders)
        }
    }

    /// Paths come from the repository's root; prefix is where the editor's
    /// folder sits in it ("desktop/"), and only files under it are kept.
    static func parse(_ output: String, prefix: String) -> Parsed {
        var parsed = Parsed()
        var records = output.split(separator: "\0", omittingEmptySubsequences: true).map(String.init)[...]
        while let record = records.popFirst() {
            guard record.count > 3 else { continue }
            let x = record[record.startIndex]
            let y = record[record.index(after: record.startIndex)]
            var path = String(record.dropFirst(3))
            // A rename or copy is followed by the path it came from.
            let source = x == "R" || x == "C" ? records.popFirst() : nil
            guard path.hasPrefix(prefix) else { continue }
            path = String(path.dropFirst(prefix.count))
            let mark: GitMark
            if x == "?" && y == "?" {
                if path.hasSuffix("/") {
                    parsed.untrackedFolders.append(String(path.dropLast()))
                    continue
                }
                mark = .untracked
            } else if x == "U" || y == "U" || (x == "A" && y == "A") || (x == "D" && y == "D") {
                mark = .conflicted
            } else if x == "D" || y == "D" {
                mark = .deleted
            } else if x == "A" {
                mark = .added
            } else if x == "R" || y == "R" {
                mark = .renamed
            } else {
                mark = .modified
            }
            guard !path.isEmpty else { continue }
            parsed.marks[path] = mark
            if x == "R", let source, source.hasPrefix(prefix) { parsed.renamedFrom[path] = String(source.dropFirst(prefix.count)) }
        }
        return parsed
    }
}

/// Runs git without taking its index lock, so a refresh never gets in the
/// way of an agent committing at the same moment.
enum Git {
    /// What git printed, or nil when it failed. `accept` are the exit codes
    /// that aren't failures (a diff of a new file exits 1).
    static func run(_ arguments: [String], in folder: URL, accept: Set<Int32> = [0]) async -> String? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
                process.arguments = ["-C", folder.path] + arguments
                var environment = ProcessInfo.processInfo.environment
                environment["GIT_OPTIONAL_LOCKS"] = "0"
                process.environment = environment
                let output = Pipe()
                process.standardOutput = output
                process.standardError = FileHandle.nullDevice
                do {
                    try process.run()
                } catch {
                    continuation.resume(returning: nil)
                    return
                }
                let data = output.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                continuation.resume(returning: accept.contains(process.terminationStatus) ? String(decoding: data, as: UTF8.self) : nil)
            }
        }
    }
}

/// Finds a file by a few of its letters in order: "atv" finds
/// AgentThreadView.swift. Letters in the file's name, at the start of
/// words and next to each other count most, and shorter paths win ties.
enum Fuzzy {
    static func score(_ query: String, _ path: String) -> Int? {
        let needle = Array(query.lowercased().filter { !$0.isWhitespace })
        guard !needle.isEmpty else { return 0 }
        let name = (path as NSString).lastPathComponent
        // The letters as typed, together, beat the same letters scattered:
        // "need" is the word in "Show Agents That Need You", not n…e…e…d.
        let typed = query.lowercased().trimmingCharacters(in: .whitespaces)
        for (candidate, base) in [(name, 40_000), (path, 30_000)] {
            if let found = candidate.lowercased().range(of: typed) {
                let start = found.lowerBound == candidate.startIndex
                    || " /._-".contains(candidate[candidate.index(before: found.lowerBound)])
                return base + (start ? 5_000 : 0) - path.count
            }
        }
        if let inName = match(needle, name) {
            return 10_000 + inName * 10 - path.count
        }
        guard let inPath = match(needle, path) else { return nil }
        return inPath * 10 - path.count
    }

    private static func match(_ needle: [Character], _ candidate: String) -> Int? {
        let original = Array(candidate)
        let lower = Array(candidate.lowercased())
        guard lower.count == original.count else {
            return candidate.lowercased().contains(String(needle)) ? 1 : nil
        }
        var score = 0
        var found = 0
        var last = -2
        for (index, character) in lower.enumerated() where found < needle.count {
            guard character == needle[found] else { continue }
            var points = 1
            if index == last + 1 { points += 5 }
            if index == 0 || "/._- ".contains(original[index - 1])
                || (original[index].isUppercase && original[index - 1].isLowercase) {
                points += 8
            }
            score += points
            last = index
            found += 1
        }
        return found == needle.count ? score : nil
    }
}
