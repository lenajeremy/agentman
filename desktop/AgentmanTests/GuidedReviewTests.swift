import AppKit
import SwiftUI
import XCTest
@testable import Agentman

@MainActor
final class GuidedReviewTests: XCTestCase {

    func testChangeCategoryClassification() {
        XCTAssertEqual(ChangeCategory.classify("src/webhooks/dispatch.ts"), .code)
        XCTAssertEqual(ChangeCategory.classify("desktop/Agentman/Views/GuidedReviewView.swift"), .code)
        XCTAssertEqual(ChangeCategory.classify("internal/protocol/review.go"), .code)
        XCTAssertEqual(ChangeCategory.classify("desktop/Agentman/Daemon/Protocol.swift"), .code)
        XCTAssertEqual(ChangeCategory.classify("internal/daemon/workspace_test.go"), .tests)
        XCTAssertEqual(ChangeCategory.classify("src/webhooks/dispatch.test.ts"), .tests)
        XCTAssertEqual(ChangeCategory.classify("desktop/AgentmanTests/GuidedReviewTests.swift"), .tests)
        XCTAssertEqual(ChangeCategory.classify("package-lock.json"), .generated)
        XCTAssertEqual(ChangeCategory.classify("go.sum"), .generated)
        XCTAssertEqual(ChangeCategory.classify("src/webhooks/fixtures.json"), .generated)
        XCTAssertEqual(ChangeCategory.classify("api/schema.pb.go"), .generated)
    }

    func testTaskWorkHeaderDisplayCountsAndChapterReviewed() {
        let work = TaskWork()
        let changes = [
            WorkspaceChange(path: "internal/daemon/handoff.go", status: "M", category: "code", added: 80, removed: 12),
            WorkspaceChange(path: "internal/daemon/handoff_test.go", status: "M", category: "tests", added: 90, removed: 10),
            WorkspaceChange(path: "go.sum", status: "M", category: "generated", added: 30, removed: 5),
        ]
        work.show(git: nil, changes: changes, guide: nil)

        // Default shows meaningful Code-only counts with approximate marker.
        let approx = work.headerDisplayCounts()
        XCTAssertTrue(approx.approximate)
        XCTAssertEqual(approx.added, 80)
        XCTAssertEqual(approx.removed, 12)

        // Toggling showTotalCounts switches to exact total counts.
        work.showTotalCounts = true
        let total = work.headerDisplayCounts()
        XCTAssertFalse(total.approximate)
        XCTAssertEqual(total.added, 200)
        XCTAssertEqual(total.removed, 27)

        // Chapter-level reviewed toggles all files in the chapter together.
        let ch = ReviewChapter(
            id: "ch-1",
            index: 1,
            role: "core",
            title: "Delta handoff",
            summary: "Sends unseen turns.",
            files: ["internal/daemon/handoff.go", "internal/daemon/session.go"]
        )
        XCTAssertFalse(work.isChapterReviewed(ch))
        work.toggleChapterReviewed(ch)
        XCTAssertTrue(work.isChapterReviewed(ch))
        XCTAssertEqual(work.reviewedFiles, Set(ch.files))
        work.toggleChapterReviewed(ch)
        XCTAssertFalse(work.isChapterReviewed(ch))
        XCTAssertTrue(work.reviewedFiles.isEmpty)
    }

    func testDiffHunkParsingAndMatching() {
        let diff = """
        --- a/src/dispatch.ts
        +++ b/src/dispatch.ts
        @@ -10,4 +10,6 @@
         export async function send(url: string) {
        -  const res = await fetch(url)
        +  const controller = new AbortController()
        +  const timer = setTimeout(() => controller.abort(), 4000)
        +  const res = await fetch(url, { signal: controller.signal })
           return res
         }
        @@ -40,2 +42,3 @@
         export function retry() {
        +  return enqueue()
         }
        """
        let hunks = DiffHunk.parse(diff)
        XCTAssertEqual(hunks.count, 2)
        XCTAssertEqual(hunks[0].newStart, 10)
        XCTAssertEqual(hunks[0].oldLines.count, 4)
        XCTAssertEqual(hunks[0].newLines.count, 6)
        XCTAssertEqual(hunks[0].undoChange.newStart, 10)

        let matched = DiffHunk.matching(startLine: 12, endLine: 14, in: hunks)
        XCTAssertEqual(matched?.id, 0)
        let matchedSecond = DiffHunk.matching(startLine: 43, endLine: 44, in: hunks)
        XCTAssertEqual(matchedSecond?.id, 1)
    }

    func testQueuedReviewNotePromptFormatting() {
        let single = [QueuedReviewNote(path: "src/webhooks/dispatch.ts", startLine: 12, endLine: 15, text: "Make the 4s timeout configurable via env")]
        XCTAssertEqual(
            QueuedReviewNote.composePrompt(single),
            "Regarding `src/webhooks/dispatch.ts:12-15`:\nMake the 4s timeout configurable via env"
        )

        let multi = [
            QueuedReviewNote(path: "src/webhooks/dispatch.ts", startLine: 12, endLine: 15, text: "Make timeout configurable"),
            QueuedReviewNote(path: "src/webhooks/worker.ts", startLine: 28, endLine: 28, text: "Cap retry backoff at 5m"),
        ]
        let composed = QueuedReviewNote.composePrompt(multi)
        XCTAssertTrue(composed.contains("1. `src/webhooks/dispatch.ts:12-15`: Make timeout configurable"))
        XCTAssertTrue(composed.contains("2. `src/webhooks/worker.ts:28`: Cap retry backoff at 5m"))
    }

    func testLargeFileReviewScrollPerformance() throws {
        let client = DaemonClient(socketPath: "/nonexistent/agentman-scroll-bench.sock")
        let store = AgentsStore(client: client)
        let now = Int64(Date().timeIntervalSince1970 * 1000)

        let session = Session(
            id: "claude:bench",
            kind: "claude",
            name: "Scroll bench",
            cwd: "/tmp/bench-repo",
            state: .idle,
            inject: "tmux",
            lastActivityAt: now
        )
        var lines = ["--- a/internal/daemon/large.go", "+++ b/internal/daemon/large.go", "@@ -1,600 +1,600 @@"]
        lines.reserveCapacity(1210)
        for i in 1...600 {
            lines.append("-func handleOldEvent\(i)(ctx context.Context, payload []byte) error { return dispatchLegacy(ctx, \(i), payload) }")
            lines.append("+func handleNewEvent\(i)(ctx context.Context, payload []byte) error { return dispatchFast(ctx, \(i), payload, true) }")
        }
        let bigDiff = lines.joined(separator: "\n")

        let cache = GuidedDiffCache()
        cache.seed(["internal/daemon/large.go": bigDiff])

        let changes = [
            WorkspaceChange(path: "internal/daemon/large.go", status: "M", category: "code", added: 600, removed: 600),
        ]
        let work = TaskWork()
        work.show(git: nil, changes: changes, guide: TaskWork.localFallbackGuide(changes: changes, scope: .uncommitted, baseBranch: "main"))

        let drillIn = TaskPanel(
            session: session,
            work: work,
            tab: .constant(.diff),
            maximised: .constant(false),
            route: .constant(.diff("internal/daemon/large.go")),
            commit: { _ in },
            askForChanges: {},
            initialReviewMode: .guide,
            seededCache: cache,
            close: {}
        )
        .environment(store)

        let size = CGSize(width: 540, height: 800)
        let host = NSHostingView(rootView: drillIn.frame(width: size.width, height: size.height))
        host.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        window.orderBack(nil)
        defer { window.orderOut(nil) }

        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        host.layoutSubtreeIfNeeded()

        func findScrollView(in view: NSView) -> NSScrollView? {
            if let sv = view as? NSScrollView, (sv.documentView?.frame.height ?? 0) > 1000 { return sv }
            for sub in view.subviews {
                if let found = findScrollView(in: sub) { return found }
            }
            return nil
        }

        let sv = try XCTUnwrap(findScrollView(in: host), "Expected NSScrollView inside GuidedDockedDrillInView")
        let docHeight = sv.documentView?.frame.height ?? 0
        XCTAssertGreaterThan(docHeight, 5000)

        let steps = 40
        let start = CACurrentMediaTime()
        var maxStepMs: Double = 0
        for step in 1...steps {
            let t0 = CACurrentMediaTime()
            let y = min(docHeight - size.height, CGFloat(step) * 320)
            sv.contentView.scroll(to: NSPoint(x: 0, y: y))
            sv.reflectScrolledClipView(sv.contentView)
            host.layoutSubtreeIfNeeded()
            let dt = (CACurrentMediaTime() - t0) * 1000
            if dt > maxStepMs { maxStepMs = dt }
        }
        let totalMs = (CACurrentMediaTime() - start) * 1000
        let avgMs = totalMs / Double(steps)
        print("SCROLL_BENCH_1200_LINES: total=\(String(format: "%.1f", totalMs))ms avg=\(String(format: "%.2f", avgMs))ms max=\(String(format: "%.2f", maxStepMs))ms docH=\(Int(docHeight))")
        XCTAssertLessThan(avgMs, 25.0, "Average scroll frame time \(avgMs)ms exceeded budget")
    }

    func testAllHarnessesMetadataAndMinifiedLineClamp() {
        let ids = ManagerStore.defaultSubscriptions.map(\.id)
        XCTAssertEqual(ids, ["claude", "codex", "agy", "opencode", "kiro", "cursor-cli", "gemini"])
        XCTAssertEqual(ManagerStore.harnessMarkKind(for: "agy"), "antigravity")
        XCTAssertEqual(ManagerStore.harnessMarkKind(for: "codex"), "codex")
        XCTAssertEqual(ManagerStore.harnessMarkKind(for: "opencode"), "opencode")
        XCTAssertEqual(ManagerStore.harnessMarkKind(for: "kiro"), "kiro")
        XCTAssertEqual(ManagerStore.harnessMarkKind(for: "cursor-cli"), "cursor-cli")

        let hugeLine = String(repeating: "a", count: 5000)
        let diff = """
        --- a/bundle.js
        +++ b/bundle.js
        @@ -1,1 +1,1 @@
        -old
        +\(hugeLine)
        """
        let built = GuidedDiffCache.buildSync(path: "bundle.js", raw: diff, truncated: false, foldExpansions: [:], fileLines: nil)
        let styledHuge = built.styled.values.map { String($0.characters) }.first { $0.hasPrefix("aaaa") }
        XCTAssertNotNil(styledHuge)
        XCTAssertLessThanOrEqual(styledHuge?.count ?? 9999, 1205)
    }

    func testScrollTrackerUpdatesActiveFileWhileScrolling() {
        let tracker = GuideScrollTracker()
        tracker.registerCard(section: "ch-1", path: "a.ts", rect: CGRect(x: 0, y: 100, width: 700, height: 320))
        tracker.registerCard(section: "ch-1", path: "b.ts", rect: CGRect(x: 0, y: 430, width: 700, height: 300))
        tracker.registerCard(section: "ch-1", path: "c.ts", rect: CGRect(x: 0, y: 740, width: 700, height: 280))

        XCTAssertEqual(tracker.activeFile(in: "ch-1"), "a.ts")

        // Once a.ts only has its pinned header + cap left (420 - 375 = 45pt <= 54pt), b.ts becomes active.
        tracker.offsetY = 375
        XCTAssertEqual(tracker.activeFile(in: "ch-1"), "b.ts")

        tracker.offsetY = 690
        XCTAssertEqual(tracker.activeFile(in: "ch-1"), "c.ts")

        // Scrolling back up restores the earlier file as active.
        tracker.offsetY = 120
        XCTAssertEqual(tracker.activeFile(in: "ch-1"), "a.ts")

        // Short 38pt folded card stays active when aligned at top, advances once scrolled halfway past.
        tracker.registerCard(section: "ch-fold", path: "first.ts", rect: CGRect(x: 0, y: 100, width: 700, height: 300))
        tracker.registerCard(section: "ch-fold", path: "folded.ts", rect: CGRect(x: 0, y: 410, width: 700, height: 38))
        tracker.registerCard(section: "ch-fold", path: "third.ts", rect: CGRect(x: 0, y: 458, width: 700, height: 300))
        tracker.offsetY = 410
        XCTAssertEqual(tracker.activeFile(in: "ch-fold"), "folded.ts")
        tracker.offsetY = 435
        XCTAssertEqual(tracker.activeFile(in: "ch-fold"), "third.ts")

        // Unpinned Raw Diff section bounds (top + optional bottom) track across open and closed sections.
        tracker.registerSectionTop(section: "raw", path: "one.go", minY: 20)
        tracker.registerSectionBottom(section: "raw", path: "one.go", maxY: 420)
        tracker.registerSectionTop(section: "raw", path: "two.go", minY: 436)
        tracker.offsetY = 200
        XCTAssertEqual(tracker.activeFile(in: "raw"), "one.go")
        tracker.offsetY = 390
        XCTAssertEqual(tracker.activeFile(in: "raw"), "two.go")

        // Manual click selection highlights and holds briefly during programmatic scroll.
        tracker.select(section: "ch-1", path: "c.ts", pinDuration: 1.0)
        XCTAssertEqual(tracker.activeFile(in: "ch-1"), "c.ts")
        tracker.offsetY = 125
        XCTAssertEqual(tracker.activeFile(in: "ch-1"), "c.ts")
        tracker.select(section: "ch-1", path: "a.ts", pinDuration: 0)
        tracker.offsetY = 690
        XCTAssertEqual(tracker.activeFile(in: "ch-1"), "c.ts")

        // Marking a tall card reviewed collapses its tracked height and skips to the open file right below.
        tracker.registerCard(section: "ch-collapse", path: "long.ts", rect: CGRect(x: 0, y: 120, width: 700, height: 900))
        tracker.registerCard(section: "ch-collapse", path: "next.ts", rect: CGRect(x: 0, y: 1030, width: 700, height: 400))
        XCTAssertEqual(tracker.cardMinY(section: "ch-collapse", path: "long.ts"), 120)
        tracker.offsetY = 120
        tracker.markCollapsed(section: "ch-collapse", path: "long.ts")
        tracker.registerCard(section: "ch-collapse", path: "next.ts", rect: CGRect(x: 0, y: 168, width: 700, height: 400))
        XCTAssertEqual(tracker.activeFile(in: "ch-collapse"), "next.ts")
    }

    func testInlineNotesAndBlockSelectionSegments() {
        let rawDiff = """
        --- a/foo.go
        +++ b/foo.go
        @@ -10,5 +10,7 @@
         func run() {
        +  step1()
        +  step2()
        +  step3()
           done()
         }
        """
        let loaded = GuidedDiffCache.buildSync(path: "foo.go", raw: rawDiff, truncated: false, foldExpansions: [:], fileLines: nil)
        let note1 = QueuedReviewNote(path: "foo.go", startLine: 11, endLine: 12, text: "Combine step1 and step2.")
        let noteHidden = QueuedReviewNote(path: "foo.go", startLine: 999, endLine: 999, text: "Off-screen note.")
        let layout = GuidedDiffHelpers.noteInsertGroups(
            items: loaded.items,
            notes: [note1, noteHidden],
            visibleRange: 0..<loaded.items.count
        )
        XCTAssertEqual(layout.inline.count, 1)
        XCTAssertEqual(layout.overflow.map(\.id), [noteHidden.id])

        let commented = GuidedDiffHelpers.commentedRanges(for: [note1])
        XCTAssertTrue(GuidedDiffHelpers.isInCommentedRanges(targetLine: 11, ranges: commented))
        XCTAssertTrue(GuidedDiffHelpers.isInCommentedRanges(targetLine: 12, ranges: commented))
        XCTAssertFalse(GuidedDiffHelpers.isInCommentedRanges(targetLine: 13, ranges: commented))

        let askAfter = GuidedDiffHelpers.askInsertAfterIndex(items: loaded.items, askRange: (11, 13))
        let segments = GuidedDiffSegment.build(
            range: 0..<loaded.items.count,
            firstSpotlightIndex: nil,
            askInsertAfterIndex: askAfter,
            noteInsertGroups: layout.inline
        )
        let hasInlineNotes = segments.contains {
            if case .inlineNotes(_, let notes) = $0.kind { return notes.count == 1 }
            return false
        }
        let hasInlineAsk = segments.contains {
            if case .inlineAsk = $0.kind { return true }
            return false
        }
        XCTAssertTrue(hasInlineNotes)
        XCTAssertTrue(hasInlineAsk)
    }

    func testDiffSyntaxHighlightingTokens() throws {
        let goLang = try XCTUnwrap(CodeHighlighter.language(for: "internal/source/antigravity.go"))
        let goLine = #"    if wt := s.cwds.lookup(transcript, cwd); wt != "" { s.lsofMu.Lock(); return nil } // keep worktree"#
        let goTokens = CodeHighlighter.tokens(in: goLine, language: goLang)
        let goTexts = goTokens.map { ((goLine as NSString).substring(with: $0.0), $0.1) }
        XCTAssertTrue(goTexts.contains { $0.0 == "if" && $0.1 == .keyword })
        XCTAssertTrue(goTexts.contains { $0.0 == "cwds" && $0.1 == .property })
        XCTAssertTrue(goTexts.contains { $0.0 == "lookup" && $0.1 == .function })
        XCTAssertTrue(goTexts.contains { $0.0 == "lsofMu" && $0.1 == .property })
        XCTAssertTrue(goTexts.contains { $0.0 == "Lock" && $0.1 == .function })
        XCTAssertTrue(goTexts.contains { $0.0 == #""""# && $0.1 == .string })
        XCTAssertTrue(goTexts.contains { $0.1 == .comment })

        let goSig = "func parse(path string) error { return slot.error }"
        let goSigTokens = CodeHighlighter.tokens(in: goSig, language: goLang)
        let goSigTexts = goSigTokens.map { ((goSig as NSString).substring(with: $0.0), $0.1) }
        XCTAssertTrue(goSigTexts.contains { $0.0 == "string" && $0.1 == .type })
        XCTAssertTrue(goSigTexts.contains { $0.0 == "error" && $0.1 == .type })
        // Return type `error` is a type token; property access `.error` is a property token, not a type.
        XCTAssertTrue(goSigTexts.contains { $0.0 == "error" && $0.1 == .property })
        let errorTypeMatches = goSigTexts.filter { $0.0 == "error" && $0.1 == .type }
        XCTAssertEqual(errorTypeMatches.count, 1)

        let tsLang = try XCTUnwrap(CodeHighlighter.language(for: "mobile/components/review/InlineAskSheet.tsx"))
        let tsLine = "  visible: boolean; path: string; startLine: number; notes: QueuedReviewNote[];"
        let tsTokens = CodeHighlighter.tokens(in: tsLine, language: tsLang)
        let tsTexts = tsTokens.map { ((tsLine as NSString).substring(with: $0.0), $0.1) }
        XCTAssertTrue(tsTexts.contains { $0.0 == "boolean" && $0.1 == .type })
        XCTAssertTrue(tsTexts.contains { $0.0 == "string" && $0.1 == .type })
        XCTAssertTrue(tsTexts.contains { $0.0 == "number" && $0.1 == .type })
        XCTAssertTrue(tsTexts.contains { $0.0 == "QueuedReviewNote" && $0.1 == .type })
    }

    func testProtocolDecodesReviewGuideAndSubscriptions() throws {
        let guideJSON = """
        {
          "type": "review_guide",
          "sessionId": "claude:1",
          "reviewGuide": {
            "headline": "Replace sync webhook delivery with bounded retries",
            "intent": "Stop slow webhook endpoints from blocking request workers.",
            "chapters": [
              {
                "id": "ch-1",
                "index": 1,
                "role": "core",
                "title": "Bounded 4s timeout",
                "summary": "Outbound calls now abort after 4s and re-queue failed events.",
                "mechanism": "dispatch.send wires an AbortController into fetch and drops timed-out deliveries onto retryQueue.",
                "watchOut": {
                  "text": "Timeout is hardcoded to 4000ms instead of reading WEBHOOK_TIMEOUT_MS.",
                  "path": "src/webhooks/dispatch.ts",
                  "startLine": 12,
                  "endLine": 14,
                  "code": "4000"
                },
                "links": [
                  {"text": "abort after 4s", "path": "src/webhooks/dispatch.ts", "startLine": 12, "endLine": 14, "highlight": "4000"}
                ],
                "files": ["src/webhooks/dispatch.ts"],
                "fileHunks": {
                  "src/webhooks/dispatch.ts": [
                    {"startLine": 10, "endLine": 16, "label": "4s abort timeout"}
                  ]
                }
              }
            ],
            "scope": "uncommitted",
            "diffHash": "abc123",
            "generatedAt": 1700000000000,
            "source": "ai",
            "codeFiles": 2,
            "testFiles": 1,
            "generatedFiles": 1,
            "codeAdded": 58,
            "codeRemoved": 14,
            "testAdded": 90,
            "testRemoved": 0,
            "genAdded": 120,
            "genRemoved": 20,
            "formattingHidden": 19
          }
        }
        """
        let event = try JSONDecoder().decode(DaemonEvent.self, from: Data(guideJSON.utf8))
        let guide = try XCTUnwrap(event.reviewGuide)
        XCTAssertEqual(guide.headline, "Replace sync webhook delivery with bounded retries")
        XCTAssertEqual(guide.intent, "Stop slow webhook endpoints from blocking request workers.")
        XCTAssertEqual(guide.chapters.count, 1)
        XCTAssertEqual(guide.chapters[0].role, "core")
        XCTAssertEqual(guide.chapters[0].watchOut?.code, "4000")
        XCTAssertEqual(guide.chapters[0].fileHunks?["src/webhooks/dispatch.ts"]?.first?.label, "4s abort timeout")
        XCTAssertEqual(guide.chapters[0].links?.first?.highlight, "4000")
        XCTAssertEqual(guide.hiddenNonCodeCount, 2)
        XCTAssertEqual(guide.totalAdded, 268)
        XCTAssertEqual(guide.formattingHidden, 19)

        let settingsJSON = """
        {
          "type": "manager_settings",
          "managerSettings": {
            "chatModel": "claude-opus-5-5",
            "briefModel": "claude-opus-5-5",
            "effort": "medium",
            "briefs": true,
            "autoApprove": true,
            "style": "Calm",
            "instructions": "",
            "keySet": true,
            "subscription": "codex",
            "activeSubscription": "codex",
            "subscriptions": [
              {"id": "claude", "name": "Claude Code", "available": true},
              {"id": "codex", "name": "Codex", "available": true},
              {"id": "agy", "name": "Antigravity", "available": false}
            ]
          },
          "managerStatus": {
            "state": "idle",
            "keySet": true,
            "activeSubscription": "codex"
          }
        }
        """
        let settingsEvent = try JSONDecoder().decode(DaemonEvent.self, from: Data(settingsJSON.utf8))
        let settings = try XCTUnwrap(settingsEvent.managerSettings)
        XCTAssertTrue(settings.keySet)
        XCTAssertEqual(settings.subscription, "codex")
        XCTAssertEqual(settings.activeSubscription, "codex")
        XCTAssertEqual(settings.subscriptions?.count, 3)
        XCTAssertNil(settings.editable.activeSubscription)
        XCTAssertNil(settings.editable.subscriptions)
        XCTAssertEqual(settings.editable.subscription, "codex")
    }

    /// Renders Guided Review (Expanded Paired Chapters, Expanded Raw Diff,
    /// Docked Overview, Docked Drill-In, and Subscription Settings) in Light & Dark
    /// when `AGENTMAN_GUIDED_REVIEW_SHOTS` is set.
    func testRenderGuidedReviewScreens() throws {
        guard let dir = ProcessInfo.processInfo.environment["AGENTMAN_GUIDED_REVIEW_SHOTS"], !dir.isEmpty else {
            return
        }
        let out = URL(fileURLWithPath: dir)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

        let client = DaemonClient(socketPath: "/nonexistent/agentman-guided-shots.sock")
        let store = AgentsStore(client: client)
        let now = Int64(Date().timeIntervalSince1970 * 1000)

        var settingsEvent = DaemonEvent(type: "manager_settings")
        settingsEvent.managerSettings = ManagerSettings(
            chatModel: "claude-opus-5-5",
            briefModel: "claude-opus-5-5",
            effort: "medium",
            briefs: true,
            autoApprove: true,
            style: "Calm and concise.",
            instructions: "",
            keySet: true,
            provider: "anthropic",
            anthropicKeySet: false,
            geminiKeySet: false,
            subscription: "claude",
            activeSubscription: "claude",
            subscriptions: [
                SubscriptionOption(id: "claude", name: "Claude Code", available: true),
                SubscriptionOption(id: "codex", name: "Codex", available: true),
                SubscriptionOption(id: "agy", name: "Antigravity", available: true),
                SubscriptionOption(id: "opencode", name: "OpenCode", available: true),
                SubscriptionOption(id: "kiro", name: "Kiro", available: true),
                SubscriptionOption(id: "cursor-cli", name: "Cursor", available: true),
                SubscriptionOption(id: "gemini", name: "Gemini CLI", available: false),
            ]
        )
        settingsEvent.managerStatus = ManagerStatus(state: "idle", keySet: true, activeSubscription: "claude")
        store.manager.apply(settingsEvent)

        var verifyEvent = DaemonEvent(type: "manager_verification")
        verifyEvent.verification = Verification(sessionId: "claude:demo", state: "passed", summary: "Tests pass (14 passed)", updatedAt: now)
        store.manager.apply(verifyEvent)

        let session = Session(
            id: "claude:demo",
            kind: "claude",
            name: "In-place model switching",
            cwd: "/tmp/demo-repo",
            state: .idle,
            inject: "tmux",
            lastActivityAt: now,
            model: "claude-opus-4-6"
        )
        var sessEvent = DaemonEvent(type: "sessions")
        sessEvent.sessions = [session]
        store.apply(sessEvent)

        let changes = [
            WorkspaceChange(path: "internal/daemon/handoff.go", status: "M", category: "code", added: 58, removed: 8),
            WorkspaceChange(path: "internal/daemon/session.go", status: "M", category: "code", added: 20, removed: 4),
            WorkspaceChange(path: "desktop/Agentman/Views/AgentThreadView.swift", status: "M", category: "code", added: 31, removed: 19),
            WorkspaceChange(path: "desktop/Agentman/Views/ProviderHandoffViews.swift", status: "M", category: "code", added: 13, removed: 9),
            WorkspaceChange(path: "desktop/Agentman/Views/ThreadTimeline.swift", status: "M", category: "code", added: 20, removed: 6),
            WorkspaceChange(path: "internal/daemon/handoff_test.go", status: "??", category: "tests", added: 62, removed: 14),
            WorkspaceChange(path: "internal/daemon/session_test.go", status: "M", category: "tests", added: 32, removed: 10),
            WorkspaceChange(path: "desktop/AgentmanTests/T3ParityFeaturesTests.swift", status: "M", category: "tests", added: 38, removed: 8),
            WorkspaceChange(path: "desktop/AgentmanTests/ProviderHandoffTests.swift", status: "??", category: "tests", added: 22, removed: 6),
            WorkspaceChange(path: "desktop/Agentman/Daemon/Protocol.swift", status: "M", category: "generated", added: 34, removed: 6),
            WorkspaceChange(path: "internal/daemon/fixtures.json", status: "M", category: "generated", added: 18, removed: 2),
        ]

        let link1 = ReviewLink(text: "only unseen turns", path: "internal/daemon/handoff.go", startLine: 91, endLine: 98, highlight: "TurnsAfter")
        let link2 = ReviewLink(text: "4,000 tokens", path: "internal/daemon/handoff.go", startLine: 143, endLine: 151, highlight: "4000")
        let guide = ReviewGuide(
            headline: "Models now switch inside the same chat",
            intent: "Switch between Claude and Codex mid-thread without spawning a second conversation.",
            summary: nil,
            chapters: [
                ReviewChapter(
                    id: "ch-1",
                    index: 1,
                    role: "core",
                    title: "Waits until you send to hand off",
                    summary: "Picking another model doesn't open a modal or start a new chat. On your next send, it sends only unseen turns and trims long threads to 4,000 tokens.",
                    mechanism: "BuildDeltaHandoff reads the provider cursor from Session.RecordCursor and packs a bounded delta summary on send.",
                    watchOut: ReviewWatchOut(
                        text: "Token budget is hardcoded to 4000 in maxHandoffTokens instead of scaling with the target model.",
                        path: "internal/daemon/handoff.go",
                        startLine: 143,
                        endLine: 145,
                        code: "maxHandoffTokens"
                    ),
                    links: [link1, link2],
                    files: ["internal/daemon/handoff.go", "internal/daemon/session.go"],
                    fileHunks: [
                        "internal/daemon/handoff.go": [
                            ReviewHunkRef(startLine: 91, endLine: 98, label: "delta cursor"),
                            ReviewHunkRef(startLine: 143, endLine: 151, label: "token budget"),
                        ]
                    ]
                ),
                ReviewChapter(
                    id: "ch-2",
                    index: 2,
                    role: "consequence",
                    title: "Moves model switching into the composer",
                    summary: "Replaces Switch Agent… with the composer menu so switching stays in one thread.",
                    mechanism: "AgentThreadView writes the selected provider into pendingHandoff and renders an inline boundary via ThreadTimeline.",
                    links: nil,
                    files: ["desktop/Agentman/Views/AgentThreadView.swift", "desktop/Agentman/Views/ProviderHandoffViews.swift"]
                ),
                ReviewChapter(
                    id: "ch-3",
                    index: 3,
                    role: "consequence",
                    title: "Marks the switch in the conversation",
                    summary: "Draws a quiet divider where one model hands off to the next.",
                    links: nil,
                    files: ["desktop/Agentman/Views/ThreadTimeline.swift"]
                ),
            ],
            scope: "uncommitted",
            baseBranch: "main",
            diffHash: "demo",
            generatedAt: now,
            source: "ai",
            note: nil,
            codeFiles: 5,
            testFiles: 4,
            generatedFiles: 2,
            codeAdded: 142,
            codeRemoved: 46,
            testAdded: 154,
            testRemoved: 38,
            genAdded: 52,
            genRemoved: 8,
            formattingHidden: 14
        )

        let handoffDiff = """
        --- a/internal/daemon/handoff.go
        +++ b/internal/daemon/handoff.go
        @@ -91,3 +91,8 @@
         func BuildDeltaHandoff(t *Thread, target ProviderKind) (string, error) {
        -  return spawnForkedThread(t, target, t.AllTurns())
        +  lastSeen := t.LastCursorFor(target)
        +  turns := t.TurnsAfter(lastSeen)
        +  if lastSeen == "" {
        +    return buildFullSummary(t.Goal, turns, maxHandoffTokens)
        +  }
        +  return buildDeltaSummary(t.Goal, turns, maxHandoffTokens)
         }
        @@ -138,3 +143,9 @@
         const maxHandoffTokens = 4000
         func buildDeltaSummary(goal string, turns []Turn, budget int) (string, error) {
        +  if budget <= 0 { budget = maxHandoffTokens }
        +  var b strings.Builder
        +  for _, turn := range trimRecentTurns(turns, budget-len(goal)/4) {
        +    writeCompactTurn(&b, turn)
        +  }
        +  return b.String(), nil
         }
        """
        let sessionDiff = """
        --- a/internal/daemon/session.go
        +++ b/internal/daemon/session.go
        @@ -40,3 +40,5 @@
         func (s *Session) RecordCursor(kind ProviderKind, turnID string) {
        +  if s.cursors == nil { s.cursors = map[ProviderKind]string{} }
        +  s.cursors[kind] = turnID
         }
        """
        let timelineDiff = """
        --- a/desktop/Agentman/Views/ThreadTimeline.swift
        +++ b/desktop/Agentman/Views/ThreadTimeline.swift
        @@ -512,2 +512,5 @@
         struct ProviderBoundaryRow: View {
        +  let from: ProviderKind
        +  let to: ProviderKind
        +  var body: some View { HandoffDivider(from: from, to: to) }
         }
        """

        let cache = GuidedDiffCache()
        cache.seed([
            "internal/daemon/handoff.go": handoffDiff,
            "internal/daemon/session.go": sessionDiff,
            "desktop/Agentman/Views/ThreadTimeline.swift": timelineDiff,
        ], formattingHidden: [
            "internal/daemon/handoff.go": 14,
        ])

        let git = GitState(sessionId: session.id, branch: "feat/model-handoff", defaultBranch: "main", ahead: 0, behind: 0, aheadOfDefault: 0, changes: changes.count)

        ThemeChoice.shared.theme = .site

        for dark in [false, true] {
            let suffix = dark ? "dark" : "light"

            // 1. Direction B · Expanded Paired Chapters (matching xoeq0ge6v2)
            let workDirB = TaskWork()
            workDirB.show(
                git: git,
                changes: changes,
                guide: guide,
                notes: [],
                reviewed: [
                    "internal/daemon/session.go",
                    "desktop/Agentman/Views/AgentThreadView.swift",
                    "desktop/Agentman/Views/ProviderHandoffViews.swift",
                ]
            )
            let dirB = TaskPanel(
                session: session,
                work: workDirB,
                tab: .constant(.diff),
                maximised: .constant(true),
                route: .constant(nil),
                commit: { _ in },
                askForChanges: {},
                initialReviewMode: .guide,
                seededCache: cache,
                close: {}
            )
            .environment(store)
            try renderView(dirB, size: CGSize(width: 1168, height: 830), dark: dark,
                           to: out.appendingPathComponent("direction-b-\(suffix).png"))

            // 2. State 1 · Inline Ask & Queued Notes (matching 4c5aduh4o7)
            let workState1 = TaskWork()
            workState1.show(
                git: git,
                changes: changes,
                guide: guide,
                notes: [
                    QueuedReviewNote(path: "desktop/Agentman/Views/AgentThreadView.swift", startLine: 185, endLine: 185, text: "Keep a keyboard shortcut hint next to the active provider name.")
                ],
                reviewed: [
                    "internal/daemon/session.go",
                    "desktop/Agentman/Views/AgentThreadView.swift",
                    "desktop/Agentman/Views/ProviderHandoffViews.swift",
                ]
            )
            let state1 = TaskPanel(
                session: session,
                work: workState1,
                tab: .constant(.diff),
                maximised: .constant(true),
                route: .constant(nil),
                commit: { _ in },
                askForChanges: {},
                initialReviewMode: .guide,
                seededCache: cache,
                initialAsk: (
                    path: "internal/daemon/handoff.go",
                    start: 94,
                    end: 96,
                    draft: "Scale the token budget to 15% of the target model's context window instead of hardcoding 4,000."
                ),
                close: {}
            )
            .environment(store)
            try renderView(state1, size: CGSize(width: 1168, height: 830), dark: dark,
                           to: out.appendingPathComponent("state1-inline-ask-\(suffix).png"))

            // 3. State 2 · Link Jump Spotlight (matching pa2uypfryp)
            let workState2 = TaskWork()
            workState2.show(
                git: git,
                changes: changes,
                guide: guide,
                notes: [],
                reviewed: [
                    "internal/daemon/session.go",
                    "desktop/Agentman/Views/AgentThreadView.swift",
                    "desktop/Agentman/Views/ProviderHandoffViews.swift",
                ]
            )
            workState2.activeLink = ActiveReviewLink(chapterID: "ch-1", link: link2)
            let state2 = TaskPanel(
                session: session,
                work: workState2,
                tab: .constant(.diff),
                maximised: .constant(true),
                route: .constant(nil),
                commit: { _ in },
                askForChanges: {},
                initialReviewMode: .guide,
                seededCache: cache,
                close: {}
            )
            .environment(store)
            try renderView(state2, size: CGSize(width: 1168, height: 830), dark: dark,
                           to: out.appendingPathComponent("state2-link-jump-\(suffix).png"))

            // 4. Docked Overview (matching jikq8j5fmz)
            let workDocked = TaskWork()
            workDocked.show(
                git: git,
                changes: changes,
                guide: guide,
                notes: [],
                reviewed: ["internal/daemon/session.go"]
            )
            let dockedGuide = TaskPanel(
                session: session,
                work: workDocked,
                tab: .constant(.diff),
                maximised: .constant(false),
                route: .constant(nil),
                commit: { _ in },
                askForChanges: {},
                initialReviewMode: .guide,
                seededCache: cache,
                close: {}
            )
            .environment(store)
            try renderView(dockedGuide, size: CGSize(width: 448, height: 830), dark: dark,
                           to: out.appendingPathComponent("docked-guide-\(suffix).png"))

            // 5. State 3 · Docked Drill-In with Spotlighted 2nd Hunk (matching 07va1yq3on)
            let workDrillIn = TaskWork()
            workDrillIn.show(
                git: git,
                changes: changes,
                guide: guide,
                notes: [],
                reviewed: ["internal/daemon/session.go"]
            )
            workDrillIn.activeLink = ActiveReviewLink(chapterID: "ch-1", link: link2)
            let dockedDrillIn = TaskPanel(
                session: session,
                work: workDrillIn,
                tab: .constant(.diff),
                maximised: .constant(false),
                route: .constant(.diff("internal/daemon/handoff.go")),
                commit: { _ in },
                askForChanges: {},
                initialReviewMode: .guide,
                seededCache: cache,
                close: {}
            )
            .environment(store)
            try renderView(dockedDrillIn, size: CGSize(width: 510, height: 830), dark: dark,
                           to: out.appendingPathComponent("docked-drillin-\(suffix).png"))

            // 6. State 4 · Expanded Raw Diff Tab Grouped by File Type (matching yze8ciav9f)
            let rawDiff = TaskPanel(
                session: session,
                work: workDirB,
                tab: .constant(.diff),
                maximised: .constant(true),
                route: .constant(nil),
                commit: { _ in },
                askForChanges: {},
                initialReviewMode: .diff,
                seededCache: cache,
                close: {}
            )
            .environment(store)
            try renderView(rawDiff, size: CGSize(width: 1168, height: 830), dark: dark,
                           to: out.appendingPathComponent("raw-diff-\(suffix).png"))

            // 6b. Review v2 · Diff tab with Comments filter active
            let workCommentsFilter = TaskWork()
            workCommentsFilter.show(
                git: git,
                changes: changes,
                guide: guide,
                notes: [
                    QueuedReviewNote(path: "internal/daemon/handoff.go", startLine: 94, endLine: 96, text: "Skip empty system turns when computing the delta."),
                    QueuedReviewNote(path: "desktop/Agentman/Views/ThreadTimeline.swift", startLine: 514, endLine: 515, text: "Hide provider icon when switching between models from the same vendor."),
                ],
                reviewed: []
            )
            workCommentsFilter.diffCommentsOnly = true
            let rawCommentsDiff = TaskPanel(
                session: session,
                work: workCommentsFilter,
                tab: .constant(.diff),
                maximised: .constant(true),
                route: .constant(nil),
                commit: { _ in },
                askForChanges: {},
                initialReviewMode: .diff,
                seededCache: cache,
                close: {}
            )
            .environment(store)
            try renderView(rawCommentsDiff, size: CGSize(width: 1168, height: 830), dark: dark,
                           to: out.appendingPathComponent("raw-diff-comments-\(suffix).png"))

            // 7. Harness selector in Agentman Chat + Settings General + Scrolled Sticky Guide
            if !dark {
                let managerChat = ManagerChatView()
                    .environment(store)
                try renderView(managerChat, size: CGSize(width: 900, height: 680), dark: false,
                               to: out.appendingPathComponent("manager-chat-harness.png"))
                let settingsView = SettingsView()
                    .environment(store)
                try renderView(settingsView, size: CGSize(width: 780, height: 680), dark: false,
                               to: out.appendingPathComponent("settings-harness.png"))

                // Scrolled Guide & Raw Diff to verify sticky chapter sidebar + pinned file headers.
                let workScroll = TaskWork()
                workScroll.show(git: git, changes: changes, guide: guide, notes: [], reviewed: [])
                let tallGuide = TaskPanel(
                    session: session,
                    work: workScroll,
                    tab: .constant(.diff),
                    maximised: .constant(true),
                    route: .constant(nil),
                    commit: { _ in },
                    askForChanges: {},
                    initialReviewMode: .guide,
                    seededCache: cache,
                    close: {}
                )
                .environment(store)
                try renderView(tallGuide, size: CGSize(width: 1168, height: 830), dark: false, scrollY: 320,
                               to: out.appendingPathComponent("scrolled-sticky-guide.png"))
                try renderView(tallGuide, size: CGSize(width: 1168, height: 830), dark: false, scrollY: 720,
                               to: out.appendingPathComponent("scrolled-second-file-guide.png"))

                let tallRaw = TaskPanel(
                    session: session,
                    work: workScroll,
                    tab: .constant(.diff),
                    maximised: .constant(true),
                    route: .constant(nil),
                    commit: { _ in },
                    askForChanges: {},
                    initialReviewMode: .diff,
                    seededCache: cache,
                    close: {}
                )
                .environment(store)
                try renderView(tallRaw, size: CGSize(width: 1168, height: 830), dark: false, scrollY: 280,
                               to: out.appendingPathComponent("scrolled-sticky-raw.png"))

                // Verify DiffView syntax highlighting on Go code (the < Review antigravity.go view).
                let goDiffSample = """
                @@ -275,7 +275,7 @@
                 \t}
                 \tcwd = preferLiveDir(cwd, procFn(pid))
                 \tif s.cwds != nil {
                -\t\tif wt := s.cwds.lookup(transcript, cwd, antigravityTranscriptWorktreeCwd); wt != "" {
                +\t\tif wt := s.cwds.lookup(transcript, cwd, antigravityTranscriptWorktreeCwdRange); wt != "" {
                 \t\t\tcwd = preferLiveDir(cwd, wt)
                 \t\t}
                 \t}
                @@ -488,8 +488,11 @@
                 \t}
                 \theld := s.openConversations(ctx, s.home, pids)
                 \tif held == nil {
                -\t\t// lsof missing or timed out: do not remember a blank answer as if it
                -\t\t// were a real one, or every session would vanish for the whole TTL.
                +\t\t// lsof missing or timed out: reuse the last known map when available so
                +\t\t// pane-backed sessions do not flash back to their raw pane title/cwd.
                +\t\tif cached.held != nil {
                +\t\t\treturn cached.held
                +\t\t}
                 \t\treturn nil
                 \t}
                 \ts.lsofMu.Lock()
                """
                let diffViewGo = DiffView(
                    rows: DiffRow.folded(DiffRow.parse(goDiffSample)),
                    path: "internal/source/antigravity.go",
                    folds: true
                )
                .background(Palette.surface)
                try renderView(diffViewGo, size: CGSize(width: 920, height: 480), dark: false,
                               to: out.appendingPathComponent("diff-view-go-light.png"))
                try renderView(diffViewGo, size: CGSize(width: 920, height: 480), dark: true,
                               to: out.appendingPathComponent("diff-view-go-dark.png"))

                // 8. Responsive wide docked panel (maximised: false, width: 920 >= 820) auto-expands.
                let wideDocked = TaskPanel(
                    session: session,
                    work: workDirB,
                    tab: .constant(.diff),
                    maximised: .constant(false),
                    route: .constant(nil),
                    commit: { _ in },
                    askForChanges: {},
                    initialReviewMode: .guide,
                    seededCache: cache,
                    close: {}
                )
                .environment(store)
                try renderView(wideDocked, size: CGSize(width: 920, height: 830), dark: true,
                               to: out.appendingPathComponent("responsive-wide-docked-dark.png"))

                // 9. Inline review comment card on diff lines + multi-line block selection + indented folded notes.
                let workComments = TaskWork()
                workComments.show(
                    git: git,
                    changes: changes,
                    guide: guide,
                    notes: [
                        QueuedReviewNote(path: "internal/daemon/handoff.go", startLine: 145, endLine: 147, text: "Trim by rune count instead of raw bytes so UTF-8 messages never split mid-character."),
                        QueuedReviewNote(path: "internal/daemon/session.go", startLine: 41, endLine: 42, text: "Guard concurrent cursor writes with a mutex."),
                        QueuedReviewNote(path: "internal/daemon/session.go", startLine: 43, endLine: 43, text: "Keep plain English naming here."),
                    ],
                    reviewed: ["internal/daemon/session.go"]
                )
                let commentsView = TaskPanel(
                    session: session,
                    work: workComments,
                    tab: .constant(.diff),
                    maximised: .constant(true),
                    route: .constant(nil),
                    commit: { _ in },
                    askForChanges: {},
                    initialReviewMode: .guide,
                    seededCache: cache,
                    initialAsk: (path: "internal/daemon/handoff.go", start: 92, end: 95, draft: "Skip empty system turns when computing the delta."),
                    close: {}
                )
                .environment(store)
                try renderView(commentsView, size: CGSize(width: 1168, height: 920), dark: false,
                               to: out.appendingPathComponent("inline-comments-light.png"))
                try renderView(commentsView, size: CGSize(width: 1168, height: 920), dark: true,
                               to: out.appendingPathComponent("inline-comments-dark.png"))

                // 10. Folded reviewed file with indented queued notes underneath (dark & light).
                let foldedWithNotes = VStack(alignment: .leading, spacing: 12) {
                    GuidedFoldedStrip(
                        change: WorkspaceChange(path: "mobile/app/agentman-settings/models.tsx", status: "M", category: "code", added: 112, removed: 5),
                        scope: .uncommitted,
                        isSplit: false,
                        fileNotes: [
                            QueuedReviewNote(path: "mobile/app/agentman-settings/models.tsx", startLine: 44, endLine: 44, text: "Use plain English here."),
                            QueuedReviewNote(path: "mobile/app/agentman-settings/models.tsx", startLine: 50, endLine: 50, text: "Keep the previous shorter wording."),
                        ],
                        onToggleReviewed: {},
                        onOpenInEditor: {},
                        onToggleSplit: {},
                        onExpandUnchanged: {},
                        onUndoFile: {},
                        onRemoveNote: { _ in }
                    )
                }
                .padding(20)
                .background(GuideInk.canvas)
                try renderView(foldedWithNotes, size: CGSize(width: 900, height: 220), dark: true,
                               to: out.appendingPathComponent("folded-notes-dark.png"))
            }
        }
    }

    private func renderView<V: View>(_ view: V, size: CGSize, dark: Bool, scrollY: CGFloat = 0, to url: URL) throws {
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
        if scrollY > 0 {
            func findTallScrollView(in v: NSView) -> NSScrollView? {
                if let sv = v as? NSScrollView, (sv.documentView?.frame.height ?? 0) > size.height { return sv }
                for sub in v.subviews {
                    if let found = findTallScrollView(in: sub) { return found }
                }
                return nil
            }
            if let sv = findTallScrollView(in: host) {
                sv.contentView.scroll(to: NSPoint(x: 0, y: scrollY))
                sv.reflectScrolledClipView(sv.contentView)
                RunLoop.main.run(until: Date().addingTimeInterval(0.2))
                host.layoutSubtreeIfNeeded()
            }
        }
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
