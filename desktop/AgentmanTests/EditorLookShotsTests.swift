import SwiftUI
import XCTest
@testable import Agentman

/// The editor as the board draws it: writing code with the agent beside it,
/// with no file open, in New (light and dark) and Classic.
extension SiteShotsTests {
    func testRenderEditorLook() throws {
        let shots = try out
        let theme = ThemeChoice.shared.theme
        defer { ThemeChoice.shared.theme = theme }
        for (look, dark) in [(AppTheme.site, false), (.site, true), (.classic, false)] {
            ThemeChoice.shared.theme = look
            let name = "\(look == .site ? "new" : "classic")-\(dark ? "dark" : "light")"
            try shootEditorLook(open: true, dark: dark, to: shots.appendingPathComponent("editor-writing-\(name).png"))
            if !dark {
                try shootEditorLook(open: false, dark: dark, to: shots.appendingPathComponent("editor-nofile-\(name).png"))
            }
        }
    }

    private func shootEditorLook(open: Bool, dark: Bool, to url: URL) throws {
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
        try shoot(EditorWindow(folder: root.path, client: world.store.client), size: CGSize(width: 1440, height: 900), dark: dark,
                  // With no file open the empty page is over the code's; a
                  // picture would draw the code's page over it.
                  store: world.store, wait: 5.0, titled: false, webPages: open, prepare: { _ in
                      editor.selection = open ? "src/checkout/CheckoutSheet.tsx" : nil
                      if let terminal = editor.terminals.first { terminal.view.feed(text: Self.testRun) }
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
