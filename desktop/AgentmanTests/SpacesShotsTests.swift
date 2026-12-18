import SwiftUI
import XCTest
@testable import Agentman

/// Spaces for review: the footer with none yet and with three, the sidebar
/// and Today in one, an empty one, the New Space box, and the Settings
/// switch, in both looks, light and dark. Runs with
/// TEST_RUNNER_AGENTMAN_SHOTS=<folder> set; skipped otherwise.
extension SiteShotsTests {
    func testRenderSpaces() throws {
        let shots = try out
        let theme = ThemeChoice.shared.theme
        let prefs = ProjectPrefs.shared
        let keys = [ProjectPrefs.spacesKey, ProjectPrefs.currentSpaceKey, ProjectPrefs.projectSpacesKey,
                    ProjectPrefs.notifyAllSpacesKey, ProjectPrefs.namesKey, ProjectPrefs.iconsKey, ProjectPrefs.hiddenKey]
        let kept = keys.map { ($0, UserDefaults.standard.object(forKey: $0)) }
        defer {
            ThemeChoice.shared.theme = theme
            for (key, value) in kept {
                if let value { UserDefaults.standard.set(value, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) }
            }
            prefs.forgetDaemon()
        }
        let size = CGSize(width: 1280, height: 800)
        let work = Space(id: "space-work", name: "Work", icon: "💼")
        let personal = Space(id: "space-home", name: "Personal", icon: "🏠")
        let side = Space(id: "space-side", name: "Side projects")

        /// The app as the daemon tells it these spaces, the user in `current`.
        func world(spaces: [Space], current: String, in work: [String] = ["storefront", "api"], connected: Bool = true) throws -> AgentsStore {
            var told: Prefs?
            let world = try self.world(connected: connected, fresh: true, more: { folders in
                var projects: [String: ProjectPref] = [:]
                for (name, folder) in folders {
                    let id = ProjectGroups.project(of: folder.path).id
                    projects[id] = ProjectPref(space: spaces.isEmpty ? nil : work.contains(name) ? "space-work" : "space-home")
                }
                var event = DaemonEvent(type: "prefs")
                event.prefs = Prefs(projects: projects, seeded: true, spaces: spaces, space: current)
                told = event.prefs
                return ["prefs": event]
            })
            // As the daemon tells them on connecting.
            prefs.apply(try XCTUnwrap(told))
            settle(0.3)
            XCTAssertEqual(prefs.spaces.map(\.id), spaces.map(\.id))
            XCTAssertEqual(prefs.currentSpace, current)
            return world.store
        }

        for look in [AppTheme.site, .classic] {
            ThemeChoice.shared.theme = look
            let name = look == .site ? "new" : "classic"
            for dark in [false, true] {
                let mode = dark ? "dark" : "light"
                // None yet: the footer offers one, in words.
                try shoot(ContentView(), size: size, dark: dark, store: try world(spaces: [], current: ""),
                          to: shots.appendingPathComponent("spaces-none-\(name)-\(mode).png"))
                // In Work: its projects only, and Today says so.
                let inWork = try world(spaces: [work, personal, side], current: work.id)
                inWork.selection = .manager
                try shoot(ContentView(), size: size, dark: dark, store: inWork,
                          to: shots.appendingPathComponent("spaces-work-\(name)-\(mode).png"))
            }
        }

        ThemeChoice.shared.theme = .site
        for dark in [false, true] {
            let mode = dark ? "dark" : "light"
            // Every space, from All.
            try shoot(ContentView(), size: size, dark: dark, store: try world(spaces: [work, personal, side], current: ""),
                      to: shots.appendingPathComponent("spaces-all-\(mode).png"))
            // Nine, the most there can be: more than the footer fits.
            let nine = [work, personal, side] + ["Clients", "School", "Music", "Garden", "Travel", "Games"].enumerated().map {
                Space(id: "space-\($0.offset)", name: $0.element, icon: SpaceEditor.choices[$0.offset + 8])
            }
            try shoot(ContentView(), size: size, dark: dark, store: try world(spaces: nine, current: "space-5"),
                      to: shots.appendingPathComponent("spaces-nine-\(mode).png"))
            // With the connection's state to tell, on its own line.
            try shoot(ContentView(), size: size, dark: dark, store: try world(spaces: nine, current: "space-5", connected: false),
                      to: shots.appendingPathComponent("spaces-status-\(mode).png"))
            // A space with nothing in it yet.
            try shoot(ContentView(), size: size, dark: dark, store: try world(spaces: [work, personal, side], current: side.id),
                      to: shots.appendingPathComponent("spaces-empty-\(mode).png"))
            // The Settings switch.
            let settings = try world(spaces: [work, personal, side], current: work.id)
            settings.showSettings(.notifications)
            try shoot(ContentView(), size: size, dark: dark, store: settings,
                      to: shots.appendingPathComponent("spaces-settings-\(mode).png"))
            // The New Space box, the first time and when changing one.
            let box = VStack(alignment: .leading, spacing: 24) {
                SpaceEditor(title: "New Space", action: "Create", name: "", icon: "",
                            note: "All your projects go into it to start with. Make a second space, then move projects into it from each project's menu.",
                            done: { _, _ in }, cancel: {})
                    .background(Palette.surface, in: RoundedRectangle(cornerRadius: 10))
                SpaceEditor(title: "Edit Space", action: "Save", name: "Work", icon: "💼", done: { _, _ in }, cancel: {})
                    .background(Palette.surface, in: RoundedRectangle(cornerRadius: 10))
            }
            .padding(30)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Palette.sidebar)
            try shoot(box, size: CGSize(width: 380, height: 580), dark: dark, store: settings, titled: false,
                      to: shots.appendingPathComponent("spaces-editor-\(mode).png"))
            // A space's menu, in the middle of three.
            let menu = SpaceMenu(space: personal, index: 1, count: 3, projects: 2, edit: {}, move: { _ in }, remove: {})
            let card = DropMenuCard(width: SpaceMenu.width, inlineMode: true) { menu.header } content: { menu.content }
                .padding(30)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(Palette.sidebar)
            try shoot(card, size: CGSize(width: 320, height: 300), dark: dark, store: settings, titled: false,
                      to: shots.appendingPathComponent("spaces-menu-\(mode).png"))
        }
    }
}
