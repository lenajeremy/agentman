import AppKit
import XCTest
@testable import Agentman

/// The Mac's keys for a line of text, pressed in a terminal with a real
/// program on its pty.
@MainActor
final class TerminalKeysTests: XCTestCase {
    private var session: TerminalSession!
    private var window: NSWindow!

    override func tearDown() async throws {
        session?.terminate()
        window?.orderOut(nil)
        session = nil
        window = nil
    }

    private func open(_ command: [String]) {
        session = TerminalSession(folder: FileManager.default.temporaryDirectory, number: 1, command: command)
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 320), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.contentView = session.view
        window.orderFrontRegardless()
        window.makeFirstResponder(session.view)
    }

    private var screen: String {
        let terminal = session.view.getTerminal()
        return (0..<terminal.rows).compactMap { terminal.getLine(row: $0)?.translateToString(trimRight: true) }
            // A cell nothing was ever put in, which tmux jumps over.
            .joined(separator: "\n").replacingOccurrences(of: "\0", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Waits for the screen to show it: a program takes a moment to draw.
    private func shows(_ text: String, line: UInt = #line) {
        let deadline = Date().addingTimeInterval(8)
        while Date() < deadline, !screen.hasSuffix(text) { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        XCTAssertTrue(screen.hasSuffix(text), "wanted \(text.debugDescription), the screen shows \(screen.debugDescription)", line: line)
    }

    private enum Key: UInt16 { case home = 115, end = 119, left = 123, right = 124, delete = 51 }

    /// Presses a key as the keyboard does. Those the terminal takes for
    /// itself go through the app, which is where it takes them; the app
    /// gives the rest to the window in front, which this one never is.
    private func press(_ key: Key, _ flags: NSEvent.ModifierFlags = []) throws {
        let (code, extra): (Int, NSEvent.ModifierFlags) = switch key {
        case .home: (NSHomeFunctionKey, .function)
        case .end: (NSEndFunctionKey, .function)
        case .left: (NSLeftArrowFunctionKey, [.function, .numericPad])
        case .right: (NSRightArrowFunctionKey, [.function, .numericPad])
        case .delete: (0x7f, [])
        }
        let text = String(UnicodeScalar(UInt32(code))!)
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags.union(extra), timestamp: ProcessInfo.processInfo.systemUptime,
                                                   windowNumber: window.windowNumber, context: nil, characters: text, charactersIgnoringModifiers: text,
                                                   isARepeat: false, keyCode: key.rawValue))
        if session.view.lineKey(event) != nil { NSApp.sendEvent(event) } else { session.view.keyDown(with: event) }
    }

    // zsh as it comes, without anyone's settings: Home and End mean nothing
    // to it, and neither did they in the terminal.
    func testTheKeysForALineWorkInAShell() throws {
        open(["/usr/bin/env", "PS1=> ", "/bin/zsh", "-f", "-i"])
        shows(">")
        session.view.send(txt: "one two")
        shows("> one two")
        try press(.home)
        session.view.send(txt: "a")
        shows("> aone two")
        try press(.end)
        session.view.send(txt: "b")
        shows("> aone twob")
        try press(.left, .command)
        session.view.send(txt: "c")
        shows("> caone twob")
        try press(.right, .command)
        session.view.send(txt: "d")
        shows("> caone twobd")
        try press(.left)
        session.view.send(txt: "e")
        shows("> caone twobed")
        try press(.delete)
        shows("> caone twobd")
        try press(.home)
        shows("> caone twobd")
        try press(.delete, .command)
        shows(">")
        session.view.send(txt: "new")
        shows("> new")
    }

    // bash's ⌃U clears only what is before the cursor.
    func testClearingALineInBashTakesAllOfIt() throws {
        open(["/usr/bin/env", "PS1=> ", "/bin/bash", "--norc", "--noprofile", "-i"])
        shows(">")
        session.view.send(txt: "one two")
        shows("> one two")
        try press(.home)
        try press(.delete, .command)
        session.view.send(txt: "new")
        shows("> new")
    }

    /// A tmux server of the test's own, with zsh in a session, shown in the
    /// terminal. Answers how to give it more commands.
    private func openTmux(_ settings: [String]...) throws -> ([String]) throws -> Void {
        guard let tmux = ["/opt/homebrew/bin/tmux", "/usr/local/bin/tmux"].first(where: FileManager.default.isExecutableFile) else {
            throw XCTSkip("tmux isn't installed")
        }
        let socket = FileManager.default.temporaryDirectory.appendingPathComponent("am-keys-\(UUID().uuidString.prefix(8)).sock").path
        func run(_ arguments: [String]) throws {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: tmux)
            process.arguments = ["-S", socket, "-f", "/dev/null"] + arguments
            process.environment = ProcessInfo.processInfo.environment.filter { $0.key != "TMUX" }
            try process.run()
            process.waitUntilExit()
        }
        addTeardownBlock {
            try? run(["kill-server"])
            try? FileManager.default.removeItem(atPath: socket)
        }
        try run(["new-session", "-d", "-s", "the keys", "-x", "80", "-y", "20", "/usr/bin/env", "PS1=> ", "/bin/zsh", "-f", "-i"])
        try run(["set-option", "-g", "status", "off"])
        for setting in settings { try run(["set-option", "-g"] + setting) }
        open([tmux, "-S", socket, "attach-session", "-t", "=the keys"])
        shows(">")
        return run
    }

    // An agent's terminal is tmux: a shell in it, once the agent has ended,
    // gets the keys a shell knows, and any other program the real ones.
    func testTheKeysInAShellAndAProgramInTmux() throws {
        _ = try openTmux()
        try typeAlongTheLine()
        session.view.send(txt: "cat -v\r")
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        try press(.home)
        try press(.right, .command)
        // As tmux names Home and End to the programs in it.
        shows("^[[1~^[[4~")
    }

    // ⌃A is many people's tmux prefix: sent as typed, tmux would take it for
    // the start of a command, and the next key with it.
    func testTheKeysWorkWhereTmuxHasThemForItself() throws {
        for prefix in ["C-a", "C-e", "C-u"] {
            _ = try openTmux(["prefix", prefix])
            try typeAlongTheLine()
            session.terminate()
            window.orderOut(nil)
        }
        _ = try openTmux(["prefix2", "C-a"])
        try typeAlongTheLine()
    }

    // Another session picked in tmux itself: the keys are for that one.
    func testTheKeysAreForTheTmuxSessionShown() throws {
        let run = try openTmux()
        try run(["new-session", "-d", "-s", "other", "cat", "-v"])
        try run(["switch-client", "-t", "=other"])
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        try press(.home)
        shows("^[[1~")
        try run(["switch-client", "-t", "=the keys"])
        shows(">")
        try typeAlongTheLine()
    }

    /// Types and moves at an empty prompt, and leaves it empty.
    private func typeAlongTheLine(line: UInt = #line) throws {
        session.view.send(txt: "one two")
        shows("> one two", line: line)
        try press(.home)
        session.view.send(txt: "a")
        shows("> aone two", line: line)
        try press(.right, .command)
        session.view.send(txt: "b")
        shows("> aone twob", line: line)
        try press(.left, .command)
        try press(.delete, .command)
        session.view.send(txt: "c")
        shows("> c", line: line)
        try press(.delete, .command)
        shows(">", line: line)
    }

    func testReadsTheTmuxServerFromItsCommand() {
        XCTAssertEqual(TmuxClient(["tmux", "-L", "agentman", "attach-session", "-t", "=claude 1"])?.server, ["-L", "agentman"])
        XCTAssertEqual(TmuxClient(["/opt/homebrew/bin/tmux", "attach-session", "-t", "=a"])?.server, [])
        XCTAssertNil(TmuxClient(nil))
        XCTAssertNil(TmuxClient(["/bin/zsh"]))
        XCTAssertNil(TmuxClient(["tmux", "new-session"]))
    }

    // `cat` stands in for a program with the whole screen: the pty shows
    // what reaches it. It gets the keys themselves.
    func testAProgramWithTheWholeScreenGetsTheRealKeys() throws {
        open(["/bin/cat"])
        RunLoop.main.run(until: Date().addingTimeInterval(1))
        session.view.feed(text: "\u{1b}[?1049h\u{1b}[H")
        try press(.home)
        shows("^[[H")
        try press(.right, .command)
        shows("^[[H^[[F")
        session.view.feed(text: "\u{1b}[?1h")
        try press(.left, .command)
        shows("^[[H^[[F^[OH")
        try press(.end)
        shows("^[[H^[[F^[OH^[OF")
    }
}
