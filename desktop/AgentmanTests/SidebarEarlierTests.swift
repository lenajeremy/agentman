import SwiftUI
import XCTest
@testable import Agentman

/// The sidebar shows the agents at work; the filter shows one project alone,
/// with what ran there before under its agents.
extension SiteShotsTests {
    func testRenderSidebarEarlier() throws {
        let shots = try out
        let theme = ThemeChoice.shared.theme
        let prefs = ProjectPrefs.shared
        var docs = ""
        defer {
            ThemeChoice.shared.theme = theme
            Sidebar.pictureFilterMenu = false
            prefs.setHidden(docs, false)
        }
        ThemeChoice.shared.theme = .site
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
        docs = ProjectGroups.project(of: world.folders["docs"]!.path).id
        prefs.setHidden(docs, true)
        world.store.selection = .manager
        let size = CGSize(width: 1440, height: 1000)
        // As it opens: the agents at work, no Earlier anywhere.
        try shoot(ContentView(), size: size, dark: false, store: world.store, wait: 2,
                  to: shots.appendingPathComponent("sidebar-unfiltered.png"))
        // The filter: every project, those from before and the hidden too.
        Sidebar.pictureFilterMenu = true
        try shoot(ContentView(), size: size, dark: false, store: world.store, wait: 2,
                  to: shots.appendingPathComponent("sidebar-filter-menu.png"))
        Sidebar.pictureFilterMenu = false
        // Filtered to a project at work: its agents, then what ran before.
        world.store.projectFilter = ProjectFilter(folder: world.folders["storefront"]!.path)
        for dark in [false, true] {
            try shoot(ContentView(), size: size, dark: dark, store: world.store, wait: 2.5,
                      to: shots.appendingPathComponent("sidebar-filtered-\(dark ? "dark" : "light").png"))
        }
        // And to one with none now.
        world.store.projectFilter = ProjectFilter(folder: old)
        try shoot(ContentView(), size: size, dark: false, store: world.store, wait: 2.5,
                  to: shots.appendingPathComponent("sidebar-filtered-past.png"))
        world.store.projectFilter = nil
    }
}

@MainActor
final class ProjectFilterTests: XCTestCase {
    func testTheFilterOffersProjectsAtWorkThenThoseFromBefore() {
        func group(_ path: String, agents: Int) -> ProjectGroup {
            ProjectGroup(id: path, name: (path as NSString).lastPathComponent, folder: path,
                         sessions: (0..<agents).map { Session(id: "\(path)\($0)", kind: "claude", name: "", cwd: path, state: .idle) },
                         colour: 0)
        }
        let choices = FilterChoice.make(live: [group("/r/api", agents: 2), group("/r/shop", agents: 1)],
                                        past: [("/r/blog", "blog", ["/r/blog"], 3), ("/r/none", "none", [], 1)],
                                        hidden: ["/r/shop"])
        XCTAssertEqual(choices.map(\.id), ["/r/api", "/r/shop", "/r/blog"], "a project with no folder can't be shown")
        XCTAssertEqual(choices.map(\.active), [2, 1, 0])
        XCTAssertEqual(choices.map(\.hidden), [false, true, false])
        XCTAssertEqual(choices[2].group.folder, "/r/blog")
    }

    func testAProjectWithOnlyArchivedAgentsIsOffered() {
        func group(_ path: String) -> ProjectGroup {
            ProjectGroup(id: path, name: (path as NSString).lastPathComponent, folder: path,
                         sessions: [Session(id: path, kind: "claude", name: "", cwd: path, state: .idle)], colour: 0)
        }
        // Not among the daemon's recent folders, and once with agents at work.
        let choices = FilterChoice.make(live: [group("/r/api")], archived: [group("/r/old"), group("/r/api")],
                                        past: [("/r/old", "old", ["/r/old"], 1), ("/r/blog", "blog", ["/r/blog"], 3)], hidden: [])
        XCTAssertEqual(choices.map(\.id), ["/r/api", "/r/old", "/r/blog"])
        XCTAssertEqual(choices.map(\.active), [1, 0, 0])
    }

    func testAFilterIsTheFoldersProject() {
        let filter = ProjectFilter(folder: "/Users/someone/code/storefront")
        XCTAssertEqual(filter.id, ProjectGroups.project(of: "/Users/someone/code/storefront").id)
        XCTAssertEqual(filter.folder, "/Users/someone/code/storefront")
    }

    func testAFolderInsideARepositoryReadsTheWholeRepository() {
        let root: (String) -> String = { $0.hasPrefix("/code/shop") ? "/code/shop" : $0 }
        let filter = ProjectFilter(folder: "/code/shop/web/src", root: root)
        XCTAssertEqual(filter.id, "/code/shop")
        XCTAssertEqual(filter.folder, "/code/shop", "the history is read from the repository, not only the subfolder")
    }
}
