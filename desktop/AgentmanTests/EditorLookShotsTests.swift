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

    private func shootEditorLook(open: Bool, review: Bool = false, split: Bool = false, dark: Bool, width: CGFloat = 1440, preview: Bool = false, to url: URL,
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
