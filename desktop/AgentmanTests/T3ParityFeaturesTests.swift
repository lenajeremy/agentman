import AppKit
import SwiftUI
import WebKit
import XCTest
@testable import Agentman

@MainActor
final class T3ParityFeaturesTests: XCTestCase {
    /// What the app asked for. It asks from several tasks at once, and two
    /// adding to one list together ended the test app.
    private final class Asked: @unchecked Sendable {
        private let door = NSLock()
        private var requests: [DaemonRequest] = []
        func add(_ request: DaemonRequest) { door.withLock { requests.append(request) } }
        var all: [DaemonRequest] { door.withLock { requests } }
    }


    // MARK: - 1. Side chats (/btw), lineage, and top-level filtering

    func testSlashCommandsRecognizeBtwAndSide() {
        XCTAssertEqual(SlashCommands.send("/btw does this need a lock?", commands: []), .sideChat("does this need a lock?"))
        XCTAssertEqual(SlashCommands.send("/side", commands: []), .sideChat(""))
        XCTAssertEqual(SlashCommands.send("  /BTW   check auth  ", commands: []), .sideChat("check auth"))
        XCTAssertEqual(SlashCommands.send("/model", commands: []), .model)
        XCTAssertEqual(SlashCommands.send("normal message", commands: []), .message)

        let slash = SlashCommands(includeBuiltins: true) { .success([]) }
        XCTAssertTrue(slash.commands.contains { $0.name == "btw" })
        XCTAssertTrue(slash.commands.contains { $0.name == "side" })
    }

    func testSideChatsAreHiddenFromSidebarTodayAndBoard() {
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        let parent = Session(id: "claude:p1", kind: "claude", name: "Main task", cwd: "/tmp/repo", state: .idle, lastActivityAt: now)
        let side = Session(id: "claude:s1", kind: "claude", name: "Quick check", cwd: "/tmp/repo", state: .busy, lastActivityAt: now + 10,
                           parentSessionId: "claude:p1", relation: "side")
        let fork = Session(id: "claude:f1", kind: "claude", name: "Fork: Main task", cwd: "/tmp/repo", state: .idle, lastActivityAt: now + 20,
                           parentSessionId: "claude:p1", relation: "fork")
        let handoff = Session(id: "codex:h1", kind: "codex", name: "Main task", cwd: "/tmp/repo", state: .idle, lastActivityAt: now + 30,
                              parentSessionId: "claude:p1", relation: "handoff")
        let superseded = Session(id: "claude:old", kind: "claude", name: "Main task", cwd: "/tmp/repo", state: .idle, lastActivityAt: now + 5,
                                 supersededBy: "codex:h1")

        XCTAssertTrue(side.isSideChat)
        XCTAssertTrue(fork.isFork)
        XCTAssertTrue(handoff.isHandoff)
        XCTAssertTrue(superseded.isSuperseded)
        XCTAssertTrue(superseded.isHiddenFromLists)

        let all = [parent, side, fork, handoff, superseded]
        let sidebar = SidebarSections.make(all, choices: .init())
        let shownSidebar = Set((sidebar.pinned + sidebar.needsYou + sidebar.working + sidebar.active + sidebar.archived).map(\.id))
        XCTAssertFalse(shownSidebar.contains(side.id), "Side chat must not clutter the sidebar")
        XCTAssertFalse(shownSidebar.contains(superseded.id), "Superseded handoff predecessor must stay hidden so one thread stays one row")
        XCTAssertTrue(shownSidebar.contains(parent.id))
        XCTAssertTrue(shownSidebar.contains(fork.id))
        XCTAssertTrue(shownSidebar.contains(handoff.id))

        let today = TodayAgents.make(all, archived: { _ in false }, news: { _ in false })
        let shownToday = Set((today.needsYou + today.ready + today.working + today.finished).map(\.id))
        XCTAssertFalse(shownToday.contains(side.id), "Side chat must not appear in Today")
        XCTAssertFalse(shownToday.contains(superseded.id), "Superseded session must not appear in Today")

        let board = BoardSections.make(all, choices: .init(), hidden: [])
        let shownBoard = Set((board.needsYou + board.working + board.idle + board.hidden).map(\.id))
        XCTAssertFalse(shownBoard.contains(side.id), "Side chat must not appear on the Board")
        XCTAssertFalse(shownBoard.contains(superseded.id), "Superseded session must not appear on the Board")

        var mutated = parent
        mutated.parentSessionId = "other"
        mutated.relation = "fork"
        XCTAssertNotEqual(parent, mutated)
        XCTAssertFalse(parent.identical(to: mutated))
    }

    // MARK: - 2. Prompt stash, richer mentions (picked vs unpicked PRs), & real MessageTextView

    func testPromptStashRoundTripsTextQuotesAndAttachments() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("stash-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("notes.txt")
        try "hello world".write(to: fileURL, atomically: true, encoding: .utf8)
        let att = try XCTUnwrap(Attachments.make(anyFile: fileURL))
        let quote = ReplyQuote(text: "selected snippet", label: "Side chat", raw: true)

        let stashURL = dir.appendingPathComponent("prompt-stash.json")
        let stash = PromptStash(storageURL: stashURL)
        let saved = stash.stash(text: "Finish the migration", attachments: [att], quotes: [quote], sessionId: "claude:1")
        XCTAssertNotNil(saved)
        XCTAssertEqual(stash.entries.count, 1)

        let reloaded = PromptStash(storageURL: stashURL)
        XCTAssertEqual(reloaded.entries.count, 1)
        let popped = try XCTUnwrap(reloaded.pop())
        XCTAssertEqual(popped.text, "Finish the migration")
        XCTAssertEqual(popped.quotes.count, 1)
        XCTAssertEqual(popped.quotes[0].text, "selected snippet")
        XCTAssertEqual(popped.quotes[0].label, "Side chat")
        XCTAssertEqual(popped.attachments.count, 1)
        XCTAssertEqual(popped.attachments[0].file?.path, fileURL.path)
        XCTAssertTrue(reloaded.entries.isEmpty)
    }

    func testRealMessageTextViewCmdSStashLargePasteAndPickedPRChip() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("mentions-tv-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try "code".write(to: dir.appendingPathComponent("App.swift"), atomically: true, encoding: .utf8)

        let textView = MessageTextView(usingTextLayoutManager: false)
        textView.frame = NSRect(x: 0, y: 0, width: 420, height: 80)
        textView.isEditable = true
        textView.font = NSFont.systemFont(ofSize: 14)

        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 460, height: 140),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView?.addSubview(textView)
        window.makeFirstResponder(textView)
        defer { window.orderOut(nil) }

        // 1. Real ⌘S vs ⇧⌘S gating (main window vs editor panel)
        var stashedCount = 0
        textView.onStash = { stashedCount += 1; return true }
        textView.allowCmdSStash = true
        let cmdS = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                                                  timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                                  characters: "s", charactersIgnoringModifiers: "s", isARepeat: false, keyCode: 1))
        XCTAssertTrue(textView.performKeyEquivalent(with: cmdS))
        XCTAssertEqual(stashedCount, 1)

        textView.allowCmdSStash = false // Editor panel mode: bare ⌘S must pass through to File > Save
        XCTAssertFalse(textView.performKeyEquivalent(with: cmdS))
        XCTAssertEqual(stashedCount, 1)

        let shiftCmdS = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command, .shift],
                                                       timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                                       characters: "S", charactersIgnoringModifiers: "s", isARepeat: false, keyCode: 1))
        XCTAssertTrue(textView.performKeyEquivalent(with: shiftCmdS))
        XCTAssertEqual(stashedCount, 2)

        // 2. Real large paste (>= 32 KiB) triggers onLargePaste; small paste does not
        var pastedLarge: String?
        textView.onLargePaste = { pastedLarge = $0; return true }
        let pb = NSPasteboard(name: .init("agentman-paste-test-\(UUID().uuidString)"))
        defer { pb.releaseGlobally() }

        pb.clearContents()
        pb.setString("small snippet", forType: .string)
        XCTAssertFalse(textView.takeLargePaste(from: pb))
        XCTAssertNil(pastedLarge)

        let huge = String(repeating: "log line 1234567890\n", count: 2000) // 40 KB
        pb.clearContents()
        pb.setString(huge, forType: .string)
        XCTAssertTrue(textView.takeLargePaste(from: pb))
        XCTAssertEqual(pastedLarge, huge)

        // 3. Real #PR picking: typing #22 does NOT prematurely dismiss when #22 and #228 exist,
        // unpicked #22 stays plain text, and explicitly choosing #228 creates a real ReferenceChip!
        let mentions = FileMentions(root: dir, files: { ["App.swift"] }, suggested: { ["App.swift"] }, load: {})
        mentions.textView = textView
        textView.mentions = mentions
        mentions.threadsProvider = {
            [MentionThread(id: "claude:auth-1", name: "OAuth Refactor", kind: "claude", cwd: "/tmp/auth", project: "auth")]
        }
        mentions.projectsProvider = {
            [MentionProject(id: "p1", name: "Agentman", folder: "/Users/mac/Desktop/all/agentman")]
        }
        mentions.prsProvider = { query in
            let all = [
                PullRequest(number: 22, title: "Old PR", state: "CLOSED", branch: "old", author: "a", url: "https://github.com/o/r/pull/22", draft: false, updatedAt: nil),
                PullRequest(number: 228, title: "Mac 0.53.0 release", state: "MERGED", branch: "site/mac-0.53.0", author: "lenajeremy", url: "https://github.com/lenajeremy/agentman/pull/228", draft: false, updatedAt: nil),
            ]
            return query.isEmpty ? all : all.filter { "\($0.number)".hasPrefix(query) }
        }

        textView.string = "Check #22"
        mentions.update(text: textView.string, caret: textView.string.count)
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertTrue(mentions.isOpen, "Typing #22 must keep the PR picker open while typing #228")
        XCTAssertEqual(mentions.items.count, 2)
        // Before choosing, #22 must NOT become a PR chip or expand!
        XCTAssertTrue(mentions.referenceChips(in: "Check #22").isEmpty, "Unpicked #22 must never become a PR chip")

        // User chooses #228 (index 1)
        mentions.choose(1)
        XCTAssertEqual(textView.plainText, "Check #228 ")
        textView.makeChips(all: true, notify: false)
        // Verify an actual ReferenceChip NSTextAttachmentCell was inserted into textStorage
        var foundChip: ReferenceChip?
        if let storage = textView.textStorage {
            storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { val, _, _ in
                if let cell = (val as? NSTextAttachment)?.attachmentCell as? ReferenceChip { foundChip = cell }
            }
        }
        XCTAssertEqual(foundChip?.kind, .pr)
        XCTAssertEqual(foundChip?.plain, "#228")
        XCTAssertEqual(textView.plainText, "Check #228 ", "PlainChip serialization must round-trip cleanly")

        let resolved = mentions.resolveWithReferences(
            "Compare @App.swift with @thread:claude:auth-1, @thread:claude:auth-1 in @project:Agentman, #228 and casual #22",
            folder: dir.path
        )
        XCTAssertTrue(resolved.text.contains("@App.swift"))
        XCTAssertTrue(resolved.text.contains("Thread \"OAuth Refactor\""))
        XCTAssertTrue(resolved.text.contains("Project \"Agentman\""))
        XCTAssertTrue(resolved.text.contains("PR #228 (\"Mac 0.53.0 release\")"))
        XCTAssertTrue(resolved.text.contains("casual #22"), "Unpicked #22 must remain untouched on send")
        // Structured references are deduplicated and preserve mention order.
        XCTAssertEqual(resolved.references.count, 3)
        XCTAssertEqual(resolved.references[0], MentionRef(kind: "thread", id: "claude:auth-1", name: "OAuth Refactor", path: "/tmp/auth"))
        XCTAssertEqual(resolved.references[1], MentionRef(kind: "project", name: "Agentman", path: "/Users/mac/Desktop/all/agentman"))
        XCTAssertEqual(resolved.references[2], MentionRef(kind: "pr", name: "Mac 0.53.0 release", number: 228, branch: "site/mac-0.53.0", url: "https://github.com/lenajeremy/agentman/pull/228"))
    }

    func testSentMessageExtractsReferencedContextAndPreservesCasualMention() {
        let wrapped = """
        Compare Thread "OAuth Refactor" with PR #228

        <referenced_context>
        Attached context from Agentman mentions:
        <thread id="claude:auth-1" name="OAuth Refactor" agent="claude" folder="/tmp/auth">
        User: Fix PKCE
        Assistant: Done.
        </thread>

        <project name="Agentman" path="/Users/mac/Desktop/all/agentman">
        Git branch: main
        </project>

        <pull_request number="228" title="Mac 0.53.0 release" state="MERGED">
        Branch: site/mac-0.53.0 -> main
        </pull_request>
        </referenced_context>
        """
        let sent = SentMessage(wrapped)
        XCTAssertEqual(sent.text, "Compare Thread \"OAuth Refactor\" with PR #228")
        XCTAssertEqual(sent.references.count, 3)
        XCTAssertEqual(sent.references[0].kind, .thread)
        XCTAssertEqual(sent.references[0].title, "OAuth Refactor")
        XCTAssertEqual(sent.references[0].agentKind, "claude")
        XCTAssertTrue(sent.references[0].body.contains("Fix PKCE"))
        XCTAssertEqual(sent.references[1].kind, .project)
        XCTAssertEqual(sent.references[1].title, "Agentman")
        XCTAssertEqual(sent.references[2].kind, .pr)
        XCTAssertEqual(sent.references[2].title, "#228 Mac 0.53.0 release")
        XCTAssertEqual(sent.references[2].state, "MERGED")

        let casual = SentMessage("What does <referenced_context> mean?")
        XCTAssertEqual(casual.text, "What does <referenced_context> mean?")
        XCTAssertTrue(casual.references.isEmpty)
        XCTAssertNil(casual.handoff)
    }

    func testSentMessageExtractsHandoffPreambleAndReferencedContextTogether() {
        let wrapped = """
        <agentman-handoff from="claude" to="codex" mode="delta">
        You (Codex) are resuming this thread after Claude Code handled the intervening turns.
        <carried_context>
        Assistant: Fixed retry lock.
        </carried_context>
        </agentman-handoff>

        Run the full integration test suite for PR #228

        <referenced_context>
        Attached context from Agentman mentions:
        <pull_request number="228" title="Retry lock fix" state="OPEN">
        Branch: fix/lock -> main
        </pull_request>
        </referenced_context>
        """
        let sent = SentMessage(wrapped)
        XCTAssertEqual(sent.text, "Run the full integration test suite for PR #228")
        XCTAssertEqual(sent.handoff?.fromKind, "claude")
        XCTAssertEqual(sent.handoff?.toKind, "codex")
        XCTAssertEqual(sent.handoff?.mode, "delta")
        XCTAssertTrue(sent.handoff?.body.contains("Fixed retry lock.") == true)
        XCTAssertEqual(sent.references.count, 1)
        XCTAssertEqual(sent.references[0].kind, .pr)
    }

    func testInPlaceProviderStagingLazyHandoffAndStateTransfer() async throws {
        let client = DaemonClient(socketPath: "/nonexistent/agentman-inplace.sock")
        let captured = Asked()
        client.answer = { req in
            captured.add(req)
            if req.type == .switchAgent {
                var ev = DaemonEvent(type: "session_started")
                ev.sessionId = "codex:h2"
                return ev
            }
            if req.type == .fetchMessages && req.sessionId == "codex:h2" {
                var ev = DaemonEvent(type: "page")
                ev.page = Page(
                    sessionId: "codex:h2",
                    messages: [
                        Message(id: "hseg:0:m1", sessionId: "codex:h2", role: .user, ts: 1000, text: "Initial goal"),
                        Message(id: "handoff-div:1", sessionId: "codex:h2", role: .system, ts: 2000,
                                text: "Switched from Claude Code to Codex", notice: "handoff",
                                handoff: HandoffNotice(fromKind: "claude", toKind: "codex", toModel: "gpt-5.4", mode: "full")),
                        Message(id: "c1", sessionId: "codex:h2", role: .user, ts: 2010, text: "Write unit tests"),
                    ],
                    nextCursor: nil,
                    hasMore: false
                )
                return ev
            }
            return nil
        }

        let store = AgentsStore(client: client)
        var snap = DaemonEvent(type: "sessions")
        snap.sessions = [
            Session(id: "claude:p1", kind: "claude", name: "Auth", cwd: "/tmp/auth", state: .idle, inject: "tmux"),
            Session(id: "codex:h2", kind: "codex", name: "Auth", cwd: "/tmp/auth", state: .idle, inject: "tmux",
                    parentSessionId: "claude:p1", relation: "handoff"),
        ]
        store.apply(snap)
        store.selection = .agent("claude:p1")
        store.pin("claude:p1")
        store.activeSideChat["claude:p1"] = "claude:side-1"

        // 1. Staging another provider is lazy — zero daemon RPCs until send.
        store.stageProviderSwitch(for: "claude:p1", to: "codex", model: "gpt-5.4")
        XCTAssertEqual(store.pendingProviderSwitch["claude:p1"], PendingProviderSwitch(kind: "codex", model: "gpt-5.4"))
        XCTAssertTrue(captured.all.filter { $0.type == .switchAgent }.isEmpty, "Staging must not spawn a session prematurely")

        // Picking current provider cancels staging cleanly.
        store.stageProviderSwitch(for: "claude:p1", to: "claude")
        XCTAssertNil(store.pendingProviderSwitch["claude:p1"])

        // 2. Stage again and execute in-place handoff on send.
        store.stageProviderSwitch(for: "claude:p1", to: "codex", model: "gpt-5.4")
        let ref = MentionRef(kind: "pr", name: "Auth PR", number: 42)
        let err = await store.switchAgent(from: "claude:p1", to: "codex", model: "gpt-5.4", prompt: "Write unit tests", references: [ref])
        XCTAssertNil(err)
        XCTAssertNil(store.pendingProviderSwitch["claude:p1"], "Staged switch must clear after send")
        XCTAssertEqual(store.selection, .agent("codex:h2"))
        XCTAssertTrue(store.isPinned("codex:h2"), "Pin state must carry over to new active session")
        XCTAssertFalse(store.isPinned("claude:p1"))
        XCTAssertEqual(store.activeSideChat["codex:h2"], "claude:side-1")
        XCTAssertEqual(store.messages["codex:h2"]?.count, 3, "Stitched timeline must be prefetched before switching selection")

        let swReq = try XCTUnwrap(captured.all.first { $0.type == .switchAgent })
        XCTAssertEqual(swReq.kind, "codex")
        XCTAssertEqual(swReq.model, "gpt-5.4")
        XCTAssertEqual(swReq.references, [ref])
        // Because prefetchFirstPage already contained "Write unit tests" after the divider,
        // no duplicate optimistic queued bubble should remain.
        XCTAssertTrue(store.queued["codex:h2"]?.isEmpty ?? true)
    }

    func testThreadItemsPlacesWorkedLineBeforeHandoffDividerAndResetsLatestTurn() {
        let messages: [Message] = [
            Message(id: "c-u1", sessionId: "ag:1", role: .user, ts: 1_000, text: "Inspect auth"),
            Message(id: "c-t1", sessionId: "ag:1", role: .tool, ts: 5_000, tool: ToolCall(name: "Read", summary: "auth.go", status: "ok")),
            Message(id: "c-t2", sessionId: "ag:1", role: .tool, ts: 10_000, tool: ToolCall(name: "Bash", summary: "go test", status: "ok")),
            Message(id: "c-a1", sessionId: "ag:1", role: .assistant, ts: 15_000, text: "Checked auth."),
            Message(id: "handoff-div:1", sessionId: "ag:1", role: .system, ts: 15_001,
                    text: "Switched from Claude Code to Antigravity", notice: "handoff",
                    handoff: HandoffNotice(fromKind: "claude", toKind: "antigravity", toModel: nil, mode: "full")),
            Message(id: "s000000", sessionId: "ag:1", role: .user, ts: 16_000,
                    text: "<agentman-handoff from=\"claude\" to=\"antigravity\" mode=\"full\">\nContext\n</agentman-handoff>\n\nhey dude"),
            Message(id: "s000001", sessionId: "ag:1", role: .assistant, ts: 17_000, text: "Hey. Ready when you are."),
        ]

        // 1. Before Antigravity writes its first message, latestTurn must NOT bleed Claude's 14s · 2 steps below the divider.
        let beforeNewUser = Array(messages.prefix(5))
        let turnAtDivider = ThreadItem.latestTurn(in: beforeNewUser)
        XCTAssertNil(turnAtDivider.start)
        XCTAssertNil(turnAtDivider.seconds)
        XCTAssertEqual(turnAtDivider.steps, 0)

        // 2. Full stitched timeline must place Claude's WorkedLine strictly BEFORE handoff-div, never between handoff-div and hey dude.
        let items = ThreadItem.items(from: messages)
        guard let workedIdx = items.firstIndex(where: { if case .worked("c-u1", 14, 2) = $0 { return true }; return false }),
              let divIdx = items.firstIndex(where: { $0.id == "handoff-div:1" }),
              let userIdx = items.firstIndex(where: { $0.id == "s000000" }) else {
            XCTFail("Expected worked, divider, and new user items in \(items.map(\.id))")
            return
        }
        XCTAssertLessThan(workedIdx, divIdx, "Outgoing provider's WorkedLine must sit above the handoff divider")
        XCTAssertEqual(divIdx + 1, userIdx, "New provider's user message must sit directly below the handoff divider")
    }

    func testSentMessageAndPromptHistoryCleanSideForkAndTruncatedHandoff() {
        let side = SentMessage("""
        <agentman-handoff from="claude" to="antigravity" mode="side">
        You are an isolated side chat (/btw).
        </agentman-handoff>

        Quick question about PKCE?
        """)
        XCTAssertEqual(side.text, "Quick question about PKCE?")
        XCTAssertEqual(side.handoff?.mode, "side")
        XCTAssertEqual(side.handoff?.label, "Context from Claude Code")

        let fork = SentMessage("""
        <agentman-handoff from="claude" to="codex" mode="fork">
        You are a forked branch.
        </agentman-handoff>

        Try an alternative approach
        """)
        XCTAssertEqual(fork.text, "Try an alternative approach")
        XCTAssertEqual(fork.handoff?.mode, "fork")
        XCTAssertEqual(fork.handoff?.label, "Forked from Claude Code")

        // Truncated/unclosed handoff tag (e.g. clipped pane queue) must never leak raw XML into .text.
        let clipped = SentMessage("<agentman-handoff from=\"claude\" to=\"antigravity\" mode=\"delta\">\nYou (Antigravity) are resuming…")
        XCTAssertEqual(clipped.text, "")
        XCTAssertEqual(clipped.handoff?.fromKind, "claude")
        XCTAssertEqual(clipped.handoff?.mode, "delta")

        let clippedTag = SentMessage("<agentman-handoff from=\"claude")
        XCTAssertEqual(clippedTag.text, "")
        XCTAssertNotNil(clippedTag.handoff)

        // PromptHistory.words must strip both handoff and mention wrappers for Up-arrow recall.
        let recalled = PromptHistory.words("""
        <agentman-handoff from="claude" to="antigravity" mode="full">
        Carried context
        </agentman-handoff>

        hey dude

        <referenced_context>
        Attached context from Agentman mentions:
        <pull_request number="237" title="Handoff" state="OPEN">
        Details
        </pull_request>
        </referenced_context>
        """)
        XCTAssertEqual(recalled, "hey dude")
    }

    func testSwitchAgentShowsOptimisticQueuedMessageAndClearsWhenWrappedTurnArrives() async throws {
        let client = DaemonClient(socketPath: "/nonexistent/agentman-optimistic.sock")
        client.answer = { req in
            if req.type == .switchAgent {
                var ev = DaemonEvent(type: "session_started")
                ev.sessionId = "antigravity:tmux-new"
                return ev
            }
            if req.type == .fetchMessages && req.sessionId == "antigravity:tmux-new" {
                var ev = DaemonEvent(type: "page")
                ev.page = Page(
                    sessionId: "antigravity:tmux-new",
                    messages: [
                        Message(id: "hseg:0:m1", sessionId: "antigravity:tmux-new", role: .user, ts: 1000, text: "Earlier turn"),
                        Message(id: "handoff-div:1", sessionId: "antigravity:tmux-new", role: .system, ts: 1001,
                                text: "Switched from Claude Code to Antigravity", notice: "handoff",
                                handoff: HandoffNotice(fromKind: "claude", toKind: "antigravity", toModel: nil, mode: "full")),
                    ],
                    nextCursor: nil,
                    hasMore: false
                )
                return ev
            }
            return nil
        }

        let store = AgentsStore(client: client)
        var snap = DaemonEvent(type: "sessions")
        snap.sessions = [
            Session(id: "claude:p1", kind: "claude", name: "Demo", cwd: "/tmp/demo", state: .idle, inject: "tmux"),
            Session(id: "antigravity:tmux-new", kind: "antigravity", name: "Demo", cwd: "/tmp/demo", state: .idle, inject: "tmux"),
        ]
        store.apply(snap)

        let err = await store.switchAgent(from: "claude:p1", to: "antigravity", prompt: "hey dude")
        XCTAssertNil(err)
        XCTAssertEqual(store.queued["antigravity:tmux-new"]?.count, 1)
        XCTAssertEqual(store.queued["antigravity:tmux-new"]?.first?.words, "hey dude")
        XCTAssertEqual(store.queued["antigravity:tmux-new"]?.first?.note, "Handing off context…")

        // When Antigravity writes USER_INPUT wrapped in <agentman-handoff>, the optimistic bubble clears seamlessly.
        var live = DaemonEvent(type: "messages")
        live.sessionId = "antigravity:tmux-new"
        live.messages = [
            Message(id: "s000000", sessionId: "antigravity:tmux-new", role: .user, ts: 2000,
                    text: "<agentman-handoff from=\"claude\" to=\"antigravity\" mode=\"full\">\nContext\n</agentman-handoff>\n\nhey dude")
        ]
        store.apply(live)
        XCTAssertTrue(store.queued["antigravity:tmux-new"]?.isEmpty ?? false, "Optimistic handoff bubble must clear when wrapped USER_INPUT arrives")
    }

    func testSendAndStartAttachMentionReferencesToDaemonRequest() async throws {
        let client = DaemonClient(socketPath: "/nonexistent/agentman-refs.sock")
        let captured = Asked()
        client.answer = { req in
            captured.add(req)
            if req.type == .sendMessage {
                var ev = DaemonEvent(type: "send_result")
                ev.sessionId = req.sessionId
                ev.clientId = req.clientId
                ev.status = .delivered
                return ev
            }
            if req.type == .startSession {
                var ev = DaemonEvent(type: "session_started")
                ev.sessionId = "claude:started-ref"
                return ev
            }
            return nil
        }
        let store = AgentsStore(client: client)
        var snap = DaemonEvent(type: "sessions")
        snap.sessions = [
            Session(id: "claude:cur", kind: "claude", name: "Cur", cwd: "/tmp/cur", state: .idle),
            Session(id: "claude:started-ref", kind: "claude", name: "Started", cwd: "/tmp/cur", state: .idle),
        ]
        store.apply(snap)
        let ref = MentionRef(kind: "thread", id: "claude:prev", name: "Prev", path: "/tmp/prev")
        let ok = await store.send("Check Thread \"Prev\"", references: [ref], to: "claude:cur")
        XCTAssertTrue(ok)
        let sendReq = try XCTUnwrap(captured.all.first { $0.type == .sendMessage })
        XCTAssertEqual(sendReq.references, [ref])

        let startErr = await store.startAgent(kind: "claude", folder: NSHomeDirectory() + "/Desktop", message: "Start with ref", references: [ref])
        XCTAssertNil(startErr)
        let startReq = try XCTUnwrap(captured.all.first { $0.type == .startSession })
        XCTAssertEqual(startReq.references, [ref])
    }

    func testLargePasteCreatesFileAttachmentAndEncodedSkipsFiles() throws {
        let huge = String(repeating: "line of log output\n", count: 2200)
        XCTAssertGreaterThanOrEqual(huge.utf8.count, Attachments.largePasteThreshold)
        let att = try XCTUnwrap(Attachments.make(pastedText: huge))
        let file = try XCTUnwrap(att.file)
        defer { try? FileManager.default.removeItem(at: file) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), huge)
        XCTAssertTrue(Attachments.encoded([att]).isEmpty, "File attachments must not be base64-encoded as inline images")
    }

    // MARK: - 3. Cross-provider handoff, fork, and side-chat RPC wiring

    func testRelatedSessionRPCsSendExpectedRequests() async throws {
        let client = DaemonClient(socketPath: "/nonexistent/agentman-related.sock")
        let seen = Asked()
        client.answer = { req in
            seen.add(req)
            var ev = DaemonEvent(type: "session_started")
            switch req.type {
            case .startSideChat: ev.sessionId = "claude:side-9"
            case .forkSession: ev.sessionId = "claude:fork-9"
            case .switchAgent: ev.sessionId = "codex:handoff-9"
            default: return nil
            }
            return ev
        }

        let store = AgentsStore(client: client)
        var snapshot = DaemonEvent(type: "sessions")
        snapshot.sessions = [
            Session(id: "claude:p1", kind: "claude", name: "Main", cwd: "/tmp/repo", state: .idle),
            Session(id: "claude:side-9", kind: "claude", name: "Quick check?", cwd: "/tmp/repo", state: .idle, parentSessionId: "claude:p1", relation: "side"),
            Session(id: "claude:fork-9", kind: "claude", name: "Fork: Main", cwd: "/tmp/repo", state: .idle, parentSessionId: "claude:p1", relation: "fork"),
            Session(id: "codex:handoff-9", kind: "codex", name: "Main", cwd: "/tmp/repo", state: .idle, parentSessionId: "claude:p1", relation: "handoff"),
        ]
        store.apply(snapshot)
        store.selection = .agent("claude:p1")

        let sideResult = await store.startSideChat(from: "claude:p1", question: "Quick check?", kind: "claude")
        guard case .success(let sideId) = sideResult else { return XCTFail("Expected side chat success") }
        XCTAssertEqual(sideId, "claude:side-9")
        XCTAssertEqual(store.activeSideChat["claude:p1"], "claude:side-9")
        XCTAssertNil(store.startingSideChat["claude:p1"], "Starting indicator must clear after completion")
        XCTAssertEqual(store.selection, .agent("claude:p1"), "Starting a side chat must keep parent selected")

        let forkErr = await store.forkSession("claude:p1", prompt: "Try SQLite instead")
        XCTAssertNil(forkErr)
        XCTAssertEqual(store.selection, .agent("claude:fork-9"))

        let switchErr = await store.switchAgent(from: "claude:p1", to: "codex", prompt: "Continue tests")
        XCTAssertNil(switchErr)
        XCTAssertEqual(store.selection, .agent("codex:handoff-9"))

        let related = seen.all.filter { [.startSideChat, .forkSession, .switchAgent].contains($0.type) }
        XCTAssertEqual(related.map(\.type), [.startSideChat, .forkSession, .switchAgent])
        XCTAssertEqual(related[0].text, "Quick check?")
        XCTAssertEqual(related[1].text, "Try SQLite instead")
        XCTAssertEqual(related[2].kind, "codex")
        XCTAssertEqual(related[2].text, "Continue tests")
    }

    // MARK: - 4. Live WKWebView DOM Element Picker & Snapshot End-to-End

    func testLiveWKWebViewElementPickerAndSnapshot() async throws {
        let ctrl = PreviewBrowserController()
        defer { ctrl.teardown() }

        // Persistent WKWebsiteDataStore survives reloads and app restarts.
        XCTAssertTrue(ctrl.webView.configuration.websiteDataStore.isPersistent, "Preview browser must use a persistent website data store")

        // RightPanel.toggle(.preview) mirrors ⇧⌘B toggle semantics.
        let defaults = UserDefaults.standard
        let origOpen = defaults.object(forKey: RightPanel.openKey)
        let origTab = defaults.object(forKey: RightPanel.tabKey)
        let origTabs = defaults.object(forKey: RightPanel.tabsKey)
        defer {
            if let origOpen { defaults.set(origOpen, forKey: RightPanel.openKey) } else { defaults.removeObject(forKey: RightPanel.openKey) }
            if let origTab { defaults.set(origTab, forKey: RightPanel.tabKey) } else { defaults.removeObject(forKey: RightPanel.tabKey) }
            if let origTabs { defaults.set(origTabs, forKey: RightPanel.tabsKey) } else { defaults.removeObject(forKey: RightPanel.tabsKey) }
        }
        defaults.set(false, forKey: RightPanel.openKey)
        defaults.set(RightPanelTab.diff.rawValue, forKey: RightPanel.tabKey)
        RightPanel.toggle(.preview)
        XCTAssertTrue(defaults.bool(forKey: RightPanel.openKey))
        XCTAssertEqual(defaults.string(forKey: RightPanel.tabKey), RightPanelTab.preview.rawValue)
        RightPanel.toggle(.preview)
        XCTAssertFalse(defaults.bool(forKey: RightPanel.openKey), "Toggling again on Preview must close the panel")

        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 480),
                              styleMask: [.titled], backing: .buffered, defer: false)
        ctrl.webView.frame = NSRect(x: 0, y: 0, width: 640, height: 480)
        window.contentView?.addSubview(ctrl.webView)
        window.orderBack(nil)
        defer { window.orderOut(nil) }

        let html = """
        <!doctype html>
        <html><body style="margin:0;padding:24px;background:#fff;font-family:-apple-system,sans-serif;">
          <h1>Preview Test App</h1>
          <button id="deploy-btn" class="cta primary" style="padding:12px 20px;font-size:15px;border-radius:8px;background:#f97316;color:#fff;border:0;">Deploy Now</button>
        </body></html>
        """
        ctrl.webView.loadHTMLString(html, baseURL: URL(string: "http://localhost:5173/dashboard"))

        let loaded = await waitUntil(timeout: 5.0) { !ctrl.isLoading && ctrl.webView.url != nil }
        XCTAssertTrue(loaded, "WKWebView did not finish loading test HTML")
        try await Task.sleep(for: .milliseconds(150))

        // Arm the real DOM element picker in .defaultClient content world
        var picked: PickedElement?
        ctrl.onElementPicked = { picked = $0 }
        ctrl.setElementPicker(true)
        XCTAssertTrue(ctrl.pickingElement)
        try await Task.sleep(for: .milliseconds(100))

        // Simulate real pointer hover + mousedown/mouseup click at #deploy-btn's center
        let triggerClickJS = """
        (() => {
          const btn = document.getElementById('deploy-btn');
          const r = btn.getBoundingClientRect();
          const cx = r.left + r.width / 2;
          const cy = r.top + r.height / 2;
          btn.dispatchEvent(new MouseEvent('mousemove', { bubbles: true, clientX: cx, clientY: cy }));
          btn.dispatchEvent(new MouseEvent('mousedown', { bubbles: true, cancelable: true, button: 0, clientX: cx, clientY: cy }));
          btn.dispatchEvent(new MouseEvent('mouseup', { bubbles: true, cancelable: true, button: 0, clientX: cx, clientY: cy }));
          return { w: Math.round(r.width), h: Math.round(r.height) };
        })();
        """
        _ = try await ctrl.webView.evaluateJavaScript(triggerClickJS)

        let gotPick = await waitUntil(timeout: 3.0) { picked != nil && ctrl.pendingSelection != nil }
        XCTAssertTrue(gotPick, "WKScriptMessageHandler did not deliver PickedElement + PreviewSelection from live WKWebView")
        let element = try XCTUnwrap(picked)
        XCTAssertEqual(element.selector, "#deploy-btn")
        XCTAssertEqual(element.tag, "button")
        XCTAssertEqual(element.text, "Deploy Now")
        XCTAssertGreaterThan(element.width, 40)
        XCTAssertGreaterThan(element.height, 20)
        XCTAssertTrue(element.outerHTML.contains("Deploy Now"))
        let singleSelection = try XCTUnwrap(ctrl.pendingSelection)
        XCTAssertEqual(singleSelection.mode, .element)
        XCTAssertGreaterThan(singleSelection.rect.width, 40)

        // Real snapshot capture + automatic highlight rendering
        let snapshot = await ctrl.captureSnapshot()
        XCTAssertNotNil(snapshot, "captureSnapshot() should produce a live NSImage")
        XCTAssertGreaterThan(snapshot?.size.width ?? 0, 100)
        XCTAssertGreaterThan(snapshot?.size.height ?? 0, 100)
        if let snapshot {
            let highlighted = PreviewAnnotationView.renderSelectionHighlight(image: snapshot, selection: singleSelection)
            XCTAssertGreaterThan(highlighted.size.width, 100)
        }

        // Click-and-drag bounding box selection across both <h1> and #deploy-btn
        ctrl.clearSelection(keepAsking: true)
        try await Task.sleep(for: .milliseconds(80))
        let triggerDragJS = """
        (() => {
          const h1 = document.querySelector('h1').getBoundingClientRect();
          const btn = document.getElementById('deploy-btn').getBoundingClientRect();
          const x0 = Math.max(4, Math.min(h1.left, btn.left) - 4);
          const y0 = Math.max(4, h1.top - 4);
          const x1 = Math.max(h1.right, btn.right) + 8;
          const y1 = btn.bottom + 8;
          document.body.dispatchEvent(new MouseEvent('mousedown', { bubbles: true, cancelable: true, button: 0, clientX: x0, clientY: y0 }));
          document.body.dispatchEvent(new MouseEvent('mousemove', { bubbles: true, cancelable: true, buttons: 1, clientX: (x0 + x1) / 2, clientY: (y0 + y1) / 2 }));
          document.body.dispatchEvent(new MouseEvent('mousemove', { bubbles: true, cancelable: true, buttons: 1, clientX: x1, clientY: y1 }));
          document.body.dispatchEvent(new MouseEvent('mouseup', { bubbles: true, cancelable: true, button: 0, clientX: x1, clientY: y1 }));
          return true;
        })();
        """
        _ = try await ctrl.webView.evaluateJavaScript(triggerDragJS)
        let gotRegion = await waitUntil(timeout: 3.0) { ctrl.pendingSelection?.mode == .region }
        XCTAssertTrue(gotRegion, "Click-and-drag should produce a .region PreviewSelection")
        let region = try XCTUnwrap(ctrl.pendingSelection)
        XCTAssertGreaterThanOrEqual(region.elements.count, 2, "Dragged box across heading + button should collect both DOM elements")
        XCTAssertTrue(region.promptContext.contains("#deploy-btn"))
        ctrl.setElementPicker(false)
        XCTAssertNil(ctrl.pendingSelection)

        // JS console.error + runtime error + unhandledrejection capture in .page world
        let triggerErrorsJS = """
        (() => {
          console.error('Failed to load cart', { status: 500 });
          window.dispatchEvent(new ErrorEvent('error', { message: 'TypeError: null checkout', filename: 'checkout.tsx', lineno: 42, colno: 9 }));
          Promise.reject(new Error('Network timeout'));
          return true;
        })();
        """
        _ = try await ctrl.webView.evaluateJavaScript(triggerErrorsJS)
        let gotErrors = await waitUntil(timeout: 3.0) { ctrl.consoleErrors.count >= 3 }
        XCTAssertTrue(gotErrors, "Expected console.error, window error, and unhandledrejection to be captured, got \(ctrl.consoleErrors)")
        let formattedErrors = PreviewConsoleError.formatForChat(ctrl.consoleErrors, url: ctrl.urlString)
        XCTAssertTrue(formattedErrors.contains("Failed to load cart"))
        XCTAssertTrue(formattedErrors.contains("checkout.tsx:42:9"))
        XCTAssertTrue(formattedErrors.contains("Network timeout"))

        // Shadow DOM element picking: deepElementFromPoint pierces open shadow roots
        let shadowHTML = """
        <!doctype html>
        <html><body style="margin:0;padding:24px;background:#fff;">
          <x-card id="host"></x-card>
          <script>
            const host = document.getElementById('host');
            const root = host.attachShadow({ mode: 'open' });
            root.innerHTML = '<button id="shadow-cta" style="padding:10px 18px;">Shadow Click</button>';
          </script>
        </body></html>
        """
        ctrl.webView.loadHTMLString(shadowHTML, baseURL: URL(string: "http://localhost:5173/shadow"))
        let shadowLoaded = await waitUntil(timeout: 5.0) { !ctrl.isLoading }
        XCTAssertTrue(shadowLoaded)
        try await Task.sleep(for: .milliseconds(150))

        picked = nil
        ctrl.setElementPicker(true)
        try await Task.sleep(for: .milliseconds(100))
        let clickShadowJS = """
        (() => {
          const btn = document.getElementById('host').shadowRoot.getElementById('shadow-cta');
          const r = btn.getBoundingClientRect();
          btn.dispatchEvent(new MouseEvent('click', { bubbles: true, composed: true, cancelable: true, clientX: r.left + r.width / 2, clientY: r.top + r.height / 2 }));
          return true;
        })();
        """
        _ = try await ctrl.webView.evaluateJavaScript(clickShadowJS)
        let gotShadowPick = await waitUntil(timeout: 3.0) { picked != nil }
        XCTAssertTrue(gotShadowPick, "Picker should pierce open Shadow DOM")
        XCTAssertEqual(picked?.selector, "#shadow-cta")
        XCTAssertEqual(picked?.text, "Shadow Click")

        // URL normalization edge cases (bare port, :port, localhost, domain)
        ctrl.load("5173")
        XCTAssertTrue(ctrl.urlString == "http://localhost:5173" || ctrl.urlString == "http://localhost:5173/", "got \(ctrl.urlString)")
        ctrl.load(":3000")
        XCTAssertTrue(ctrl.urlString == "http://localhost:3000" || ctrl.urlString == "http://localhost:3000/", "got \(ctrl.urlString)")
        ctrl.load("127.0.0.1:8080/api")
        XCTAssertEqual(ctrl.urlString, "http://127.0.0.1:8080/api")
        ctrl.load("example.com")
        XCTAssertTrue(ctrl.urlString == "https://example.com" || ctrl.urlString == "https://example.com/", "got \(ctrl.urlString)")
    }

    func testPromptStashCorruptionRecoveryAndMaxEntries() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("am-stash-corrupt-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("prompt-stash.json")
        try Data("{corrupt json".utf8).write(to: file)

        let stash = PromptStash(storageURL: file)
        XCTAssertTrue(stash.entries.isEmpty, "Corrupt stash JSON should recover cleanly as empty")

        // Exceeding maxEntries evicts oldest entries cleanly.
        for i in 0..<(PromptStash.maxEntries + 15) {
            stash.stash(text: "Draft \(i)", attachments: [], quotes: [], sessionId: nil)
        }
        XCTAssertEqual(stash.entries.count, PromptStash.maxEntries)
        XCTAssertEqual(stash.entries.first?.text, "Draft \(PromptStash.maxEntries + 14)")

        // Reloading after overwrite works cleanly.
        let reloaded = PromptStash(storageURL: file)
        XCTAssertEqual(reloaded.entries.count, PromptStash.maxEntries)
    }

    // MARK: - 5. Visual Verification Screenshots (when AGENTMAN_SHOTS is set)

    func testRenderFeatureScreenshots() async throws {
        guard let outPath = ProcessInfo.processInfo.environment["AGENTMAN_SHOTS"] else {
            throw XCTSkip("Set TEST_RUNNER_AGENTMAN_SHOTS to render feature screenshots")
        }
        let out = URL(fileURLWithPath: outPath)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let savedTheme = ThemeChoice.shared.theme
        defer { ThemeChoice.shared.theme = savedTheme }

        let client = DaemonClient(socketPath: "/nonexistent/agentman-shots.sock")
        let store = AgentsStore(client: client)
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        let demoCwd = out.appendingPathComponent("agentman").path
        try? FileManager.default.createDirectory(atPath: demoCwd, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: demoCwd) }
        let parent = Session(
            id: "claude:demo",
            kind: "claude",
            name: "Checkout API refactor",
            cwd: demoCwd,
            state: .idle,
            inject: "tmux",
            lastActivityAt: now,
            model: "claude-opus-4-6",
            servers: [Server(port: 5173, command: "vite", title: "Storefront", link: nil)]
        )
        var snap = DaemonEvent(type: "sessions")
        snap.sessions = [parent]
        store.apply(snap)
        store.pendingSideChatDraft[parent.id] = "We changed retryToken() to acquire a mutex before refreshing OAuth credentials."

        // Render key surfaces in BOTH New (.site) and Classic (.classic), Light and Dark.
        for theme in [AppTheme.site, AppTheme.classic] {
            ThemeChoice.shared.theme = theme
            let prefix = theme == .site ? "new" : "classic"

            for dark in [false, true] {
                let mode = dark ? "dark" : "light"
                let handoffPreview = VStack(alignment: .leading, spacing: 14) {
                    HandoffTimelineDivider(
                        text: "Switched from Claude Code to Codex · gpt-5.4",
                        handoff: HandoffNotice(fromKind: "claude", toKind: "codex", toModel: "gpt-5.4", mode: "full")
                    )
                    HandoffTimelineDivider(
                        text: "Switched back to Claude Code",
                        handoff: HandoffNotice(fromKind: "codex", toKind: "claude", toModel: nil, mode: "delta")
                    )
                    HStack {
                        Spacer()
                        SentHandoffChip(handoff: SentHandoffContext(
                            fromKind: "claude", toKind: "codex", mode: "full",
                            body: "Carried context from Claude Code"
                        ))
                    }
                    StagedProviderBanner(
                        currentKind: "claude",
                        target: PendingProviderSwitch(kind: "codex", model: "gpt-5.4"),
                        cancel: {}
                    )
                    HStack {
                        Spacer()
                        ProviderModelMenu(
                            session: parent,
                            enabled: true,
                            staged: nil,
                            allowProviderSwitch: true,
                            selectModel: { _ in },
                            stageProvider: { _ in }
                        )
                        ProviderModelMenu(
                            session: parent,
                            enabled: true,
                            staged: PendingProviderSwitch(kind: "codex", model: "gpt-5.4"),
                            allowProviderSwitch: true,
                            selectModel: { _ in },
                            stageProvider: { _ in }
                        )
                    }
                }
                .padding(20)
                .frame(width: 560)
                .background(Palette.paper)
                .environment(store)
                try renderView(handoffPreview, size: CGSize(width: 560, height: 320), dark: dark,
                               to: out.appendingPathComponent("\(prefix)-inplace-handoff-\(mode).png"))

                let side = SideChatPanel(parent: parent) { _ in }.environment(store)
                try renderView(side, size: CGSize(width: 440, height: 540), dark: dark,
                               to: out.appendingPathComponent("\(prefix)-side-chat-\(mode).png"))
            }
        }

        // PromptStashPopover + QuoteButton — New & Classic, Light & Dark
        let stashURL = out.appendingPathComponent("demo-stash.json")
        let stash = PromptStash(storageURL: stashURL)
        stash.stash(text: "Refactor the retry loop to use exponential backoff with jitter", attachments: [], quotes: [ReplyQuote(text: "token.go")], sessionId: parent.id)
        stash.stash(text: "Add Playwright test for OAuth callback redirect", attachments: [], quotes: [], sessionId: parent.id)
        for theme in [AppTheme.site, AppTheme.classic] {
            ThemeChoice.shared.theme = theme
            let prefix = theme == .site ? "new" : "classic"
            let stashAndQuote = VStack(spacing: 24) {
                PromptStashPopover(stash: stash, restore: { _ in }, dismiss: {})
                    .frame(width: 480)
                HStack(spacing: 16) {
                    QuoteButton(reply: {}, sideChat: {})
                    QuoteButton(reply: nil, sideChat: {})
                }
            }
            .padding(24)
            .background(Palette.paper)
            for dark in [false, true] {
                try renderView(stashAndQuote, size: CGSize(width: 540, height: 260), dark: dark,
                               to: out.appendingPathComponent("\(prefix)-stash-quote-\(dark ? "dark" : "light").png"))
            }
        }
        try? FileManager.default.removeItem(at: stashURL)

        // PreviewBrowserView & Annotation — New & Classic, Light & Dark
        let ctrl = PreviewBrowserRegistry.shared.controller(for: parent.id)
        let demoHTML = """
        <!doctype html>
        <html><body style="margin:0;padding:32px;background:#fafaf9;font-family:-apple-system,sans-serif;color:#18181b;">
          <div style="max-width:420px;background:#fff;border:1px solid #e4e4e7;border-radius:14px;padding:24px;box-shadow:0 4px 16px rgba(0,0,0,0.06);">
            <h2 style="margin:0 0 8px;font-size:18px;">Checkout Preview</h2>
            <p style="margin:0 0 18px;color:#52525b;font-size:13px;">Live local dev server on :5173 rendered directly inside Agentman.</p>
            <button id="pay-btn" style="background:#f97316;color:#fff;border:0;padding:10px 18px;border-radius:8px;font-weight:600;font-size:13px;">Pay $49.00</button>
          </div>
        </body></html>
        """
        ctrl.urlString = "http://localhost:5173/checkout"
        ctrl.webView.loadHTMLString(demoHTML, baseURL: URL(string: "http://localhost:5173/checkout"))
        _ = await waitUntil(timeout: 4.0) { !ctrl.isLoading }
        let shot = await ctrl.captureSnapshot()
        let sampleStrokes = [
            AnnotationStroke(tool: .rect, color: NSColor(rgb: 0xEF4444), points: [CGPoint(x: 0.12, y: 0.34), CGPoint(x: 0.36, y: 0.48)]),
            AnnotationStroke(tool: .arrow, color: NSColor(rgb: 0x3B82F6), points: [CGPoint(x: 0.56, y: 0.25), CGPoint(x: 0.37, y: 0.39)]),
        ]

        for theme in [AppTheme.site, AppTheme.classic] {
            ThemeChoice.shared.theme = theme
            let prefix = theme == .site ? "new" : "classic"
            ctrl.consoleErrors = [
                PreviewConsoleError(kind: "console.error", message: "POST /api/checkout returned 500 Internal Server Error", source: "checkout.tsx:84:12"),
                PreviewConsoleError(kind: "unhandledrejection", message: "Error: Stripe token expired", source: "payment.ts:19:4"),
            ]
            ctrl.pickingElement = true
            ctrl.pendingSelection = PreviewSelection(
                mode: .element,
                url: "http://localhost:5173/checkout",
                rect: PreviewSelectionRect(x: 56, y: 152, width: 112, height: 38, viewportWidth: 560, viewportHeight: 444),
                elements: [
                    PickedElement(url: "http://localhost:5173/checkout", tag: "button", selector: "#pay-btn",
                                  text: "Pay $49.00", outerHTML: "<button id=\"pay-btn\">Pay $49.00</button>",
                                  width: 112, height: 38, styles: "backgroundColor: rgb(249, 115, 22); borderRadius: 8px")
                ]
            )
            let previewView = PreviewBrowserView(session: parent) { _, _ in }.environment(store)
            for dark in [false, true] {
                try renderView(previewView, size: CGSize(width: 560, height: 480), dark: dark,
                               to: out.appendingPathComponent("\(prefix)-preview-ask-\(dark ? "dark" : "light").png"))
            }
            ctrl.setElementPicker(false)
            ctrl.clearConsoleErrors()

            if let shot {
                for dark in [false, true] {
                    let annoView = PreviewAnnotationView(
                        image: shot,
                        pageURL: "http://localhost:5173/checkout",
                        initialStrokes: sampleStrokes,
                        initialNote: "Increase button horizontal padding and contrast",
                        attach: { _, _ in },
                        cancel: {}
                    )
                    try renderView(annoView, size: CGSize(width: 560, height: 480), dark: dark,
                                   to: out.appendingPathComponent("\(prefix)-annotation-\(dark ? "dark" : "light").png"))
                }
            }

            ctrl.viewport = .mobile
            ctrl.loadError = "Could not connect to the server (http://localhost:5173)."
            try renderView(previewView, size: CGSize(width: 520, height: 480), dark: false,
                           to: out.appendingPathComponent("\(prefix)-preview-error.png"))
            ctrl.loadError = nil
            ctrl.viewport = .fill
        }

        // MentionList (@ & #PR) — New & Classic
        let tmpDir = out.appendingPathComponent("mention-demo-repo")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        try Data("package daemon".utf8).write(to: tmpDir.appendingPathComponent("context_handoff.go"))
        try Data("struct Preview {}".utf8).write(to: tmpDir.appendingPathComponent("PreviewBrowser.swift"))
        let mentions = FileMentions(
            root: tmpDir,
            files: { ["context_handoff.go", "PreviewBrowser.swift"] },
            suggested: { ["context_handoff.go"] },
            load: {}
        )
        mentions.threadsProvider = {
            [MentionThread(id: "claude:auth-2", name: "OAuth PKCE token refresh", kind: "claude", cwd: tmpDir.path, project: "agentman"),
             MentionThread(id: "codex:ui-9", name: "Checkout modal layout", kind: "codex", cwd: tmpDir.path, project: "storefront")]
        }
        mentions.projectsProvider = {
            [MentionProject(id: "agentman", name: "agentman", folder: tmpDir.path)]
        }
        mentions.prsProvider = { _ in
            [PullRequest(number: 228, title: "Site: Download for Mac gets Agentman 0.53.0", state: "MERGED", branch: "site/mac-0.53.0", author: "lenajeremy", url: nil, draft: false, updatedAt: nil),
             PullRequest(number: 229, title: "Side chats, prompt stash, handoff & preview", state: "OPEN", branch: "feat/t3-parity", author: "lenajeremy", url: nil, draft: false, updatedAt: nil),
             PullRequest(number: 221, title: "Experimental legacy websocket transport", state: "CLOSED", branch: "exp/ws", author: "alice", url: nil, draft: false, updatedAt: nil)]
        }
        ThemeChoice.shared.theme = .site
        mentions.update(text: "@", caret: 1)
        try renderView(MentionList(mentions: mentions).padding(20).background(Palette.paper),
                       size: CGSize(width: 500, height: 280), dark: false,
                       to: out.appendingPathComponent("new-mentions-at-light.png"))
        try renderView(MentionList(mentions: mentions).padding(20).background(Palette.paper),
                       size: CGSize(width: 500, height: 280), dark: true,
                       to: out.appendingPathComponent("new-mentions-at-dark.png"))
        mentions.update(text: "#", caret: 1)
        _ = await waitUntil(timeout: 2.0) { !mentions.loading && !mentions.items.isEmpty }
        try renderView(MentionList(mentions: mentions).padding(20).background(Palette.paper),
                       size: CGSize(width: 520, height: 190), dark: false,
                       to: out.appendingPathComponent("new-mentions-pr-light.png"))
        try renderView(MentionList(mentions: mentions).padding(20).background(Palette.paper),
                       size: CGSize(width: 520, height: 190), dark: true,
                       to: out.appendingPathComponent("new-mentions-pr-dark.png"))

        // Full Thread + TaskPanel (New & Classic, Light & Dark)
        let side1 = Session(id: "claude:side-a", kind: "claude", name: "Does PKCE need S256?", cwd: parent.cwd, state: .idle, inject: "tmux", lastActivityAt: now, parentSessionId: parent.id, relation: "side")
        let side2 = Session(id: "codex:side-b", kind: "codex", name: "Check retry mutex scope", cwd: parent.cwd, state: .idle, inject: "tmux", lastActivityAt: now - 60_000, parentSessionId: parent.id, relation: "side")
        let forked = Session(id: "claude:fork-1", kind: "claude", name: "Fork: Checkout API refactor", cwd: parent.cwd, state: .idle, inject: "tmux", lastActivityAt: now, model: "claude-opus-4-6", servers: parent.servers, parentSessionId: parent.id, relation: "fork")
        var snap2 = DaemonEvent(type: "sessions")
        snap2.sessions = [parent, side1, side2, forked]
        store.apply(snap2)
        store.pendingSideChatDraft.removeValue(forKey: parent.id)
        store.activeSideChat[parent.id] = side1.id

        UserDefaults.standard.set(true, forKey: RightPanel.openKey)
        UserDefaults.standard.set(RightPanelTab.sideChat.rawValue, forKey: RightPanel.tabKey)
        UserDefaults.standard.set(420.0, forKey: RightPanel.widthKey)
        for theme in [AppTheme.site, AppTheme.classic] {
            ThemeChoice.shared.theme = theme
            let prefix = theme == .site ? "new" : "classic"
            for dark in [false, true] {
                let full = AgentThreadView(session: forked).background(Palette.paper).environment(store)
                try renderView(full, size: CGSize(width: 1120, height: 620), dark: dark,
                               to: out.appendingPathComponent("\(prefix)-thread-panel-\(dark ? "dark" : "light").png"))
            }
        }
    }

    func testRenderAppIconAudit() async throws {
        guard let outPath = ProcessInfo.processInfo.environment["AGENTMAN_ICON_AUDIT"] else {
            throw XCTSkip("Set TEST_RUNNER_AGENTMAN_ICON_AUDIT to render app-wide icon audit screenshots")
        }
        let out = URL(fileURLWithPath: outPath)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let savedTheme = ThemeChoice.shared.theme
        defer { ThemeChoice.shared.theme = savedTheme }

        // 1. Complete VectorGlyph specimen grid (every case at 15pt + 22pt)
        ThemeChoice.shared.theme = .site
        let glyphs = VectorGlyph.allCases
        let columns = Array(repeating: GridItem(.fixed(116), spacing: 10), count: 8)
        let specimen = VStack(alignment: .leading, spacing: 12) {
            Text("VectorGlyph Specimen (\(glyphs.count) icons · 15pt & 22pt)")
                .font(Fonts.sans(14, .semibold))
                .foregroundStyle(Palette.text)
            LazyVGrid(columns: columns, alignment: .leading, spacing: 10) {
                ForEach(glyphs, id: \.rawValue) { glyph in
                    VStack(spacing: 6) {
                        HStack(spacing: 12) {
                            VectorIcon(glyph: glyph, size: 15)
                                .foregroundStyle(Palette.muted)
                            VectorIcon(glyph: glyph, size: 22)
                                .foregroundStyle(Palette.text)
                        }
                        .frame(height: 26)
                        Text(glyph.rawValue)
                            .font(Fonts.mono(9.5))
                            .foregroundStyle(Palette.faint)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .padding(.horizontal, 4)
                    .background(Palette.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(AskInk.hairline))
                }
            }
        }
        .padding(18)
        .background(Palette.paper)

        let rows = Int(ceil(Double(glyphs.count) / 8.0))
        let specimenHeight = CGFloat(rows * 68 + 80)
        try renderView(specimen, size: CGSize(width: 1030, height: specimenHeight), dark: false,
                       to: out.appendingPathComponent("glyph-sheet-light.png"))
        try renderView(specimen, size: CGSize(width: 1030, height: specimenHeight), dark: true,
                       to: out.appendingPathComponent("glyph-sheet-dark.png"))

        // 2. Real app surfaces across New & Classic (Light & Dark)
        let client = DaemonClient(socketPath: "/nonexistent/agentman-icon-audit.sock")
        let store = AgentsStore(client: client)
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        let demoCwd = out.appendingPathComponent("agentman").path
        try? FileManager.default.createDirectory(atPath: demoCwd, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: demoCwd) }

        let s1 = Session(id: "claude:main-1", kind: "claude", name: "Checkout API refactor", cwd: demoCwd, state: .idle, inject: "tmux", lastActivityAt: now, model: "claude-opus-4-6", servers: [Server(port: 5173, command: "vite", title: "Storefront", link: nil)])
        let s2 = Session(id: "codex:main-2", kind: "codex", name: "Fix mobile header spacing", cwd: demoCwd, state: .busy, inject: "tmux", lastActivityAt: now - 30_000)
        let s3 = Session(id: "claude:side-1", kind: "claude", name: "Does PKCE need S256?", cwd: demoCwd, state: .idle, inject: "tmux", lastActivityAt: now - 10_000, parentSessionId: s1.id, relation: "side")
        var snap = DaemonEvent(type: "sessions")
        snap.sessions = [s1, s2, s3]
        store.apply(snap)
        store.selection = .agent(s1.id)

        // Sidebar + SidebarRail side-by-side
        for theme in [AppTheme.site, AppTheme.classic] {
            ThemeChoice.shared.theme = theme
            let prefix = theme == .site ? "new" : "classic"
            let sidebars = HStack(spacing: 0) {
                Sidebar()
                    .frame(width: 260)
                Rectangle().fill(Palette.line).frame(width: 1)
                SidebarRail()
            }
            .environment(store)
            for dark in [false, true] {
                try renderView(sidebars, size: CGSize(width: 340, height: 640), dark: dark,
                               to: out.appendingPathComponent("\(prefix)-sidebars-\(dark ? "dark" : "light").png"))
            }

            // SettingsView (left nav + general page)
            let settings = SettingsView().environment(store)
            for dark in [false, true] {
                try renderView(settings, size: CGSize(width: 820, height: 560), dark: dark,
                               to: out.appendingPathComponent("\(prefix)-settings-\(dark ? "dark" : "light").png"))
            }

            // Shared chrome controls strip: Palette + ChromeButtons + PanelButtons + FindBar + BoardLinks
            let items: [PaletteItem] = [
                PaletteItem(id: "new", title: "New Task", detail: "Start a new agent", icon: "plus", shortcut: "⌘N"),
                PaletteItem(id: "term", title: "Toggle Terminal", detail: "Open shell under conversation", icon: "terminal", shortcut: "⌃`"),
                PaletteItem(id: "diff", title: "Review Changes", detail: "Open diff panel", icon: "plusminus", shortcut: "⇧⌘D"),
                PaletteItem(id: "switch", title: "Switch Agent (Handoff)…", detail: "Hand off mid-thread", icon: "arrow.left.arrow.right"),
                PaletteItem(id: "set", title: "Settings", detail: "Preferences and keys", icon: "gearshape", shortcut: "⌘,"),
            ]
            let chromeShowcase = VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 8) {
                    ChromeButton(symbol: "magnifyingglass", help: "Search") {}
                    ChromeButton(symbol: "sidebar.left", help: "Sidebar") {}
                    ChromeButton(symbol: "sidebar.right", help: "Panel", active: true) {}
                    ChromeButton(symbol: "arrow.up.left.and.arrow.down.right", help: "Expand") {}
                    ChromeButton(symbol: "bubble.left.and.bubble.right", help: "Chat") {}
                    ChromeButton(symbol: "plus.bubble", help: "New chat") {}
                    ChromeButton(symbol: "arrow.clockwise", help: "Refresh") {}
                    Spacer(minLength: 8)
                    PanelButton(symbol: "rectangle.split.1x2", help: "Stacked", on: true) {}
                    PanelButton(symbol: "rectangle.split.2x1", help: "Split") {}
                    PanelButton(symbol: "arrow.turn.down.left", help: "Wrap", on: true) {}
                    PanelButton(symbol: "paragraphsign", help: "Whitespace") {}
                    PanelButton(symbol: "list.bullet.indent", help: "Tree", on: true) {}
                }
                HStack(spacing: 8) {
                    BoardLink(link: .init(title: "Review 4 files", symbol: "plus.forwardslash.minus") {})
                    BoardLink(link: .init(title: "View", symbol: "chevron.left.forwardslash.chevron.right") {})
                    BoardLink(link: .init(title: "localhost:5173", symbol: "globe") {})
                    BoardLink(link: .init(title: "View PR", symbol: "arrow.up.right") {})
                    SmallButton(title: "New Task", symbol: "plus", primary: true) {}
                    SmallButton(title: "Copy", symbol: "doc.on.doc") {}
                }
                FindBar(finding: .constant(Finding(query: "retry", searched: "retry", matches: [], index: nil)), previous: {}, next: {})
                PaletteView(
                    placeholder: "Search agents, commands, and messages…",
                    results: { _ in items },
                    choose: { _ in },
                    dismiss: {}
                )
                .frame(height: 290)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .padding(20)
            .background(Palette.paper)

            for dark in [false, true] {
                try renderView(chromeShowcase, size: CGSize(width: 720, height: 480), dark: dark,
                               to: out.appendingPathComponent("\(prefix)-chrome-\(dark ? "dark" : "light").png"))
            }

            // Full Thread + Diff RightPanel (header + servers + Open in + composer + RightPanel tabs)
            UserDefaults.standard.set(true, forKey: RightPanel.openKey)
            UserDefaults.standard.set(RightPanelTab.diff.rawValue, forKey: RightPanel.tabKey)
            UserDefaults.standard.set(420.0, forKey: RightPanel.widthKey)
            let thread = AgentThreadView(session: s1).background(Palette.paper).environment(store)
            for dark in [false, true] {
                try renderView(thread, size: CGSize(width: 1120, height: 600), dark: dark,
                               to: out.appendingPathComponent("\(prefix)-thread-diff-\(dark ? "dark" : "light").png"))
            }
        }
    }

    private func waitUntil(timeout: TimeInterval, _ condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(30))
        }
        return condition()
    }

    private func renderView<V: View>(_ view: V, size: CGSize, dark: Bool, to url: URL) throws {
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
        host.frame = NSRect(origin: .zero, size: size)
        host.appearance = appearance
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = appearance
        window.contentView = host
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        RunLoop.main.run(until: Date().addingTimeInterval(0.35))
        host.layoutSubtreeIfNeeded()
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
            XCTFail("Failed to create bitmap rep for \(url.lastPathComponent)")
            return
        }
        host.cacheDisplay(in: host.bounds, to: rep)
        guard let png = rep.representation(using: .png, properties: [:]) else {
            XCTFail("Failed to encode PNG for \(url.lastPathComponent)")
            return
        }
        try png.write(to: url)
    }
}
