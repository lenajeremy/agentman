import XCTest
@testable import Agentman

@MainActor
final class CommandRunTests: XCTestCase {
    private var root: URL!
    private var store: EditorStore!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("runs-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        store = EditorStore(root: root)
    }

    override func tearDown() async throws {
        for session in store.terminals { store.closeTerminal(session) }
        try? FileManager.default.removeItem(at: root)
    }

    private func command(_ line: String, id: String = "c", folder: String = "") -> ProjectCommand {
        ProjectCommand(id: id, name: id, command: line, icon: .run, folder: folder)
    }

    private func wait(_ seconds: TimeInterval = 10, _ what: String = "", file: StaticString = #filePath, line: UInt = #line, _ until: () -> Bool) async {
        let end = Date().addingTimeInterval(seconds)
        while !until(), Date() < end { try? await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(until(), "Never happened: \(what)", file: file, line: line)
    }

    private func text(_ session: TerminalSession) -> String {
        String(decoding: session.view.getTerminal().getBufferAsData(), as: UTF8.self)
    }

    /// As one line: a long path wraps.
    private func unwrapped(_ session: TerminalSession) -> String {
        text(session).filter { !$0.isNewline }
    }

    func testExitStatusesAsShellsCountThem() {
        XCTAssertEqual(CommandRun.exitCode(0), 0)
        XCTAssertEqual(CommandRun.exitCode(256), 1)
        XCTAssertEqual(CommandRun.exitCode(127 << 8), 127)
        XCTAssertEqual(CommandRun.exitCode(SIGKILL), 137)
    }

    func testACommandPassesOrFailsInATabThatStays() async throws {
        store.run(command("echo hello && pwd", id: "good"))
        let good = try XCTUnwrap(store.tab(of: "good"))
        XCTAssertTrue(store.showTerminal)
        XCTAssertEqual(store.terminals.count, 1, "No shell opened beside it")
        await wait { good.run?.state == .passed }
        await wait(3, "its output") { self.text(good).contains("hello") }
        XCTAssertTrue(text(good).contains("❯ echo hello && pwd"))
        XCTAssertTrue(unwrapped(good).contains(root.lastPathComponent))

        store.run(command("exit 3", id: "bad"))
        let bad = try XCTUnwrap(store.tab(of: "bad"))
        await wait { bad.run?.state == .failed(3) }
        XCTAssertEqual(store.terminals.count, 2)
        XCTAssertEqual(store.activeTerminalID, bad.id)
    }

    func testAgainUsesTheSameTab() async throws {
        store.run(command("true", id: "a"))
        store.run(command("true", id: "b"))
        let first = try XCTUnwrap(store.tab(of: "a"))
        await wait { first.run?.state == .passed }
        store.run(command("exit 1", id: "a"))
        XCTAssertEqual(store.terminals.map { $0.run?.command.id }, ["a", "b"])
        await wait { self.store.tab(of: "a")?.run?.state == .failed(1) }
        XCTAssertNotEqual(store.tab(of: "a")?.id, first.id)
        XCTAssertEqual(store.activeTerminalID, store.tab(of: "a")?.id)
    }

    /// A dev server is npm's child, and what holds the port.
    func testStoppingEndsWhatItStarted() async throws {
        store.run(command("sleep 300 & echo child $!; sleep 301", id: "dev"))
        let session = try XCTUnwrap(store.tab(of: "dev"))
        await wait { session.run?.group != nil && self.text(session).firstMatch(of: #/child \d+/#) != nil }
        let group = try XCTUnwrap(session.run?.group)
        XCTAssertTrue(ProcessGroup.isAlive(group))
        store.stop(command("", id: "dev"))
        await wait(4) { session.run?.state == .stopped }
        await wait(4, "all of it gone") { !ProcessGroup.isAlive(group) }
        XCTAssertNil(session.run?.result, "Stopped by the user: neither a tick nor a cross")
        XCTAssertEqual(store.terminals.count, 1, "The tab stays")
    }

    func testOneThatIgnoresBeingAskedIsKilled() async throws {
        store.run(command("trap '' INT TERM; echo ready; while true; do sleep 0.1; done", id: "deaf"))
        let session = try XCTUnwrap(store.tab(of: "deaf"))
        await wait { self.text(session).contains("ready\n") || self.text(session).contains("ready ") }
        let group = try XCTUnwrap(session.run?.group)
        store.stop(command("", id: "deaf"))
        XCTAssertEqual(session.run?.stopping, true)
        await wait(9) { session.run?.state == .stopped && !ProcessGroup.isAlive(group) }
    }

    func testRunningAgainWaitsForTheLastToBeGone() async throws {
        let line = "if [ -e lock ]; then echo busy; exit 9; fi; touch lock; trap 'sleep 0.4; rm lock; exit 0' INT; echo up; while true; do sleep 0.05; done"
        store.run(command(line, id: "dev"))
        let first = try XCTUnwrap(store.tab(of: "dev"))
        await wait { FileManager.default.fileExists(atPath: self.root.appendingPathComponent("lock").path) }
        try await Task.sleep(for: .milliseconds(150))
        store.run(command(line, id: "dev"))
        store.run(command(line, id: "dev"))
        XCTAssertTrue(store.startingAgain.contains("dev"))
        await wait { self.store.tab(of: "dev")?.id != first.id }
        let second = try XCTUnwrap(store.tab(of: "dev"))
        await wait { self.text(second).contains("up") }
        XCTAssertEqual(second.run?.state, .running)
        XCTAssertEqual(store.terminals.count, 1)
    }

    func testClosingTheTabEndsIt() async throws {
        store.run(command("sleep 300 & echo child; sleep 301", id: "dev"))
        let session = try XCTUnwrap(store.tab(of: "dev"))
        await wait { session.run?.group != nil && self.text(session).firstMatch(of: #/child\s*\n/#) != nil }
        let group = try XCTUnwrap(session.run?.group)
        store.closeTerminal(session)
        XCTAssertFalse(store.showTerminal)
        await wait(6) { !ProcessGroup.isAlive(group) }
    }

    func testItRunsInItsFolderAndSaysWhenThatIsGone() async throws {
        try FileManager.default.createDirectory(at: root.appendingPathComponent("apps/web"), withIntermediateDirectories: true)
        store.run(command("pwd", id: "in", folder: "apps/web"))
        let session = try XCTUnwrap(store.tab(of: "in"))
        await wait { session.run?.state == .passed }
        await wait(3, "its folder") { self.unwrapped(session).contains("apps/web") }
        store.run(command("pwd", id: "gone", folder: "apps/old"))
        XCTAssertEqual(store.tab(of: "gone")?.run?.state, .failed(-1))
    }

    func testFilesAreSavedFirstButNotOverSomeoneElses() async throws {
        let file = root.appendingPathComponent("a.txt"), other = root.appendingPathComponent("b.txt")
        try Data("old".utf8).write(to: file)
        try Data("old".utf8).write(to: other)
        store.open("a.txt")
        store.open("b.txt")
        for document in store.documents { document.text = "mine" }
        try await Task.sleep(for: .milliseconds(20))
        try Data("theirs".utf8).write(to: other)
        store.documents.forEach { $0.checkDisk() }
        store.run(command("cat a.txt b.txt", id: "cat"))
        let session = try XCTUnwrap(store.tab(of: "cat"))
        await wait { self.text(session).contains("minetheirs") }
        XCTAssertTrue(store.documents.last?.isDirty == true)
    }

    func testTheTickGoesWhenTheCodeChanges() async throws {
        store.run(command("true", id: "test"))
        let run = try XCTUnwrap(store.tab(of: "test")?.run)
        await wait { run.result == .passed }
        store.codeChanged()
        XCTAssertNil(run.result)
        XCTAssertEqual(run.state, .passed)
    }

    /// An agent editing a file counts; what the command wrote doesn't.
    func testTheTickGoesWhenAnAgentEditsButNotForWhatTheCommandWrote() async throws {
        func git(_ words: String...) async { _ = await Git.run(["-c", "user.name=t", "-c", "user.email=t@t"] + words, in: root) }
        try Data("one".utf8).write(to: root.appendingPathComponent("a.txt"))
        await git("init", "-q")
        await git("add", "-A")
        await git("commit", "-qm", "a")
        await store.refresh()
        store.run(command("echo built > out.txt", id: "build"))
        let run = try XCTUnwrap(store.tab(of: "build")?.run)
        await wait { run.result == .passed }
        await store.refresh()
        await store.refresh()
        XCTAssertEqual(run.result, .passed, "out.txt is its own")
        await git("add", "out.txt")
        await git("commit", "-qm", "b")
        await store.refresh()
        XCTAssertEqual(run.result, .passed, "A commit changes no code")
        try Data("two".utf8).write(to: root.appendingPathComponent("a.txt"))
        await store.refresh()
        XCTAssertNil(run.result)
    }

    func testAServedPageIsFoundAndOpenedOnceItAnswers() async throws {
        var opened: [URL] = []
        let before = LocalPage.open
        LocalPage.open = { opened.append($0) }
        defer { LocalPage.open = before }
        let port = Int.random(in: 42000...48000)
        var serve = command("echo 'Local: http://localhost:\(port)/app'; sleep 0.5; exec python3 -m http.server \(port) --bind 127.0.0.1", id: "dev")
        serve.opensPage = true
        store.run(serve)
        let run = try XCTUnwrap(store.tab(of: "dev")?.run)
        await wait { run.page != nil }
        XCTAssertEqual(run.page?.absoluteString, "http://localhost:\(port)/app")
        XCTAssertEqual(opened, [], "Not before it answers")
        await wait { !opened.isEmpty }
        XCTAssertEqual(opened.map(\.absoluteString), ["http://localhost:\(port)/app"])
        store.stop(serve)
        await wait { run.page == nil }
    }

    func testPagesInWhatCommandsPrint() {
        func page(_ text: String) -> String? {
            var finder = PageFinder()
            var last: URL?
            // In pieces, as a terminal gets it.
            for start in stride(from: 0, to: text.utf8.count, by: 7) {
                if let found = finder.read(Array(text.utf8)[start..<min(start + 7, text.utf8.count)]) { last = found }
            }
            return last?.absoluteString
        }
        XCTAssertEqual(page("  \u{1b}[32m➜\u{1b}[39m  \u{1b}[1mLocal\u{1b}[22m:   \u{1b}[36mhttp://localhost:\u{1b}[1m5173\u{1b}[22m/\u{1b}[39m\r\n  ➜  Network: http://192.168.1.4:5173/\r\n"), "http://localhost:5173/")
        XCTAssertEqual(page("   - Local:        http://localhost:3000\r\n"), "http://localhost:3000")
        XCTAssertEqual(page("Serving HTTP on 0.0.0.0 port 8000 (http://0.0.0.0:8000/) ...\n"), "http://localhost:8000/")
        XCTAssertEqual(page("Example app listening on port 3000\n"), "http://localhost:3000")
        XCTAssertEqual(page("2026/12/24 listening on :8080\n"), "http://localhost:8080")
        XCTAssertEqual(page("Calling http://localhost:9000/api\nServer ready at http://localhost:4000.\n"), "http://localhost:4000", "The one being served")
        XCTAssertNil(page("Debugger listening on ws://127.0.0.1:9229/abc\n"))
        XCTAssertNil(page("listening on IPv4 address \"0.0.0.0\", port 5432\n"))
        XCTAssertNil(page("see http://localhost.example.com:80/ and https://vite.dev\n"))
        XCTAssertNil(page("http://localhost:51"), "Not until the line ends")
        XCTAssertNil(page("main.go:1234 listening\n"))
    }

    func testTheUsersEnvironmentIsRead() async throws {
        let values = try XCTUnwrap(UserEnvironment.parse(Data("noise\0AGENTMAN_ENVIRONMENT_FOLLOWS\0PATH=/a:/b\0MANY=one\ntwo=2\0PWD=/x\0".utf8)))
        XCTAssertEqual(values, ["PATH": "/a:/b", "MANY": "one\ntwo=2"])
        XCTAssertNil(UserEnvironment.parse(Data("PATH=/a\0".utf8)))
        // A shell of the test's own, whose startup never ends.
        let hang = root.appendingPathComponent("hang.sh")
        try Data("#!/bin/sh\ntrap '' TERM\nwhile true; do sleep 0.1; done\n".utf8).write(to: hang)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hang.path)
        let started = Date()
        let none = await UserEnvironment.ask(hang.path, in: root, timeout: 0.5)
        XCTAssertNil(none)
        XCTAssertLessThan(Date().timeIntervalSince(started), 3)
    }
}
