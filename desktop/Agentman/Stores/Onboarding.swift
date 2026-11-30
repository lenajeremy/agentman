import Foundation
import Observation

/// The first run, over the window: a welcome, the agents found on this
/// Mac, setting up, a first task, and staying in the loop. Then, in the
/// sidebar, a few things to try, each ticked as it's done.
///
/// Shown again from Settings, it sets nothing up that is already right: a
/// replay only walks through.
@MainActor @Observable
final class Onboarding {
    enum Page: Int, CaseIterable {
        case welcome, agents, setup, firstTask, loop
    }

    /// Over the window.
    var active = false
    var page: Page = .welcome
    /// Shown again from Settings.
    private(set) var replaying = false
    /// The task started from it, which says "You're all set" once.
    var startedTask: String?
    /// The agents whose programs are on this Mac, and the rest, in the
    /// order they're offered.
    private(set) var found: [String] = []
    private(set) var missing: [String] = []
    private(set) var looked = false

    static let finishedKey = "onboardingFinished"
    static let checklistClosedKey = "gettingStartedClosed"
    static let metAgentmanKey = "gettingStartedMetAgentman"
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// Whether it was gone through on this Mac before.
    var finishedBefore: Bool { defaults.bool(forKey: Self.finishedKey) }

    func begin(replaying: Bool) {
        page = .welcome
        self.replaying = replaying
        active = true
    }

    func finish() {
        active = false
        replaying = false
        defaults.set(true, forKey: Self.finishedKey)
    }

    func next() {
        if let after = Page(rawValue: page.rawValue + 1) { page = after }
    }

    func back() {
        if let before = Page(rawValue: page.rawValue - 1) { page = before }
    }

    // MARK: - The agents on this Mac

    /// Each agent's program, by the names its installer gives it.
    nonisolated static let programs: [(kind: String, names: [String])] = [
        ("claude", ["claude"]), ("codex", ["codex"]), ("cursor-cli", ["cursor-agent", "agent"]),
        ("opencode", ["opencode"]), ("kiro", ["kiro-cli"]), ("antigravity", ["agy"]), ("muse", ["muse"]),
    ]

    /// Where a shell finds programs, and where installers put them when it
    /// doesn't say.
    nonisolated static func folders(path: [String], home: String = NSHomeDirectory()) -> [String] {
        let usual = ["/opt/homebrew/bin", "/usr/local/bin", "/opt/local/bin"]
            + [".local/bin", ".claude/local", ".bun/bin", ".npm-global/bin", ".cargo/bin", ".opencode/bin"].map { home + "/" + $0 }
        var seen = Set<String>()
        return (path + usual).filter { seen.insert($0).inserted }
    }

    /// Which agents are installed, by their programs in `folders`.
    nonisolated static func installed(in folders: [String],
                                      exists: (String, [String]) -> Bool = { DaemonSetup.find($0, in: $1) != nil }) -> (found: [String], missing: [String]) {
        var found: [String] = [], missing: [String] = []
        for program in programs {
            if program.names.contains(where: { exists($0, folders) }) { found.append(program.kind) } else { missing.append(program.kind) }
        }
        return (found, missing)
    }

    func lookForAgents(path: [String]) {
        let result = Self.installed(in: Self.folders(path: path))
        found = result.found
        missing = result.missing
        looked = true
    }

    // MARK: - Getting started

    var checklistClosed: Bool {
        get { defaults.bool(forKey: Self.checklistClosedKey) }
        set { defaults.set(newValue, forKey: Self.checklistClosedKey) }
    }

    /// Agentman's conversation was opened.
    var metAgentman: Bool {
        get { defaults.bool(forKey: Self.metAgentmanKey) }
        set { defaults.set(newValue, forKey: Self.metAgentmanKey) }
    }

    /// The things to try after the first run, in order.
    struct Item: Equatable, Identifiable {
        let id: String
        let title: String
        var done: Bool
    }

    nonisolated static func checklist(connected: Bool, startedATask: Bool, notifications: Bool, phone: Bool, metAgentman: Bool) -> [Item] {
        [
            Item(id: "connect", title: "Connect your agents", done: connected),
            Item(id: "task", title: "Start a first task", done: startedATask),
            Item(id: "notify", title: "Notifications on this Mac", done: notifications),
            Item(id: "phone", title: "Pair your phone", done: phone),
            Item(id: "agentman", title: "Meet Agentman, your assistant", done: metAgentman),
        ]
    }
}
