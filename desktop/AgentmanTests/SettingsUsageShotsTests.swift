import SwiftUI
import XCTest
@testable import Agentman

/// Settings and Usage, as the board draws them: in the main window.
extension SiteShotsTests {
    func testRenderSettingsAndUsage() throws {
        let shots = try out
        let theme = ThemeChoice.shared.theme
        let keys = ["usageMetric", "settingsTab"]
        let saved = keys.map { ($0, UserDefaults.standard.object(forKey: $0)) }
        defer {
            ThemeChoice.shared.theme = theme
            for (key, value) in saved { if let value { UserDefaults.standard.set(value, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) } }
        }
        let size = CGSize(width: 1440, height: 900)
        for (look, dark) in [(AppTheme.site, false), (.site, true), (.classic, false)] {
            ThemeChoice.shared.theme = look
            let name = "\(look == .site ? "new" : "classic")-\(dark ? "dark" : "light")"
            for metric in ["cost", "limits"] {
                UserDefaults.standard.set(metric, forKey: "usageMetric")
                let world = try world(fresh: true)
                world.store.selection = .usage
                try shoot(ContentView(), size: CGSize(width: 1440, height: metric == "cost" ? 1200 : 1000), dark: dark, store: world.store,
                          wait: 2.5, to: shots.appendingPathComponent("usage-\(metric)-\(name).png"))
            }
            for page in ["general", "devices"] where !dark || page == "general" {
                UserDefaults.standard.set(page, forKey: "settingsTab")
                let world = try world(fresh: true)
                world.store.selection = .settings
                try shoot(ContentView(), size: size, dark: dark, store: world.store, wait: 2.5,
                          to: shots.appendingPathComponent("settings-\(page)-\(name).png"))
            }
        }
    }
}
