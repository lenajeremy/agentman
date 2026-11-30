import SwiftUI
import XCTest
@testable import Agentman

/// Sessions from before, in the sidebar: under a project that has agents now,
/// and under Earlier for a project that has none.
extension SiteShotsTests {
    func testRenderSidebarEarlier() throws {
        let shots = try out
        let theme = ThemeChoice.shared.theme
        let open = UserDefaults.standard.object(forKey: "sidebarArchivedOpen")
        defer {
            ThemeChoice.shared.theme = theme
            Sidebar.pictureEarlier = []
            UserDefaults.standard.set(open, forKey: "sidebarArchivedOpen")
        }
        ThemeChoice.shared.theme = .site
        UserDefaults.standard.set(true, forKey: "sidebarArchivedOpen")
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        let old = FileManager.default.temporaryDirectory.appendingPathComponent("blog-" + UUID().uuidString).appendingPathComponent("blog").path
        let world = try world(fresh: true, more: { folders in
            let storefront = folders["storefront"]!.path
            var listed = DaemonEvent(type: "folders")
            listed.folders = [Folder(path: storefront, agents: 6, running: 2, lastActivityAt: now),
                              Folder(path: old, agents: 3, running: 0, lastActivityAt: now - 86_400_000 * 4)]
            func past(_ id: String, _ name: String, _ kind: String, _ cwd: String, days: Double) -> Session {
                Session(id: id, kind: kind, name: name, cwd: cwd, state: .ended, inject: "tmux",
                        startedAt: now - Int64(days * 86_400_000), lastActivityAt: now - Int64(days * 86_400_000))
            }
            var here = DaemonEvent(type: "sessions")
            here.sessions = [past("p1", "Move checkout to Stripe Elements", "claude", storefront, days: 2),
                             past("p2", "Fix the coupon field on Safari", "codex", storefront, days: 6)]
            var there = DaemonEvent(type: "sessions")
            there.sessions = [past("p3", "Write the launch post", "claude", old, days: 4),
                              past("p4", "Add an RSS feed", "opencode", old, days: 9)]
            return ["list_folders": listed, "directory_sessions||\(storefront)": here, "directory_sessions||\(old)": there]
        })
        let blog = ProjectGroups.project(of: old).id
        Sidebar.pictureEarlier = [ProjectGroups.project(of: world.folders["storefront"]!.path).id, blog]
        world.store.selection = .manager
        try shoot(ContentView(), size: CGSize(width: 1440, height: 1000), dark: false, store: world.store, wait: 2.5, prepare: { _ in
            Task { await world.store.loadEarlier(project: blog, folders: [old]) }
        }, to: shots.appendingPathComponent("sidebar-earlier.png"))
    }
}
