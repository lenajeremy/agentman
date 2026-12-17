import AppKit
import SwiftUI
import XCTest
@testable import Agentman

/// The editor's sidebar: its keys, finding a row by its name, naming a new
/// file in place, what Changes lists and commits, and how wide it can be.
@MainActor
final class EditorSidebarTests: XCTestCase {
    private var folders: [URL] = []
    private var saved: [(String, Any?)] = []

    override func setUp() {
        super.setUp()
        let defaults = UserDefaults.standard
        saved = [EditorWindow.filesKey, EditorSide.key, "editorSideWidth", "editorVim", "agentPanelOpen"].map { ($0, defaults.object(forKey: $0)) }
        for (key, _) in saved { defaults.removeObject(forKey: key) }
    }

    override func tearDown() {
        for (key, value) in saved {
            if let value { UserDefaults.standard.set(value, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) }
        }
        for folder in folders { try? FileManager.default.removeItem(at: folder) }
        super.tearDown()
    }

    private func folder(_ files: [String]) throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        folders.append(root)
        for file in files { try write(file, file, in: root) }
        // /var is a link to /private/var, and git names the real one.
        return URL(fileURLWithPath: root.resolvingSymlinksInPath().path, isDirectory: true).standardizedFileURL
    }

    private func write(_ file: String, _ text: String, in root: URL) throws {
        let url = root.appendingPathComponent(file)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    private func git(_ arguments: String..., in root: URL) async throws {
        let done = await Git.run(["-c", "user.name=Test", "-c", "user.email=test@example.com", "-c", "commit.gpgsign=false"] + arguments, in: root)
        XCTAssertNotNil(done, arguments.joined(separator: " "))
    }

    private func key(_ characters: String, code: UInt16 = 0, flags: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
                         characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!
    }

    // MARK: - Keys without Vim

    func testArrowsMoveOpenAndCloseWithoutOpeningFiles() throws {
        let store = EditorStore(root: try folder(["a.ts", "b.ts", "lib/c.ts", "lib/d.ts"]))
        let down = key("", code: 125), up = key("", code: 126), left = key("", code: 123), right = key("", code: 124)
        XCTAssertTrue(store.handleTreeArrow(down))
        XCTAssertEqual(store.selection, "lib")
        XCTAssertTrue(store.handleTreeArrow(right), "opens the folder")
        XCTAssertTrue(store.isExpanded("lib"))
        XCTAssertTrue(store.handleTreeArrow(right), "then goes into it")
        XCTAssertEqual(store.selection, "lib/c.ts")
        XCTAssertTrue(store.handleTreeArrow(right), "nothing to open in a file, and no beep")
        XCTAssertTrue(store.documents.isEmpty, "moving opens nothing")
        XCTAssertTrue(store.handleTreeArrow(left))
        XCTAssertEqual(store.selection, "lib", "out to the folder around it")
        XCTAssertTrue(store.handleTreeArrow(left))
        XCTAssertFalse(store.isExpanded("lib"))
        XCTAssertTrue(store.handleTreeArrow(key("", code: 119)))
        XCTAssertEqual(store.selection, "b.ts", "End")
        XCTAssertTrue(store.handleTreeArrow(up))
        XCTAssertEqual(store.selection, "a.ts")
        XCTAssertTrue(store.handleTreeArrow(key("\r", code: 36)))
        XCTAssertEqual(store.documents.map(\.path), ["a.ts"], "Return opens it")
    }

    func testCommandDeleteAsksBeforeTrashing() throws {
        let root = try folder(["a.ts", "b.ts"])
        let store = EditorStore(root: root)
        XCTAssertFalse(store.handleTreeArrow(key("\u{7F}", code: 51, flags: .command)), "nothing picked")
        store.selectInTree("a.ts")
        XCTAssertTrue(store.handleTreeArrow(key("\u{7F}", code: 51, flags: .command)))
        XCTAssertEqual(store.trashing.map(\.path), ["a.ts"])
        _ = store.handleTreeArrow(key("\u{1B}", code: 53))
        XCTAssertTrue(store.trashing.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("a.ts").path))
    }

    func testTypingFindsARowByItsName() throws {
        let store = EditorStore(root: try folder(["src/x.ts", "package.json", "page.tsx", "readme.md", "server.ts"]))
        let now = Date()
        store.findTreeRow("p", now: now)
        XCTAssertEqual(store.selection, "package.json")
        store.findTreeRow("p", now: now.addingTimeInterval(0.2))
        XCTAssertEqual(store.selection, "page.tsx", "the same letter goes on to the next")
        store.findTreeRow("p", now: now.addingTimeInterval(0.4))
        XCTAssertEqual(store.selection, "package.json", "and round again")
        store.findTreeRow("a", now: now.addingTimeInterval(0.6))
        store.findTreeRow("g", now: now.addingTimeInterval(0.8))
        XCTAssertEqual(store.selection, "page.tsx", "letters typed together are one word")
        store.findTreeRow("S", now: now.addingTimeInterval(5))
        XCTAssertEqual(store.selection, "server.ts", "after a pause it starts over, from where it is")
        store.findTreeRow("z", now: now.addingTimeInterval(10))
        XCTAssertEqual(store.selection, "server.ts", "no such row: it stays")
        XCTAssertFalse(store.handleTreeArrow(key("p", flags: .command)), "a shortcut isn't typing")
    }

    // MARK: - Naming in place, folding

    func testANewFileIsNamedWhereItWillBe() throws {
        let store = EditorStore(root: try folder(["lib/c.ts"]))
        UserDefaults.standard.set(false, forKey: EditorWindow.filesKey)
        UserDefaults.standard.set(EditorSide.changes.rawValue, forKey: EditorSide.key)
        store.treeFilter = "c"
        store.startCreating(in: "lib", isFolder: false)
        XCTAssertEqual(store.creatingIn, "lib")
        XCTAssertTrue(store.isExpanded("lib"), "its row is in sight")
        XCTAssertNil(store.treeFilter)
        XCTAssertTrue(UserDefaults.standard.bool(forKey: EditorWindow.filesKey), "the sidebar too")
        XCTAssertEqual(UserDefaults.standard.string(forKey: EditorSide.key), EditorSide.files.rawValue)
    }

    func testCollapsingAllKeepsTheSelectionInSight() throws {
        let store = EditorStore(root: try folder(["src/ui/a.ts", "b.ts"]))
        store.setExpanded("src", true)
        store.setExpanded("src/ui", true)
        store.selectInTree("src/ui/a.ts")
        store.collapseAll()
        XCTAssertEqual(store.visibleTreeRows().map(\.path), ["src", "b.ts"])
        XCTAssertEqual(store.selection, "src")
        store.selectInTree("b.ts")
        store.collapseAll()
        XCTAssertEqual(store.selection, "b.ts")
    }

    // MARK: - Changes

    func testChangedFilesAreListedFolderByFolder() {
        XCTAssertEqual(EditorStore.byFolder(["src/b.ts", "src/ui/a.ts", "z.md", "src/a10.ts", "src/a2.ts", "README.md"]),
                       ["README.md", "z.md", "src/a2.ts", "src/a10.ts", "src/b.ts", "src/ui/a.ts"])
    }

    func testARenameRemembersItsOldName() {
        let parsed = GitStatus.parse("R  app/new.ts\0app/old.ts\0C  app/copy.ts\0app/new.ts\0R  app/in.ts\0out.ts\0", prefix: "app/")
        XCTAssertEqual(parsed.marks, ["new.ts": .renamed, "copy.ts": .modified, "in.ts": .renamed])
        XCTAssertEqual(parsed.renamedFrom, ["new.ts": "old.ts"], "a copy's source hasn't changed, and out.ts is outside the folder")
    }

    func testLineCountsAreReadWhole() {
        let counts = FileLineCounts.parse("3\t1\tsrc/a b.ts\0-\t-\tlogo.png\0" + "0\t12\ttab\there.ts\0")
        XCTAssertEqual(counts, ["src/a b.ts": FileLineCounts(added: 3, removed: 1), "tab\there.ts": FileLineCounts(added: 0, removed: 12)])
        XCTAssertEqual(FileLineCounts.parse(""), [:])
    }

    func testACommitTakesOldNamesAndLeavesSecretsOut() {
        let files = EditorStore.commitFiles(["a.ts", "new.ts", ".env"], renamedFrom: ["new.ts": "old.ts"])
        XCTAssertEqual(files.paths, ["a.ts", "new.ts", "old.ts"])
        XCTAssertEqual(files.hidden, 1)
        // With only the secret left, there's nothing to commit, but a commit
        // to push.
        var state = GitState(sessionId: "", branch: "main", defaultBranch: "main", upstream: nil, ahead: 0, behind: 0, aheadOfDefault: 0, remote: nil, changes: 1)
        XCTAssertTrue(GitAction.next(committing: 0, state).isIdle)
        state.remote = "origin"
        state.ahead = 2
        XCTAssertEqual(GitAction.next(committing: 0, state), .push)
        XCTAssertEqual(GitAction.next(committing: 3, state), .commit(push: false))
    }

    /// Before the first commit HEAD has nothing to read, but the branch has
    /// its name, and can be committed to.
    func testANewRepositoryHasItsBranch() async throws {
        let root = try folder(["a.ts"])
        try await git("init", "-q", "-b", "trunk", in: root)
        let store = EditorStore(root: root)
        await store.refresh()
        XCTAssertEqual(store.branch, "trunk")
        XCTAssertEqual(store.changedPaths, ["a.ts"])
    }

    /// In a real repository, the editor on a folder inside it: files in a new
    /// folder one by one, the counts under the same names, and nothing from
    /// outside the folder.
    func testAFolderInsideARepositoryListsItsOwnChanges() async throws {
        let top = try folder(["app/kept.ts", "app/edited.ts", "app/moved.ts", "other/x.ts"])
        try await git("init", "-q", in: top)
        try await git("add", "-A", in: top)
        try await git("commit", "-q", "-m", "First", in: top)
        try write("app/edited.ts", "one\ntwo\n", in: top)
        try write("app/fresh/one.ts", "1\n2\n3\n", in: top)
        try write("app/fresh/two.ts", "1\n", in: top)
        try write("other/x.ts", "changed\n", in: top)
        try await git("mv", "app/moved.ts", "app/renamed.ts", in: top)

        let store = EditorStore(root: top.appendingPathComponent("app", isDirectory: true))
        await store.refresh()
        XCTAssertEqual(store.changedPaths, ["edited.ts", "renamed.ts", "fresh/one.ts", "fresh/two.ts"])
        XCTAssertEqual(store.renamedFrom, ["renamed.ts": "moved.ts"])
        XCTAssertEqual(store.commitFiles.paths, ["edited.ts", "renamed.ts", "fresh/one.ts", "fresh/two.ts", "moved.ts"])
        let counts = await EditorChangedFiles.counts(in: store, paths: store.changedPaths)
        XCTAssertEqual(counts["edited.ts"], FileLineCounts(added: 2, removed: 1))
        XCTAssertEqual(counts["fresh/one.ts"], FileLineCounts(added: 3, removed: 0))
        XCTAssertNil(counts["other/x.ts"])
    }

    // MARK: - Width

    func testTheSidebarLeavesTheCodeItsRoom() {
        XCTAssertEqual(EditorWindow.sideWidth(dragged: 264, window: 1440, panel: 400), 264)
        XCTAssertEqual(EditorWindow.sideWidth(dragged: 900, window: 1440, panel: 0), 480, "its most")
        XCTAssertEqual(EditorWindow.sideWidth(dragged: 50, window: 1440, panel: 0), 200, "its least")
        XCTAssertEqual(EditorWindow.sideWidth(dragged: 480, window: 1000, panel: 400), 278, "what the code and the agent leave")
        XCTAssertEqual(EditorWindow.sideWidth(dragged: 480, window: 700, panel: 400), 200)
    }

    // MARK: - Asking an agent

    func testAFileIsNamedFromTheAgentsFolder() {
        XCTAssertEqual(AgentPanel.mention("src/a.ts", root: "/w/app", cwd: "/w/app"), "@src/a.ts")
        XCTAssertEqual(AgentPanel.mention("src/a.ts", root: "/w/app", cwd: "/w"), "@app/src/a.ts")
        XCTAssertEqual(AgentPanel.mention("src/a.ts", root: "/w/app", cwd: "/w/app/lib"), "@/w/app/src/a.ts")
        XCTAssertEqual(AgentPanel.mention("my notes.md", root: "/w/app", cwd: "/w/app"), "`my notes.md`")
    }

    // MARK: - On screen

    /// The tree takes the keyboard when asked for while the sidebar is
    /// hidden or on another view, and dragging its edge changes its width.
    func testTheTreeTakesTheKeyboardOnceShownAndTheEdgeDrags() throws {
        let root = try folder(["a.ts", "lib/c.ts"])
        let agents = AgentsStore()
        let editor = EditorRegistry.shared.store(for: root.path)
        editor.showAgentPanel = false
        let defaults = UserDefaults.standard
        defaults.set(false, forKey: EditorWindow.filesKey)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 700),
                              styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.contentView = NSHostingView(rootView: EditorWindow(folder: root.path, client: agents.client).environment(agents))
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        func settle() { for _ in 0..<12 { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) } }
        settle()
        editor.focusTree()
        settle()
        XCTAssertTrue(window.firstResponder is TreeKeyView, "hidden before: \(String(describing: window.firstResponder))")
        XCTAssertTrue(editor.treeFocused)
        editor.showSide(.changes)
        settle()
        XCTAssertFalse(editor.treeFocused, "the tree is gone")
        editor.focusTree()
        settle()
        XCTAssertTrue(window.firstResponder is TreeKeyView, "from Changes")

        func handles(in view: NSView) -> [ResizeDragNSView] { (view as? ResizeDragNSView).map { [$0] } ?? view.subviews.flatMap(handles) }
        let edge = try XCTUnwrap(handles(in: try XCTUnwrap(window.contentView)).first { $0.axis == .horizontal })
        edge.beginDrag(at: NSPoint(x: 264, y: 300))
        edge.continueDrag(at: NSPoint(x: 324, y: 300))
        edge.finishDrag()
        XCTAssertEqual(defaults.double(forKey: "editorSideWidth"), 324, accuracy: 0.5, "dragged right, it is wider")
        edge.onDoubleClick()
        XCTAssertEqual(defaults.double(forKey: "editorSideWidth"), EditorWindow.sideDefault)
    }

    /// Clicks, as the mouse sends them: a folder opens and closes, a file
    /// opens, and the buttons at the top change the view.
    ///
    /// Runs alone, with TEST_RUNNER_AGENTMAN_CLICKS=1 set: after mouse events
    /// made here, windows opened by later tests in the same run stop
    /// following what changes in them.
    func testClicksInTheSidebar() throws {
        guard ProcessInfo.processInfo.environment["AGENTMAN_CLICKS"] != nil else { throw XCTSkip("run alone") }
        let root = try folder(["lib/c.ts", "b.ts"])
        let (editor, window, click) = try clickable(root)
        defer { window.orderOut(nil) }
        // Under the title bar (38) and the buttons (36), rows of 22.
        let row: (Int) -> CGFloat = { 38 + 36 + 4 + 22 * CGFloat($0) + 11 }
        click(80, row(0))
        XCTAssertTrue(editor.isExpanded("lib"), "a click opens the folder")
        XCTAssertEqual(editor.selection, "lib")
        XCTAssertTrue(window.firstResponder is TreeKeyView, "and the tree has the keyboard")
        click(80, row(1))
        XCTAssertEqual(editor.active?.path, "lib/c.ts", "a click opens the file")
        click(80, row(0))
        XCTAssertFalse(editor.isExpanded("lib"), "and again closes the folder")
        click(80, row(1))
        XCTAssertEqual(editor.active?.path, "b.ts")
        // Search, Changes, and Files again.
        let side = { UserDefaults.standard.string(forKey: EditorSide.key) }
        click(52, 56)
        XCTAssertEqual(side(), "search")
        click(84, 56)
        XCTAssertEqual(side(), "changes")
        click(22, 56)
        XCTAssertEqual(side(), "files")
    }

    /// The bar above the code: its buttons work wherever they're clicked,
    /// between the icon and the word too, and a folder in the path shows
    /// itself in the sidebar. Runs alone, as the test above.
    func testClicksInTheBarAboveTheCode() throws {
        guard ProcessInfo.processInfo.environment["AGENTMAN_CLICKS"] != nil else { throw XCTSkip("run alone") }
        let root = try folder(["docs/guide/README.md", "b.ts"])
        let (editor, window, click) = try clickable(root)
        defer { window.orderOut(nil) }
        editor.open("docs/guide/README.md")
        click(700, 400)
        // Under the title bar (38) and the tabs (36), 34 high.
        let top: CGFloat = 38 + 36
        let hits: (CGFloat) -> [CGFloat] = { down in
            stride(from: 1080, through: 1198, by: 3).filter { x in
                editor.active?.previewing = false
                click(x, top + down)
                return editor.active?.previewing == true
            }
        }
        let middle = hits(17)
        let width = try XCTUnwrap(middle.last) - (middle.first ?? 0)
        XCTAssertGreaterThan(width, 65, "the eye, the word and the room around them")
        XCTAssertEqual(CGFloat(middle.count - 1) * 3, width, "with no gap between them: \(middle)")
        XCTAssertEqual(hits(8), middle, "along its top")
        XCTAssertEqual(hits(26), middle, "along its bottom")
        editor.active?.previewing = true
        click(middle[middle.count / 2], top + 17)
        XCTAssertEqual(editor.active?.previewing, false, "and Edit goes back")

        editor.collapseAll()
        editor.showSide(.search)
        click(264 + 12 + 14, top + 17)
        XCTAssertEqual(UserDefaults.standard.string(forKey: EditorSide.key), "files", "a folder in the path opens the files")
        XCTAssertEqual(editor.selection, "docs")
        XCTAssertTrue(editor.isExpanded("docs"))
        XCTAssertEqual(editor.active?.path, "docs/guide/README.md", "with the file still open")
    }

    /// An editor in a window, and clicks at a place in it, from its top left.
    private func clickable(_ root: URL) throws -> (EditorStore, NSWindow, (CGFloat, CGFloat) -> Void) {
        let agents = AgentsStore()
        let editor = EditorRegistry.shared.store(for: root.path)
        editor.showAgentPanel = false
        editor.showSide(.files)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 700),
                              styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        let host = NSHostingView(rootView: EditorWindow(folder: root.path, client: agents.client).environment(agents))
        window.contentView = host
        window.orderFrontRegardless()
        func settle(_ times: Int) { for _ in 0..<times { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) } }
        settle(10)
        return (editor, window, { x, down in
            let point = NSPoint(x: x, y: host.bounds.height - down)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                window.sendEvent(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!)
                settle(1)
            }
            settle(8)
        })
    }
}
