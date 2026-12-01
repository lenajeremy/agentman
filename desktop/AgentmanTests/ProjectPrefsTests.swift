import AppKit
import SwiftUI
import XCTest
@testable import Agentman

@MainActor
final class ProjectPrefsTests: XCTestCase {
    private var saved: [String: Any?] = [:]

    override func setUp() async throws {
        // The sidebar's choices too: pinning in a test keeps them.
        for key in [ProjectPrefs.namesKey, ProjectPrefs.iconsKey, ProjectPrefs.hiddenKey, "sidebarChoices"] {
            saved[key] = UserDefaults.standard.object(forKey: key)
        }
    }

    override func tearDown() async throws {
        let prefs = ProjectPrefs.shared
        prefs.forgetDaemon()
        prefs.rename(Self.shop, to: "")
        prefs.setHidden(Self.shop, false)
        prefs.removePicture(of: Self.shop)
        for (key, value) in saved {
            if let value { UserDefaults.standard.set(value, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) }
        }
        prefs.forgetDaemon()
        try? FileManager.default.removeItem(at: ProjectPrefs.pictures.appendingPathComponent(FakePrefsDaemon.picture))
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

    func testAProjectReachedThroughALinkIsOneProject() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("link-" + UUID().uuidString)
        let repo = base.appendingPathComponent("repo")
        try FileManager.default.createDirectory(at: repo.appendingPathComponent(".git"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let link = base.appendingPathComponent("code")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: repo)
        // As the daemon names it for the phones: by its real path.
        XCTAssertEqual(RepositoryRoots.root(link.path), RepositoryRoots.root(repo.path))
        XCTAssertFalse(RepositoryRoots.root(repo.path).hasPrefix("/var/"), "The temporary folder's own link is followed too")
        XCTAssertEqual(RepositoryRoots.real("/nonexistent/folder"), "/nonexistent/folder")
    }

    func testAPictureGoesOverATilesSizeWithoutLosingDetail() throws {
        func pixels(_ data: Data?) throws -> (Int, Int) {
            let rep = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(data)))
            return (rep.pixelsWide, rep.pixelsHigh)
        }
        // A drawing a few points across, as an app's SVG logo is: drawn a
        // tile's size, not 22 pixels blown up on the phone.
        let svg = FileManager.default.temporaryDirectory.appendingPathComponent("logo-\(UUID().uuidString).svg")
        try Data(##"<svg xmlns="http://www.w3.org/2000/svg" width="22" height="22" viewBox="0 0 22 22"><rect width="22" height="22" rx="5" fill="#131D3B"/></svg>"##.utf8).write(to: svg)
        defer { try? FileManager.default.removeItem(at: svg) }
        let drawn = try pixels(ProjectPrefs.tilePNG(try XCTUnwrap(NSImage(contentsOf: svg))))
        XCTAssertEqual(drawn.0, 256)
        XCTAssertEqual(drawn.1, 256)
        // A bitmap keeps its own pixels, though it says it is half as many
        // points; a large one comes down to a tile's.
        let small = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 180, pixelsHigh: 180, bitsPerSample: 8, samplesPerPixel: 4,
                                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        small.size = NSSize(width: 90, height: 90)
        let retina = NSImage(size: small.size)
        retina.addRepresentation(small)
        XCTAssertEqual(try pixels(ProjectPrefs.tilePNG(retina)).0, 180)
        let large = NSImage(size: NSSize(width: 1024, height: 512), flipped: false) { rect in NSColor.red.setFill(); rect.fill(); return true }
        let big = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(large.tiffRepresentation)))
        let photo = NSImage(size: NSSize(width: 1024, height: 512))
        photo.addRepresentation(big)
        let shrunk = try pixels(ProjectPrefs.tilePNG(photo))
        XCTAssertEqual(shrunk.0, 256)
        XCTAssertEqual(shrunk.1, 128)
    }

    func testHidingIsKept() {
        let prefs = ProjectPrefs.shared
        prefs.setHidden(Self.shop, true)
        XCTAssertTrue(prefs.hidden.contains(Self.shop))
        XCTAssertEqual(UserDefaults.standard.stringArray(forKey: ProjectPrefs.hiddenKey)?.contains(Self.shop), true)
        prefs.setHidden(Self.shop, false)
        XCTAssertFalse(prefs.hidden.contains(Self.shop))
    }

    // MARK: - Kept by the daemon, for the phones too

    private func daemon(_ fake: FakePrefsDaemon) -> DaemonClient {
        let client = DaemonClient(socketPath: "/nonexistent/agentman-prefs.sock")
        client.answer = { fake.answer($0) }
        ProjectPrefs.shared.attach(client)
        return client
    }

    private func until(_ condition: () -> Bool) async {
        for _ in 0..<100 where !condition() {
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    func testThisMacsOwnGoOverOnceAndThenTheDaemonsShow() async throws {
        let prefs = ProjectPrefs.shared
        prefs.rename(Self.shop, to: "Shop")
        prefs.setHidden(Self.shop, true)
        let fake = FakePrefsDaemon()
        _ = daemon(fake)
        await prefs.connected(choices: SidebarSections.Choices(pinned: ["claude:a"], archived: ["claude:b": Date(timeIntervalSince1970: 2)]))
        let seed = try XCTUnwrap(fake.sent(.seedPrefs).first?.seed)
        XCTAssertEqual(seed.prefs.projects?[Self.shop]?.name, "Shop")
        XCTAssertEqual(seed.prefs.projects?[Self.shop]?.hidden, true)
        XCTAssertEqual(seed.prefs.pinned, ["claude:a"])
        XCTAssertEqual(seed.prefs.archived?["claude:b"], 2000, "In milliseconds, as the daemon keeps them")
        XCTAssertTrue(prefs.daemonKeeps)
        XCTAssertEqual(prefs.names[Self.shop], "Shop")
        XCTAssertTrue(prefs.hidden.contains(Self.shop))

        // Connected again: not brought over twice.
        await prefs.connected(choices: SidebarSections.Choices())
        XCTAssertEqual(fake.sent(.seedPrefs).count, 1)
    }

    func testChangesGoToTheDaemonAndWhatItSendsShows() async throws {
        let prefs = ProjectPrefs.shared
        let fake = FakePrefsDaemon(seeded: true)
        _ = daemon(fake)
        await prefs.connected(choices: SidebarSections.Choices())
        XCTAssertTrue(prefs.daemonKeeps)

        prefs.rename(Self.shop, to: "Storefront")
        XCTAssertEqual(prefs.names[Self.shop], "Storefront", "Shown at once")
        await until { fake.sent(.changePrefs).count == 1 }
        XCTAssertEqual(fake.sent(.changePrefs).first?.change?.name, "Storefront")
        XCTAssertEqual(fake.sent(.changePrefs).first?.change?.project, Self.shop)

        // Renamed on a phone: the daemon tells every app.
        var event = DaemonEvent(type: "prefs")
        event.prefs = Prefs(projects: [Self.shop: ProjectPref(name: "From the phone", picture: FakePrefsDaemon.picture)], seeded: true)
        let store = AgentsStore(client: DaemonClient(socketPath: "/nonexistent/agentman-prefs-2.sock"))
        prefs.attach(daemon(fake))
        store.apply(event)
        XCTAssertEqual(ProjectGroups.project(of: Self.shop, root: { $0 }).name, "From the phone")
        // Its picture, chosen on the phone, is fetched once and kept.
        XCTAssertNil(prefs.picture(for: Self.shop))
        await until { prefs.picture(for: Self.shop) != nil }
        XCTAssertNotNil(prefs.picture(for: Self.shop))
        XCTAssertEqual(fake.sent(.projectPicture).count, 1)

        // Pins and archives go over too.
        store.pin("claude:x")
        store.archive("claude:y")
        XCTAssertEqual(fake.sent(.changePrefs).compactMap { $0.change?.choice }, ["pin", "archive"])

        // And a phone's pins and archives come back to the sidebar.
        var fromPhone = DaemonEvent(type: "prefs")
        fromPhone.prefs = Prefs(projects: [:], pinned: ["claude:p"], archived: ["claude:q": 3_000], unarchived: nil, seeded: true)
        store.apply(fromPhone)
        XCTAssertTrue(store.isPinned("claude:p"))
        XCTAssertFalse(store.isPinned("claude:x"))
        XCTAssertEqual(store.sidebarChoices.archived["claude:q"], Date(timeIntervalSince1970: 3))
    }

    func testADaemonTooOldLeavesThemToThisMac() async {
        let prefs = ProjectPrefs.shared
        let fake = FakePrefsDaemon(old: true)
        _ = daemon(fake)
        await prefs.connected(choices: SidebarSections.Choices())
        XCTAssertFalse(prefs.daemonKeeps)
        prefs.rename(Self.shop, to: "Shop")
        XCTAssertEqual(prefs.names[Self.shop], "Shop")
        XCTAssertTrue(fake.sent(.changePrefs).isEmpty)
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

/// A daemon keeping prefs as am serve does, for the tests.
final class FakePrefsDaemon: @unchecked Sendable {
    static let picture = "fakefake00000001.png"
    private let lock = NSLock()
    private var requests: [DaemonRequest] = []
    private var prefs: Prefs
    private let old: Bool

    init(seeded: Bool = false, old: Bool = false) {
        prefs = Prefs(projects: [:], seeded: seeded)
        self.old = old
    }

    func sent(_ type: RequestType) -> [DaemonRequest] {
        lock.lock()
        defer { lock.unlock() }
        return requests.filter { $0.type == type }
    }

    func answer(_ request: DaemonRequest) -> DaemonEvent? {
        lock.lock()
        defer { lock.unlock() }
        requests.append(request)
        if old {
            var error = DaemonEvent(type: "error")
            error.error = "unsupported request: \(request.type.rawValue)"
            return error
        }
        switch request.type {
        case .prefs:
            break
        case .seedPrefs:
            if prefs.seeded != true, let seed = request.seed {
                prefs.projects = seed.prefs.projects
                prefs.pinned = seed.prefs.pinned
                prefs.seeded = true
            }
        case .changePrefs:
            guard let change = request.change else { return nil }
            if let project = change.project {
                var pref = prefs.projects?[project] ?? ProjectPref()
                if let name = change.name { pref.name = name.isEmpty ? nil : name }
                if let hidden = change.hidden { pref.hidden = hidden }
                if change.clearPicture == true { pref.picture = nil }
                if change.picture != nil { pref.picture = Self.picture }
                prefs.projects = (prefs.projects ?? [:]).merging([project: pref]) { $1 }
            }
        case .projectPicture:
            let image = NSImage(size: NSSize(width: 8, height: 8), flipped: false) { rect in NSColor.blue.setFill(); rect.fill(); return true }
            let png = ProjectPrefs.tilePNG(image) ?? Data()
            var event = DaemonEvent(type: "project_picture")
            event.projectPicture = ProjectPicture(project: request.change?.project ?? "", picture: Self.picture, data: png.base64EncodedString(), type: "png")
            return event
        default:
            return nil
        }
        var event = DaemonEvent(type: "prefs")
        event.prefs = prefs
        return event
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
