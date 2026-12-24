import SwiftUI
import XCTest
@testable import Agentman

/// The rail keeps what the sidebar offers: a menu open from a project's
/// list, or a name typed in it, keeps the list where it is.
@MainActor
final class RailMenusTests: XCTestCase {
    private func wait(_ ms: Int) {
        RunLoop.main.run(until: Date().addingTimeInterval(Double(ms) / 1000))
    }

    func testAMenuFromTheListKeepsItOpen() {
        let hover = RailHover()
        hover.show("api")
        hover.overCard(true)
        // The menu is a window of its own: the pointer leaves the list for it.
        hover.menu("options", open: true)
        hover.overCard(false)
        wait(400)
        XCTAssertEqual(hover.shown, "api", "Kept while its menu is open")
        hover.menu("options", open: false)
        wait(400)
        XCTAssertNil(hover.shown, "Gone once the menu has closed, the pointer elsewhere")
    }

    func testAMenuOpenKeepsOtherTilesFromTakingTheList() {
        let hover = RailHover()
        hover.show("api")
        hover.menu("options", open: true)
        hover.overTile("docs", true)
        wait(300)
        XCTAssertEqual(hover.shown, "api")
    }

    func testAMenuOverAnotherHoldsTheListUntilItCloses() {
        let hover = RailHover()
        hover.show("api")
        hover.menu("options", open: true)
        // A right-click: the second is open before the first says it closed.
        hover.menu("name", open: true)
        hover.menu("options", open: false)
        wait(400)
        XCTAssertEqual(hover.shown, "api")
        hover.menu("name", open: false)
        wait(400)
        XCTAssertNil(hover.shown)

        // One from elsewhere, which says nothing here, holds nothing.
        hover.show("api")
        hover.menu("options", open: true)
        hover.menu("options", open: false)
        wait(400)
        XCTAssertNil(hover.shown)
    }

    func testRenamingShowsTheProjectAndHoldsIt() {
        let hover = RailHover()
        hover.rename(.agent("a"), in: "storefront")
        XCTAssertEqual(hover.shown, "storefront")
        XCTAssertEqual(hover.renaming, .agent("a"))
        hover.overCard(false)
        wait(400)
        XCTAssertEqual(hover.shown, "storefront", "Kept while the name is typed")
        hover.doneRenaming()
        XCTAssertNil(hover.renaming)
        wait(400)
        XCTAssertNil(hover.shown)
    }

    func testClosingForgetsTheNameAndTheMenu() {
        let hover = RailHover()
        hover.rename(.project("api"), in: "api")
        hover.menu("options", open: true)
        hover.close()
        XCTAssertNil(hover.shown)
        XCTAssertNil(hover.renaming)
        hover.overTile("docs", true)
        wait(250)
        XCTAssertEqual(hover.shown, "docs", "Nothing holds it any more")
    }
}

/// The rail tells what the sidebar's foot tells: an update of Agentman
/// waiting for the user, a click away.
@MainActor
final class RailNoteTests: XCTestCase {
    func testAnUpdateWaitingShowsInTheRail() throws {
        let suite = "dev.agentman.mac.tests.railnote"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("am-railnote-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: home.appendingPathComponent(".agentman"), withIntermediateDirectories: true)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: home)
        }
        let catchUp = AppCatchUp(updater: FakeUpdater(), home: home.path, defaults: defaults, appVersion: "0.39.0")
        let store = AgentsStore(client: DaemonClient(socketPath: "/nonexistent/agentman-rail-note.sock"), catchUp: catchUp)
        store.statusChanged(.connected)
        XCTAssertFalse(FooterNote(store: store).news, "Nothing to tell")
        XCTAssertTrue(FooterNote(store: store).quiet)

        // am serve is newer; the user said Not Now to the pop-up.
        catchUp.daemonReported(DaemonInfo(version: "0.40.0", apiLevel: 1, install: "homebrew"))
        catchUp.notNow(automatically: false)
        let note = FooterNote(store: store)
        XCTAssertTrue(note.news)
        XCTAssertFalse(note.quiet)
        XCTAssertEqual(note.text, "Update Agentman to 0.40.0")
        XCTAssertEqual(note.help, "am serve was updated to 0.40.0. Click to update Agentman to match.")
        XCTAssertEqual(note.glyph, .arrowDown)
    }
}

/// The rail for review, folded in a space: a project's list with its
/// menus, names typed in place, and the space tile's menu, in both looks,
/// light and dark. Runs with TEST_RUNNER_AGENTMAN_SHOTS=<folder> set.
extension SiteShotsTests {
    func testRenderRailMenus() throws {
        let shots = try out
        let theme = ThemeChoice.shared.theme
        let prefs = ProjectPrefs.shared
        let keys = [ProjectPrefs.spacesKey, ProjectPrefs.currentSpaceKey, ProjectPrefs.projectSpacesKey,
                    ProjectPrefs.notifyAllSpacesKey, ProjectPrefs.namesKey, ProjectPrefs.iconsKey, ProjectPrefs.hiddenKey,
                    Sidebar.hiddenKey]
        let kept = keys.map { ($0, UserDefaults.standard.object(forKey: $0)) }
        defer {
            ThemeChoice.shared.theme = theme
            for (key, value) in kept {
                if let value { UserDefaults.standard.set(value, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) }
            }
            prefs.forgetDaemon()
            SidebarRail.pictureProject = nil
            SidebarRail.pictureRenaming = nil
            SidebarRail.pictureSpacesMenu = false
        }
        let size = CGSize(width: 1280, height: 800)
        let work = Space(id: "space-work", name: "Work", icon: "💼")
        let personal = Space(id: "space-home", name: "Personal", icon: "🏠")
        let side = Space(id: "space-side", name: "Side projects")

        /// The app as the daemon tells it these spaces, the user in `current`.
        func world(spaces: [Space], current: String) throws -> (store: AgentsStore, storefront: String) {
            var told: Prefs?
            let world = try self.world(connected: true, fresh: true, more: { folders in
                var projects: [String: ProjectPref] = [:]
                for (name, folder) in folders {
                    let id = ProjectGroups.project(of: folder.path).id
                    projects[id] = ProjectPref(space: spaces.isEmpty ? nil : ["storefront", "api"].contains(name) ? "space-work" : "space-home")
                }
                var event = DaemonEvent(type: "prefs")
                event.prefs = Prefs(projects: projects, seeded: true, spaces: spaces, space: current)
                told = event.prefs
                return ["prefs": event]
            })
            prefs.apply(try XCTUnwrap(told))
            settle(0.3)
            world.store.selection = .agent("a")
            return (world.store, ProjectGroups.project(of: world.folders["storefront"]!.path).id)
        }

        UserDefaults.standard.set(true, forKey: Sidebar.hiddenKey)
        for look in [AppTheme.site, .classic] {
            ThemeChoice.shared.theme = look
            let name = look == .site ? "new" : "classic"
            for dark in [false, true] {
                let mode = dark ? "dark" : "light"
                // In Work: its two projects, the space at the foot, a
                // project's list open beside its tile.
                let inWork = try world(spaces: [work, personal, side], current: work.id)
                SidebarRail.pictureProject = inWork.storefront
                try shoot(ContentView(), size: size, dark: dark, store: inWork.store,
                          to: shots.appendingPathComponent("rail-work-\(name)-\(mode).png"))
                SidebarRail.pictureProject = nil
                // The space tile's menu.
                SidebarRail.pictureSpacesMenu = true
                try shoot(ContentView(), size: size, dark: dark, store: try world(spaces: [work, personal, side], current: work.id).store,
                          to: shots.appendingPathComponent("rail-spaces-menu-\(name)-\(mode).png"))
                SidebarRail.pictureSpacesMenu = false
            }
        }

        ThemeChoice.shared.theme = .site
        for dark in [false, true] {
            let mode = dark ? "dark" : "light"
            // All: the grid on the tile, every project.
            try shoot(ContentView(), size: size, dark: dark, store: try world(spaces: [work, personal, side], current: "").store,
                      to: shots.appendingPathComponent("rail-all-\(mode).png"))
            // No spaces yet: no tile.
            try shoot(ContentView(), size: size, dark: dark, store: try world(spaces: [], current: "").store,
                      to: shots.appendingPathComponent("rail-none-\(mode).png"))
            // A project's name typed in its list, then an agent's.
            let renaming = try world(spaces: [work, personal, side], current: work.id)
            SidebarRail.pictureProject = renaming.storefront
            SidebarRail.pictureRenaming = .project(renaming.storefront)
            try shoot(ContentView(), size: size, dark: dark, store: renaming.store,
                      to: shots.appendingPathComponent("rail-rename-project-\(mode).png"))
            let agent = try world(spaces: [work, personal, side], current: work.id)
            SidebarRail.pictureProject = agent.storefront
            SidebarRail.pictureRenaming = .agent("b")
            try shoot(ContentView(), size: size, dark: dark, store: agent.store,
                      to: shots.appendingPathComponent("rail-rename-agent-\(mode).png"))
            SidebarRail.pictureRenaming = nil
            SidebarRail.pictureProject = nil
            // ⌘K's Rename… while folded: the name is typed in the
            // project's list, as the rail lists the agent.
            let palette = try world(spaces: [work, personal, side], current: work.id)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { palette.store.renaming = "a" }
            try shoot(ContentView(), size: size, dark: dark, store: palette.store,
                      to: shots.appendingPathComponent("rail-rename-palette-\(mode).png"))
            XCTAssertNil(palette.store.renaming, "The rail took the rename")
            // The two menus the rail now shares with the sidebar, for the
            // world whose spaces were told last.
            let store = agent.store
            let group = try XCTUnwrap(ProjectGroups.make(store.sessions).first { $0.id == agent.storefront })
            let project = ProjectMenu(group: group, store: store, rename: {}, confirmRemove: { _ in })
            let agentMenu = AgentMenu(session: try XCTUnwrap(store.session("a")), store: store, rename: {})
            let cards = HStack(alignment: .top, spacing: 24) {
                DropMenuCard(width: ProjectMenu.width, inlineMode: true) { project.header } content: { project.content }
                DropMenuCard(width: AgentMenu.width, inlineMode: true) { agentMenu.header } content: { agentMenu.content }
            }
            .padding(30)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Palette.sidebar)
            try shoot(cards, size: CGSize(width: 640, height: 720), dark: dark, store: store, titled: false,
                      to: shots.appendingPathComponent("rail-menus-\(mode).png"))
        }
    }
}
