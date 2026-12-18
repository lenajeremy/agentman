import AppKit
import Observation
import UniformTypeIdentifiers

/// What the user sets for their projects: a name of their own, a picture,
/// and the projects they've hidden from the sidebar. Kept by project
/// (ProjectGroups' key), so a project's copies share them.
///
/// The daemon keeps them for this Mac and the user's phones alike, so a
/// project renamed or given a picture on one shows so on all: changes go to
/// it, and what it sends back (to every app, whoever changed them) is what
/// shows. This Mac's own, from before, go over once. A daemon too old to
/// keep them leaves them to this Mac alone, as they always were. Either
/// way the last known are kept here too, to show before the daemon answers.
@MainActor @Observable
final class ProjectPrefs {
    static let shared = ProjectPrefs()

    private(set) var names: [String: String]
    /// Each project's picture: a file in `pictures`. Kept by the daemon,
    /// it is named as the daemon names it.
    private(set) var icons: [String: String]
    private(set) var hidden: Set<String>
    /// Goes up with any change: views that name projects read it, so a
    /// rename shows at once.
    private(set) var revision = 0
    /// Whether the daemon keeps them, for the phones too.
    private(set) var daemonKeeps = false
    /// The spaces, in order; the one the user is in ("" is every space);
    /// each project's space, by project; and whether every space notifies.
    private(set) var spaces: [Space]
    private(set) var currentSpace: String
    private(set) var spaceOf: [String: String]
    private(set) var notifyAllSpaces: Bool

    nonisolated static let namesKey = "projectNames"
    static let iconsKey = "projectIcons"
    static let hiddenKey = "hiddenProjects"
    static let spacesKey = "spaces"
    static let currentSpaceKey = "currentSpace"
    static let projectSpacesKey = "projectSpaces"
    static let notifyAllSpacesKey = "notifyAllSpaces"

    /// The names, for ProjectGroups, which names projects off the main
    /// actor; written only here, on it.
    nonisolated(unsafe) private(set) static var nameSnapshot: [String: String] =
        UserDefaults.standard.dictionary(forKey: namesKey) as? [String: String] ?? [:]

    @ObservationIgnored private var loaded: [String: NSImage] = [:]
    @ObservationIgnored private var client: DaemonClient?
    /// Pictures being fetched from the daemon, by name.
    @ObservationIgnored private var fetching: Set<String> = []

    private init() {
        let defaults = UserDefaults.standard
        names = defaults.dictionary(forKey: Self.namesKey) as? [String: String] ?? [:]
        icons = defaults.dictionary(forKey: Self.iconsKey) as? [String: String] ?? [:]
        hidden = Set(defaults.stringArray(forKey: Self.hiddenKey) ?? [])
        spaces = defaults.data(forKey: Self.spacesKey).flatMap { try? JSONDecoder().decode([Space].self, from: $0) } ?? []
        currentSpace = defaults.string(forKey: Self.currentSpaceKey) ?? ""
        spaceOf = defaults.dictionary(forKey: Self.projectSpacesKey) as? [String: String] ?? [:]
        notifyAllSpaces = defaults.bool(forKey: Self.notifyAllSpacesKey)
    }

    /// Where the pictures are kept: copies, so moving the original changes
    /// nothing.
    nonisolated static var pictures: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return support.appendingPathComponent("Agentman/ProjectPictures", isDirectory: true)
    }

    // MARK: - The daemon

    /// The daemon the prefs are kept with.
    func attach(_ client: DaemonClient) {
        self.client = client
    }

    /// The daemon is there: its prefs are asked for, and the first time
    /// this Mac's own go over, with the agents pinned and archived. The
    /// prefs as they then are, or nil from a daemon too old to keep them.
    @discardableResult
    func connected(choices: SidebarSections.Choices) async -> Prefs? {
        guard let client else { return nil }
        guard let reply = try? await client.request(DaemonRequest(.prefs), timeout: 15) else { return nil }
        // A daemon too old to keep them: this Mac keeps them alone.
        guard reply.type == "prefs", var prefs = reply.prefs else {
            daemonKeeps = false
            // Spaces are the daemon's: with none to switch them, every
            // project shows.
            if !spaces.isEmpty || !currentSpace.isEmpty {
                spaces = []
                currentSpace = ""
                spaceOf = [:]
                keep()
            }
            return nil
        }
        if prefs.seeded != true {
            var request = DaemonRequest(.seedPrefs)
            request.seed = seed(choices: choices)
            if let seeded = try? await client.request(request, timeout: 30), seeded.type == "prefs", let next = seeded.prefs {
                prefs = next
            }
        }
        apply(prefs)
        return prefs
    }

    /// The prefs as the daemon has them: in answer, or sent to every app
    /// when any of them changes them.
    func apply(_ prefs: Prefs) {
        daemonKeeps = true
        let projects = prefs.projects ?? [:]
        names = projects.compactMapValues { $0.name?.isEmpty == false ? $0.name : nil }
        icons = projects.compactMapValues { $0.picture?.isEmpty == false ? $0.picture : nil }
        hidden = Set(projects.filter { $0.value.hidden == true }.keys)
        spaces = prefs.spaces ?? []
        currentSpace = prefs.space ?? ""
        spaceOf = projects.compactMapValues { $0.space?.isEmpty == false ? $0.space : nil }
        notifyAllSpaces = prefs.notifyAllSpaces ?? false
        loaded = loaded.filter { icons.values.contains($0.key) }
        keep()
        SeenAgents.shared.adopt(prefs.seen ?? [:])
    }

    /// An agent pinned, unpinned, archived or brought back on this Mac,
    /// told to the daemon so its prefs stay this Mac's.
    func tell(_ choice: String, agent id: String) {
        guard daemonKeeps, let client else { return }
        var request = DaemonRequest(.changePrefs)
        request.change = PrefsChange(sessionId: id, choice: choice)
        client.send(request)
    }

    /// An agent looked at on this Mac, as far along as it then was: seen on
    /// the phones too.
    func tellSeen(_ id: String, at last: Int64) {
        guard daemonKeeps, let client else { return }
        var request = DaemonRequest(.changePrefs)
        request.change = PrefsChange(seen: [id: last])
        client.send(request)
    }

    // MARK: - Changes

    /// A name of the user's own; empty gives back the folder's.
    func rename(_ project: String, to name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        names[project] = name.isEmpty ? nil : String(name.prefix(60))
        keep()
        if daemonKeeps { change(PrefsChange(project: project, name: names[project] ?? "")) }
    }

    // MARK: - Spaces

    /// The space the user is in, if they are in one.
    var space: Space? { spaces.first { $0.id == currentSpace } }

    /// Whether a project shows in the space the user is in.
    func inSpace(_ project: String) -> Bool {
        currentSpace.isEmpty || spaceOf[project] == currentSpace
    }

    /// Whether an agent in project keeps quiet: it is outside the space the
    /// user is in, and they haven't asked to hear from every space.
    func quiet(_ project: String) -> Bool {
        !currentSpace.isEmpty && !notifyAllSpaces && spaceOf[project] != currentSpace
    }

    /// Goes into a space, or every space with "".
    func enter(_ space: String) {
        guard space != currentSpace, space.isEmpty || spaces.contains(where: { $0.id == space }) else { return }
        currentSpace = space
        keep()
        if daemonKeeps { change(PrefsChange(enterSpace: space)) }
    }

    /// A new space; the first takes in the projects given, so it isn't
    /// empty.
    func makeSpace(named name: String, icon: String, projects: [String]) {
        guard daemonKeeps else { return }
        change(PrefsChange(editSpace: Space(id: "", name: name, icon: icon), projects: spaces.isEmpty ? projects : nil))
    }

    func editSpace(_ id: String, name: String, icon: String) {
        guard daemonKeeps, let i = spaces.firstIndex(where: { $0.id == id }) else { return }
        spaces[i].name = name
        spaces[i].icon = icon
        keep()
        change(PrefsChange(editSpace: Space(id: id, name: name, icon: icon)))
    }

    func removeSpace(_ id: String) {
        guard daemonKeeps else { return }
        spaces.removeAll { $0.id == id }
        spaceOf = spaceOf.filter { $0.value != id }
        if currentSpace == id { currentSpace = "" }
        keep()
        change(PrefsChange(removeSpace: id))
    }

    func moveSpace(_ id: String, by offset: Int) {
        guard daemonKeeps, let i = spaces.firstIndex(where: { $0.id == id }),
              spaces.indices.contains(i + offset) else { return }
        spaces.swapAt(i, i + offset)
        keep()
        change(PrefsChange(spaceOrder: spaces.map(\.id)))
    }

    /// Puts a project in a space, or in none with "".
    func move(_ project: String, to space: String) {
        guard daemonKeeps else { return }
        spaceOf[project] = space.isEmpty ? nil : space
        keep()
        change(PrefsChange(project: project, space: space))
    }

    func setNotifyAllSpaces(_ on: Bool) {
        guard daemonKeeps else { return }
        notifyAllSpaces = on
        keep()
        change(PrefsChange(notifyAllSpaces: on))
    }

    func setHidden(_ project: String, _ on: Bool) {
        if on { hidden.insert(project) } else { hidden.remove(project) }
        keep()
        if daemonKeeps { change(PrefsChange(project: project, hidden: on)) }
    }

    /// Asks for a picture and keeps a copy of it as the project's. False
    /// when none was picked or it couldn't be read.
    @discardableResult
    func choosePicture(for project: String) -> Bool {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .jpeg, .heic, .gif, .tiff, .icns, .svg, .webP]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.message = "A picture for this project"
        panel.prompt = "Use Picture"
        guard panel.runModal() == .OK, let url = panel.url else { return false }
        return setPicture(from: url, for: project)
    }

    /// The picture at url, a tile's size, as the project's. Kept by the
    /// daemon, it goes there and shows once it is kept.
    @discardableResult
    func setPicture(from url: URL, for project: String) -> Bool {
        guard let image = NSImage(contentsOf: url), let png = Self.tilePNG(image) else { return false }
        if daemonKeeps, let client {
            var request = DaemonRequest(.changePrefs)
            request.change = PrefsChange(project: project, picture: PictureContent(data: png.base64EncodedString(), type: "png"))
            Task {
                guard let reply = try? await client.request(request, timeout: 30), reply.type == "prefs", let prefs = reply.prefs else {
                    await refresh()
                    return
                }
                // Kept as the daemon names it, so it isn't fetched back.
                if let name = prefs.projects?[project]?.picture { write(png, as: name) }
                apply(prefs)
            }
            return true
        }
        let name = UUID().uuidString + ".png"
        guard write(png, as: name) else { return false }
        removePicture(of: project)
        icons[project] = name
        keep()
        return true
    }

    /// Back to the project's own logo, or its letter.
    func removePicture(of project: String) {
        guard let name = icons[project] else { return }
        try? FileManager.default.removeItem(at: Self.pictures.appendingPathComponent(name))
        loaded[name] = nil
        icons[project] = nil
        keep()
        if daemonKeeps { change(PrefsChange(project: project, clearPicture: true)) }
    }

    func picture(for project: String) -> NSImage? {
        // Read, so a tile drawn before its picture arrived is drawn again.
        _ = revision
        guard let name = icons[project] else { return nil }
        if let image = loaded[name] { return image }
        if let image = NSImage(contentsOf: Self.pictures.appendingPathComponent(name)) {
            loaded[name] = image
            return image
        }
        // Set on a phone: fetched once, then kept here.
        fetch(name, of: project)
        return nil
    }

    // MARK: - Keeping

    /// Kept for the next launch, and shown at once.
    private func keep() {
        let defaults = UserDefaults.standard
        defaults.set(names, forKey: Self.namesKey)
        defaults.set(icons, forKey: Self.iconsKey)
        defaults.set(hidden.sorted(), forKey: Self.hiddenKey)
        defaults.set(try? JSONEncoder().encode(spaces), forKey: Self.spacesKey)
        defaults.set(currentSpace, forKey: Self.currentSpaceKey)
        defaults.set(spaceOf, forKey: Self.projectSpacesKey)
        defaults.set(notifyAllSpaces, forKey: Self.notifyAllSpacesKey)
        Self.nameSnapshot = names
        revision += 1
    }

    /// One change to the daemon; what it sends back is what shows, and if
    /// it can't be made, what it has.
    private func change(_ change: PrefsChange) {
        guard let client else { return }
        var request = DaemonRequest(.changePrefs)
        request.change = change
        Task {
            if let reply = try? await client.request(request, timeout: 30), reply.type == "prefs", let prefs = reply.prefs {
                apply(prefs)
            } else {
                await refresh()
            }
        }
    }

    private func refresh() async {
        guard let client, let reply = try? await client.request(DaemonRequest(.prefs), timeout: 15),
              reply.type == "prefs", let prefs = reply.prefs else { return }
        apply(prefs)
    }

    private func fetch(_ name: String, of project: String) {
        guard daemonKeeps, let client, !fetching.contains(name) else { return }
        fetching.insert(name)
        var request = DaemonRequest(.projectPicture)
        request.change = PrefsChange(project: project)
        Task {
            defer { fetching.remove(name) }
            guard let reply = try? await client.request(request, timeout: 30), let sent = reply.projectPicture,
                  sent.picture == name, let data = Data(base64Encoded: sent.data) else { return }
            if write(data, as: name) { revision += 1 }
        }
    }

    @discardableResult
    private func write(_ data: Data, as name: String) -> Bool {
        let folder = Self.pictures
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return (try? data.write(to: folder.appendingPathComponent(name), options: .atomic)) != nil
    }

    /// This Mac's prefs, from before the daemon kept them, to bring over.
    private func seed(choices: SidebarSections.Choices) -> PrefsSeed {
        var projects: [String: ProjectPref] = [:]
        var sent: [String: PictureContent] = [:]
        for project in Set(names.keys).union(icons.keys).union(hidden) {
            projects[project] = ProjectPref(name: names[project], picture: nil, hidden: hidden.contains(project) ? true : nil)
            if let name = icons[project], let image = NSImage(contentsOf: Self.pictures.appendingPathComponent(name)),
               let png = Self.tilePNG(image) {
                sent[project] = PictureContent(data: png.base64EncodedString(), type: "png")
            }
        }
        let millis = { (dates: [String: Date]) in dates.mapValues { Int64($0.timeIntervalSince1970 * 1000) } }
        return PrefsSeed(
            prefs: Prefs(projects: projects, pinned: choices.pinned, archived: millis(choices.archived), unarchived: millis(choices.unarchived)),
            pictures: sent
        )
    }

    /// A picture as a tile shows it: PNG, no more than side pixels across.
    /// A bitmap keeps the pixels it has (a point may be two of them); a
    /// drawing (SVG, PDF) has none of its own, and is drawn side across.
    nonisolated static func tilePNG(_ image: NSImage, side: CGFloat = 256) -> Data? {
        let size = image.size
        guard size.width > 0, size.height > 0 else { return nil }
        let pixels = image.representations
            .compactMap { $0 as? NSBitmapImageRep }
            .map { CGFloat(max($0.pixelsWide, $0.pixelsHigh)) }
            .max()
        let scale = min(pixels ?? side, side) / max(size.width, size.height)
        let width = max(1, Int((size.width * scale).rounded())), height = max(1, Int((size.height * scale).rounded()))
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: NSRect(x: 0, y: 0, width: width, height: height), from: .zero, operation: .copy, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])
    }

    #if DEBUG
    /// For tests: back to this Mac alone, as it last kept them.
    func forgetDaemon() {
        client = nil
        daemonKeeps = false
        let defaults = UserDefaults.standard
        names = defaults.dictionary(forKey: Self.namesKey) as? [String: String] ?? [:]
        icons = defaults.dictionary(forKey: Self.iconsKey) as? [String: String] ?? [:]
        hidden = Set(defaults.stringArray(forKey: Self.hiddenKey) ?? [])
        spaces = defaults.data(forKey: Self.spacesKey).flatMap { try? JSONDecoder().decode([Space].self, from: $0) } ?? []
        currentSpace = defaults.string(forKey: Self.currentSpaceKey) ?? ""
        spaceOf = defaults.dictionary(forKey: Self.projectSpacesKey) as? [String: String] ?? [:]
        notifyAllSpaces = defaults.bool(forKey: Self.notifyAllSpacesKey)
        Self.nameSnapshot = names
        revision += 1
    }
    #endif
}
