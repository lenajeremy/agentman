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
    /// All changes on the current branch vs its base branch (committed + uncommitted).
    private(set) var branchChanges: [WorkspaceChange] = []
    private(set) var branchHidden = 0
    private(set) var branchBase: String?
    private(set) var branchLoaded = false
    private(set) var loaded = false
    /// The working directory the current snapshot was read from.
    private(set) var cwd: String?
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

    /// Whether the session is on a branch that has a base branch to diff against.
    var canShowBranch: Bool {
        guard let state = git, let branch = state.branch else { return false }
        if let base = state.defaultBranch, !base.isEmpty {
            return branch != base || state.ahead > 0
        }
        return state.ahead > 0
    }

    func changes(for scope: DiffScope) -> [WorkspaceChange] {
        scope == .branch ? branchChanges : changes
    }

    func hiddenCount(for scope: DiffScope) -> Int {
        scope == .branch ? branchHidden : hidden
    }

    func read(_ store: AgentsStore, session: String, cwd: String? = nil, includeBranch: Bool = false) async {
        if let cwd, self.cwd != nil, self.cwd != cwd {
            // The agent moved to a different working directory (e.g. a worktree):
            // drop stale state immediately so old diffs never flash for the new folder.
            git = nil
            changes = []
            hidden = 0
            branchChanges = []
            branchHidden = 0
            branchBase = nil
            branchLoaded = false
            loaded = false
            outcome = nil
        }
        if let cwd, self.cwd != cwd { self.cwd = cwd }
        let state = try? await store.git(.gitStatus, session: session)
        if state != git { git = state }
        let listed = try? await store.workspace(.listChanges, session: session)
        let nextChanges = listed?.changes ?? []
        if nextChanges != changes { changes = nextChanges }
        let nextHidden = listed?.hidden ?? 0
        if nextHidden != hidden { hidden = nextHidden }
        if !loaded { loaded = true }
        if includeBranch {
            await readBranch(store, session: session)
        }
    }

    func readBranch(_ store: AgentsStore, session: String) async {
        let listed = try? await store.workspace(.listChanges, session: session, scope: .branch)
        let nextChanges = listed?.changes ?? []
        if nextChanges != branchChanges { branchChanges = nextChanges }
        let nextHidden = listed?.hidden ?? 0
        if nextHidden != branchHidden { branchHidden = nextHidden }
        let nextBase = listed?.baseBranch ?? git?.defaultBranch
        if nextBase != branchBase { branchBase = nextBase }
        if !branchLoaded { branchLoaded = true }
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
