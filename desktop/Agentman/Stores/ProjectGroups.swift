import Foundation
import Observation

/// One project in the sidebar: the agents working in it, under its name.
struct ProjectGroup: Identifiable, Equatable, Sendable {
    /// The project's key: its repository's folder, so an Agentman worktree
    /// and the checkout it came from are one project.
    let id: String
    let name: String
    /// A folder in it, for starting a new task there: a checkout of its own
    /// when one of its agents works in one, otherwise the first agent's.
    let folder: String
    /// Its agents, running or paused.
    var sessions: [Session]
    /// The sessions that closed in it, the last at work first: not listed
    /// among the projects, only when the sidebar is filtered to this one.
    var closed: [Session] = []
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
    ///
    /// The projects saved are there with or without an agent in them, and
    /// the sessions closed under theirs; one closed in a project that isn't
    /// shown brings nothing back.
    static func make(_ sessions: [Session], saved: [SavedProject] = [], closed: [Session] = [],
                     root: (String) -> String = RepositoryRoots.root) -> [ProjectGroup] {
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
        for project in saved where groups[project.id] == nil {
            order.append(project.id)
            groups[project.id] = ProjectGroup(id: project.id, name: ProjectGroups.project(of: project.id, root: root).name,
                                              folder: project.id, sessions: [])
        }
        for session in closed { groups[project(of: session.cwd, root: root).id]?.closed.append(session) }
        // A copy that couldn't be traced to its checkout joins the one
        // checkout here with its repository's name, if there is one.
        for id in order where id.hasPrefix("copies:") {
            let repo = String(id.dropFirst("copies:".count))
            let homes = order.filter { !$0.hasPrefix("copies:") && ($0 as NSString).lastPathComponent.lowercased() == repo }
            guard homes.count == 1, let home = homes.first, let copies = groups[id] else { continue }
            groups[home]?.sessions.insert(contentsOf: copies.sessions, at: 0)
            groups[home]?.closed.append(contentsOf: copies.closed)
            groups[id] = nil
        }
        let sorted = order.compactMap { id -> ProjectGroup? in
            guard var group = groups[id] else { return nil }
            // New tasks start in a checkout of the project, not in one
            // agent's worktree, when the project has one.
            if let checkout = group.sessions.first(where: { Worktrees.parts(of: $0.cwd) == nil }) {
                group = ProjectGroup(id: group.id, name: group.name, folder: root(checkout.cwd), sessions: group.sessions, closed: group.closed)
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

    /// The project a folder belongs to: its key and its name. The key is
    /// the repository's own folder (a copy's leads back to the checkout it
    /// came from), so two repositories with one name are two projects.
    static func project(of cwd: String, root: (String) -> String = RepositoryRoots.root) -> (id: String, name: String) {
        let base = root(cwd)
        let copy = Worktrees.parts(of: base)
        // A copy whose checkout can't be found: its repository's name.
        let id = copy.map { "copies:" + $0.repo.lowercased() } ?? base
        let name = copy?.repo ?? (base as NSString).lastPathComponent
        // Named by the user, it keeps its key: what's kept for it stays.
        return (id, ProjectPrefs.nameSnapshot[id] ?? name)
    }

    /// What ran in the project filtered to before, the latest first: one
    /// conversation once, as one paused or closed lately is in the folder's
    /// recorded history too.
    static func earlier(in group: ProjectGroup?, archived: [Session], recorded: [Session]) -> [Session] {
        var seen = Set((group?.sessions ?? []).map(\.conversation))
        let all = archived + (group?.closed ?? []) + recorded
        return all.filter { seen.insert($0.conversation).inserted }
            .sorted { ($0.lastActivityAt ?? 0) > ($1.lastActivityAt ?? 0) }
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
        let found = real(search(folder))
        cache.set(folder, found)
        return found
    }

    /// The project of a folder that may be gone since, as a worktree
    /// removed after its session: nothing on disk says it any more.
    static func remember(_ folder: String, project: String) {
        guard cache.get(folder) == nil, !FileManager.default.fileExists(atPath: folder) else { return }
        cache.set(folder, project)
    }

    /// A folder by its real path, through any link to it, as the daemon
    /// names a project (and git a worktree's checkout): one project is one
    /// key, on this Mac and the phones. One that isn't there stays as it is.
    static func real(_ folder: String) -> String {
        guard let resolved = realpath(folder, nil) else { return folder }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    private static func search(_ folder: String) -> String {
        let home = NSHomeDirectory()
        var path = folder
        while path.hasPrefix(home + "/") {
            var directory: ObjCBool = false
            if FileManager.default.fileExists(atPath: path + "/.git", isDirectory: &directory) {
                // A copy (a worktree): its .git is a file naming the
                // checkout's; the checkout is the project.
                if !directory.boolValue, let checkout = checkout(ofWorktree: path) { return checkout }
                return path
            }
            path = (path as NSString).deletingLastPathComponent
        }
        return folder
    }

    /// The checkout a worktree came from, from its .git file
    /// ("gitdir: /repo/.git/worktrees/name" or a relative path).
    static func checkout(ofWorktree path: String) -> String? {
        guard let text = try? String(contentsOfFile: path + "/.git", encoding: .utf8),
              let line = text.split(separator: "\n").first(where: { $0.hasPrefix("gitdir:") }) else { return nil }
        var gitdir = line.dropFirst("gitdir:".count).trimmingCharacters(in: .whitespaces)
        if !gitdir.hasPrefix("/") {
            gitdir = URL(fileURLWithPath: gitdir, relativeTo: URL(fileURLWithPath: path, isDirectory: true))
                .standardizedFileURL.path
        }
        guard let range = gitdir.range(of: "/.git/worktrees/") else { return nil }
        return String(gitdir[..<range.lowerBound])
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
/// its thread was open, here or, kept by the daemon, on any of their apps.
/// An agent that finished something since has news, and the sidebar ticks
/// it until it is opened.
@MainActor
@Observable
final class SeenAgents {
    static let shared = SeenAgents()
    static let key = "seenAgents"
    static let sinceKey = "seenAgentsSince"

    /// Each agent's last activity when last seen, in milliseconds.
    private(set) var seen: [String: Int64]
    /// The same, as the daemon keeps it for every app: what was seen on a
    /// phone is no news here.
    private(set) var shared: [String: Int64] = [:]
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

    /// The agent was looked at as it is now: on every app, once it is done
    /// (news is only ever what an idle agent did, and a working one would be
    /// told at every step).
    func mark(_ session: Session) {
        guard let last = session.lastActivityAt else { return }
        if session.state == .idle, last > (shared[session.id] ?? 0) {
            shared[session.id] = last
            ProjectPrefs.shared.tellSeen(session.id, at: last)
        }
        guard seen[session.id] != last else { return }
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
        return last > max(seen[session.id] ?? since, shared[session.id] ?? 0)
    }

    /// What the daemon keeps as seen, on any app; a look this Mac has just
    /// told it of stays until the daemon has it.
    func adopt(_ kept: [String: Int64]) {
        var next = kept
        for (id, at) in shared where at > (next[id] ?? 0) { next[id] = at }
        if next != shared { shared = next }
    }
}

/// The project the sidebar is filtered to: its key, and a folder in it to
/// read what ran there from.
struct ProjectFilter: Equatable, Sendable {
    let id: String
    let folder: String

    /// A folder inside a repository reads the whole repository's past, as
    /// the project it names is the whole repository.
    init(folder: String, root: (String) -> String = RepositoryRoots.root) {
        id = ProjectGroups.project(of: folder, root: root).id
        self.folder = root(folder)
    }
}

/// A project offered by the sidebar's filter: one with agents at work, or
/// one agents worked in before.
struct FilterChoice: Identifiable, Equatable {
    let group: ProjectGroup
    /// Its agents at work now.
    let active: Int
    let hidden: Bool
    var id: String { group.id }

    /// The projects at work first, by name; then those whose agents are all
    /// archived; then those from before, newest first.
    static func make(live: [ProjectGroup], archived: [ProjectGroup] = [], past: [(id: String, name: String, folders: [String], agents: Int)], hidden: Set<String>) -> [FilterChoice] {
        let working = Set(live.map(\.id))
        let shelved = archived.filter { !working.contains($0.id) }
        let listed = working.union(shelved.map(\.id))
        return live.map { FilterChoice(group: $0, active: $0.sessions.count, hidden: hidden.contains($0.id)) }
            + shelved.map { FilterChoice(group: $0, active: 0, hidden: hidden.contains($0.id)) }
            + past.filter { !listed.contains($0.id) }.compactMap { project in
                guard let folder = project.folders.first else { return nil }
                let group = ProjectGroup(id: project.id, name: project.name, folder: folder, sessions: [],
                                         colour: ProjectGroups.colourIndex(for: project.id))
                return FilterChoice(group: group, active: 0, hidden: hidden.contains(project.id))
            }
    }
}
