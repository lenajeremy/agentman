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
                  }, to: url)
        for terminal in editor.terminals { editor.closeTerminal(terminal) }
        for document in editor.documents { editor.close(document) }
    }
}
