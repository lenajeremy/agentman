import XCTest
@testable import Agentman

/// The tests found in a Kraken file, and what `kraken test` says of them.
@MainActor
final class FileTestsTests: XCTestCase {
    private func reader(_ text: String, path: String = "src/main.kr", by step: Int = 1000) -> KrakenTestReader {
        var reader = KrakenTestReader(path: path)
        let bytes = Array(text.utf8)
        for start in stride(from: 0, to: bytes.count, by: step) { reader.read(bytes[start..<min(start + step, bytes.count)]) }
        return reader
    }

    func testFindsTheTestsInAFile() {
        let text = #"""
        // test "in a comment" {
        fn test(test: int) -> int {
            let quote = '"'
            return test // "
        }

        test "adds up" {
            let s = "test \"not this\" {"
            if s == "" {
            }
        }

        let page = """
        test "in a text" {
        }
        """

        test "says \"hi\"\tand \u{41}" { assert(1 == 1) }
          test  "indented"   {
            assert(true)
          }
        test "not a test" + 1
        test "being typed
        test "open" {
            let x = 1
        """#
        XCTAssertEqual(KrakenTestFinder.find(in: text), [
            CodeTest(name: "adds up", line: 7, end: 11),
            CodeTest(name: "says \"hi\"\tand A", line: 18, end: 18),
            CodeTest(name: "indented", line: 19, end: 21),
            CodeTest(name: "open", line: 24, end: 25),
        ])
        XCTAssertEqual(KrakenTestFinder.find(in: "test \"a\" {\r\n    assert(true)\r\n}\r\n"), [CodeTest(name: "a", line: 1, end: 3)])
        // Each on one line, whatever comes after it or is in its texts.
        let short = [#"test "a" { assert(true) } // smoke test"#, #"test "b" { assert(x == "}") }  "#, #"test "c" { assert(first("{") == '{') } // {"#, #"test "d" { if x { y() } }"#]
        XCTAssertEqual(KrakenTestFinder.find(in: short.joined(separator: "\n") + "\nfn after() {\n}\n").map(\.end), [1, 2, 3, 4])
        XCTAssertEqual(KrakenTestFinder.find(in: "test \"a {}\"\n{\n    assert(true)\n}\n"), [CodeTest(name: "a {}", line: 1, end: 4)])
        XCTAssertEqual(KrakenTestFinder.find(in: ""), [])
        XCTAssertEqual(KrakenTestFinder.find(in: "fn main() {\n    print(\"test\")\n}\n"), [])
    }

    private let printed = """
      \u{1B}[1;32mPASS\u{1B}[0m  src/main.kr :: adds up (206ms)\r
      \u{1B}[1;31mFAIL\u{1B}[0m  src/main.kr :: adds "wrong" (2ms)\r
            looking at [1, 2]\r
            kraken panic: assertion failed\r
              --> src/main.kr:15:12\r
                 in test "adds "wrong""\r
      FAIL  src/main.kr :: with words (3ms)
            kraken panic: assertion failed: one is not two
              --> helper.kr:2:12
                 in helper.must
                 called by test "with words" at src/main.kr:18:5
      FAIL  src/main.kr :: stops (3ms)
            test process exited with exit status: 3
      FAIL  src/main.kr :: stops after words (3ms)
            goodbye
      PASS  src/main.kr :: two
    lines (12ms)
      FAIL  src/main.kr :: says :: it (3ms) (11ms)
            kraken panic: list index out of bounds: index 5, len 2
              --> src/main.kr:31:12
                 in test "says :: it (3ms)"
      PASS  src/main.kr :: slow (2.04s)

    4 passed, 4 failed (2.40s)

    """

    func testReadsHowEachTestWent() throws {
        for step in [1, 7, 10_000] {
            let results = reader(printed, by: step).results
            XCTAssertEqual(results.map(\.name), ["adds up", "adds \"wrong\"", "with words", "stops", "stops after words", "two\nlines", "says :: it (3ms)", "slow"])
            XCTAssertEqual(results.map(\.passed), [true, false, false, false, false, true, false, true])
            XCTAssertEqual(results.map(\.seconds), [0.206, 0.002, 0.003, 0.003, 0.003, 0.012, 0.011, 2.04])
            XCTAssertEqual(results.map(\.message), ["", "Assertion failed", "one is not two", "Test process exited with exit status: 3",
                                                    "The test ended early", "", "List index out of bounds: index 5, len 2", ""])
            XCTAssertEqual(results[1].output, ["looking at [1, 2]"])
            XCTAssertEqual(results[1].places, [.init(path: "src/main.kr", line: 15, column: 12)])
            XCTAssertEqual(results[2].places, [.init(path: "helper.kr", line: 2, column: 12), .init(path: "src/main.kr", line: 18, column: 5)])
            XCTAssertEqual(results[4].output, ["goodbye"])
        }
        XCTAssertEqual([0.0004, 0.038, 0.9996, 2.04].map(FileTests.time), ["0 ms", "38 ms", "1000 ms", "2.04 s"])
    }

    func testATestThatSaysALotKeepsItsStartAndItsEnd() throws {
        let lines = (1...5000).map { "        line \($0)\n" }.joined()
        let result = try XCTUnwrap(reader("  FAIL  a.kr :: loud (1ms)\n" + lines + "        kraken panic: assertion failed\n          --> a.kr:3:1\n", path: "a.kr").results.first)
        XCTAssertEqual(result.message, "Assertion failed")
        XCTAssertEqual(result.output.first, "line 1")
        XCTAssertEqual(result.output.last, "line 5000")
        XCTAssertLessThan(result.output.count, 1001)
    }

    func testSaysWhyTheTestsDidNotRun() {
        let broken = reader("""
        error: unknown name `totl`
         --> src/main.kr:4:12
          |
        4 |     assert(totl == 1)
          |            ^^^^


        0 passed, 0 failed, 1 file failed to compile (5ms)

        """).problem(id: UUID(), code: 1, first: "adds up")
        XCTAssertEqual(broken.message, "The tests didn’t build: unknown name `totl`")
        XCTAssertEqual(broken.place, .init(path: "src/main.kr", line: 4, column: 12))
        XCTAssertEqual(broken.output.count, 5)
        let missing = reader("zsh:1: command not found: kraken\n").problem(id: UUID(), code: 127, first: nil)
        XCTAssertEqual(missing.message, "Kraken isn’t installed, or your shell can’t find it.")
        XCTAssertEqual(reader("no tests matched filter `x`\n").problem(id: UUID(), code: 0, first: nil).message, "The tests didn’t run.")
    }

    func testAProjectsTestsAreRunFromItsFolder() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("tests-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root.appendingPathComponent("shop/src"), withIntermediateDirectories: true)
        try Data().write(to: root.appendingPathComponent("shop/kraken.toml"))
        let own = FileRunner.krakenTests("shop/src/my cart.kr", in: root)
        XCTAssertEqual(own.command, "kraken test 'src/my cart.kr'")
        XCTAssertEqual(own.folder, "shop")
        XCTAssertEqual(own.path, "src/my cart.kr")
        XCTAssertEqual(FileRunner.krakenTests("a/b.kr", in: root).command, "kraken test a/b.kr")
    }

    func testAnAgentIsToldWhatFailed() throws {
        let result = try XCTUnwrap(reader(printed).results.first { $0.name == "with words" })
        XCTAssertEqual(EditorStore.failureMessage(result, path: "shop/src/main.kr", line: 18), """
        The test "with words" in `shop/src/main.kr` fails at line 18:
        ```
        one is not two
        ```
        It failed in helper.kr:2, called from there.
        """)
    }
}
