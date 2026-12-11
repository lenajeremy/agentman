import AppKit
import SwiftUI
import XCTest
@testable import Agentman

/// The ask card: its rows, its words, and its keys, pressed in a window and
/// checked against what reaches the daemon.
@MainActor
final class AskCardTests: XCTestCase {
    private let approval = Question(id: "q1", prompt: "Do you want to proceed?", title: "Bash command", detail: "npm install pdf-lib", options: [
        QuestionOption(key: "1", label: "Yes"),
        QuestionOption(key: "2", label: "Yes, and don't ask again for npm install"),
        QuestionOption(key: "3", label: "No, and tell Claude what to do differently (esc)", withText: true),
    ])

    // An option that takes a note is a line to type on, in its place; an
    // answer of your own is one more at the end; several to tick are ticks.
    func testRowsFollowTheQuestion() {
        let rows = AskRow.make(approval)
        XCTAssertEqual(rows.count, 3)
        guard case .typing(let option?, let placeholder, needsWords: false) = rows[2] else { return XCTFail("the note row is a line to type on") }
        XCTAssertEqual(option.key, "3")
        XCTAssertEqual(placeholder, "No, and tell Claude what to do differently…")

        let own = Question(id: "q2", prompt: "Which?", options: [QuestionOption(key: "a", label: "A")], custom: true)
        guard case .typing(nil, let something, needsWords: true)? = AskRow.make(own).last else { return XCTFail("an answer of your own comes last") }
        XCTAssertEqual(something, "Something else…")
        guard case .typing(nil, let only, _)? = AskRow.make(Question(id: "q3", prompt: "Name?", options: [], custom: true)).first else {
            return XCTFail("a question with no options is a line to type on")
        }
        XCTAssertEqual(only, "Type your answer…")

        let ticks = AskRow.make(Question(id: "q4", prompt: "Which?", options: [QuestionOption(key: "a", label: "A"), QuestionOption(key: "b", label: "B")],
                                         multiple: true, custom: true))
        XCTAssertEqual(ticks.count, 2)
        guard case .tick = ticks[0] else { return XCTFail("several to tick are ticks") }
    }

    // Antigravity carries a note on its "Yes", Kiro on its "No": those stay
    // one click, and the note gets a line of its own after the choices,
    // which sends nothing while empty.
    func testANoteOnAPlainChoiceGetsALineOfItsOwn() {
        let antigravity = Question(id: "ag", prompt: "Run command?", title: "Bash command", detail: "ls", options: [
            QuestionOption(key: "1", label: "Yes", withText: true), QuestionOption(key: "2", label: "No"),
        ])
        let rows = AskRow.make(antigravity)
        XCTAssertEqual(rows.count, 3)
        guard case .choice(let yes) = rows[0], yes.key == "1" else { return XCTFail("Yes stays one click") }
        guard case .typing(let noted?, let prompt, needsWords: true) = rows[2], noted.key == "1" else { return XCTFail("its note has a line") }
        XCTAssertEqual(prompt, "Yes, with instructions…")

        let kiro = Question(id: "k", prompt: "Allow?", options: [QuestionOption(key: "y", label: "Yes"), QuestionOption(key: "n", label: "No", withText: true)])
        guard case .typing(_, let why, needsWords: true)? = AskRow.make(kiro).last else { return XCTFail("Kiro's reason has a line") }
        XCTAssertEqual(why, "No, with a reason…")

        let cursor = Question(id: "c", prompt: "Run?", options: [QuestionOption(key: "y", label: "Run"),
                                                                QuestionOption(key: "s", label: "Skip & tell the agent what to do instead", withText: true)])
        XCTAssertEqual(AskRow.make(cursor).count, 2)
        guard case .typing(_, _, needsWords: false) = AskRow.make(cursor)[1] else { return XCTFail("Cursor's note is its row") }
    }

    // The row lit first: the answer given before, Agentman's pick, the
    // agent's own, a yes, else the first.
    func testTheLikelyAnswerIsLitFirst() {
        let options = [QuestionOption(key: "n", label: "No"), QuestionOption(key: "p", label: "PDF (Recommended)"),
                       QuestionOption(key: "y", label: "Yes, go on")]
        let question = Question(id: "q", prompt: "?", options: options)
        let rows = AskRow.make(question)
        XCTAssertEqual(AskRow.likely(question, in: rows, suggested: "y"), 2)
        XCTAssertEqual(AskRow.likely(question, in: rows, suggested: nil), 1)
        var given = question
        given.options[0].checked = true
        XCTAssertEqual(AskRow.likely(given, in: AskRow.make(given), suggested: "y"), 0)
        let plain = Question(id: "q", prompt: "?", options: [QuestionOption(key: "a", label: "Red"), QuestionOption(key: "b", label: "Blue")])
        XCTAssertEqual(AskRow.likely(plain, in: AskRow.make(plain), suggested: nil), 0)
        XCTAssertEqual(AskRow.clean("PDF (Recommended)"), "PDF")
        XCTAssertTrue(AskRow.recommends("PDF (recommended)"))
    }

    // Each agent's way of asking reads the same: a sentence, the command,
    // and its reasons in words.
    func testEveryAgentsPermissionReadsTheSameWay() {
        // Claude: the kind over the command and what it does.
        let claude = AskWords.make(Question(id: "c", prompt: "Do you want to proceed?", title: "Bash command",
                                            detail: "npm install pdf-lib\nInstall the PDF library", options: []), agent: "Claude")
        XCTAssertEqual(claude, AskWords(heading: "Claude wants to run a command", command: "npm install pdf-lib", notes: ["Install the PDF library"]))

        // Codex: "$ command" where the question goes, and a reason.
        let codex = AskWords.make(Question(id: "x", prompt: "$ npm install pdf-lib",
                                           detail: "Would you like to run the following command?\n\nReason: PDF export needs it", options: []), agent: "Codex")
        XCTAssertEqual(codex, AskWords(heading: "Codex wants to run a command", command: "npm install pdf-lib", notes: ["Reason: PDF export needs it"]))
        let edits = AskWords.make(Question(id: "x", prompt: "Would you like to make the following edits?", options: []), agent: "Codex")
        XCTAssertEqual(edits, AskWords(heading: "Codex wants to change files"))

        // OpenCode: "Permission", "Allow bash?", and its scope.
        let opencode = AskWords.make(Question(id: "o", prompt: "Allow bash?", title: "Permission",
                                              detail: "Requested scope:\nls -la\n\nContext:\n{\"cwd\": \"/tmp\"}", options: []), agent: "OpenCode")
        XCTAssertEqual(opencode.heading, "OpenCode wants to run a command")
        XCTAssertEqual(opencode.command, "ls -la")
        XCTAssertEqual(opencode.code, "Context:\n{\"cwd\": \"/tmp\"}")
        XCTAssertEqual(opencode.notes, [])

        // Muse: the ask as the title, the reviewer's reason as the prompt.
        let muse = AskWords.make(Question(id: "m", prompt: "It writes outside the project.", title: "Allow shell?",
                                          detail: "rm -rf build", options: []), agent: "Muse")
        XCTAssertEqual(muse, AskWords(heading: "Muse wants to run a command", command: "rm -rf build", notes: ["It writes outside the project."]))

        // A change shown as written, and the question that names the file.
        let edit = AskWords.make(Question(id: "e", prompt: "Do you want to make this edit to migrate.sql?", title: "Edit file",
                                          detail: "- a\n+ b", options: []), agent: "Claude")
        XCTAssertEqual(edit, AskWords(heading: "Claude wants to change a file", code: "- a\n+ b", notes: ["Do you want to make this edit to migrate.sql?"]))

        // A title of its own stays; a prompt that only repeats the command goes.
        let push = AskWords.make(Question(id: "p", prompt: "Run git push origin main?", title: "Wants to push to main",
                                          detail: "git push origin main", options: []), agent: "Codex")
        XCTAssertEqual(push, AskWords(heading: "Wants to push to main", code: "git push origin main"))
        XCTAssertEqual(AskWords.make(Question(id: "t", prompt: "Do you trust this folder?", title: "Workspace trust", detail: "/tmp/x", options: []),
                                     agent: "Claude").heading, "Do you trust this folder?")
        XCTAssertEqual(AskWords.make(Question(id: "g", prompt: "Allow this action?", title: "Permission", options: []), agent: "Kiro").heading,
                       "Kiro needs approval")

        XCTAssertTrue(AskCard.saysOnlyProceed("Do you want to proceed?"))
        XCTAssertTrue(AskCard.saysOnlyProceed("Run this command?"))
        XCTAssertTrue(AskCard.saysOnlyProceed("Run command?"))
        XCTAssertFalse(AskCard.saysOnlyProceed("Do you want to make this edit to migrate.sql?"))

        // Antigravity: leading Reason line separates cleanly from the command and redundant prompt drops.
        let ag = AskWords.make(
            Question(
                id: "ag-cmd",
                prompt: "Run this command?",
                title: "Run command",
                detail: "Reason: Deletes and overwrites /Applications/Glassine.app outside the workspace.\nrm -rf /Applications/Glassine.app && ditto build/Glassine.app /Applications/Glassine.app",
                options: []
            ),
            agent: "Antigravity"
        )
        XCTAssertEqual(ag.heading, "Antigravity wants to run a command")
        XCTAssertEqual(ag.command, "rm -rf /Applications/Glassine.app && ditto build/Glassine.app /Applications/Glassine.app")
        XCTAssertEqual(ag.notes, ["Reason: Deletes and overwrites /Applications/Glassine.app outside the workspace."])
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertEqual(AskCard.waiting(now.addingTimeInterval(-720), now: now), "waiting 12m")
        XCTAssertEqual(AskCard.waiting(now.addingTimeInterval(-5), now: now), "just asked")
        XCTAssertEqual(AskCard.shortName("claude"), "Claude")
    }

    // MARK: - Keys

    /// What reached the daemon.
    private final class Sent: @unchecked Sendable {
        private let lock = NSLock()
        private var requests: [DaemonRequest] = []
        func add(_ request: DaemonRequest) { lock.withLock { requests.append(request) } }
        var all: [DaemonRequest] { lock.withLock { requests } }
    }

    private func open(_ question: Question) throws -> (NSWindow, Sent) {
        let sent = Sent()
        let client = DaemonClient(socketPath: "/nonexistent/agentman-ask.sock")
        client.answer = { request in
            sent.add(request)
            return DaemonEvent(type: "ok")
        }
        let store = AgentsStore(client: client)
        var list = DaemonEvent(type: "sessions")
        list.sessions = [Session(id: "s", kind: "claude", name: "Add PDF export", cwd: NSTemporaryDirectory(), state: .waitingInput,
                                 inject: "tmux", lastActivityAt: Int64(Date().timeIntervalSince1970 * 1000), question: question)]
        store.apply(list)
        store.selection = .agent("s")
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 760), styleMask: [.titled, .closable, .resizable],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.contentView = NSHostingView(rootView: ContentView().environment(store).frame(width: 1100, height: 760))
        window.makeKeyAndOrderFront(nil)
        settle(1.0)
        return (window, sent)
    }

    private func settle(_ seconds: TimeInterval, until done: () -> Bool = { false }) {
        let deadline = Date().addingTimeInterval(seconds)
        while !done(), Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.015))
        }
    }

    private func press(_ window: NSWindow, _ characters: String, code: UInt16) {
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                         windowNumber: window.windowNumber, context: nil, characters: characters,
                                         charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!
            window.sendEvent(event)
        }
        settle(0.15)
    }

    private func answered(_ sent: Sent) -> DaemonRequest? {
        sent.all.last { $0.type == .answerQuestion || $0.type == .closeQuestion }
    }

    // A number picks its row at once.
    func testANumberAnswersAtOnce() throws {
        let (window, sent) = try open(approval)
        defer { window.orderOut(nil) }
        press(window, "2", code: 19)
        settle(1.0) { answered(sent) != nil }
        XCTAssertEqual(answered(sent)?.optionKey, "2")
    }

    // ↓ lights the next row and Return answers it: the yes is lit first.
    func testArrowsChooseAndReturnAnswers() throws {
        let (window, sent) = try open(approval)
        defer { window.orderOut(nil) }
        press(window, String(UnicodeScalar(NSDownArrowFunctionKey)!), code: 125)
        press(window, "\r", code: 36)
        settle(1.0) { answered(sent) != nil }
        XCTAssertEqual(answered(sent)?.optionKey, "2")
    }

    // Return on the note row with nothing typed sends its option alone;
    // typed words go with it.
    func testTheNoteRowSendsItsOption() throws {
        let (window, sent) = try open(approval)
        defer { window.orderOut(nil) }
        press(window, "3", code: 20)
        press(window, "\r", code: 36)
        settle(1.0) { answered(sent) != nil }
        XCTAssertEqual(answered(sent)?.optionKey, "3")
        XCTAssertNil(answered(sent)?.answerText)
    }

    // An answer of your own: its number goes to its line, the words typed
    // there go on Return.
    func testWordsTypedAreTheAnswer() throws {
        let own = Question(id: "q-own", prompt: "Which format?", options: [QuestionOption(key: "a", label: "PNG"), QuestionOption(key: "b", label: "PDF")],
                           custom: true)
        let (window, sent) = try open(own)
        defer { window.orderOut(nil) }
        press(window, "3", code: 20)
        for (letter, code) in [("S", UInt16(1)), ("V", 9), ("G", 5)] { press(window, letter, code: code) }
        press(window, "\r", code: 36)
        settle(1.0) { answered(sent) != nil }
        XCTAssertNil(answered(sent)?.optionKey)
        XCTAssertEqual(answered(sent)?.answerText, "SVG")
    }

    // ↑ from an empty line goes back to the choices.
    func testUpFromTheLineGoesBackToTheChoices() throws {
        let (window, sent) = try open(approval)
        defer { window.orderOut(nil) }
        press(window, "3", code: 20)
        press(window, String(UnicodeScalar(NSUpArrowFunctionKey)!), code: 126)
        press(window, "\r", code: 36)
        settle(1.0) { answered(sent) != nil }
        XCTAssertEqual(answered(sent)?.optionKey, "2")
    }

    // Several to tick: a number or Space ticks, Return sends them all, in
    // the order listed.
    func testSpaceTicksAndReturnSends() throws {
        let several = Question(id: "q-many", prompt: "What goes in?", options: [
            QuestionOption(key: "a", label: "Pages"), QuestionOption(key: "b", label: "Names"), QuestionOption(key: "c", label: "Comments"),
        ], multiple: true)
        let (window, sent) = try open(several)
        defer { window.orderOut(nil) }
        // A number ticks its row at once; Space ticks the lit one.
        press(window, "3", code: 20)
        press(window, String(UnicodeScalar(NSUpArrowFunctionKey)!), code: 126)
        press(window, String(UnicodeScalar(NSUpArrowFunctionKey)!), code: 126)
        press(window, " ", code: 49)
        press(window, "\r", code: 36)
        settle(1.0) { !sent.all.isEmpty }
        XCTAssertEqual(sent.all.last?.optionKeys, ["a", "c"])
    }

    // Escape closes a question the agent allows to be left for later.
    func testEscapeClosesForLater() throws {
        var own = Question(id: "q-own", prompt: "Which format?", options: [QuestionOption(key: "a", label: "PNG"), QuestionOption(key: "b", label: "PDF")],
                           custom: true)
        own.closable = true
        let (window, sent) = try open(own)
        defer { window.orderOut(nil) }
        press(window, "\u{1B}", code: 53)
        settle(1.0) { answered(sent) != nil }
        XCTAssertEqual(answered(sent)?.type, .closeQuestion)
    }
}

final class StepSummaryTests: XCTestCase {
    func testToolsWithoutAKindCountTogether() {
        let kinds = ["ToolSearch", "Bash", "mcp__paper__get_guide", "AskUserQuestion", "Bash"].map { ToolKind($0) }
        XCTAssertEqual(ToolRun.phrases(kinds), ["Used 3 tools", "Ran 2 commands"])
    }
}
