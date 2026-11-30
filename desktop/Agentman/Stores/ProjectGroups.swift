import Foundation
import Observation

/// One project in the sidebar: the agents working in it, under its name.
struct ProjectGroup: Identifiable, Equatable, Sendable {
    /// The project's key: its name, lowercased, so an Agentman worktree and
    /// the checkout it came from are one project.
    let id: String
    let name: String
    /// A folder in it, for starting a new task there: a checkout of its own
    /// when one of its agents works in one, otherwise the first agent's.
    let folder: String
    var sessions: [Session]
    /// Which of the tile colours it has: its own among the projects shown.
    var colour = 0
}

/// The sidebar's projects. Each agent goes under the repository its folder
/// is in (a worktree under ~/Agentman/Worktrees under its repository), named
/// after the repository's folder; a folder outside any repository is a
/// project of its own.
enum ProjectGroups {
    /// The agents by project, the projects by name. Within one, the agents
    /// keep the order they came in: pinned, what needs you, what works, then
    /// the rest, as the sections sort them.
    static func make(_ sessions: [Session], root: (String) -> String = RepositoryRoots.root) -> [ProjectGroup] {
        var order: [String] = []
        var groups: [String: ProjectGroup] = [:]
        for session in sessions {
            let place = project(of: session.cwd, root: root)
            if var group = groups[place.id] {
                group.sessions.append(session)
                groups[place.id] = group
            } else {
                order.append(place.id)
                groups[place.id] = ProjectGroup(id: place.id, name: place.name, folder: session.cwd, sessions: [session])
            }
        }
        let sorted = order.compactMap { id -> ProjectGroup? in
            guard var group = groups[id] else { return nil }
            // New tasks start in a checkout of the project, not in one
            // agent's worktree, when the project has one.
            if let checkout = group.sessions.first(where: { Worktrees.parts(of: $0.cwd) == nil }) {
                group = ProjectGroup(id: group.id, name: group.name, folder: root(checkout.cwd), sessions: group.sessions)
            }
            return group
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        // Each its colour, the same on every launch; one taken already moves
        // a project to the next free one, while any is free.
        var taken = Set<Int>()
        return sorted.map { group in
            var group = group
            var colour = colourIndex(for: group.id)
            if taken.count < colourCount {
                while taken.contains(colour) { colour = (colour + 1) % colourCount }
            }
            taken.insert(colour)
            group.colour = colour
            return group
        }
    }

    /// How many colours the tiles have (ProjectTile's).
    static let colourCount = 7

    /// A project's own colour, before any other takes it: the same on every
    /// launch (String's hash isn't).
    static func colourIndex(for key: String) -> Int {
        Int(key.unicodeScalars.reduce(UInt32(0)) { $0 &* 31 &+ $1.value } % UInt32(colourCount))
    }

    /// The project a folder belongs to: its key and its name.
    static func project(of cwd: String, root: (String) -> String = RepositoryRoots.root) -> (id: String, name: String) {
        let name = Worktrees.parts(of: cwd)?.repo ?? (root(cwd) as NSString).lastPathComponent
        // Named by the user, it keeps its key: what's kept for it stays.
        return (name.lowercased(), ProjectPrefs.nameSnapshot[name.lowercased()] ?? name)
    }

    /// The order the agents show in, top to bottom, for the arrow keys:
    /// each project open, then the earlier ones if shown.
    static func shown(groups: [ProjectGroup], closed: Set<String>, earlier: [Session]?) -> [Session] {
        groups.flatMap { closed.contains($0.id) ? [] : $0.sessions } + (earlier ?? [])
    }
}

/// The repository a folder is in: the nearest folder up from it, up to
/// home, holding .git; the folder itself when none does. Asked once per
/// folder: a project's agents redraw often, and its folder doesn't move.
enum RepositoryRoots {
    private static let cache = Cache()

    static func root(_ folder: String) -> String {
        if let known = cache.get(folder) { return known }
        let found = search(folder)
        cache.set(folder, found)
        return found
    }

    private static func search(_ folder: String) -> String {
        let home = NSHomeDirectory()
        var path = folder
        while path.hasPrefix(home + "/") {
            if FileManager.default.fileExists(atPath: path + "/.git") { return path }
            path = (path as NSString).deletingLastPathComponent
        }
        return folder
    }

    private final class Cache: @unchecked Sendable {
        private var roots: [String: String] = [:]
        private let lock = NSLock()

        func get(_ key: String) -> String? {
            lock.lock()
            defer { lock.unlock() }
            return roots[key]
        }

        func set(_ key: String, _ value: String) {
            lock.lock()
            defer { lock.unlock() }
            roots[key] = value
        }
    }
}

/// What the user has seen of each agent: how far along it was the last time
/// its thread was open. An agent that finished something since has news,
/// and the sidebar ticks it until it is opened.
@MainActor
@Observable
final class SeenAgents {
    static let shared = SeenAgents()
    static let key = "seenAgents"
    static let sinceKey = "seenAgentsSince"

    /// Each agent's last activity when last seen, in milliseconds.
    private(set) var seen: [String: Int64]
    /// When the app first kept track: what finished before that isn't news.
    /// (Settable for pictures of the sidebar.)
    var since: Int64
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        seen = (defaults.dictionary(forKey: Self.key) as? [String: Int64]) ?? [:]
        if let since = defaults.object(forKey: Self.sinceKey) as? Int64 {
            self.since = since
        } else {
            since = Int64(Date().timeIntervalSince1970 * 1000)
            defaults.set(since, forKey: Self.sinceKey)
        }
    }

    /// The agent was looked at as it is now.
    func mark(_ session: Session) {
        guard let last = session.lastActivityAt, seen[session.id] != last else { return }
        seen[session.id] = last
        // Kept to the agents still listed, give or take: the newest 500.
        if seen.count > 500 {
            let keep = seen.sorted { $0.value > $1.value }.prefix(400)
            seen = Dictionary(uniqueKeysWithValues: keep.map { ($0.key, $0.value) })
        }
        defaults.set(seen, forKey: Self.key)
    }

    /// Finished something the user hasn't looked at: done for now (not
    /// working, not asking, not ended) and active since they last saw it.
    func hasNews(_ session: Session) -> Bool {
        guard session.state == .idle, let last = session.lastActivityAt else { return false }
        return last > (seen[session.id] ?? since)
    }
}
