import SwiftUI
import XCTest
@testable import Agentman

/// Pictures of running the file in front, and what its card does when
/// clicked: TEST_RUNNER_AGENTMAN_SHOTS=<folder>.
extension SiteShotsTests {
    private static let hello = """
    // hello.kr (Kraken)
    struct User {
        name: str
        age: int
    }

    fn birthday(u: &mut User) {
        u.age += 1
    }

    fn main() {
        let mut u = User(name: str("Jeremiah"), age: 25)
        birthday(&mut u)
        let status = u.age >= 18 ? "adult" : "minor"
        print(&u.name, u.age, status)

        let mut scores: [str: int] = [str("alice"): 10, str("bob"): 20]
        scores["alice"] += 5
        let alice = scores.get("alice") else { return }
        print("alice score:", alice)
    }

    """

    /// A folder with Kraken's compiler in it, as its own project has.
    private func krakenProject() throws -> (World, EditorStore) {
        let world = try world(fresh: true)
        let root = world.folders["storefront"]!
        let compiler = NSHomeDirectory() + "/.cargo/bin/kraken"
        guard FileManager.default.isExecutableFile(atPath: compiler) else { throw XCTSkip("No Kraken here") }
        try FileManager.default.createDirectory(at: root.appendingPathComponent("target/release"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("target/release/kraken"), withDestinationURL: URL(fileURLWithPath: compiler))
        try Data(Self.hello.utf8).write(to: root.appendingPathComponent("hello.kr"))
        let editor = EditorRegistry.shared.store(for: root.path)
        editor.showAgentPanel = false
        return (world, editor)
    }

    private func write(_ editor: EditorStore, _ name: String, _ text: String) throws {
        try Data(text.utf8).write(to: editor.root.appendingPathComponent(name))
    }

    private func until(_ what: String, _ seconds: TimeInterval = 12, _ ready: () -> Bool) {
        let end = Date().addingTimeInterval(seconds)
        while !ready(), Date() < end { settle(0.05) }
        XCTAssertTrue(ready(), "Never happened: \(what)")
    }

    /// Runs the file in front and waits for its end, or for some of its output.
    private func runFront(_ editor: EditorStore, untilPrinted: String? = nil) {
        guard let file = editor.active else { return XCTFail("No file") }
        until("it can be run") { file.runnable != nil }
        Task { await editor.runFile(file) }
        until("the run") {
            guard let run = editor.run(of: file) else { return false }
            return untilPrinted.map { run.printed().text.contains($0) } ?? !run.isRunning
        }
        settle(0.6)
    }

    private func end(_ editor: EditorStore) {
        for document in editor.documents { editor.close(document) }
        for terminal in editor.terminals { editor.closeTerminal(terminal) }
    }

    private func shot(_ world: World, _ editor: EditorStore, _ size: CGSize = CGSize(width: 1000, height: 640), dark: Bool = true, to name: String,
                      prepare: @escaping () -> Void) throws {
        try shoot(EditorWindow(folder: editor.root.path, client: world.store.client), size: size, dark: dark, store: world.store, wait: 3,
                  titled: false, prepare: { _ in prepare() }, to: try out.appendingPathComponent(name + ".png"))
    }

    func testRenderRunFile() throws {
        let theme = ThemeChoice.shared.theme
        defer { ThemeChoice.shared.theme = theme }
        for (look, dark, name) in [(AppTheme.classic, true, "classic-dark"), (.classic, false, "classic-light"), (.site, true, "new-dark"), (.site, false, "new-light")] {
            ThemeChoice.shared.theme = look
            let (world, editor) = try krakenProject()
            editor.open("hello.kr")
            try shot(world, editor, dark: dark, to: "run-kraken-\(name)") { self.runFront(editor) }
            try shootMenu(editor, world, dark: dark, height: 440, to: try out.appendingPathComponent("run-menu-\(name).png"))
            end(editor)
        }
    }

    func testRenderRunFileStates() throws {
        let theme = ThemeChoice.shared.theme
        defer { ThemeChoice.shared.theme = theme }
        ThemeChoice.shared.theme = .classic
        let (world, editor) = try krakenProject()
        try write(editor, "bad.kr", "fn main() {\n    let x: int = \"a\"\n    print(y)\n}\n")
        try write(editor, "serve.py", "import time\n\nprint('\\033[32mReady\\033[0m on \\033[34mhttp://localhost:8000\\033[0m', flush=True)\nfor i in range(9999):\n    print(f'GET /orders/{i} \\033[2m200\\033[0m', flush=True)\n    time.sleep(0.2)\n")
        try write(editor, "ask.py", "name = input('What is your name? ')\nprint(f'Hello {name}')\n")
        try write(editor, "quiet.py", "import os\n\nif __name__ == \"__main__\":\n    os.getcwd()\n")
        try write(editor, "trace.py", "import json\n\n\ndef read(text):\n    return json.loads(text)\n\n\nif __name__ == \"__main__\":\n    print(\"Reading\")\n    read(\"{\")\n")
        try write(editor, "missing", "#!/usr/bin/env krakn\nprint(\"hi\")\n")
        for (file, printed) in [("bad.kr", nil), ("serve.py", "orders/3"), ("ask.py", "name?"), ("quiet.py", nil), ("trace.py", nil), ("missing", nil)] as [(String, String?)] {
            editor.open(file)
            try shot(world, editor, CGSize(width: 1000, height: 520), to: "run-state-\(file.replacingOccurrences(of: ".", with: "-"))") {
                self.runFront(editor, untilPrinted: printed)
                if file == "ask.py" { self.settle(1) }
            }
        }
        // In a split, narrow, the same file in both.
        editor.open("trace.py")
        editor.split()
        try shot(world, editor, CGSize(width: 860, height: 520), to: "run-split") { self.runFront(editor) }
        end(editor)
    }
}

/// Pictures of a Kraken file being edited, with its own language server:
/// KrakenEditorTests says how to hold that up.
extension SiteShotsTests {
    /// Opens a file of a Kraken project with the server connected, and calls
    /// back once it knows the file.
    fileprivate func krakenShot(_ files: [String: String], open: String, size: CGSize = CGSize(width: 1000, height: 560), dark: Bool = true, to name: String,
                                then: @escaping (EditorStore) -> Void) throws {
        guard let hold = ProcessInfo.processInfo.environment["AGENTMAN_LSP_HOLD"] else { throw XCTSkip("needs the language server") }
        let parts = try String(contentsOfFile: hold, encoding: .utf8).split(separator: "\n").map(String.init)
        let world = try world(fresh: true), root = world.folders["storefront"]!
        for (path, text) in files {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        let editor = EditorRegistry.shared.store(for: root.path)
        editor.showAgentPanel = false
        editor.open(open)
        try shoot(EditorWindow(folder: root.path, client: world.store.client), size: size, dark: dark, store: world.store, wait: 1.5, titled: false, prepare: { _ in
            editor.monaco?.webView.callAsyncJavaScript("agentman.connect(url, token, folder)", arguments: ["url": parts[0], "token": parts[1], "folder": root.path], in: nil, in: .page)
            let end = Date().addingTimeInterval(15)
            while editor.active?.language?.state != "ready", Date() < end { self.settle(0.1) }
            XCTAssertEqual(editor.active?.language?.state, "ready")
            self.settle(1)
            then(editor)
        }, to: try out.appendingPathComponent(name + ".png"))
        for document in editor.documents { editor.close(document) }
        for terminal in editor.terminals { editor.closeTerminal(terminal) }
    }

    private static let shapes = """
    import "std/fs"

    /// Something with an area.
    pub trait Shape {
        fn area(&self) -> float
    }

    struct Square { side: float }

    impl Shape for Square {
        fn area(&self) -> float { return self.side * self.side }
    }

    pub const LIMIT = 3

    fn total(squares: &[Square]) -> float {
        let mut sum = 0.0
        for square in squares { sum += square.area() }
        return sum
    }

    fn main() {
        let squares = [Square(side: 2.0), Square(side: 1.5)]
        print(f"{squares.len()} squares, {total(squares):.2} in all, {{at most}} {LIMIT}")
    }

    test "adds the areas" {
        assert(total([Square(side: 2.0)]) == 4.0)
    }

    """

    func testRenderKrakenColours() throws {
        for (dark, name) in [(true, "kraken-colours-dark"), (false, "kraken-colours-light")] {
            try krakenShot(["shapes.kr": Self.shapes], open: "shapes.kr", size: CGSize(width: 1000, height: 700), dark: dark, to: name) { _ in }
        }
    }

    private static let untidy = """
    import "std/fs"
    import "std/json"

    fn main() {
        let mut limit=3
        let names = ["Ada","Grace"]
        for name in names { print(name) }
        print(limit)
    }

    """

    func testRenderKrakenFixes() throws {
        let size = CGSize(width: 900, height: 420)
        try krakenShot(["src/main.kr": Self.untidy], open: "src/main.kr", size: size, to: "kraken-fix-before") { _ in }
        try krakenShot(["src/main.kr": Self.untidy], open: "src/main.kr", size: size, to: "kraken-fix-after") { editor in
            Task { await editor.fixProblems() }
            let end = Date().addingTimeInterval(8)
            while editor.notice == nil, Date() < end { self.settle(0.05) }
            editor.saveActive()
            self.settle(0.9)
        }
        try krakenShot(["src/main.kr": Self.untidy], open: "src/main.kr", size: size, dark: false, to: "kraken-fix-light") { _ in }
    }

    func testRenderKrakenSettings() throws {
        let world = try world(fresh: true)
        for dark in [true, false] {
            _ = try shoot(SettingsPageView(title: "General") { KrakenSection() }.background(Palette.surface), size: CGSize(width: 600, height: 300), dark: dark, store: world.store, titled: false,
                          to: try out.appendingPathComponent("kraken-settings-\(dark ? "dark" : "light").png"))
        }
    }
}
