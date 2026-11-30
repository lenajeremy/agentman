import SwiftUI
import XCTest
@testable import Agentman

/// A project's agents beside the rail: when they open, move and close.
@MainActor
final class RailHoverTests: XCTestCase {
    private func wait(_ ms: Int) {
        RunLoop.main.run(until: Date().addingTimeInterval(Double(ms) / 1000))
    }

    func testPassingOverATileOpensNothing() {
        let hover = RailHover()
        hover.overTile("api", true)
        wait(60)
        hover.overTile("api", false)
        wait(400)
        XCTAssertNil(hover.shown)
    }

    func testRestingOnATileOpensItsList() {
        let hover = RailHover()
        hover.overTile("api", true)
        wait(250)
        XCTAssertEqual(hover.shown, "api")
    }

    func testGoingDownTheRailMovesTheListAtOnce() {
        let hover = RailHover()
        hover.show("api")
        hover.overTile("api", false)
        hover.overTile("docs", true)
        XCTAssertEqual(hover.shown, "docs", "No closing and opening again between tiles")
        wait(400)
        XCTAssertEqual(hover.shown, "docs")
    }

    func testCrossingToTheListKeepsIt() {
        let hover = RailHover()
        hover.show("api")
        hover.overTile("api", true)
        hover.overTile("api", false)
        wait(120)
        hover.overCard(true)
        wait(400)
        XCTAssertEqual(hover.shown, "api")
        hover.overCard(false)
        wait(400)
        XCTAssertNil(hover.shown, "Gone once the pointer has left both")
    }
}

extension SiteShotsTests {
    func testRenderRailList() throws {
        let shots = try out
        let theme = ThemeChoice.shared.theme
        let folded = UserDefaults.standard.object(forKey: Sidebar.hiddenKey)
        defer {
            ThemeChoice.shared.theme = theme
            UserDefaults.standard.set(folded, forKey: Sidebar.hiddenKey)
            SidebarRail.pictureProject = nil
        }
        UserDefaults.standard.set(true, forKey: Sidebar.hiddenKey)
        SidebarRail.pictureProject = "storefront"
        for (look, dark) in [(AppTheme.site, false), (.site, true), (.classic, false)] {
            ThemeChoice.shared.theme = look
            let world = try world()
            world.store.selection = .agent("a")
            try shoot(ContentView(), size: CGSize(width: 1440, height: 900), dark: dark, store: world.store,
                      to: shots.appendingPathComponent("rail-list-\(look == .site ? "new" : "classic")-\(dark ? "dark" : "light").png"))
        }
    }
}

final class RailClickTests: XCTestCase {
    func testAProjectWithOneTaskOpensIt() {
        let one = Session(id: "a", kind: "claude", name: "Fix it", cwd: "/tmp/site", state: .idle, inject: "tmux", startedAt: 0, lastActivityAt: 0)
        let two = Session(id: "b", kind: "codex", name: "Other", cwd: "/tmp/site", state: .idle, inject: "tmux", startedAt: 0, lastActivityAt: 0)
        XCTAssertEqual(ProjectRailTile.onlyTask(ProjectGroups.make([one]).first!), "a")
        XCTAssertNil(ProjectRailTile.onlyTask(ProjectGroups.make([one, two]).first!), "Two tasks: the list")
    }
}
