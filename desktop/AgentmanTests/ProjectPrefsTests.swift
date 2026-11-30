import AppKit
import SwiftUI
import XCTest
@testable import Agentman

@MainActor
final class ProjectPrefsTests: XCTestCase {
    private var saved: [String: Any?] = [:]

    override func setUp() async throws {
        for key in [ProjectPrefs.namesKey, ProjectPrefs.iconsKey, ProjectPrefs.hiddenKey] {
            saved[key] = UserDefaults.standard.object(forKey: key)
        }
    }

    override func tearDown() async throws {
        let prefs = ProjectPrefs.shared
        prefs.rename("storefront", to: "")
        prefs.setHidden("storefront", false)
        prefs.removePicture(of: "storefront")
        for (key, value) in saved {
            if let value { UserDefaults.standard.set(value, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) }
        }
    }

    func testARenameNamesTheProjectEverywhereAndKeepsItsKey() {
        let prefs = ProjectPrefs.shared
        prefs.rename("storefront", to: "  Shop  ")
        let place = ProjectGroups.project(of: "/Users/someone/code/storefront", root: { $0 })
        XCTAssertEqual(place.id, "storefront", "The key stays, so what's kept for it stays")
        XCTAssertEqual(place.name, "Shop")
        prefs.rename("storefront", to: "")
        XCTAssertEqual(ProjectGroups.project(of: "/Users/someone/code/storefront", root: { $0 }).name, "storefront", "Empty gives the folder's back")
    }

    func testHidingIsKept() {
        let prefs = ProjectPrefs.shared
        prefs.setHidden("storefront", true)
        XCTAssertTrue(prefs.hidden.contains("storefront"))
        XCTAssertEqual(UserDefaults.standard.stringArray(forKey: ProjectPrefs.hiddenKey)?.contains("storefront"), true)
        prefs.setHidden("storefront", false)
        XCTAssertFalse(prefs.hidden.contains("storefront"))
    }

    func testAPictureIsACopyOfTheFile() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("logo-\(UUID().uuidString).png")
        let image = NSImage(size: NSSize(width: 8, height: 8), flipped: false) { rect in NSColor.orange.setFill(); rect.fill(); return true }
        let data = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(image.tiffRepresentation))?.representation(using: .png, properties: [:]))
        try data.write(to: file)
        let prefs = ProjectPrefs.shared
        XCTAssertTrue(prefs.setPicture(from: file, for: "storefront"))
        try FileManager.default.removeItem(at: file)
        XCTAssertNotNil(prefs.picture(for: "storefront"), "The copy stays when the original goes")
        let kept = try XCTUnwrap(prefs.icons["storefront"])
        prefs.removePicture(of: "storefront")
        XCTAssertNil(prefs.picture(for: "storefront"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: ProjectPrefs.pictures.appendingPathComponent(kept).path), "Its copy goes with it")
        XCTAssertFalse(prefs.setPicture(from: URL(fileURLWithPath: "/nonexistent.png"), for: "storefront"))
    }
}

extension SiteShotsTests {
    func testRenderProjectNamesPicturesAndHidden() throws {
        let shots = try out
        let prefs = ProjectPrefs.shared
        let theme = ThemeChoice.shared.theme
        let open = UserDefaults.standard.object(forKey: "sidebarArchivedOpen")
        defer {
            ThemeChoice.shared.theme = theme
            UserDefaults.standard.set(open, forKey: "sidebarArchivedOpen")
            prefs.rename("api", to: "")
            prefs.removePicture(of: "storefront")
            prefs.setHidden("docs", false)
        }
        ThemeChoice.shared.theme = .site
        UserDefaults.standard.set(true, forKey: "sidebarArchivedOpen")
        prefs.rename("api", to: "Orders API")
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("shop-\(UUID().uuidString).png")
        let image = NSImage(size: NSSize(width: 64, height: 64), flipped: false) { rect in
            NSColor(red: 0.07, green: 0.65, blue: 0.42, alpha: 1).setFill(); NSBezierPath(roundedRect: rect, xRadius: 14, yRadius: 14).fill()
            NSColor.white.setFill(); NSBezierPath(ovalIn: rect.insetBy(dx: 18, dy: 18)).fill(); return true
        }
        try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(image.tiffRepresentation))?.representation(using: .png, properties: [:])).write(to: file)
        prefs.setPicture(from: file, for: "storefront")
        prefs.setHidden("docs", true)
        let world = try world(fresh: true, more: { folders in
            var listed = DaemonEvent(type: "folders")
            listed.folders = folders.values.map { Folder(path: $0.path, agents: 2, running: 1, lastActivityAt: 0) }
            return ["list_folders": listed]
        })
        world.store.selection = .agent("a")
        for dark in [false, true] {
            try shoot(ContentView(), size: CGSize(width: 1440, height: 900), dark: dark, store: world.store, wait: 2.5,
                      to: shots.appendingPathComponent("projects-named-\(dark ? "dark" : "light").png"))
        }
    }
}
