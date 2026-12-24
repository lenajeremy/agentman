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
        let compiler = "/Users/mac/Desktop/pl/target/release/kraken"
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
