import AppKit
import Observation
import UniformTypeIdentifiers

/// What the user sets for their projects on this Mac: a name of their own,
/// a picture, and the projects they've hidden from the sidebar. Kept by
/// project (ProjectGroups' key), so a project's copies share them.
@MainActor @Observable
final class ProjectPrefs {
    static let shared = ProjectPrefs()

    private(set) var names: [String: String]
    /// Each project's picture: a file in `pictures`.
    private(set) var icons: [String: String]
    private(set) var hidden: Set<String>
    /// Goes up with any change: views that name projects read it, so a
    /// rename shows at once.
    private(set) var revision = 0

    nonisolated static let namesKey = "projectNames"
    static let iconsKey = "projectIcons"
    static let hiddenKey = "hiddenProjects"

    /// The names, for ProjectGroups, which names projects off the main
    /// actor; written only here, on it.
    nonisolated(unsafe) private(set) static var nameSnapshot: [String: String] =
        UserDefaults.standard.dictionary(forKey: namesKey) as? [String: String] ?? [:]

    @ObservationIgnored private var loaded: [String: NSImage] = [:]

    private init() {
        let defaults = UserDefaults.standard
        names = defaults.dictionary(forKey: Self.namesKey) as? [String: String] ?? [:]
        icons = defaults.dictionary(forKey: Self.iconsKey) as? [String: String] ?? [:]
        hidden = Set(defaults.stringArray(forKey: Self.hiddenKey) ?? [])
    }

    /// Where the pictures are kept: copies, so moving the original changes
    /// nothing.
    nonisolated static var pictures: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return support.appendingPathComponent("Agentman/ProjectPictures", isDirectory: true)
    }

    /// A name of the user's own; empty gives back the folder's.
    func rename(_ project: String, to name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        names[project] = name.isEmpty ? nil : String(name.prefix(60))
        UserDefaults.standard.set(names, forKey: Self.namesKey)
        Self.nameSnapshot = names
        revision += 1
    }

    func setHidden(_ project: String, _ on: Bool) {
        if on { hidden.insert(project) } else { hidden.remove(project) }
        UserDefaults.standard.set(hidden.sorted(), forKey: Self.hiddenKey)
        revision += 1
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

    @discardableResult
    func setPicture(from url: URL, for project: String) -> Bool {
        guard NSImage(contentsOf: url) != nil else { return false }
        let folder = Self.pictures
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = UUID().uuidString + "." + (url.pathExtension.isEmpty ? "png" : url.pathExtension.lowercased())
        do {
            try FileManager.default.copyItem(at: url, to: folder.appendingPathComponent(name))
        } catch {
            return false
        }
        removePicture(of: project)
        icons[project] = name
        UserDefaults.standard.set(icons, forKey: Self.iconsKey)
        revision += 1
        return true
    }

    /// Back to the project's own logo, or its letter.
    func removePicture(of project: String) {
        guard let name = icons[project] else { return }
        try? FileManager.default.removeItem(at: Self.pictures.appendingPathComponent(name))
        loaded[name] = nil
        icons[project] = nil
        UserDefaults.standard.set(icons, forKey: Self.iconsKey)
        revision += 1
    }

    func picture(for project: String) -> NSImage? {
        guard let name = icons[project] else { return nil }
        if let image = loaded[name] { return image }
        let image = NSImage(contentsOf: Self.pictures.appendingPathComponent(name))
        loaded[name] = image
        return image
    }
}
