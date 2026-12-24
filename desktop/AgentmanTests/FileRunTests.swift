import XCTest
@testable import Agentman

/// Running the file in front: what it prints is kept beside it, and the
/// terminal opens only when asked.
@MainActor
final class FileRunTests: XCTestCase {
    private var root: URL!
    private var store: EditorStore!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("filerun-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        store = EditorStore(root: root)
    }

    override func tearDown() async throws {
        for document in store.documents { store.close(document) }
        for session in store.terminals { store.closeTerminal(session) }
        try? FileManager.default.removeItem(at: root)
    }

    private func open(_ name: String, _ text: String) async throws -> EditorDocument {
        try Data(text.utf8).write(to: root.appendingPathComponent(name))
        store.open(name)
        let document = try XCTUnwrap(store.active)
        await wait("the file") { document.kind == .text && document.text == text }
        return document
    }

    private func wait(_ what: String, _ seconds: TimeInterval = 10, file: StaticString = #filePath, line: UInt = #line, _ until: () -> Bool) async {
        let end = Date().addingTimeInterval(seconds)
        while !until(), Date() < end { try? await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(until(), "Never happened: \(what)", file: file, line: line)
    }

    func testRunsAndKeepsWhatItPrintedWithoutTheTerminal() async throws {
        let file = try await open("hi.sh", "echo hello\nprintf 'no end'\n")
        let ran = await store.runFile(file)
        XCTAssertTrue(ran)
        let run = try XCTUnwrap(store.run(of: file))
        await wait("the end") { run.state == .passed }
        await wait("its output") { run.printed().text == "hello\nno end" }
        XCTAssertFalse(store.showTerminal)
        XCTAssertTrue(store.terminals.isEmpty)
        XCTAssertGreaterThan(run.elapsed, 0)
        let shown = try XCTUnwrap(MonacoController.output(run))
        XCTAssertEqual(shown["state"] as? String, "passed")

        store.clearOutput(of: file)
        XCTAssertNil(store.run(of: file))
    }

    func testRunsWhatIsTypedNotWhatWasSaved() async throws {
        let file = try await open("a.sh", "echo old\n")
        file.text = "echo new\n"
        await store.runFile(file)
        let run = try XCTUnwrap(store.run(of: file))
        await wait("its output") { run.printed().text == "new" }
        XCTAssertFalse(file.isDirty)
    }

    func testFailsAndSaysWhatIsMissing() async throws {
        let bad = try await open("bad.sh", "echo oops >&2\nexit 3\n")
        await store.runFile(bad)
        let run = try XCTUnwrap(store.run(of: bad))
        await wait("it fails") { run.state == .failed(3) }
        await wait("what it said") { run.printed().text == "oops" }
        XCTAssertEqual(MonacoController.output(run)?["code"] as? Int, 3)

        let missing = try await open("gone", "#!/usr/bin/env no-such-tool-here\n")
        await store.runFile(missing)
        let lost = try XCTUnwrap(store.run(of: missing))
        await wait("it fails") { lost.state == .failed(127) }
        XCTAssertEqual(MonacoController.output(lost)?["note"] as? String, "no-such-tool-here isn’t installed, or your shell can’t find it.")
    }

    func testStopsAndRunsAgain() async throws {
        let file = try await open("loop.sh", "echo started\nsleep 60\n")
        await store.runFile(file)
        let first = try XCTUnwrap(store.run(of: file))
        await wait("it starts") { first.printed().text == "started" }
        store.stopFile(file)
        await wait("it stops") { first.state == .stopped }

        await store.runFile(file)
        await wait("another run") { self.store.run(of: file).map { $0 !== first && $0.isRunning } ?? false }
        let second = try XCTUnwrap(store.run(of: file))
        await wait("it starts") { second.printed().text == "started" }
        // Again while it runs: the old one goes first.
        await store.runFile(file)
        await wait("a third") { self.store.run(of: file).map { $0 !== second && $0.isRunning } ?? false }
        XCTAssertFalse(second.isRunning)
        XCTAssertEqual(store.fileRuns.count, 1)
    }

    func testCodeThatIsNotOnDiskIsNotRun() async throws {
        let file = try await open("a.sh", "echo old\n")
        file.text = "echo mine\n"
        try await Task.sleep(for: .milliseconds(20))
        try Data("echo theirs\n".utf8).write(to: root.appendingPathComponent("a.sh"))
        file.checkDisk()
        XCTAssertTrue(file.changedOnDisk)
        await store.runFile(file)
        XCTAssertNil(store.run(of: file))
        XCTAssertEqual(file.problem?.hasPrefix("a.sh wasn't run. It changed on disk"), true)
        // Settled, it runs.
        file.problem = nil
        file.keepMine()
        await store.runFile(file)
        let run = try XCTUnwrap(store.run(of: file))
        await wait("its output") { run.printed().text == "mine" }

        try FileManager.default.removeItem(at: root.appendingPathComponent("a.sh"))
        file.checkDisk()
        await store.runFile(file)
        XCTAssertTrue(store.run(of: file) === run)
        XCTAssertEqual(file.problem?.contains("deleted"), true)
        file.save()
        await store.runFile(file)
        await wait("another run") { self.store.run(of: file) !== run }

        // One that can't be saved says why.
        file.text = "echo newer\n"
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: root.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.path) }
        let last = store.run(of: file)
        await store.runFile(file)
        XCTAssertEqual(file.problem?.hasPrefix("Couldn't save a.sh"), true)
        XCTAssertTrue(store.run(of: file) === last)
    }

    func testStopAlsoStopsTheOneWaitingToStart() async throws {
        let file = try await open("slow.sh", "trap 'sleep 0.4; exit 0' INT\necho up\nwhile true; do sleep 0.05; done\n")
        await store.runFile(file)
        let run = try XCTUnwrap(store.run(of: file))
        await wait("it starts") { run.printed().text == "up" }
        await store.runFile(file)
        XCTAssertFalse(store.startingAgain.isEmpty)
        store.stopFile(file)
        XCTAssertTrue(store.startingAgain.isEmpty)
        await wait("it stops") { !run.isRunning && run.group == nil }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(store.run(of: file) === run, "Nothing took its place")
    }

    func testRunAgainInTheTerminalStaysInFront() async throws {
        let file = try await open("a.sh", "echo hi\n")
        await store.runFile(file)
        let first = try XCTUnwrap(store.run(of: file))
        await wait("the end") { first.state == .passed }
        store.showRunInTerminal(file)
        XCTAssertEqual(store.activeTerminal?.run === first, true)
        await store.runFile(file)
        await wait("another run") { self.store.run(of: file) !== first }
        XCTAssertNotNil(store.activeTerminal)
        XCTAssertTrue(store.activeTerminal?.run === store.run(of: file))
        XCTAssertEqual(store.activeTerminal?.staysOutOfTheWay, true, "The keyboard stays in the code")
        // Another tab in front keeps its place.
        store.run(ProjectCommand(id: "c", name: "c", command: "true", icon: .run))
        let other = store.activeTerminalID
        let second = store.run(of: file)
        await store.runFile(file)
        await wait("a third") { self.store.run(of: file) !== second }
        XCTAssertEqual(store.activeTerminalID, other)
    }

    func testMovesToTheTerminalToBeAnswered() async throws {
        let file = try await open("ask.sh", "printf 'Name? '\nread name\necho \"hi $name\"\n")
        await store.runFile(file)
        let run = try XCTUnwrap(store.run(of: file))
        await wait("the question") { run.printed().text == "Name?" }
        XCTAssertEqual(MonacoController.output(run)?["asks"] as? Bool, true)
        store.showRunInTerminal(file)
        XCTAssertTrue(store.showTerminal)
        XCTAssertEqual(store.terminals.count, 1)
        XCTAssertTrue(store.fileRuns.isEmpty)
        let session = try XCTUnwrap(store.tab(of: FileRun.id("ask.sh")))
        session.view.send(txt: "Ann\r")
        await wait("the end") { run.state == .passed }
        await wait("the answer") { run.printed().text.hasSuffix("hi Ann") }
        XCTAssertTrue(store.run(of: file) === run, "Still under the code")

        // Closed under the code, its tab stays; run again, it is back in both.
        store.clearOutput(of: file)
        XCTAssertNil(MonacoController.output(run))
        XCTAssertEqual(store.terminals.count, 1)
        await store.runFile(file)
        await wait("another run") { self.store.run(of: file) !== run }
        XCTAssertEqual(store.terminals.count, 1)
        XCTAssertNotNil(store.run(of: file).flatMap(MonacoController.output))
    }

    func testClosingTheFileEndsItsRun() async throws {
        let file = try await open("loop.sh", "sleep 60\n")
        await store.runFile(file)
        let run = try XCTUnwrap(store.run(of: file))
        await wait("it starts") { run.group != nil }
        let group = try XCTUnwrap(run.group)
        store.close(file)
        XCTAssertTrue(store.fileRuns.isEmpty)
        await wait("all of it is gone") { kill(-group, 0) != 0 }
    }

    func testNothingToRun() async throws {
        let file = try await open("notes.md", "# hi\n")
        let ran = await store.runFile(file)
        XCTAssertFalse(ran)
        XCTAssertNil(store.run(of: file))
        XCTAssertNil(store.runnableFile)
    }

    func testAFloodKeepsItsEnd() async throws {
        let file = try await open("flood.sh", "i=0; while [ $i -lt 60000 ]; do echo \"line $i of the flood\"; i=$((i+1)); done\n")
        await store.runFile(file)
        let run = try XCTUnwrap(store.run(of: file))
        await wait("the end", 30) { run.state == .passed }
        await wait("its last line") { run.printed().text.hasSuffix("line 59999 of the flood") }
        XCTAssertTrue(run.printed().isCut)
    }

    func testOpensAPlaceItNamed() async throws {
        let file = try await open("a.sh", "echo b.txt:2:1\n")
        try Data("one\ntwo\n".utf8).write(to: root.appendingPathComponent("b.txt"))
        await store.runFile(file)
        store.open(place: "b.txt", line: 2, column: 1, from: file)
        XCTAssertEqual(store.active?.path, "b.txt")
        store.open(place: root.appendingPathComponent("a.sh").path, line: 1, column: 1, from: file)
        XCTAssertEqual(store.active?.path, "a.sh")
    }
}
