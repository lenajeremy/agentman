import AppKit
import SwiftUI
import XCTest
@testable import Agentman

@MainActor
final class GuidedReviewTests: XCTestCase {

    func testChangeCategoryClassification() {
        XCTAssertEqual(ChangeCategory.classify("src/webhooks/dispatch.ts"), .code)
        XCTAssertEqual(ChangeCategory.classify("desktop/Agentman/Views/GuidedReviewView.swift"), .code)
        XCTAssertEqual(ChangeCategory.classify("internal/daemon/workspace_test.go"), .tests)
        XCTAssertEqual(ChangeCategory.classify("src/webhooks/dispatch.test.ts"), .tests)
        XCTAssertEqual(ChangeCategory.classify("desktop/AgentmanTests/GuidedReviewTests.swift"), .tests)
        XCTAssertEqual(ChangeCategory.classify("package-lock.json"), .generated)
        XCTAssertEqual(ChangeCategory.classify("go.sum"), .generated)
        XCTAssertEqual(ChangeCategory.classify("src/webhooks/fixtures.json"), .generated)
        XCTAssertEqual(ChangeCategory.classify("api/schema.pb.go"), .generated)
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

    func testProtocolDecodesReviewGuideAndSubscriptions() throws {
        let guideJSON = """
        {
          "type": "review_guide",
          "sessionId": "claude:1",
          "reviewGuide": {
            "headline": "Replace sync webhook delivery with bounded retries",
            "chapters": [
              {
                "id": "ch-1",
                "index": 1,
                "title": "Bounded 4s timeout",
                "summary": "Outbound calls now abort after 4s and re-queue failed events.",
                "links": [
                  {"text": "abort after 4s", "path": "src/webhooks/dispatch.ts", "startLine": 12, "endLine": 14, "highlight": "4000"}
                ],
                "files": ["src/webhooks/dispatch.ts"]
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
            "genRemoved": 20
          }
        }
        """
        let event = try JSONDecoder().decode(DaemonEvent.self, from: Data(guideJSON.utf8))
        let guide = try XCTUnwrap(event.reviewGuide)
        XCTAssertEqual(guide.headline, "Replace sync webhook delivery with bounded retries")
        XCTAssertEqual(guide.chapters.count, 1)
        XCTAssertEqual(guide.chapters[0].links?.first?.highlight, "4000")
        XCTAssertEqual(guide.hiddenNonCodeCount, 2)
        XCTAssertEqual(guide.totalAdded, 268)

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
            summary: nil,
            chapters: [
                ReviewChapter(
                    id: "ch-1",
                    index: 1,
                    title: "Waits until you send to hand off",
                    summary: "Picking another model doesn't open a modal or start a new chat. On your next send, it sends only unseen turns and trims long threads to 4,000 tokens.",
                    links: [link1, link2],
                    files: ["internal/daemon/handoff.go", "internal/daemon/session.go"]
                ),
                ReviewChapter(
                    id: "ch-2",
                    index: 2,
                    title: "Moves model switching into the composer",
                    summary: "Replaces Switch Agent… with the composer menu so switching stays in one thread.",
                    links: nil,
                    files: ["desktop/Agentman/Views/AgentThreadView.swift", "desktop/Agentman/Views/ProviderHandoffViews.swift"]
                ),
                ReviewChapter(
                    id: "ch-3",
                    index: 3,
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
            genRemoved: 8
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
        }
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
