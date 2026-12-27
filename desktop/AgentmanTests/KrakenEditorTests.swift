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

    func testFormattingDoesNotWriteOverWhatAnAgentWroteMeanwhile() throws {
        let document = try edit(Self.untidy)
        insert("// a\n")
        wait("the edit") { document.isDirty }
        editor.saveActive()
        try Data("// the agent's\n".utf8).write(to: document.url)
        wait("it is formatted") { document.text.contains("let a = 1") }
        settle(0.5)
        XCTAssertEqual(onDisk(document), "// the agent's\n")
        XCTAssertTrue(document.changedOnDisk, "and it is asked about")
        XCTAssertTrue(document.isDirty)
    }

    func testFormattingDoesNotPutADeletedFileBack() throws {
        let document = try edit(Self.untidy)
        insert("// a\n")
        wait("the edit") { document.isDirty }
        editor.saveActive()
        try FileManager.default.removeItem(at: document.url)
        wait("it is formatted") { document.text.contains("let a = 1") }
        settle(0.5)
        XCTAssertFalse(FileManager.default.fileExists(atPath: document.url.path))
        XCTAssertTrue(document.deletedOnDisk)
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

    private static let shop = """
    import "prices"

    struct Order {
        count: int,
    }

    /// What an order costs.
    /// In cents.
    fn total(order: &Order) -> int {
        let each = prices.each()
        return order.count * each
    }

    fn main() {
        let order = Order(count: 2)
        print("{}", total(&order))
        print("{}", total(&order) + 1)
    }

    """

    private func shop() throws -> EditorDocument {
        try Data("pub fn each() -> int {\n    return 5\n}\n\npub fn eachOther() -> int {\n    return 6\n}\n".utf8).write(to: root.appendingPathComponent("prices.kr"))
        let document = try edit(Self.shop)
        XCTAssertEqual(document.problems.errors, 0)
        return document
    }

    /// The cursor put on a word, the last of them.
    private func go(to word: String, _ occurrence: Int = 1) {
        page("const e = agentman.front(), m = e.getModel(); let at = -1; for (let i = 0; i < \(occurrence); i++) at = m.getValue().indexOf('\(word)', at + 1); e.setPosition(m.getPositionAt(at + 1)); e.focus()")
    }

    func testFoldsAndSelectsByTheCodesOwnShape() throws {
        _ = try shop()
        page("await agentman.front().getAction('editor.foldAll').run()")
        let left = page("return [...document.querySelectorAll('.view-line')].map(e => e.textContent.replace(/\\u00a0/g, ' ')).join('|')")
        XCTAssertTrue(left.contains("/// What an order costs."), left)
        XCTAssertFalse(left.contains("/// In cents."), "the comment folds as one: " + left)
        XCTAssertFalse(left.contains("return order.count"), left)
        page("await agentman.front().getAction('editor.unfoldAll').run()")
        go(to: "count * each")
        var picked: [String] = []
        for _ in 0..<4 {
            page("await agentman.front().getAction('editor.action.smartSelect.expand').run()")
            picked.append(page("const e = agentman.front(); return e.getModel().getValueInRange(e.getSelection())"))
        }
        XCTAssertTrue(picked.contains("order.count"), picked.joined(separator: " / "))
        XCTAssertTrue(picked.contains("order.count * each"), picked.joined(separator: " / "))
    }

    func testFindsCallersNamesTypesAndImports() throws {
        let document = try shop()
        go(to: "total(")
        page("agentman.run('agentman.callers')")
        wait("its two callers") { self.page("return document.querySelectorAll('.peekview-widget .monaco-list-row .referenceMatch').length") == "2" }
        settle(0.3)
        XCTAssertEqual(text(".peekview-widget .meta").trimmingCharacters(in: .whitespaces), "Callers (2)")
        // Asked for again it is still there, and a file is named as the project has it.
        page("agentman.run('agentman.callers')")
        settle(0.6)
        XCTAssertEqual(page("return document.querySelectorAll('.peekview-widget .monaco-list-row .referenceMatch').length"), "2")
        XCTAssertEqual(page("return document.querySelector('.peekview-widget .filename').textContent + '|' + document.querySelector('.peekview-widget .dirname').textContent"), "main.kr|")
        page("agentman.front().trigger('t', 'closeReferenceSearch')")
        go(to: "main()")
        page("agentman.run('agentman.callers')")
        wait("nobody calls it") { self.text(".monaco-editor-overlaymessage .message") == "Nothing calls main" }

        var found: [ProjectSymbol]?
        Task { found = await editor.monaco?.symbols("each") }
        wait("the names") { found != nil }
        let names = FindName.ranked(try XCTUnwrap(found), "each")
        XCTAssertEqual(names.map(\.name), ["each", "eachOther"])
        XCTAssertEqual(names.first?.word, "function")
        editor.open(try XCTUnwrap(names.last))
        XCTAssertEqual(editor.active?.path, "prices.kr")
        wait("its line") { self.editor.active?.line == 5 }

        editor.activate(document)
        settle(0.5)
        go(to: "order.count")
        page("agentman.run('editor.action.goToTypeDefinition')")
        wait("its type") { document.line == 3 }
        go(to: "prices\"")
        page("agentman.run('editor.action.revealDefinition')")
        wait("the import's file") { self.editor.active?.path == "prices.kr" }

        editor.activate(document)
        settle(0.5)
        go(to: "total(")
        page("agentman.run('editor.action.goToReferences')")
        wait("the three places") { self.page("return document.querySelectorAll('.peekview-widget .monaco-list-row .referenceMatch').length") == "3" }
    }

    /// With a language's last file closed, its server is asked nothing: it
    /// would never answer, and the search would go on for ever.
    func testFindingNamesOnceTheLastFileIsClosed() throws {
        let document = try shop()
        func search() throws -> [ProjectSymbol]? {
            var answer: [ProjectSymbol]??
            Task { answer = .some(await editor.monaco?.symbols("each")) }
            wait("an answer", 5) { answer != nil }
            return try XCTUnwrap(answer)
        }
        XCTAssertEqual(try search()?.count, 2)
        editor.close(document)
        settle(0.5)
        XCTAssertNil(try search())
        editor.open("prices.kr")
        settle(1)
        XCTAssertEqual(try search()?.count, 2, "open again, it answers again")
    }

    /// Return pressed before the names for what was typed are in waits for
    /// them: it used to open the last search's.
    func testReturnWaitsForTheNamesOfWhatWasTyped() throws {
        _ = try shop()
        editor.quickSymbols = "total"
        settle(1.5)
        var field: NSTextView?
        wait("the box") { field = self.window.firstResponder as? NSTextView; return field?.isFieldEditor == true }
        field?.selectAll(nil)
        field?.insertText("eachOther", replacementRange: field?.selectedRange() ?? NSRange())
        window.sendEvent(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                          context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)!)
        XCTAssertNotNil(editor.quickSymbols, "it waits")
        wait("the name typed, not the last") { self.editor.active?.path == "prices.kr" && self.editor.active?.line == 5 }
        XCTAssertNil(editor.quickSymbols)
    }

    /// Every command in the app's menus is one the page can run: Monaco has
    /// moved some before, and theirs did nothing.
    func testEveryMenuCommandIsThere() throws {
        _ = try shop()
        let source = try ["EditorWindow.swift", "MonacoView.swift"].map {
            try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Agentman/Editor/" + $0), encoding: .utf8)
        }.joined()
        let ids = Set(source.matches(of: #/perform\("(editor\.[\w.]+)"/#).map { String($0.1) })
        XCTAssertGreaterThan(ids.count, 12)
        let elsewhere: Set = ["editor.action.revealDefinition", "editor.action.goToReferences", "editor.action.goToTypeDefinition"]
        for id in ids.sorted() {
            XCTAssertEqual(page("return !!agentman.front().getAction('\(id)')"), elsewhere.contains(id) ? "false" : "true", id)
        }
        // And the right-click menu has them.
        go(to: "total(")
        let menu = page("return agentman.menuTitles().join()")
        for title in ["Go to Definition", "Go to Type", "Find References", "Find Callers", "Rename Symbol"] { XCTAssertTrue(menu.contains(title), menu) }
    }

    func testShowsTheTypesWhenAskedTo() throws {
        let document = try shop()
        let shown = "return [...document.querySelectorAll('.view-line')].map(e => e.textContent.replace(/\\u00a0/g, ' ')).join('|')"
        settle(0.5)
        XCTAssertFalse(page(shown).contains("each: int"))
        page("agentman.configure({ hints: true })")
        wait("the type") { self.page(shown).contains("each: int =") }
        page("agentman.configure({ hints: false })")
        wait("it goes") { !self.page(shown).contains("each: int") }
        XCTAssertFalse(document.isDirty)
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
