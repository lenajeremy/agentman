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
        prefs.rename(Self.shop, to: "")
        prefs.setHidden(Self.shop, false)
        prefs.removePicture(of: Self.shop)
        for (key, value) in saved {
            if let value { UserDefaults.standard.set(value, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) }
        }
    }

    /// A project's key: its repository's folder.
    static let shop = "/Users/someone/code/storefront"

    func testARenameNamesTheProjectEverywhereAndKeepsItsKey() {
        let prefs = ProjectPrefs.shared
        prefs.rename(Self.shop, to: "  Shop  ")
        let place = ProjectGroups.project(of: Self.shop, root: { $0 })
        XCTAssertEqual(place.id, Self.shop, "The key stays, so what's kept for it stays")
        XCTAssertEqual(place.name, "Shop")
        prefs.rename(Self.shop, to: "")
        XCTAssertEqual(ProjectGroups.project(of: Self.shop, root: { $0 }).name, "storefront", "Empty gives the folder's back")
    }

    func testTwoRepositoriesWithOneNameAreTwoProjects() {
        let client = ProjectGroups.project(of: "/Users/someone/work/client/app", root: { $0 })
        let server = ProjectGroups.project(of: "/Users/someone/work/server/app", root: { $0 })
        XCTAssertEqual(client.name, server.name)
        XCTAssertNotEqual(client.id, server.id)
    }

    func testACopyLeadsBackToItsCheckout() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("wt-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data("gitdir: /Users/someone/code/storefront/.git/worktrees/apple-pay\n".utf8).write(to: folder.appendingPathComponent(".git"))
        XCTAssertEqual(RepositoryRoots.checkout(ofWorktree: folder.path), "/Users/someone/code/storefront")
    }

    func testHidingIsKept() {
        let prefs = ProjectPrefs.shared
        prefs.setHidden(Self.shop, true)
        XCTAssertTrue(prefs.hidden.contains(Self.shop))
        XCTAssertEqual(UserDefaults.standard.stringArray(forKey: ProjectPrefs.hiddenKey)?.contains(Self.shop), true)
        prefs.setHidden(Self.shop, false)
        XCTAssertFalse(prefs.hidden.contains(Self.shop))
    }

    func testAPictureIsACopyOfTheFile() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("logo-\(UUID().uuidString).png")
        let image = NSImage(size: NSSize(width: 8, height: 8), flipped: false) { rect in NSColor.orange.setFill(); rect.fill(); return true }
        let data = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(image.tiffRepresentation))?.representation(using: .png, properties: [:]))
        try data.write(to: file)
        let prefs = ProjectPrefs.shared
        XCTAssertTrue(prefs.setPicture(from: file, for: Self.shop))
        try FileManager.default.removeItem(at: file)
        XCTAssertNotNil(prefs.picture(for: Self.shop), "The copy stays when the original goes")
        let kept = try XCTUnwrap(prefs.icons[Self.shop])
        prefs.removePicture(of: Self.shop)
        XCTAssertNil(prefs.picture(for: Self.shop))
        XCTAssertFalse(FileManager.default.fileExists(atPath: ProjectPrefs.pictures.appendingPathComponent(kept).path), "Its copy goes with it")
        XCTAssertFalse(prefs.setPicture(from: URL(fileURLWithPath: "/nonexistent.png"), for: Self.shop))
    }
}

extension SiteShotsTests {
    func testRenderProjectNamesPicturesAndHidden() throws {
        let shots = try out
        let prefs = ProjectPrefs.shared
        let theme = ThemeChoice.shared.theme
        let open = UserDefaults.standard.object(forKey: "sidebarArchivedOpen")
        var ids: [String: String] = [:]
        defer {
            ThemeChoice.shared.theme = theme
            UserDefaults.standard.set(open, forKey: "sidebarArchivedOpen")
            for id in ids.values {
                prefs.rename(id, to: "")
                prefs.removePicture(of: id)
                prefs.setHidden(id, false)
            }
        }
        ThemeChoice.shared.theme = .site
        UserDefaults.standard.set(true, forKey: "sidebarArchivedOpen")
        let world = try world(fresh: true, more: { folders in
            var listed = DaemonEvent(type: "folders")
            listed.folders = folders.values.map { Folder(path: $0.path, agents: 2, running: 1, lastActivityAt: 0) }
            return ["list_folders": listed]
        })
        // A project's key is its repository's folder.
        for name in ["api", "storefront", "docs"] { ids[name] = ProjectGroups.project(of: world.folders[name]!.path).id }
        prefs.rename(ids["api"]!, to: "Orders API")
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("shop-\(UUID().uuidString).png")
        let image = NSImage(size: NSSize(width: 64, height: 64), flipped: false) { rect in
            NSColor(red: 0.07, green: 0.65, blue: 0.42, alpha: 1).setFill(); NSBezierPath(roundedRect: rect, xRadius: 14, yRadius: 14).fill()
            NSColor.white.setFill(); NSBezierPath(ovalIn: rect.insetBy(dx: 18, dy: 18)).fill(); return true
        }
        try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(image.tiffRepresentation))?.representation(using: .png, properties: [:])).write(to: file)
        prefs.setPicture(from: file, for: ids["storefront"]!)
        prefs.setHidden(ids["docs"]!, true)
        world.store.selection = .agent("a")
        for dark in [false, true] {
            try shoot(ContentView(), size: CGSize(width: 1440, height: 900), dark: dark, store: world.store, wait: 2.5,
                      to: shots.appendingPathComponent("projects-named-\(dark ? "dark" : "light").png"))
        }
        // Hidden, a project is still in the filter, marked.
        Sidebar.pictureFilterMenu = true
        defer { Sidebar.pictureFilterMenu = false }
        try shoot(ContentView(), size: CGSize(width: 1440, height: 900), dark: false, store: world.store, wait: 2.5,
                  to: shots.appendingPathComponent("projects-named-filter.png"))
    }
}
