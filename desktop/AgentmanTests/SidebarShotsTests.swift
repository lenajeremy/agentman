import SwiftUI
import XCTest
@testable import Agentman

/// The sidebar for review: projects with their agents beside the raised
/// page, and folded into the rail, in both looks, light and dark. Runs with
/// TEST_RUNNER_AGENTMAN_SHOTS=<folder> set; skipped otherwise.
extension SiteShotsTests {
    func testRenderSidebar() throws {
        let shots = try out
        let theme = ThemeChoice.shared.theme
        let folded = UserDefaults.standard.object(forKey: Sidebar.hiddenKey)
        let since = SeenAgents.shared.since
        defer {
            ThemeChoice.shared.theme = theme
            UserDefaults.standard.set(folded, forKey: Sidebar.hiddenKey)
            SeenAgents.shared.since = since
        }
        // What finished in the last day is news: the idle agents get ticks.
        SeenAgents.shared.since = Int64(Date().timeIntervalSince1970 * 1000) - 86_400_000
        for look in [AppTheme.site, .classic] {
            ThemeChoice.shared.theme = look
            for dark in [false, true] {
                for rail in [false, true] {
                    UserDefaults.standard.set(rail, forKey: Sidebar.hiddenKey)
                    let world = try world()
                    world.store.selection = .agent("b")
                    let name = "sidebar-\(look == .site ? "new" : "classic")-\(rail ? "rail" : "open")-\(dark ? "dark" : "light").png"
                    try shoot(ContentView(), size: CGSize(width: 1440, height: 900), dark: dark, store: world.store,
                              to: shots.appendingPathComponent(name))
                }
            }
        }

        // The edges, in New and light: a project folded and Earlier open;
        // not connected; no agents at all.
        ThemeChoice.shared.theme = .site
        UserDefaults.standard.set(false, forKey: Sidebar.hiddenKey)
        let closed = UserDefaults.standard.string(forKey: Sidebar.closedKey)
        let earlier = UserDefaults.standard.object(forKey: "sidebarArchivedOpen")
        defer {
            UserDefaults.standard.set(closed, forKey: Sidebar.closedKey)
            UserDefaults.standard.set(earlier, forKey: "sidebarArchivedOpen")
        }
        UserDefaults.standard.set(true, forKey: "sidebarArchivedOpen")
        let shut = try world()
        // A project's key is its repository's folder.
        UserDefaults.standard.set(ProjectGroups.project(of: shut.folders["api"]!.path).id, forKey: Sidebar.closedKey)
        shut.store.selection = .manager
        try shoot(ContentView(), size: CGSize(width: 1440, height: 900), dark: false, store: shut.store,
                  to: shots.appendingPathComponent("sidebar-edge-folded-earlier.png"))
        UserDefaults.standard.set("", forKey: Sidebar.closedKey)
        let offline = try world(connected: false)
        offline.store.selection = .agent("c")
        try shoot(ContentView(), size: CGSize(width: 1440, height: 900), dark: false, store: offline.store,
                  to: shots.appendingPathComponent("sidebar-edge-offline.png"))
        let empty = try world(fresh: true) { $0.sessions = [] }
        empty.store.selection = .manager
        try shoot(ContentView(), size: CGSize(width: 1440, height: 900), dark: false, store: empty.store,
                  to: shots.appendingPathComponent("sidebar-edge-empty.png"))
    }
}
