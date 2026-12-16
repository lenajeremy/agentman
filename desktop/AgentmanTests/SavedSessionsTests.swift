import SwiftUI
import XCTest
@testable import Agentman

/// What isn't running, kept by the daemon through restarts: the projects,
/// the sessions paused by one, and those that closed.
@MainActor
final class SavedSessionsTests: XCTestCase {
    private let now = Int64(Date().timeIntervalSince1970 * 1000)

    private func session(_ id: String, _ cwd: String = "/r/shop", days: Double = 0, state: SessionState = .ended,
                         inject: String = "none") -> Session {
        let parts = id.split(separator: ":")
        return Session(id: id, kind: String(parts[0]), nativeId: parts.count > 1 ? String(parts[1]) : nil, name: id, cwd: cwd,
                       state: state, inject: inject, lastActivityAt: now - Int64(days * 86_400_000))
    }

    private func library(paused: [Session] = [], closed: [Session] = [], projects: [String] = []) -> SavedLibrary {
        SavedLibrary(projects: projects.map { SavedProject(id: $0, usedAt: now) },
                     sessions: paused.map { SavedSession(session: $0, project: $0.cwd, paused: true) }
                        + closed.map { SavedSession(session: $0, project: $0.cwd, closedAt: now) })
    }

    private func event(_ library: SavedLibrary) -> DaemonEvent {
        var event = DaemonEvent(type: "library")
        event.library = library
        return event
    }

    private func listed(_ sessions: [Session]) -> DaemonEvent {
        var event = DaemonEvent(type: "sessions")
        event.sessions = sessions
        return event
    }

    // MARK: Reading the library

    func testTheDaemonsLibraryIsRead() throws {
        let json = """
        {"type":"library","library":{"projects":[{"id":"/r/shop","usedAt":5}],
         "sessions":[{"session":{"id":"claude:a","kind":"claude","nativeId":"a","name":"Cart","cwd":"/r/shop","state":"ended","inject":"none"},
                      "project":"/r/shop","paused":true},
                     {"session":{"id":"codex:b","kind":"codex","nativeId":"b","name":"Tax","cwd":"/r/shop","state":"ended","inject":"none"},
                      "project":"/r/shop","closedAt":9}]}}
        """
        let library = try XCTUnwrap(JSONDecoder().decode(DaemonEvent.self, from: Data(json.utf8)).library)
        let resting = RestingSessions.make(library, running: [])
        XCTAssertEqual(resting.paused.map(\.id), ["claude:a"])
        XCTAssertEqual(resting.closed.map(\.id), ["codex:b"])
        XCTAssertTrue(resting.paused[0].isPaused)
        XCTAssertFalse(resting.closed[0].isPaused)
    }

    func testOneRunningAgainIsNotAlsoPaused() {
        var pane = session("claude:tmux-1", state: .idle, inject: "tmux")
        pane.nativeId = "a"
        let resting = RestingSessions.make(library(paused: [session("claude:a"), session("claude:b")]), running: [pane])
        XCTAssertEqual(resting.paused.map(\.id), ["claude:b"], "the same conversation, under its pane's id")
    }

    func testAStoppedCodexStaysPausedThoughTheDaemonListsIt() {
        let store = AgentsStore(client: DaemonClient(socketPath: "/nonexistent/am.sock"))
        store.apply(event(library(paused: [session("codex:a")])))
        store.apply(listed([session("codex:a", state: .idle), session("claude:x", state: .idle, inject: "tmux")]))
        XCTAssertEqual(store.sessions.map(\.id), ["claude:x"])
        XCTAssertEqual(store.sidebarSessions.map(\.id), ["claude:x", "codex:a"])
        XCTAssertEqual(store.session("codex:a")?.isPaused, true)
    }

    func testADaemonWithNoLibraryLeavesTheListAsItWas() {
        let store = AgentsStore(client: DaemonClient(socketPath: "/nonexistent/am.sock"))
        store.apply(listed([session("codex:a", state: .idle)]))
        XCTAssertEqual(store.sidebarSessions.map(\.id), ["codex:a"])
        XCTAssertFalse(store.revivable(session("claude:a")), "it would drop the message")
    }

    // MARK: In the sidebar

    func testPausedStaysInPlaceAndClosedDoesNot() {
        var paused = session("claude:a", days: 1)
        paused.paused = true
        let sections = SidebarSections.make([paused, session("claude:b", days: 1)], choices: .init())
        XCTAssertEqual(sections.active.map(\.id), ["claude:a"])
        XCTAssertEqual(sections.archived.map(\.id), ["claude:b"])
    }

    func testLongPausedIsListedWithTheClosed() {
        let resting = RestingSessions.make(library(paused: [session("claude:new", days: 1), session("claude:old", days: 5)],
                                                   closed: [session("claude:shut", days: 2), session("claude:older", days: 9)]), running: [])
        XCTAssertEqual(resting.shelved(choices: .init()).map(\.id), ["claude:shut", "claude:old", "claude:older"])
    }

    func testArchivedByHandIsOutOfTheClosed() {
        let resting = RestingSessions.make(library(paused: [session("claude:p", days: 1)], closed: [session("claude:c", days: 1)]), running: [])
        XCTAssertEqual(resting.shelved(choices: .init(archived: ["claude:p": .now, "claude:c": .now])), [])
        let before = Date(timeIntervalSinceNow: -5 * 86_400)
        XCTAssertEqual(resting.shelved(choices: .init(archived: ["claude:c": before])).map(\.id), ["claude:c"], "at work since")
    }

    func testSavedProjectsShowWithNothingRunning() {
        let groups = ProjectGroups.make([session("claude:a", "/r/shop")],
                                        saved: [SavedProject(id: "/r/shop", usedAt: 2), SavedProject(id: "/r/blog", usedAt: 1)],
                                        closed: [session("claude:c", "/r/blog"), session("claude:z", "/r/removed")], root: { $0 })
        XCTAssertEqual(groups.map(\.id), ["/r/blog", "/r/shop"])
        XCTAssertEqual(groups.first?.sessions, [])
        XCTAssertEqual(groups.first?.closed.map(\.id), ["claude:c"])
        XCTAssertEqual(groups.first?.folder, "/r/blog")
        XCTAssertFalse(groups.contains { $0.id == "/r/removed" }, "what closed doesn't bring a removed project back")
    }

    func testAFewClosedShowUntilAskedForMore() {
        let closed = (0..<5).map { session("claude:c\($0)") }
        let group = ProjectGroup(id: "/r/shop", name: "shop", folder: "/r/shop", sessions: [session("claude:a")], closed: closed)
        XCTAssertEqual(ProjectGroups.closedRows(group, all: false).count, 3)
        XCTAssertEqual(ProjectGroups.shown(groups: [group], closed: [], earlier: nil).map(\.id),
                       ["claude:a", "claude:c0", "claude:c1", "claude:c2"])
        XCTAssertEqual(ProjectGroups.shown(groups: [group], closed: [], expanded: ["/r/shop"], earlier: nil).count, 6)
        XCTAssertEqual(ProjectGroups.shown(groups: [group], closed: ["/r/shop"], expanded: ["/r/shop"], earlier: nil), [])
    }

    func testFilteredAConversationIsListedOnce() {
        let group = ProjectGroup(id: "/r/shop", name: "shop", folder: "/r/shop", sessions: [session("claude:a")], closed: [session("claude:b", days: 1)])
        let earlier = ProjectGroups.earlier(in: group, archived: [session("claude:b", days: 1)],
                                            recorded: [session("claude:a"), session("claude:b", days: 1), session("claude:c", days: 0.5)])
        XCTAssertEqual(earlier.map(\.id), ["claude:c", "claude:b"])
    }

    func testAWorktreeGoneSinceKeepsItsProject() {
        let gone = "/r/gone-\(UUID().uuidString)/copies/tax"
        RepositoryRoots.remember(gone, project: "/r/shop")
        XCTAssertEqual(ProjectGroups.project(of: gone).id, "/r/shop")
    }

    // MARK: Carrying on

    func testAMessageReopensAPausedSession() async {
        let asked = Asked()
        let client = DaemonClient(socketPath: "/nonexistent/am.sock")
        client.answer = { request in
            asked.add(request)
            guard request.type == .resumeSession else { return DaemonEvent(type: "error") }
            var started = DaemonEvent(type: "session_started")
            started.sessionId = "claude:a"
            return started
        }
        let store = AgentsStore(client: client)
        store.apply(event(library(paused: [session("claude:a")])))
        XCTAssertTrue(store.revivable(store.session("claude:a")!))
        let sending = Task { await store.revive("claude:a", with: "Go on") }
        // Up again a moment later, as the daemon lists it.
        try? await Task.sleep(for: .milliseconds(120))
        store.apply(listed([session("claude:a", state: .busy, inject: "tmux")]))
        let problem = await sending.value
        XCTAssertNil(problem)
        let request = asked.all.first { $0.type == .resumeSession }
        XCTAssertEqual(request?.text, "Go on")
        XCTAssertNotNil(request?.clientId, "a retry must not send it twice")
        XCTAssertEqual(store.selection, .agent("claude:a"))
        XCTAssertEqual(store.queued["claude:a"]?.map(\.words), ["Go on"], "shown until the agent writes it")
        XCTAssertEqual(store.resting.paused, [])
    }

    func testAMessageAlreadyWrittenIsNotShownTwice() async {
        let client = DaemonClient(socketPath: "/nonexistent/am.sock")
        let store = AgentsStore(client: client)
        var wrote = DaemonEvent(type: "messages")
        wrote.sessionId = "claude:a"
        let copy = Message(id: "m1", sessionId: "", role: .user, ts: now, text: "Go on")
        store.apply(event(library(paused: [session("claude:a")])))
        wrote.messages = [Message(id: "m0", sessionId: "", role: .assistant, ts: now - 1000, text: "Done.")]
        store.apply(wrote)
        wrote.messages = [copy]
        let written = wrote, up = listed([session("claude:a", state: .busy, inject: "tmux")])
        // The agent's copy comes in while the daemon is still answering.
        client.answer = { request in
            guard request.type == .resumeSession else { return DaemonEvent(type: "error") }
            let write: @Sendable () -> Void = { MainActor.assumeIsolated { store.apply(written); store.apply(up) } }
            if Thread.isMainThread { write() } else { DispatchQueue.main.sync(execute: write) }
            var started = DaemonEvent(type: "session_started")
            started.sessionId = "claude:a"
            return started
        }
        let problem = await store.revive("claude:a", with: "Go on")
        XCTAssertNil(problem)
        XCTAssertEqual(store.queued["claude:a"] ?? [], [])
    }

    func testAProblemIsSaidAndNothingIsShownAsSent() async {
        let client = DaemonClient(socketPath: "/nonexistent/am.sock")
        client.answer = { _ in
            var error = DaemonEvent(type: "error")
            error.error = "daemon: the folder this session ran in is gone"
            return error
        }
        let store = AgentsStore(client: client)
        store.apply(event(library(paused: [session("claude:a")])))
        let problem = await store.revive("claude:a", with: "Go on")
        XCTAssertEqual(problem, "the folder this session ran in is gone")
        XCTAssertNil(store.queued["claude:a"])
    }

    func testThePageStaysWhenItsPaneGoes() {
        let store = AgentsStore(client: DaemonClient(socketPath: "/nonexistent/am.sock"))
        var pane = session("codex:tmux-1", state: .idle, inject: "tmux")
        pane.nativeId = "a"
        store.apply(event(library()))
        store.apply(listed([pane]))
        store.selection = .agent("codex:tmux-1")
        store.apply(listed([]))
        store.apply(event(library(closed: [session("codex:a")])))
        XCTAssertEqual(store.selection, .agent("codex:a"), "the conversation under its own id, as it is listed now")
    }

    func testRemovingAProject() async {
        let asked = Asked()
        let client = DaemonClient(socketPath: "/nonexistent/am.sock")
        let left = event(library(projects: ["/r/blog"]))
        client.answer = { request in asked.add(request); return left }
        let store = AgentsStore(client: client)
        store.apply(event(library(paused: [session("claude:a")], projects: ["/r/shop", "/r/blog"])))
        await store.removeProject("/r/shop")
        XCTAssertEqual(asked.all.first?.type, .removeProject)
        XCTAssertEqual(asked.all.first?.path, "/r/shop")
        XCTAssertEqual(store.library?.projects.map(\.id), ["/r/blog"])
        XCTAssertEqual(store.sidebarSessions, [])
    }
}

/// The requests a client was asked, kept from whichever thread asks.
private final class Asked: @unchecked Sendable {
    private let lock = NSLock()
    private var requests: [DaemonRequest] = []
    func add(_ request: DaemonRequest) { lock.withLock { requests.append(request) } }
    var all: [DaemonRequest] { lock.withLock { requests } }
}

/// The sidebar as it comes back from a restart, for review. Runs with
/// TEST_RUNNER_AGENTMAN_SHOTS=<folder> set; skipped otherwise.
extension SiteShotsTests {
    func testRenderSidebarAfterARestart() throws {
        let shots = try out
        let theme = ThemeChoice.shared.theme
        let folded = UserDefaults.standard.object(forKey: Sidebar.hiddenKey)
        defer {
            ThemeChoice.shared.theme = theme
            UserDefaults.standard.set(folded, forKey: Sidebar.hiddenKey)
            Sidebar.pictureExpanded = []
            SidebarRail.pictureProject = nil
        }
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        let gone = FileManager.default.temporaryDirectory.appendingPathComponent("blog-" + UUID().uuidString).appendingPathComponent("blog").path
        func restarted(running: Bool = true) throws -> World {
            let world = try world(fresh: false, customize: nil)
            var library = SavedLibrary(projects: [], sessions: [])
            func project(_ name: String) -> String { ProjectGroups.project(of: world.folders[name]!.path).id }
            func rest(_ id: String, _ kind: String, _ name: String, _ folder: String, hours: Double, paused: Bool) {
                let cwd = world.folders[folder]?.path ?? gone
                library.sessions.append(SavedSession(
                    session: Session(id: "\(kind):\(id)", kind: kind, nativeId: id, name: name, cwd: cwd, state: .ended, inject: "none",
                                     lastActivityAt: now - Int64(hours * 3_600_000)),
                    project: ProjectGroups.project(of: cwd).id, paused: paused ? true : nil, closedAt: paused ? nil : now))
            }
            library.projects = ["storefront", "api", "docs", "ios"].map { SavedProject(id: project($0), usedAt: now) } + [SavedProject(id: gone, usedAt: now)]
            rest("p1", "claude", "Add Apple Pay to checkout", "storefront", hours: 2, paused: true)
            rest("p2", "cursor", "Fix cart badges", "storefront", hours: 3, paused: true)
            rest("p3", "codex", "Migrate orders to Postgres 17", "api", hours: 5, paused: true)
            for (i, name) in ["Move checkout to Stripe Elements", "Fix the coupon field on Safari", "Speed up the product page",
                              "Write tests for the cart", "Try a sticky header"].enumerated() {
                rest("c\(i)", i.isMultiple(of: 2) ? "claude" : "codex", name, "storefront", hours: 20 + Double(i) * 9, paused: false)
            }
            rest("c9", "opencode", "Add an RSS feed", "blog", hours: 60, paused: false)
            var listed = DaemonEvent(type: "sessions")
            listed.sessions = !running ? [] : [Session(id: "claude:live", kind: "claude", nativeId: "live", name: "Throttle webhooks",
                                       cwd: world.folders["api"]!.path, state: .busy, inject: "tmux", lastActivityAt: now)]
            var saved = DaemonEvent(type: "library")
            saved.library = library
            let answered = (listed, saved)
            let before = world.store.client.answer
            world.store.client.answer = { request in
                switch request.type {
                case .listSessions: answered.0
                case .library: answered.1
                default: before?(request)
                }
            }
            world.store.apply(saved)
            world.store.apply(listed)
            var page = DaemonEvent(type: "messages")
            page.sessionId = "claude:p1"
            page.messages = [Message(id: "1", sessionId: "", role: .user, ts: now - 7_400_000, text: "Add Apple Pay to the checkout sheet."),
                             Message(id: "2", sessionId: "", role: .assistant, ts: now - 7_300_000, text: "Apple Pay is in the checkout sheet, above the card form. I have the tests left to write.")]
            world.store.apply(page)
            page.sessionId = "claude:c0"
            world.store.apply(page)
            return world
        }
        let size = CGSize(width: 1440, height: 900)
        for look in [AppTheme.site, .classic] {
            ThemeChoice.shared.theme = look
            for dark in [false, true] {
                let name = "\(look == .site ? "new" : "classic")-\(dark ? "dark" : "light")"
                UserDefaults.standard.set(false, forKey: Sidebar.hiddenKey)
                let world = try restarted()
                world.store.selection = .agent("claude:p1")
                try shoot(ContentView(), size: size, dark: dark, store: world.store, to: shots.appendingPathComponent("restart-\(name).png"))
            }
        }
        ThemeChoice.shared.theme = .classic
        Sidebar.pictureExpanded = [ProjectGroups.project(of: try restarted().folders["storefront"]!.path).id]
        let more = try restarted()
        more.store.selection = .agent("claude:c0")
        try shoot(ContentView(), size: size, dark: false, store: more.store, to: shots.appendingPathComponent("restart-more.png"))
        Sidebar.pictureExpanded = []
        // Straight after the Mac starts: nothing runs at all.
        let nothing = try restarted(running: false)
        nothing.store.selection = .manager
        try shoot(ContentView(), size: size, dark: false, store: nothing.store, to: shots.appendingPathComponent("restart-nothing-running.png"))
        UserDefaults.standard.set(true, forKey: Sidebar.hiddenKey)
        let rail = try restarted()
        rail.store.selection = .manager
        SidebarRail.pictureProject = ProjectGroups.project(of: rail.folders["storefront"]!.path).id
        try shoot(ContentView(), size: size, dark: false, store: rail.store, to: shots.appendingPathComponent("restart-rail.png"))
    }
}
