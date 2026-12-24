import SwiftUI
import XCTest
@testable import Agentman

/// Pictures of the commands box, its menu, its form and its terminal tabs:
/// TEST_RUNNER_AGENTMAN_SHOTS=<folder>.
extension SiteShotsTests {
    private static let vite = "\r\n  \u{1b}[1;32mVITE\u{1b}[0m  \u{1b}[2mready in\u{1b}[0m 312 ms\r\n\r\n  \u{1b}[32m➜\u{1b}[0m  Local:   \u{1b}[34mhttp://localhost:5173/\u{1b}[0m\r\n"

    /// The looks a part is drawn in: the user's own first.
    private static let looks: [(AppTheme, Bool, String)] = [
        (.classic, true, "classic-dark"), (.classic, false, "classic-light"), (.site, true, "new-dark"), (.site, false, "new-light"),
    ]

    private func project(_ name: String = "storefront") throws -> (World, EditorStore) {
        CommandChoices.defaults.removeObject(forKey: CommandChoices.key)
        let world = try world(fresh: true)
        let root = world.folders["storefront"]!
        try Data(#"{"name": "storefront", "scripts": {"dev": "vite", "test": "vitest run", "build": "vite build", "lint": "eslint src", "preview": "vite preview"}}"#.utf8)
            .write(to: root.appendingPathComponent("package.json"))
        let editor = EditorRegistry.shared.store(for: root.path)
        return (world, editor)
    }

    private func command(_ editor: EditorStore, _ id: String, runs line: String) -> ProjectCommand {
        var command = editor.commands.command("package.json:" + id)!
        command.command = line
        return command
    }

    private func wait(_ seconds: TimeInterval = 8, for ready: () -> Bool) {
        let end = Date().addingTimeInterval(seconds)
        while !ready(), Date() < end { settle(0.05) }
        XCTAssertTrue(ready())
    }

    private func load(_ editor: EditorStore) {
        let done = expectation(description: "read")
        Task { await editor.commands.refresh(); done.fulfill() }
        wait(for: [done], timeout: 10)
    }

    /// Dev running, Test as told, Build not run yet.
    private func run(_ editor: EditorStore, test: String = "exit 0") {
        load(editor)
        editor.run(command(editor, "test", runs: test))
        wait { editor.tab(of: "package.json:test")?.run?.isRunning == false }
        editor.run(command(editor, "dev", runs: "sleep 600"))
        wait { editor.tab(of: "package.json:dev")?.run?.group != nil }
        guard let dev = editor.tab(of: "package.json:dev") else { return }
        dev.view.feed(text: "\u{1b}[2J\u{1b}[H\u{1b}[2m❯\u{1b}[0m npm run dev\r\n" + Self.vite)
        dev.run?.read(Array(Self.vite.utf8)[...])
    }

    private func end(_ editor: EditorStore) {
        for terminal in editor.terminals { editor.closeTerminal(terminal) }
        for document in editor.documents { editor.close(document) }
        CommandChoices.defaults.removeObject(forKey: CommandChoices.key)
    }

    func testRenderCommandsInTheEditor() throws {
        let shots = try out
        let theme = ThemeChoice.shared.theme
        defer { ThemeChoice.shared.theme = theme }
        for (look, dark, name) in Self.looks {
            ThemeChoice.shared.theme = look
            let (world, editor) = try project()
            editor.showAgentPanel = false
            editor.open("src/checkout/CheckoutSheet.tsx")
            run(editor)
            try shoot(EditorWindow(folder: editor.root.path, client: world.store.client), size: CGSize(width: 1280, height: 800), dark: dark,
                      store: world.store, wait: 4, titled: false, prepare: { _ in }, to: shots.appendingPathComponent("commands-\(name).png"))
            end(editor)
        }
    }

    func testRenderCommandsNarrowAndFailed() throws {
        let shots = try out
        let theme = ThemeChoice.shared.theme
        defer { ThemeChoice.shared.theme = theme }
        ThemeChoice.shared.theme = .classic
        for width in [1000.0, 760.0, 640.0] {
            let (world, editor) = try project()
            editor.showAgentPanel = false
            run(editor, test: "exit 1")
            try shoot(EditorWindow(folder: editor.root.path, client: world.store.client), size: CGSize(width: width, height: 520), dark: true,
                      store: world.store, wait: 2, titled: false, webPages: false, prepare: { _ in }, to: shots.appendingPathComponent("commands-width-\(Int(width)).png"))
            end(editor)
        }
        let (world, editor) = try project()
        editor.showAgentPanel = false
        try FileManager.default.removeItem(at: editor.root.appendingPathComponent("package.json"))
        load(editor)
        try shoot(EditorWindow(folder: editor.root.path, client: world.store.client), size: CGSize(width: 1000, height: 420), dark: true,
                  store: world.store, wait: 2, titled: false, webPages: false, prepare: { _ in }, to: shots.appendingPathComponent("commands-none.png"))
        end(editor)
    }

    func testRenderCommandMenu() throws {
        let shots = try out
        let theme = ThemeChoice.shared.theme
        defer { ThemeChoice.shared.theme = theme }
        for (look, dark, name) in Self.looks {
            ThemeChoice.shared.theme = look
            let (world, editor) = try project()
            run(editor)
            try shootMenu(editor, world, dark: dark, height: 400, to: shots.appendingPathComponent("menu-\(name).png"))
            end(editor)
        }
        // A project with many: the field, what is typed in it, and nothing found.
        ThemeChoice.shared.theme = .classic
        let (world, editor) = try project()
        let make = (["test", "clean", "pier", "pier-web", "pier-dev", "pier-e2e", "site-deps", "site-run"] + (1...12).map { "job-\($0)" }).map { "\($0):\n\techo\n" }.joined()
        try Data(make.utf8).write(to: editor.root.appendingPathComponent("Makefile"))
        try FileManager.default.createDirectory(at: editor.root.appendingPathComponent("pier/web"), withIntermediateDirectories: true)
        try Data(#"{"scripts": {"dev": "vite --port 5175", "build": "tsc --noEmit && vite build", "typecheck": "tsc --noEmit"}}"#.utf8)
            .write(to: editor.root.appendingPathComponent("pier/web/package.json"))
        load(editor)
        for (typed, name) in [("", "all"), ("pier", "typed"), ("make seed", "nothing")] {
            try shootMenu(editor, world, dark: true, height: 580, typed: typed, to: shots.appendingPathComponent("menu-long-\(name).png"))
        }
        end(editor)
    }

    private func shootMenu(_ editor: EditorStore, _ world: World, dark: Bool, height: CGFloat, typed: String? = nil, to url: URL) throws {
        let nav = MenuNavigationModel()
        try shoot(DropMenuCard(width: CommandList.width, nav: nav) { EmptyView() } content: { CommandList(store: editor, add: { _ in }, edit: { _ in }) }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top).padding(.top, 20).background(EditorInk.code),
                  size: CGSize(width: 440, height: height), dark: dark, store: world.store, wait: 0.6, titled: false, webPages: false, prepare: { _ in
                      if let typed, !typed.isEmpty { nav.typed = typed } else { for _ in 0..<3 { nav.moveSelection(delta: 1) } }
                      self.settle(0.4)
                  }, to: url)
    }

    func testRenderCommandForm() throws {
        let shots = try out
        let theme = ThemeChoice.shared.theme
        defer { ThemeChoice.shared.theme = theme }
        for (look, dark, name) in Self.looks {
            ThemeChoice.shared.theme = look
            let (world, editor) = try project()
            load(editor)
            let new = ProjectCommands.Draft(name: "Database", command: "docker compose up db", icon: .database, shortcut: CommandShortcut(key: "d", command: true, option: true))
            var forms: [(String, ProjectCommands.Draft, CGFloat)] = [("new", new, 460)]
            if look == .classic, dark {
                forms.append(("empty", .init(), 460))
                forms.append(("edit", editor.commands.draft(of: editor.commands.command("package.json:dev")!), 460))
                var taken = new
                taken.shortcut = CommandShortcut(key: "f", command: true)
                forms.append(("taken", taken, 480))
            }
            for (kind, draft, height) in forms {
                try shoot(CommandForm(commands: editor.commands, draft: draft) {}.frame(maxHeight: .infinity, alignment: .top).background(EditorInk.side),
                          size: CGSize(width: 420, height: height), dark: dark, store: world.store, wait: 0.8, titled: false, webPages: false,
                          prepare: { _ in }, to: shots.appendingPathComponent("form-\(kind)-\(name).png"))
            }
            end(editor)
        }
    }
}
