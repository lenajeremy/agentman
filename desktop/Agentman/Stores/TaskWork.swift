import Foundation
import Observation

/// What a task has done to its folder, as git sees it: the branch, the
/// files changed (and how many lines), and a run of git steps with what it
/// came to. Read once for the task bar's branch button, the panel's Review
/// and the bar above the box, so they always agree.
@MainActor @Observable
final class TaskWork {
    private(set) var git: GitState?
    private(set) var changes: [WorkspaceChange] = []
    /// Files left out of the list because they hold secrets.
    private(set) var hidden = 0
    private(set) var loaded = false
    /// What git is doing, while a run of steps goes.
    private(set) var running: String?
    /// What the last run came to.
    var outcome: GitOutcome?
    /// Goes up to read again, after git did something.
    private(set) var reread = 0

    var added: Int { changes.reduce(0) { $0 + ($1.added ?? 0) } }
    var removed: Int { changes.reduce(0) { $0 + ($1.removed ?? 0) } }

    /// The git state with the changes as last listed, which are read more
    /// often than the branch.
    var state: GitState? {
        guard var git else { return nil }
        git.changes = changes.count + hidden
        return git
    }

    func read(_ store: AgentsStore, session: String) async {
        let state = try? await store.git(.gitStatus, session: session)
        if state != git { git = state }
        let listed = try? await store.workspace(.listChanges, session: session)
        if (listed?.changes ?? []) != changes { changes = listed?.changes ?? [] }
        if (listed?.hidden ?? 0) != hidden { hidden = listed?.hidden ?? 0 }
        loaded = true
    }

    /// Takes the steps in order, saying which it is on, then reads again.
    func run(_ steps: [GitStep], store: AgentsStore, session: String) {
        guard running == nil else { return }
        outcome = nil
        Task {
            outcome = await store.run(steps, session: session) { running = $0 }
            running = nil
            reread += 1
        }
    }

    /// For pictures and tests: what a read would have found.
    func show(git: GitState?, changes: [WorkspaceChange]) {
        self.git = git
        self.changes = changes
        loaded = true
    }
}
