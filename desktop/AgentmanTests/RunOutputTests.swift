import XCTest
@testable import Agentman

/// What a program printed, read as a terminal reads it.
final class RunOutputTests: XCTestCase {
    private func read(_ text: String) -> RunOutput {
        var output = RunOutput()
        output.read(Array(text.utf8))
        return output
    }

    func testLinesColoursAndCharacters() {
        XCTAssertEqual(read("one\r\ntwo\r\n").text, "one\ntwo")
        XCTAssertEqual(read("\r\n\r\na\r\n\r\nb  \r\n\r\n").text, "a\n\nb", "No empty lines at the ends")
        XCTAssertEqual(read("a\tb").text, "a       b")
        XCTAssertEqual(read("héllo 👍🏽 日本 e\u{301}").text, "héllo 👍🏽 日本 e\u{301}")
        let line = read("\u{1b}[1;31merror\u{1b}[0m: \u{1b}[38;5;196mx\u{1b}[38;2;1;2;3my\u{1b}[m z").lines[0]
        XCTAssertEqual(line, [
            .init(text: "error", style: .init(ink: .named(1), bold: true)), .init(text: ": "),
            .init(text: "x", style: .init(ink: .own(0xFF0000))), .init(text: "y", style: .init(ink: .own(0x010203))), .init(text: " z"),
        ])
    }

    func testWhatIsDrawnOverItselfIsOneLine() {
        XCTAssertEqual(read("10%\r50%\r100%\r\ndone").text, "100%\ndone")
        XCTAssertEqual(read("loading...\r\u{1b}[Kok").text, "ok")
        XCTAssertEqual(read("a\r\nb\r\n\u{1b}[2A\u{1b}[2Kc\r\n").text, "c\nb")
        XCTAssertEqual(read("old\r\n\u{1b}[2J\u{1b}[Hnew").text, "new")
        XCTAssertEqual(read("\u{1b}]0;title\u{07}\u{1b}[?25lhi\u{1b}(B").text, "hi")
        XCTAssertEqual(read("abc\u{08}\u{08}X").text, "aXc")
    }

    func testPiecesOfAnythingAreReadAsAWhole() {
        let text = "\u{1b}[32mgrün\u{1b}[0m 👍 \u{1b}[38;2;9;9;9mx\r\nnext"
        var split = RunOutput()
        for byte in Array(text.utf8) { split.read([byte]) }
        XCTAssertEqual(split, read(text))
    }

    func testKeepsTheEndOfALot() {
        let output = read((1...5000).map { "line \($0)\r\n" }.joined())
        XCTAssertTrue(output.isCut)
        XCTAssertLessThanOrEqual(output.lines.count, RunOutput.most + 100)
        XCTAssertEqual(output.lines.last, [.init(text: "line 5000")])
        XCTAssertFalse(output.endsMidLine)
        XCTAssertTrue(read("Name? ").endsMidLine)
        // Nonsense does no harm.
        _ = read("\u{1b}[999999999999A\u{1b}[;;;m\u{1b}[38;5m\u{1b}[-5C\u{1b}[99999Gx")
    }
}
