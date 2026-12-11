import XCTest
@testable import Agentman

/// Today: which agents go where, and the words at the top.
@MainActor
final class TodayTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func agent(_ id: String, _ state: SessionState, minutesAgo: Double) -> Session {
        Session(id: id, kind: "claude", name: id, cwd: "/tmp/\(id)", state: state,
                lastActivityAt: Int64((now.timeIntervalSince1970 - minutesAgo * 60) * 1000))
    }

    // Asking first, the longest waiting on top; finished and unseen to
    // review; working; and what finished earlier today, seen. Archived
    // agents only when they ask; ended ones never.
    func testEachAgentGoesToItsPart() {
        let sessions = [
            agent("ask-new", .waitingInput, minutesAgo: 2), agent("ask-old", .waitingInput, minutesAgo: 30),
            agent("done", .idle, minutesAgo: 5), agent("seen", .idle, minutesAgo: 60),
            agent("busy", .busy, minutesAgo: 1), agent("gone", .ended, minutesAgo: 3),
            agent("shelved", .idle, minutesAgo: 4),
        ]
        let today = TodayAgents.make(sessions, archived: { $0.id == "shelved" }, news: { $0.id == "done" }, now: now)
        XCTAssertEqual(today.needsYou.map(\.id), ["ask-old", "ask-new"])
        XCTAssertEqual(today.ready.map(\.id), ["done"])
        XCTAssertEqual(today.working.map(\.id), ["busy"])
        XCTAssertEqual(today.finished.map(\.id), ["seen"])
    }

    // An agent Agentman has a question about needs you, unless it went
    // back to work; ended agents never show.
    func testAgentmanQuestionsCountAsNeedingYou() {
        let sessions = [agent("flagged", .idle, minutesAgo: 9), agent("back-at-it", .busy, minutesAgo: 1),
                        agent("over", .ended, minutesAgo: 2)]
        let today = TodayAgents.make(sessions, archived: { _ in false }, waiting: ["flagged", "back-at-it", "over"],
                                     news: { _ in true }, now: now)
        XCTAssertEqual(today.needsYou.map(\.id), ["flagged"])
        XCTAssertEqual(today.working.map(\.id), ["back-at-it"])
        XCTAssertTrue(today.finished.isEmpty && today.ready.isEmpty)
    }

    // The heading says how things stand, the most pressing first.
    func testTheHeadingSaysHowThingsStand() {
        var today = TodayAgents()
        XCTAssertEqual(today.words(connected: false, loaded: true).title, "Not connected")
        XCTAssertEqual(today.words(connected: true, loaded: true),
                       .init(title: "Nothing needs you", detail: "No agents are working right now.", offersStart: true))
        today.working = [agent("a", .busy, minutesAgo: 1), agent("b", .busy, minutesAgo: 1)]
        XCTAssertEqual(today.words(connected: true, loaded: true).detail,
                       "2 agents are working. You'll be notified when one finishes or needs input.")
        today.ready = [agent("c", .idle, minutesAgo: 1)]
        XCTAssertEqual(today.words(connected: true, loaded: true).title, "1 agent finished")
        XCTAssertEqual(today.words(connected: true, loaded: true).detail, "Review its changes. 2 are still working.")
        today.needsYou = [agent("d", .waitingInput, minutesAgo: 1), agent("e", .waitingInput, minutesAgo: 1)]
        XCTAssertEqual(today.words(connected: true, loaded: true),
                       .init(title: "2 agents need you", detail: "1 more is done and ready to review. 2 are still working."))
    }
}
