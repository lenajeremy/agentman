import XCTest
@testable import Agentman

/// The editor with Kraken's own language server behind it. The server is
/// held up by a Go test, whose address is in a file:
///
///     AGENTMAN_LSP_HOLD=/tmp/lsp go test ./internal/lsp -run TestHoldForTheMacEditor -count=1 &
///     TEST_RUNNER_AGENTMAN_LSP_HOLD=/tmp/lsp xcodebuild test … -only-testing:AgentmanTests/KrakenEditorTests
final class KrakenEditorTests: EditorPageCase {
    private var kept: [(String, Any?)] = []

    override func setUp() async throws {
        try await super.setUp()
        guard ProcessInfo.processInfo.environment["AGENTMAN_LSP_HOLD"] != nil else { throw XCTSkip("needs the language server") }
        kept = [Kraken.formatKey, Kraken.importsKey, Autosave.key].map { ($0, UserDefaults.standard.object(forKey: $0)) }
        for (key, _) in kept { UserDefaults.standard.removeObject(forKey: key) }
    }

    override func tearDown() async throws {
        for (key, value) in kept { UserDefaults.standard.set(value, forKey: key) }
        try await super.tearDown()
    }

    /// Opens a file and waits for the server to know it.
    private func edit(_ text: String, named name: String = "main.kr", runs: Bool = true) throws -> EditorDocument {
        let hold = try XCTUnwrap(ProcessInfo.processInfo.environment["AGENTMAN_LSP_HOLD"])
        let parts = try String(contentsOfFile: hold, encoding: .utf8).split(separator: "\n").map(String.init)
        let document = try show(name, text, runs: runs)
        editor.monaco?.connect(url: parts[0], token: parts[1], root: editor.root)
        wait("the language server", 20) { document.language?.state == "ready" }
        settle(0.5)
        return document
    }

    private func onDisk(_ document: EditorDocument) -> String { (try? String(contentsOf: document.url, encoding: .utf8)) ?? "" }
    /// Types at the cursor, a key at a time as the keyboard does.
    private func type(_ text: String) {
        let escaped = text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "'", with: "\\'").replacingOccurrences(of: "\n", with: "\\n")
        page("for (const key of '\(escaped)') agentman.front().trigger('keyboard', 'type', { text: key })")
        settle(0.1)
    }

    /// Puts a line at the top, as a paste does.
    private func insert(_ text: String) {
        page("agentman.front().executeEdits('test', [{ range: { startLineNumber: 1, startColumn: 1, endLineNumber: 1, endColumn: 1 }, text: '\(text.replacingOccurrences(of: "\n", with: "\\n"))' }])")
        settle(0.1)
    }

    private func cursor() -> String { page("const p = agentman.front().getPosition(); return p.lineNumber + ':' + p.column") }

    private static let untidy = "import \"std/json\"\nimport \"std/fs\"\n\nfn main() {\n    let a=1\n    let kept = \"here\"\n    let b=2\n    print(a,b, kept)\n}\n"

    func testSavingFormatsAndKeepsTheCursorAndOneUndo() throws {
        let document = try edit(Self.untidy)
        page("agentman.front().setPosition({ lineNumber: 6, column: 12 }); agentman.front().executeEdits('t', [{ range: { startLineNumber: 9, startColumn: 2, endLineNumber: 9, endColumn: 2 }, text: ' ' }]); agentman.front().setPosition({ lineNumber: 6, column: 12 })")
        wait("the edit") { document.isDirty }
        editor.saveActive()
        XCTAssertFalse(document.isDirty, "on disk at once")
        wait("it is formatted") { self.onDisk(document).contains("let a = 1") }
        XCTAssertEqual(onDisk(document), "import \"std/json\"\nimport \"std/fs\"\n\nfn main() {\n    let a = 1\n    let kept = \"here\"\n    let b = 2\n    print(a, b, kept)\n}\n")
        XCTAssertEqual(document.text, onDisk(document))
        XCTAssertFalse(document.isDirty)
        XCTAssertEqual(cursor(), "6:12")
        page("agentman.front().trigger('t', 'undo')")
        wait("one undo takes the formatting back") { document.text.contains("let a=1") && document.text.contains("print(a,b, kept)") }
        XCTAssertTrue(document.isDirty)
    }

    func testImportsAreSortedOnlyWhenAsked() throws {
        UserDefaults.standard.set(true, forKey: Kraken.importsKey)
        let document = try edit("import \"std/json\"\nimport \"std/fs\"\n\nfn main() {\n    let a=1\n    print(a)\n}\n")
        type(" ")
        wait("the edit") { document.isDirty }
        editor.saveActive()
        wait("both") { self.onDisk(document) == "fn main() {\n    let a = 1\n    print(a)\n}\n" }
        XCTAssertFalse(document.isDirty)
    }

    func testSwitchedOffTheFileStaysAsTyped() throws {
        UserDefaults.standard.set(false, forKey: Kraken.formatKey)
        let document = try edit(Self.untidy)
        insert("// a\n")
        wait("the edit") { document.isDirty }
        editor.saveActive()
        settle(1.5)
        XCTAssertEqual(onDisk(document), "// a\n" + Self.untidy)
        XCTAssertFalse(document.isDirty)
    }

    func testAFileWithAMistakeStaysAsTyped() throws {
        let broken = "fn main( {\n    let a=1\n"
        let document = try edit(broken)
        insert("// a\n")
        wait("the edit") { document.isDirty }
        editor.saveActive()
        settle(1.5)
        XCTAssertEqual(onDisk(document), "// a\n" + broken)
        XCTAssertFalse(document.isDirty)
    }

    func testSavingAndClosingAtOnceLosesNothing() throws {
        let document = try edit(Self.untidy)
        insert("// a\n")
        wait("the edit") { document.isDirty }
        editor.saveActive()
        editor.requestClose(document)
        XCTAssertNil(editor.closing, "nothing to ask about")
        settle(1.5)
        XCTAssertTrue(onDisk(document).hasPrefix("// a\n"))
    }

    func testVimSaveAndCloseFormatsFirst() throws {
        let document = try edit(Self.untidy)
        insert("// a\n")
        wait("the edit") { document.isDirty }
        editor.vimCommand("saveClose")
        wait("it closes") { self.editor.documents.isEmpty }
        XCTAssertTrue(onDisk(document).contains("let a = 1"), onDisk(document))
    }

    func testSavingItselfLeavesTheCodeAsTypedUntilTheFileIsLeft() throws {
        UserDefaults.standard.set(true, forKey: Autosave.key)
        let document = try edit(Self.untidy)
        insert("// a\n")
        wait("it is saved") { self.onDisk(document) == "// a\n" + Self.untidy }
        settle(1.5)
        XCTAssertEqual(onDisk(document), "// a\n" + Self.untidy, "not formatted under the user's hands")
        try Data("hi\n".utf8).write(to: root.appendingPathComponent("notes.txt"))
        editor.open("notes.txt")
        wait("it is formatted") { self.onDisk(document).contains("let a = 1") }
        XCTAssertFalse(document.isDirty)
        // Only looked at, it is left as it is.
        editor.activate(document)
        settle(0.5)
        let saves = document.saves
        editor.open("notes.txt")
        settle(1)
        XCTAssertEqual(document.saves, saves)
        // Closed right after typing, it is formatted too.
        editor.activate(document)
        settle(0.5)
        insert("let z=1\n")
        wait("the edit") { document.isDirty }
        editor.requestClose(document)
        wait("it closes") { !self.editor.documents.contains { $0.id == document.id } }
        XCTAssertNil(editor.closing)
        XCTAssertTrue(onDisk(document).contains("let z"))
    }

    func testFixRepairsWhatTheLinterCan() throws {
        let document = try edit("import \"std/fs\"\n\nfn main() {\n    let mut count = 2\n    print(count)\n}\n")
        wait("its warnings") { document.problems.warnings > 0 }
        insert("// a\n")
        Task { await editor.fixProblems() }
        wait("the fix") { !document.text.contains("import") && self.editor.notice?.hasPrefix("Fixed") == true }
        XCTAssertTrue(document.text.hasPrefix("// a\n"), "what was typed is saved first")
        XCTAssertEqual(document.text, onDisk(document))
        XCTAssertFalse(document.isDirty)
        wait("the warnings go") { document.problems.warnings == (document.text.contains("mut") ? 1 : 0) }
        page("agentman.front().trigger('t', 'undo')")
        wait("it can be undone") { document.text.contains("import") }
    }

    func testAMistakeInTheProjectFileShowsThereAndGoesOnceSaved() throws {
        let project = root.appendingPathComponent("kraken.toml")
        try Data("[package]\nname = \"shop\"\nversion = \"0.1.0\"\nentri = \"main.kr\"\n".utf8).write(to: project)
        _ = try edit("fn main() {\n    print(1)\n}\n")
        settle(1)
        editor.open("kraken.toml")
        let toml = try XCTUnwrap(editor.active)
        XCTAssertEqual(toml.name, "kraken.toml")
        wait("its mistake") { toml.problems.errors == 1 }
        page("agentman.front().executeEdits('t', [{ range: { startLineNumber: 4, startColumn: 5, endLineNumber: 4, endColumn: 6 }, text: 'y' }])")
        wait("the edit") { toml.isDirty && toml.text.contains("entry =") }
        editor.saveActive()
        wait("it goes") { toml.problems.errors == 0 }
    }

    func testNewLinesAreIndentedAndCommentsGoOn() throws {
        UserDefaults.standard.set(false, forKey: Kraken.formatKey)
        let document = try edit("\n", runs: false)
        page("agentman.front().setPosition({ lineNumber: 1, column: 1 })")
        type("fn main() {")
        type("\n")
        type("print(1)")
        wait("the body is indented") { document.text == "fn main() {\n    print(1)\n}\n" }
        page("agentman.front().setValue('/// Adds two numbers.\\n'); agentman.front().setPosition({ lineNumber: 1, column: 14 })")
        type("\n")
        wait("the comment goes on") { document.text == "/// Adds two \n/// numbers.\n" }
        for (before, after) in [("let page = ", "let page = \"\"\"\"\"\""), ("let page = f", "let page = f\"\"\"\"\"\""), ("print(", "print(\"\"\"\"\"\")")] {
            page("agentman.front().setValue('\(before)\(before.hasSuffix("(") ? ")" : "")'); agentman.front().setPosition({ lineNumber: 1, column: \(before.count + 1) })")
            type("\"\"\"")
            let typed = page("return agentman.front().getValue()")
            XCTAssertEqual(typed, after)
        }
        // Enter between them, and the end of the text typed by hand.
        page("agentman.front().setValue('    let page = f'); agentman.front().setPosition({ lineNumber: 1, column: 17 })")
        type("\"\"\"")
        type("\n")
        type("Hello")
        XCTAssertEqual(page("return agentman.front().getValue()"), "    let page = f\"\"\"\n        Hello\n        \"\"\"")
        page("agentman.front().setValue('let a = '); agentman.front().setPosition({ lineNumber: 1, column: 9 })")
        type("\"\"\"\"\"\"")
        XCTAssertEqual(page("return agentman.front().getValue()"), "let a = \"\"\"\"\"\"", "typed in full")
        page("agentman.front().setValue('let a = \"\"\"\\n    hi\\n    '); agentman.front().setPosition({ lineNumber: 3, column: 5 })")
        type("\"\"\"")
        XCTAssertEqual(page("return agentman.front().getValue()"), "let a = \"\"\"\n    hi\n    \"\"\"", "the end of a text opens nothing")
        page("agentman.front().setValue('let a = '); agentman.front().setPosition({ lineNumber: 1, column: 9 })")
        type("\"hi\"")
        XCTAssertEqual(page("return agentman.front().getValue()"), "let a = \"hi\"")
    }
}
