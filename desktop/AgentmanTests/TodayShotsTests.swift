import SwiftUI
import XCTest
@testable import Agentman

/// Today for review: agents asking and finished, in both looks, light and
/// dark; and the quiet day, when nothing needs you. Runs with
/// TEST_RUNNER_AGENTMAN_SHOTS=<folder> set; skipped otherwise.
extension SiteShotsTests {
    func testRenderToday() throws {
        let shots = try out
        let theme = ThemeChoice.shared.theme
        let since = SeenAgents.shared.since
        defer {
            ThemeChoice.shared.theme = theme
            SeenAgents.shared.since = since
        }
        // What finished in the last day is news: ready to review.
        SeenAgents.shared.since = Int64(Date().timeIntervalSince1970 * 1000) - 86_400_000
        for look in [AppTheme.site, .classic] {
            ThemeChoice.shared.theme = look
            for dark in [false, true] {
                let world = try world()
                world.store.selection = .manager
                try shoot(ContentView(), size: CGSize(width: 1440, height: 900), dark: dark, store: world.store,
                          to: shots.appendingPathComponent("today-\(look == .site ? "new" : "classic")-\(dark ? "dark" : "light").png"))
            }
        }
        // A quiet day: nothing asks, nothing new; some work, some done.
        ThemeChoice.shared.theme = .site
        SeenAgents.shared.since = Int64(Date().timeIntervalSince1970 * 1000)
        let quiet = try world(fresh: true) { fixtures in
            fixtures.sessions = fixtures.sessions.map { session in
                var session = session
                if session.state == .waitingInput {
                    session.state = .busy
                    session.question = nil
                }
                return session
            }
        }
        // Each one looked at already: nothing is news.
        for session in quiet.store.sessions { SeenAgents.shared.mark(session) }
        quiet.store.selection = .manager
        try shoot(ContentView(), size: CGSize(width: 1440, height: 900), dark: false, store: quiet.store,
                  to: shots.appendingPathComponent("today-quiet.png"))
    }

    /// New task, beside the sidebar, in both looks.
    func testRenderNewTask() throws {
        let shots = try out
        let theme = ThemeChoice.shared.theme
        defer { ThemeChoice.shared.theme = theme }
        for look in [AppTheme.site, .classic] {
            ThemeChoice.shared.theme = look
            for dark in [false, true] {
                let world = try world()
                world.store.selection = .newAgent
                try shoot(ContentView(), size: CGSize(width: 1440, height: 900), dark: dark, store: world.store,
                          to: shots.appendingPathComponent("new-task-\(look == .site ? "new" : "classic")-\(dark ? "dark" : "light").png"))
            }
        }
    }

    /// ⌘K over Today: nothing typed, a word, and a question; New, and one
    /// in Classic.
    func testRenderSearch() throws {
        let shots = try out
        let theme = ThemeChoice.shared.theme
        defer { ThemeChoice.shared.theme = theme }
        for (look, query, name) in [(AppTheme.site, "", "search-empty"), (.site, "onboard", "search-word"),
                                    (.site, "which agent touched the receipts?", "search-question"),
                                    (.classic, "onboard", "search-word-classic")] {
            ThemeChoice.shared.theme = look
            let world = try world()
            world.store.selection = .manager
            try shoot(ZStack { ContentView(); CommandPalette(query: query) }, size: CGSize(width: 1440, height: 900), dark: false,
                      store: world.store, wait: 2.0, prepare: Self.caretAtEnd, to: shots.appendingPathComponent("\(name).png"))
        }
    }
}
