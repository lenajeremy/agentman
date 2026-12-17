import SwiftUI
import XCTest
@testable import Agentman

/// The editor as the board draws it: writing code with the agent beside it,
/// with no file open, its sidebar's three views, in New and Classic.
extension SiteShotsTests {
    func testRenderEditorLook() throws {
        let shots = try out
        let theme = ThemeChoice.shared.theme
        defer { ThemeChoice.shared.theme = theme }
        for (look, dark) in [(AppTheme.classic, true), (.classic, false), (.site, false), (.site, true)] {
            ThemeChoice.shared.theme = look
            let name = "\(look == .site ? "new" : "classic")-\(dark ? "dark" : "light")"
            try shootEditorLook(open: true, dark: dark, to: shots.appendingPathComponent("editor-writing-\(name).png"))
            if !dark {
                try shootEditorLook(open: false, dark: dark, to: shots.appendingPathComponent("editor-nofile-\(name).png"))
            }
            try shootEditorLook(open: true, review: true, dark: dark, to: shots.appendingPathComponent("editor-review-\(name).png"))
            if dark {
                // A split keeps the theme (it used to turn every editor white).
                try shootEditorLook(open: true, split: true, dark: dark, to: shots.appendingPathComponent("editor-split-\(name).png"))
            }
        }
    }

    /// The sidebar's search, its changes, a name being typed in the tree,
    /// what / finds there, and the sidebar as narrow as it goes.
    func testRenderEditorSidebar() throws {
        let shots = try out
        let theme = ThemeChoice.shared.theme
        defer { ThemeChoice.shared.theme = theme }
        ThemeChoice.shared.theme = .classic
        for dark in [true, false] {
            let name = dark ? "dark" : "light"
            try shootEditorLook(open: true, dark: dark, to: shots.appendingPathComponent("side-search-\(name).png")) { editor in
                editor.searchOptions = SearchOptions()
                editor.searchQuery = "useCheckout"
                editor.showSearch()
                self.settle(1.5)
                editor.searchSelection = editor.searchResults?.files.first?.matches.last?.id
            }
            try shootEditorLook(open: true, dark: dark, to: shots.appendingPathComponent("side-changes-\(name).png")) { editor in
                editor.showSide(.changes)
                editor.setLooked("src/checkout/ApplePayButton.tsx", true)
            }
        }
        try shootEditorLook(open: true, dark: true, to: shots.appendingPathComponent("side-new.png")) { editor in
            editor.startCreating(in: "src/checkout", isFolder: false)
        }
        try shootEditorLook(open: true, dark: true, to: shots.appendingPathComponent("side-filter.png")) { editor in
            editor.treeFilter = "check"
            self.settle(1)
        }
        UserDefaults.standard.set(200.0, forKey: "editorSideWidth")
        defer { UserDefaults.standard.removeObject(forKey: "editorSideWidth") }
        try shootEditorLook(open: true, dark: true, to: shots.appendingPathComponent("side-narrow.png")) { editor in
            editor.showSide(.changes)
        }
    }

    /// The bar above a file: over Markdown, its preview, a file with edits,
    /// a review, and with little room.
    func testRenderEditorFileBar() throws {
        let shots = try out
        let theme = ThemeChoice.shared.theme
        defer { ThemeChoice.shared.theme = theme }
        for (look, dark) in [(AppTheme.classic, true), (.classic, false), (.site, false)] {
            ThemeChoice.shared.theme = look
            let name = "\(look == .site ? "new" : "classic")-\(dark ? "dark" : "light")"
            try shootEditorLook(open: true, dark: dark, to: shots.appendingPathComponent("bar-markdown-\(name).png")) { $0.open("README.md"); self.settle(1) }
            try shootEditorLook(open: true, dark: dark, to: shots.appendingPathComponent("bar-edits-\(name).png")) { editor in
                editor.active?.text += "\n"
                self.settle(1)
            }
            try shootEditorLook(open: true, review: true, dark: dark, to: shots.appendingPathComponent("bar-review-\(name).png"))
        }
        ThemeChoice.shared.theme = .classic
        try shootEditorLook(open: true, dark: true, preview: true, to: shots.appendingPathComponent("bar-preview.png")) { editor in
            editor.open("README.md")
            editor.togglePreview()
            self.settle(1)
        }
        try shootEditorLook(open: true, dark: true, width: 960, to: shots.appendingPathComponent("bar-narrow.png")) { _ in self.settle(1) }
        try shootEditorLook(open: true, dark: true, width: 960, to: shots.appendingPathComponent("bar-narrow-edits.png")) { editor in
            editor.open("README.md")
            editor.active?.text += "\n"
            self.settle(1)
        }
        try shootEditorLook(open: true, review: true, dark: true, width: 960, to: shots.appendingPathComponent("bar-narrow-review.png"))
    }

    /// What a click or a question leads to: the tree's question before the
    /// Trash, its filter, a search with nothing found, every agent, a review
    /// already looked at, and no file open.
    func testRenderEditorMoments() throws {
        let shots = try out
        let theme = ThemeChoice.shared.theme
        defer { ThemeChoice.shared.theme = theme }
        ThemeChoice.shared.theme = .classic
        for dark in [true, false] {
            let name = dark ? "dark" : "light"
            try shootEditorLook(open: true, dark: dark, to: shots.appendingPathComponent("moment-trash-\(name).png")) { editor in
                editor.trashing = editor.entries(in: "src/checkout").suffix(1)
                editor.panelRoute = .agents
                self.settle(1)
            }
            try shootEditorLook(open: true, dark: dark, to: shots.appendingPathComponent("moment-search-\(name).png")) { editor in
                editor.searchOptions = SearchOptions(caseSensitive: true, wholeWord: true)
                editor.searchQuery = "usecheckout"
                editor.showSearch()
                self.settle(1.5)
            }
            try shootEditorLook(open: true, dark: dark, to: shots.appendingPathComponent("moment-filter-\(name).png")) { editor in
                editor.searchOptions = SearchOptions()
                editor.treeFilter = "check"
                self.settle(1)
            }
            try shootEditorLook(open: true, review: true, looked: true, dark: dark, to: shots.appendingPathComponent("moment-reviewed-\(name).png"))
            try shootEditorLook(open: false, dark: dark, to: shots.appendingPathComponent("moment-nofile-\(name).png")) { editor in
                editor.open("src/App.tsx")
                editor.close(editor.active!)
                self.settle(1)
            }
            try shootEditorLook(open: true, dark: dark, preview: true, to: shots.appendingPathComponent("moment-goto-\(name).png")) { editor in
                editor.quickOpen = true
                self.settle(1)
            }
        }
        try shootEditorLook(open: true, review: true, dark: true, width: 960, to: shots.appendingPathComponent("moment-narrow-review.png"))
        // Two steps in a file with three changes far apart.
        try shootEditorLook(open: true, dark: true, preview: true, to: shots.appendingPathComponent("moment-f7.png")) { editor in
            let file = editor.root.appendingPathComponent("src/checkout/useCheckout.ts")
            let old = (1...240).map { "const line\($0) = \($0);" }
            try? Data(old.joined(separator: "\n").utf8).write(to: file)
            for arguments in [["add", "-A"], ["-c", "user.name=Test", "-c", "user.email=test@example.com", "-c", "commit.gpgsign=false", "commit", "-q", "-m", "Long"]] {
                let git = Process()
                git.executableURL = URL(fileURLWithPath: "/usr/bin/git")
                git.arguments = arguments
                git.currentDirectoryURL = editor.root
                try? git.run()
                git.waitUntilExit()
            }
            var new = old
            for line in [4, 120, 200] { new[line] = "const changed\(line) = true;" }
            for line in 121...150 { new[line] = "const more\(line) = true;" }
            try? Data(new.joined(separator: "\n").utf8).write(to: file)
            editor.showTerminal = false
            editor.review("src/checkout/useCheckout.ts")
            self.settle(2)
            for _ in 0..<2 {
                editor.stepInReview(1)
                self.settle(0.8)
            }
        }
        try shootEditorLook(open: true, dark: true, to: shots.appendingPathComponent("moment-gotoline.png")) { editor in
            editor.monaco?.run("editor.action.gotoLine")
            self.settle(1)
        }
        try shootEditorLook(open: true, dark: true, width: 960, to: shots.appendingPathComponent("moment-narrow-trash.png")) { editor in
            UserDefaults.standard.set(200.0, forKey: "editorSideWidth")
            editor.trashing = editor.entries(in: "src/checkout").suffix(2)
            self.settle(1)
        }
        UserDefaults.standard.removeObject(forKey: "editorSideWidth")
    }

    /// The terminal as the main window has it, under a conversation: its tabs
    /// in boxes, three of them.
    func testRenderTerminalTabs() throws {
        let shots = try out
        let theme = ThemeChoice.shared.theme
        defer { ThemeChoice.shared.theme = theme }
        let world = try world(fresh: true)
        let store = EditorRegistry.shared.store(for: world.folders["storefront"]!.path)
        for (index, title) in ["zsh", "npm run dev", "a server with a long name of its own"].enumerated() {
            store.showAgentTerminal(SessionTerminal(name: title, argv: ["/bin/sleep", "\(600 + index)"]), title: title)
        }
        defer { for terminal in store.terminals { store.closeTerminal(terminal) } }
        for (choice, dark) in [(AppTheme.classic, true), (.classic, false), (.site, false)] {
            ThemeChoice.shared.theme = choice
            for width in [760.0, 380.0] {
                try shoot(TerminalPanel(store: store, hide: {}, topLine: true).padding(.top, 36), size: CGSize(width: width, height: 190), dark: dark,
                          store: world.store, wait: 1.5, titled: false, webPages: false, prepare: { _ in },
                          to: shots.appendingPathComponent("terminal-\(choice)-\(dark ? "dark" : "light")-\(Int(width)).png"))
            }
        }
    }

    private func shootEditorLook(open: Bool, review: Bool = false, looked: Bool = false, split: Bool = false, dark: Bool, width: CGFloat = 1440, preview: Bool = false, to url: URL,
                                 then: ((EditorStore) -> Void)? = nil) throws {
        let world = try world(fresh: true)
        let root = world.folders["storefront"]!
        let editor = EditorRegistry.shared.store(for: root.path)
        editors.append(editor)
        editor.showAgentPanel = open
        editor.panelRoute = open ? .agent("a") : nil
        // Agentman's word on the agent's work, naming the files it changed.
        var brief = DaemonEvent(type: "manager_brief")
        brief.brief = Brief(sessionId: "a", name: "Add Apple Pay to checkout", summary: "Apple Pay is in the checkout sheet.",
                            files: ["src/checkout/ApplePayButton.tsx", "src/checkout/CheckoutSheet.tsx"],
                            updatedAt: Int64(Date().timeIntervalSince1970 * 1000) - 240_000)
        world.store.manager.apply(brief)
        if open {
            editor.open("src/checkout/ApplePayButton.tsx")
            editor.open("src/checkout/CheckoutSheet.tsx")
            editor.showAgentTerminal(SessionTerminal(name: "shots", argv: ["/bin/sleep", "600"]), title: "zsh")
        } else {
            editor.showTerminal = false
        }
        editor.setExpanded("src", true)
        editor.setExpanded("src/checkout", true)
        editor.showSide(.files)
        defer { editor.showSide(.files) }
        try shoot(EditorWindow(folder: root.path, client: world.store.client), size: CGSize(width: width, height: 900), dark: dark,
                  // With no file open the empty page is over the code's; a
                  // picture would draw the code's page over it.
                  store: world.store, wait: 5.0, titled: false, webPages: open && !review && !preview, prepare: { _ in
                      editor.selection = open ? "src/checkout/CheckoutSheet.tsx" : nil
                      if let terminal = editor.terminals.first { terminal.view.feed(text: Self.testRun) }
                      if let then { return then(editor) }
                      if split {
                          editor.split()
                          RunLoop.main.run(until: Date().addingTimeInterval(1.5))
                          return
                      }
                      if review {
                          editor.showTerminal = false
                          editor.setLooked("src/checkout/ApplePayButton.tsx", true)
                          editor.review("src/checkout/CheckoutSheet.tsx")
                          if looked { editor.setLooked("src/checkout/CheckoutSheet.tsx", true) }
                          self.settle(1.2)
                          return
                      }
                      // Lines picked, and asked about: the hint beside them,
                      // their chip in the agent's box.
                      if open, let document = editor.active {
                          editor.monaco?.selectLines(document.id, 15...22)
                          RunLoop.main.run(until: Date().addingTimeInterval(0.6))
                          editor.sendSelectionToAgent(edit: false)
                      }
                  }, to: url)
        for terminal in editor.terminals { editor.closeTerminal(terminal) }
        for document in editor.documents { editor.close(document) }
    }
}

final class LinesForAgentTests: XCTestCase {
    func testPickedLinesAreNamedAndFenced() {
        let many = EditorStore.linesMessage(path: "src/checkout/CheckoutSheet.tsx", lines: 15...22, text: "const a = 1")
        XCTAssertEqual(many.label, "CheckoutSheet.tsx:15–22")
        XCTAssertEqual(many.text, "In `src/checkout/CheckoutSheet.tsx`, lines 15–22:\n```tsx\nconst a = 1\n```")
        let one = EditorStore.linesMessage(path: "README.md", lines: 3...3, text: "```sh\nnpm i\n```")
        XCTAssertEqual(one.label, "README.md:3")
        XCTAssertTrue(one.text.hasPrefix("In `README.md`, line 3:\n````md\n"), "A fence inside gets a longer one around it")
    }

    func testLinesGoAsTheyAreAndQuotesAsQuotes() {
        let message = ReplyQuotes.message(quotes: [ReplyQuote(text: "said"), ReplyQuote(text: "```ts\nx\n```", label: "a.ts:1", raw: true)],
                                          words: "Why?")
        XCTAssertEqual(message, "> said\n\n```ts\nx\n```\n\nWhy?")
    }
}

@MainActor
final class ReviewChangeTests: XCTestCase {
    private let diff = """
    diff --git a/a.ts b/a.ts
    --- a/a.ts
    +++ b/a.ts
    @@ -1,3 +1,4 @@
    +import { x } from "./x";
     one
     two
     three
    @@ -9,3 +10,3 @@ function f() {
     nine
    -ten
    +TEN
     eleven
    """

    func testAChangePerHunkWithItsLines() {
        let changes = ReviewChange.make(diff)
        XCTAssertEqual(changes.count, 2)
        XCTAssertEqual(changes[0].span, "1")
        XCTAssertEqual(changes[1].span, "11")
        XCTAssertEqual(changes[1].oldLines, ["nine", "ten", "eleven"])
        XCTAssertEqual(changes[1].newLines, ["nine", "TEN", "eleven"])
        // Folds: none before the first; lines 5–9 between; 3 after, in a file of 15.
        let gaps = ReviewChange.gaps(changes, lines: 15)
        XCTAssertEqual(gaps.before, [0, 5])
        XCTAssertEqual(gaps.after, 3)
    }

    func testTheButtonsGoFromChangeToChange() {
        let changes = ReviewChange.make(diff)
        XCTAssertEqual(changes.count, 2)
        let lines = (1...15).map { "line \($0)" }
        for side in [false, true] {
            let items = ReviewItem.build(changes: changes, fileLines: lines, opened: [], sideBySide: side)
            let second = items.firstIndex { $0.id == "h:1" }!
            let go = { (top: Int, at: Int?, step: Int) in ReviewItem.change(items, from: top, at: at, step: step) }
            XCTAssertEqual(go(0, nil, 1), 1, "the first is at the top already")
            XCTAssertNil(go(0, nil, -1))
            XCTAssertEqual(go(second + 1, nil, -1), 1, "inside the second, back to its own start")
            XCTAssertEqual(go(second, nil, -1), 0)
            // Where the last change is too near the end to reach the top, the
            // one gone to counts and not what the top shows.
            XCTAssertNil(go(1, 1, 1))
            XCTAssertEqual(go(1, 1, -1), 0)
            XCTAssertEqual(go(1, 0, 1), 1)
        }
        XCTAssertNil(ReviewItem.change([], from: 0, at: nil, step: 1))
    }

    func testUndoPutsAChangeBack() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("review-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let lines = ["import { x } from \"./x\";", "one", "two", "three"] + (4...8).map { "line \($0)" } + ["nine", "TEN", "eleven", "twelve"]
        let file = folder.appendingPathComponent("a.ts")
        try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: file)
        let store = EditorRegistry.shared.store(for: folder.path)
        let changes = ReviewChange.make(diff)
        XCTAssertNil(store.undo(changes[1], in: "a.ts"))
        let after = try String(contentsOf: file, encoding: .utf8)
        XCTAssertTrue(after.contains("\nten\n") && !after.contains("TEN"), after)
        XCTAssertTrue(after.hasSuffix("twelve\n"), "The rest of the file as it was")
        // Again: those lines aren't the change's any more.
        XCTAssertNotNil(store.undo(changes[1], in: "a.ts"))
    }
}

@MainActor
final class LookedTests: XCTestCase {
    func testAFileChangedAgainIsToLookAtAgain() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("looked-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("a.ts")
        try Data("one\n".utf8).write(to: file)
        let store = EditorRegistry.shared.store(for: folder.path)
        store.setLooked("a.ts", true)
        XCTAssertTrue(store.isLooked("a.ts"))
        try await Task.sleep(for: .milliseconds(20))
        try Data("one\ntwo\n".utf8).write(to: file)
        XCTAssertFalse(store.isLooked("a.ts"), "Changed again: to look at again")
        store.setLooked("a.ts", false)
    }
}
