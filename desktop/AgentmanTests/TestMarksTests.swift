import SwiftUI
import WebKit
import XCTest
@testable import Agentman

/// The marks beside a file's tests and the card under a failure, in the
/// editor's own page, with the Kraken on this Mac.
@MainActor
final class TestMarksTests: EditorPageCase {
    private let code = """
    fn double(n: int) -> int {
        return n * 2
    }

    test "doubles" {
        assert(double(2) == 4)
    }

    test "is wrong" {
        print("looking")
        assert(double(2) == 5, "four is not five")
    }

    test "is out" {
        let xs = [1, 2]
        print("{}", xs[5])
    }

    """

    override func setUp() async throws {
        try await super.setUp()
        let compiler = try XCTUnwrap(Kraken.compiler(in: root) ?? { throw XCTSkip("Kraken isn't on this Mac") }())
        // Where the shell in tests, which isn't the user's, finds it.
        try FileManager.default.createDirectory(at: root.appendingPathComponent("target/debug"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("target/debug/kraken"), withDestinationURL: compiler)
    }

    private func marks() -> String {
        page("return [...document.querySelectorAll('.test-mark')].sort((a, b) => a.getBoundingClientRect().top - b.getBoundingClientRect().top).map(e => [...e.classList].filter(c => ['test-new','test-waiting','test-passed','test-failed','test-old'].includes(c)).map(c => c.slice(5)).join('+')).join(' ')")
    }

    private func count(_ selector: String) -> String { page("return document.querySelectorAll('\(selector)').length") }

    func testRunsTheTestsAndSaysHowTheyWent() throws {
        let file = try show("a.kr", code, runs: false)
        wait("a mark beside each") { self.marks() == "new new new" }
        XCTAssertNil(file.runnable, "it has no main")
        // ⌘R, with only tests in the file.
        Task { await editor.runFile(file) }
        wait("how they went", 20) { self.marks() == "passed failed failed" }
        XCTAssertFalse(file.tests.isRunning)
        XCTAssertEqual(file.tests.passed, 1)
        XCTAssertEqual(file.tests.failed.map(\.name), ["is wrong", "is out"])
        XCTAssertEqual(count(".test-card"), "2")
        XCTAssertEqual(count(".view-overlays .test-line"), "2", "the two lines at fault")
        XCTAssertEqual(text(".test-card .run-text"), "four is not five")
        XCTAssertTrue(page("return [...document.querySelectorAll('.test-time')].map(e => e.textContent).join()").contains(/^\d+.ms,\d+.ms,\d+.ms$/))
        // The card is right under the line, and hides nothing.
        let gap = page("""
        const line = [...document.querySelectorAll('.view-line')].find(e => e.textContent.includes('four')).getBoundingClientRect()
        const next = [...document.querySelectorAll('.view-line')].filter(e => e.getBoundingClientRect().top > line.top + 2).map(e => e.getBoundingClientRect().top).sort((a, b) => a - b)[0]
        const card = document.querySelector('.test-card').getBoundingClientRect()
        return [card.top >= line.bottom, card.bottom <= next, card.height > 30].join()
        """)
        XCTAssertEqual(gap, "true,true,true")
        // What it printed.
        XCTAssertEqual(page("return document.querySelector('.test-output').hidden"), "true")
        click(".test-opens")
        XCTAssertEqual(text(".test-output"), "looking")
        click(".run-close")
        wait("one card left") { self.count(".test-card") == "1" }
    }

    func testRunsOneAndKeepsTheOthers() throws {
        let file = try show("a.kr", code, runs: false)
        editor.runTests(file)
        wait("how they went", 20) { self.marks() == "passed failed failed" }
        let others = file.tests.results["is out"]?.id
        page("const m = window.agentman.front().getModel(), at = m.getValue().indexOf('== 5'), p = m.getPositionAt(at + 3); window.agentman.front().executeEdits('t', [{ range: { startLineNumber: p.lineNumber, startColumn: p.column, endLineNumber: p.lineNumber, endColumn: p.column + 1 }, text: '4' }])")
        wait("they fade once the code is another") { self.marks() == "passed+old failed+old failed+old" }
        XCTAssertEqual(count(".view-overlays .test-line"), "0")
        XCTAssertEqual(count(".test-card"), "2", "still there to be read")
        press(".test-failed")
        wait("it passes", 20) { self.marks() == "passed+old passed failed+old" }
        XCTAssertEqual(file.tests.results["is out"]?.id, others)
        XCTAssertEqual(count(".test-card"), "1")
        XCTAssertTrue(try String(contentsOf: file.url, encoding: .utf8).contains("== 4,"), "saved first")
    }

    func testTheMarksAndTheCardMoveWithTheCode() throws {
        let file = try show("a.kr", code, runs: false)
        editor.runTests(file)
        wait("how they went", 20) { self.marks() == "passed failed failed" }
        page("window.agentman.front().executeEdits('t', [{ range: { startLineNumber: 1, startColumn: 1, endLineNumber: 1, endColumn: 1 }, text: '// one\\n// two\\n' }])")
        settle(0.8)
        XCTAssertEqual(file.tests.found.map(\.line), [7, 11, 16])
        let gap = page("""
        const line = [...document.querySelectorAll('.view-line')].find(e => e.textContent.includes('four')).getBoundingClientRect()
        const mark = document.querySelector('.test-failed').getBoundingClientRect(), test = [...document.querySelectorAll('.view-line')].find(e => e.textContent.includes('wrong')).getBoundingClientRect()
        return [Math.round(document.querySelector('.test-card').getBoundingClientRect().top - line.bottom), Math.abs(mark.top - test.top) < 2].join()
        """)
        XCTAssertEqual(gap, "6,true")
        // Renamed, it is another test.
        page("window.agentman.front().executeEdits('t', [{ range: { startLineNumber: 11, startColumn: 7, endLineNumber: 11, endColumn: 7 }, text: 'x' }])")
        wait("nothing is known of it") { self.marks() == "passed+old new failed+old" }
        XCTAssertEqual(count(".test-card"), "1")
    }

    func testStopsATestThatGoesOn() throws {
        let file = try show("a.kr", "test \"goes on\" {\n    while true {\n    }\n}\n", runs: false)
        wait("its mark") { self.marks() == "new" }
        press(".test-mark")
        wait("it waits") { self.marks() == "waiting" }
        settle(1.5)
        XCTAssertTrue(file.tests.isRunning)
        press(".test-mark")
        wait("it stops", 10) { !file.tests.isRunning }
        wait("its mark is as it was") { self.marks() == "new" }
        XCTAssertEqual(count(".test-card"), "0")
    }

    func testSaysWhyTheTestsDoNotBuild() throws {
        let file = try show("a.kr", "test \"a\" {\n    assert(true)\n}\n\ntest \"b\" {\n    assert(totl == 1)\n}\n", runs: false)
        editor.runTests(file)
        wait("why", 20) { self.count(".test-card") == "1" }
        XCTAssertTrue(text(".test-card .run-text").hasPrefix("The tests didn’t build: "), text(".test-card .run-text"))
        XCTAssertTrue(text(".test-card .run-text").contains("totl"))
        XCTAssertEqual(marks(), "new new")
        XCTAssertEqual(count(".view-overlays .test-line"), "1")
        page("const m = window.agentman.front(); m.executeEdits('t', [{ range: { startLineNumber: 6, startColumn: 12, endLineNumber: 6, endColumn: 16 }, text: '1' }])")
        wait("the edit") { file.text.contains("assert(1 == 1)") }
        press(".test-card .run-again")
        wait("they pass", 20) { self.marks() == "passed passed" }
        XCTAssertEqual(count(".test-card"), "0")
    }

    func testAFailureInAnotherFileIsShownWhereItWasCalled() throws {
        try Data("pub fn must(n: int) {\n    assert(n > 0, \"more than 0\")\n}\n".utf8).write(to: root.appendingPathComponent("helper.kr"))
        let file = try show("a.kr", "import \"helper\"\n\ntest \"asks\" {\n    let x = 0\n    helper.must(x)\n}\n", runs: false)
        editor.runTests(file)
        wait("why", 20) { self.count(".test-card") == "1" }
        XCTAssertEqual(text(".test-place"), "helper.kr:2")
        XCTAssertEqual(file.tests.results["asks"].flatMap(file.tests.line(of:)), 5)
        click(".test-place")
        wait("the other file") { self.editor.active?.path == "helper.kr" }
        wait("its line") { self.editor.active?.line == 2 }
    }

    func testAFailureGoesToTheAgent() throws {
        let file = try show("a.kr", code, runs: false)
        editor.runTests(file)
        wait("how they went", 20) { self.marks() == "passed failed failed" }
        XCTAssertEqual(page("return document.querySelector('.test-fix').hidden"), "true", "nobody to ask")
        editor.agentHere = "claude"
        wait("the button") { self.text(".test-fix") == "Fix with Claude Code" }
        XCTAssertEqual(page("const i = document.querySelector('.test-fix img'); await i.decode(); return i.naturalWidth > 10"), "true")
        let card = try XCTUnwrap(file.tests.results["is wrong"]?.id)
        editor.fixTest(card, in: file)
        XCTAssertTrue(editor.showAgentPanel)
        let sent = try XCTUnwrap(editor.linesForAgent)
        XCTAssertEqual(sent.label, "a.kr:11")
        XCTAssertTrue(sent.text.contains("four is not five") && sent.text.contains("looking"))
        editor.showAgentPanel = false
    }

    /// Closed while they run, they end, and another file has nothing of them.
    func testClosingTheFileEndsItsTests() throws {
        let file = try show("a.kr", "test \"goes on\" {\n    while true {\n    }\n}\n", runs: false)
        editor.runTests(file)
        settle(1)
        let group = try XCTUnwrap(file.tests.run?.group)
        XCTAssertTrue(ProcessGroup.isAlive(group))
        editor.close(file)
        wait("they are gone", 10) { !ProcessGroup.isAlive(group) }
    }
}
