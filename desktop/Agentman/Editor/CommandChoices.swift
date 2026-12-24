import AppKit
import Observation

/// Keys that run a command: ⌘ or ⌃ with others.
struct CommandShortcut: Codable, Equatable, Sendable {
    /// As typed without the others: "d", "5", "return".
    var key: String
    var command = false
    var shift = false
    var option = false
    var control = false

    /// Keys with names of their own, by key code.
    private static let named: [UInt16: String] = [
        36: "↩", 48: "⇥", 49: "Space", 51: "⌫", 123: "←", 124: "→", 125: "↓", 126: "↑",
        122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7", 100: "F8", 101: "F9", 109: "F10", 103: "F11", 111: "F12",
    ]

    init(key: String, command: Bool = false, shift: Bool = false, option: Bool = false, control: Bool = false) {
        (self.key, self.command, self.shift, self.option, self.control) = (key, command, shift, option, control)
    }

    /// The keys in an event; nil for ones that would type something.
    init?(_ event: NSEvent) {
        let flags = event.modifierFlags
        guard let key = Self.named[event.keyCode] ?? event.characters(byApplyingModifiers: [])?.lowercased(), !key.isEmpty else { return nil }
        self.init(key: key, command: flags.contains(.command), shift: flags.contains(.shift),
                  option: flags.contains(.option), control: flags.contains(.control))
        guard command || control || key.wholeMatch(of: /F\d+/) != nil else { return nil }
    }

    /// "⇧⌘D", the modifiers in the order menus have them.
    var label: String {
        (control ? "⌃" : "") + (option ? "⌥" : "") + (shift ? "⇧" : "") + (command ? "⌘" : "") + key.uppercased().replacingOccurrences(of: "SPACE", with: "Space")
    }

    /// What these keys do already, in the app's menus or in the code.
    @MainActor func taken(in menu: NSMenu? = NSApp.mainMenu) -> String? {
        if let menu, let title = Self.title(of: self, in: menu) { return title }
        return Self.inCode[label]
    }

    @MainActor private static func title(of keys: CommandShortcut, in menu: NSMenu) -> String? {
        for item in menu.items {
            if let submenu = item.submenu {
                if let title = title(of: keys, in: submenu) { return title }
            } else if !item.keyEquivalent.isEmpty {
                let flags = item.keyEquivalentModifierMask
                // A capital letter is ⇧ and the letter.
                let shift = flags.contains(.shift) || item.keyEquivalent != item.keyEquivalent.lowercased()
                if item.keyEquivalent.lowercased() == keys.key, shift == keys.shift, flags.contains(.command) == keys.command,
                   flags.contains(.option) == keys.option, flags.contains(.control) == keys.control {
                    return item.title.replacingOccurrences(of: "…", with: "")
                }
            }
        }
        return nil
    }

    /// The code's own keys, which no menu lists.
    private static let inCode = [
        "⌘F": "Find", "⌥⌘F": "Replace", "⌘G": "Find Next", "⇧⌘G": "Find Previous", "⌘D": "Select Next Match", "⇧⌘L": "Select All Matches",
        "⌘/": "Comment", "⌘[": "Indent Less", "⌘]": "Indent More", "⇧⌘K": "Delete Line", "⌘↩": "New Line Below", "⇧⌘↩": "New Line Above",
        "⌃Space": "Suggest", "⌃⇥": "Next Tab", "⌃⇧⇥": "Previous Tab", "⌘W": "Close Tab", "⌘Z": "Undo", "⇧⌘Z": "Redo",
        "⌘X": "Cut", "⌘C": "Copy", "⌘V": "Paste", "⌘A": "Select All", "⌘S": "Save", "⌘Q": "Quit",
        "⌘↑": "Go to Top", "⌘↓": "Go to Bottom", "⌘←": "Go to Line Start", "⌘→": "Go to Line End",
    ]
}

/// A command as the user wrote it: one of their own, or one the project has
/// with changes of theirs.
struct SavedCommand: Codable, Equatable, Sendable {
    var id: String
    var name: String
    var command: String
    var icon: CommandIcon
    var folder: String
    var opensPage: Bool

    init(_ command: ProjectCommand) {
        (id, name, self.command) = (command.id, command.title, command.command)
        (icon, folder, opensPage) = (command.icon, command.folder, command.opensPage)
    }

    var shown: ProjectCommand {
        ProjectCommand(id: id, name: name, command: command, icon: icon, folder: folder, given: name, opensPage: opensPage)
    }
}

/// What the user chose for a project, on this Mac.
struct CommandChoices: Codable, Equatable, Sendable {
    /// The commands shown as buttons, in order; nil until the user picks.
    var buttons: [String]?
    /// Commands of their own, in no file.
    var own: [SavedCommand] = []
    /// The project's commands as they changed them, by id.
    var changed: [String: SavedCommand] = [:]
    var shortcuts: [String: CommandShortcut] = [:]

    static let key = "projectCommands"
    /// Under tests, not the app's own settings.
    nonisolated(unsafe) static var defaults: UserDefaults = AgentmanApp.underTests
        ? UserDefaults(suiteName: "agentman-tests-commands-\(getpid())")! : .standard

    static func read(_ project: String) -> CommandChoices {
        guard let data = defaults.dictionary(forKey: key)?[project] as? Data else { return CommandChoices() }
        return (try? JSONDecoder().decode(CommandChoices.self, from: data)) ?? CommandChoices()
    }

    func save(_ project: String) {
        var all = Self.defaults.dictionary(forKey: Self.key) ?? [:]
        all[project] = self == CommandChoices() ? nil : try? JSONEncoder().encode(self)
        Self.defaults.set(all, forKey: Self.key)
    }

    /// What a folder's choices are kept under: its place in the project, the
    /// same in every worktree of it.
    static func project(of folder: URL) -> String {
        let path = RepositoryRoots.real(folder.path)
        var top = path
        while !FileManager.default.fileExists(atPath: top + "/.git") {
            guard top.count > 1 else { return path }
            top = (top as NSString).deletingLastPathComponent
        }
        return RepositoryRoots.real(RepositoryRoots.checkout(ofWorktree: top) ?? top) + path.dropFirst(top.count)
    }
}

/// A folder's commands: what its files name and what the user added, and
/// which of them are buttons.
@MainActor @Observable
final class ProjectCommands {
    let root: URL
    @ObservationIgnored let project: String
    /// The project's own, by the file or folder they're from, with the
    /// user's changes.
    private(set) var found: [CommandSource] = []
    private(set) var choices: CommandChoices
    /// The project's files were read at least once.
    private(set) var loaded = false
    @ObservationIgnored private var asFound: [CommandSource] = []
    @ObservationIgnored private var reading = false

    static let ownTitle = "Yours"

    init(root: URL) {
        self.root = root
        project = CommandChoices.project(of: root)
        choices = .read(project)
    }

    /// Reads the project's files again.
    func refresh() async {
        guard !reading else { return }
        reading = true
        defer { reading = false }
        let root = root
        let read = await Task.detached(priority: .utility) { CommandFinder.find(in: root) }.value
        // Another window on the project may have changed them.
        let kept = CommandChoices.read(project)
        if kept != choices { choices = kept }
        if read != asFound { asFound = read }
        rebuild()
        if !loaded { loaded = true }
    }

    private func rebuild() {
        let next = asFound.map { source in
            CommandSource(title: source.title, commands: source.commands.map { choices.changed[$0.id]?.shown ?? $0 })
        }
        if next != found { found = next }
    }

    /// Every list in the menu: the user's own first.
    var sources: [CommandSource] {
        let own = choices.own.map(\.shown)
        return (own.isEmpty ? [] : [CommandSource(title: Self.ownTitle, commands: own)]) + found
    }

    var all: [ProjectCommand] { sources.flatMap(\.commands) }

    var buttons: [ProjectCommand] {
        let all = all
        return (choices.buttons ?? CommandFinder.suggested(asFound)).compactMap { id in all.first { $0.id == id } }
    }

    func command(_ id: String) -> ProjectCommand? { all.first { $0.id == id } }

    func isButton(_ id: String) -> Bool { buttons.contains { $0.id == id } }

    /// What the project's file says of a command the user changed.
    func isChanged(_ id: String) -> Bool { choices.changed[id] != nil }

    enum Kind { case own, shared, project }

    func kind(of id: String) -> Kind {
        if choices.own.contains(where: { $0.id == id }) { return .own }
        return id.hasPrefix(CommandFinder.sharedFile + ":") ? .shared : .project
    }

    // MARK: Changing them

    private func change(_ edit: (inout CommandChoices) -> Void) {
        edit(&choices)
        choices.save(project)
        rebuild()
    }

    func setButton(_ id: String, _ on: Bool) {
        // The first choice starts from what was showing.
        var ids = buttons.map(\.id)
        guard ids.contains(id) != on else { return }
        if on { ids.append(id) } else { ids.removeAll { $0 == id } }
        change { $0.buttons = ids }
    }

    func shortcut(for id: String) -> CommandShortcut? { choices.shortcuts[id] }

    /// The command these keys run.
    func command(for keys: CommandShortcut) -> ProjectCommand? {
        guard let id = choices.shortcuts.first(where: { $0.value == keys })?.key else { return nil }
        return command(id)
    }

    /// What was filled in for a command, new or already there.
    struct Draft: Equatable {
        var id: String?
        var name = ""
        var command = ""
        var icon = CommandIcon.run
        var folder = ""
        var opensPage = false
        var shortcut: CommandShortcut?
        var button = true
        var shared = false
    }

    func draft(of command: ProjectCommand) -> Draft {
        Draft(id: command.id, name: command.title, command: command.command, icon: command.icon, folder: command.folder,
              opensPage: command.opensPage, shortcut: shortcut(for: command.id), button: isButton(command.id),
              shared: kind(of: command.id) == .shared)
    }

    /// Keeps a command, and returns why it couldn't be.
    func save(_ draft: Draft) -> String? {
        let name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let line = draft.command.trimmingCharacters(in: .whitespacesAndNewlines)
        let old = draft.id
        let wasButton = old.map(isButton) ?? false
        let place = old.flatMap { id in buttons.firstIndex { $0.id == id } }
        var saved = ProjectCommand(id: "", name: name, command: line, icon: draft.icon, folder: draft.folder, given: name, opensPage: draft.opensPage)
        saved.asksForButton = draft.button
        let id: String
        if let old, kind(of: old) == .project {
            // The project's own: its file stays as it is.
            id = old
            let original = asFound.flatMap(\.commands).first { $0.id == old }
            let next = SavedCommand(ProjectCommand(id: old, name: name, command: line, icon: draft.icon, folder: draft.folder,
                                                   given: name, opensPage: draft.opensPage))
            change { $0.changed[old] = original.map(SavedCommand.init) == next ? nil : next }
        } else if draft.shared {
            id = CommandFinder.sharedFile + ":" + name
            if id != old, asFound.flatMap(\.commands).contains(where: { $0.id == id }) { return "\(CommandFinder.sharedFile) already has a command called \(name)." }
            var shared = sharedCommands
            if let old, let index = shared.firstIndex(where: { $0.id == old }) { shared[index] = saved } else { shared.append(saved) }
            if let problem = writeShared(shared) { return problem }
            change { choices in choices.own.removeAll { $0.id == old } }
        } else {
            // One no longer shared leaves the project's file.
            if let old, kind(of: old) == .shared, let problem = writeShared(sharedCommands.filter({ $0.id != old })) { return problem }
            id = old.flatMap { kind(of: $0) == .own ? $0 : nil } ?? "own:" + UUID().uuidString
            var own = SavedCommand(saved)
            own.id = id
            change { choices in
                if let index = choices.own.firstIndex(where: { $0.id == id }) { choices.own[index] = own } else { choices.own.append(own) }
            }
        }
        change { choices in
            if let old, old != id { choices.shortcuts[old] = nil }
            for (other, keys) in choices.shortcuts where keys == draft.shortcut && other != id { choices.shortcuts[other] = nil }
            choices.shortcuts[id] = draft.shortcut
            guard draft.button || wasButton else { return }
            var ids = choices.buttons ?? CommandFinder.suggested(asFound)
            if let old, let place, draft.button, ids.indices.contains(place) {
                ids.removeAll { $0 == old || $0 == id }
                ids.insert(id, at: min(place, ids.count))
            } else {
                ids.removeAll { $0 == old || $0 == id }
                if draft.button { ids.append(id) }
            }
            choices.buttons = ids
        }
        return nil
    }

    /// Takes away one of the user's own, or one the project shares; puts back
    /// one of the project's that the user changed.
    func remove(_ id: String) -> String? {
        switch kind(of: id) {
        case .own:
            change { choices in
                choices.own.removeAll { $0.id == id }
                choices.buttons?.removeAll { $0 == id }
                choices.shortcuts[id] = nil
            }
        case .shared:
            if let problem = writeShared(sharedCommands.filter { $0.id != id }) { return problem }
            change { choices in
                choices.buttons?.removeAll { $0 == id }
                choices.shortcuts[id] = nil
            }
        case .project:
            change { $0.changed[id] = nil }
        }
        return nil
    }

    // MARK: agentman.json

    private var sharedFile: URL { root.appendingPathComponent(CommandFinder.sharedFile) }

    /// As the file has them now, not as last looked at.
    private var sharedCommands: [ProjectCommand] {
        (try? String(contentsOf: sharedFile, encoding: .utf8)).map(SharedCommands.read) ?? []
    }

    private func writeShared(_ commands: [ProjectCommand]) -> String? {
        let text = try? String(contentsOf: sharedFile, encoding: .utf8)
        if text == nil, commands.isEmpty { return nil }
        guard let next = SharedCommands.write(commands, over: text) else {
            return "\(CommandFinder.sharedFile) has a mistake in it, so nothing was saved there. Fix it, or turn sharing off."
        }
        do {
            try Data(next.utf8).write(to: sharedFile, options: .atomic)
        } catch {
            return "Couldn't save \(CommandFinder.sharedFile): \(error.localizedDescription)"
        }
        asFound.removeAll { $0.title == CommandFinder.sharedFile }
        let read = SharedCommands.read(next)
        if !read.isEmpty { asFound.insert(CommandSource(title: CommandFinder.sharedFile, commands: read), at: 0) }
        return nil
    }
}
