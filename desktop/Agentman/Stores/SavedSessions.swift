import Foundation

/// The sessions that aren't running, from the daemon's library: those open
/// when the Mac or Agentman stopped are paused, and stay in the sidebar where
/// they were; the rest closed, and show in grey under their project.
nonisolated struct RestingSessions: Equatable, Sendable {
    var paused: [Session] = []
    var closed: [Session] = []
    /// The conversations in either, by their own ids.
    var conversations: Set<String> = []

    /// The library's sessions but those running: the list of those comes
    /// apart from it, a moment before or after.
    static func make(_ library: SavedLibrary?, running: [Session]) -> RestingSessions {
        var resting = RestingSessions()
        let live = Set(running.filter(\.canReceive).map(\.conversation))
        for saved in library?.sessions ?? [] where !live.contains(saved.session.conversation) {
            var session = saved.session
            session.paused = saved.paused
            resting.conversations.insert(session.conversation)
            if session.isPaused { resting.paused.append(session) } else { resting.closed.append(session) }
        }
        return resting
    }

    /// Whether a session the daemon lists is one of these: Codex lists a
    /// conversation for days after its agent has gone, as after a restart.
    func has(_ listed: Session) -> Bool { !listed.canReceive && conversations.contains(listed.conversation) }

    func session(_ id: String) -> Session? {
        paused.first { $0.id == id } ?? closed.first { $0.id == id }
    }

    /// What the sidebar lists under the projects' agents: what closed, and
    /// what was paused so long ago that it would be archived were it running.
    /// Archived by hand, a session is out of it.
    func shelved(choices: SidebarSections.Choices, now: Date = .now) -> [Session] {
        (closed + paused.filter { SidebarSections.isArchived($0, choices: choices, now: now) })
            .filter { session in
                guard !session.isHiddenFromLists else { return false }
                guard let at = choices.archived[session.id] else { return true }
                return (session.lastActivity ?? .distantPast) > at
            }
            .sorted { ($0.lastActivityAt ?? 0) > ($1.lastActivityAt ?? 0) }
    }
}

extension AgentsStore {
    /// The library as the daemon keeps it now.
    func adopt(_ library: SavedLibrary) {
        // A worktree removed since says nothing of its project any more.
        for saved in library.sessions { RepositoryRoots.remember(saved.session.cwd, project: saved.project) }
        let before = resting.conversations
        self.library = library
        settleResting()
        // One the daemon lists that was left out while nothing ran it: it is
        // running again, and only its next news would say so.
        if !before.subtracting(resting.conversations).isEmpty { relist() }
        followToRest()
    }

    /// What the sidebar lists: the sessions running, and those paused.
    var sidebarSessions: [Session] { sessions + resting.paused }

    /// The open page, when it shows a conversation by its pane's id and the
    /// pane is gone: the conversation's own id is what is listed now.
    private func followToRest() {
        guard case .agent(let id) = selection, !sessions.contains(where: { $0.id == id }), resting.session(id) == nil,
              let shown = session(id), shown.conversation != id, resting.session(shown.conversation) != nil else { return }
        selection = .agent(shown.conversation)
    }

    /// Whether a message reopens a session that isn't running: it is one its
    /// agent can reopen, by a daemon that takes a message with that.
    func revivable(_ session: Session) -> Bool {
        library != nil && AgentThreadView.resumable(session) && !stillRunning.contains(session.id)
    }

    /// Takes a project off the sidebar, with the sessions not running in it,
    /// until an agent works there again. Its folder and every conversation
    /// stay as they are.
    func removeProject(_ id: String) async {
        var request = DaemonRequest(.removeProject)
        request.path = id
        guard let reply = try? await client.request(request), let library = reply.library else { return }
        if projectFilter?.id == id { projectFilter = nil }
        adopt(library)
    }

    /// Reopens a session that isn't running with a message for it, and opens
    /// its page once it is up. Returns the problem, if any.
    func revive(_ sessionId: String, with text: String, images: [InlineImage] = [], references: [MentionRef] = []) async -> String? {
        var request = DaemonRequest(.resumeSession, sessionId: sessionId)
        request.text = text
        request.images = images.isEmpty ? nil : images
        request.references = references.isEmpty ? nil : references
        request.clientId = "mac-revive-\(UUID().uuidString)"
        let kind = session(sessionId)?.kind ?? ""
        let last = messages[sessionId]?.last?.id
        do {
            // Starting the agent, and for OpenCode its service first.
            let reply = try await client.request(request, timeout: 75)
            guard reply.type != "error", let id = reply.sessionId else {
                return Self.plainProblem(reply.error, or: "Couldn't resume the session.")
            }
            // The words show at once; the agent writes its copy once it is up.
            // Unless it already has, the conversation being followed here.
            let sent = QueuedMessage(words: text, images: images.count, after: id == sessionId ? last : nil,
                                     note: "Starting \(AgentName.of(kind))…")
            let since = messages[sessionId] ?? []
            let new = last.flatMap { last in since.lastIndex { $0.id == last } }.map { since[($0 + 1)...] } ?? since[...]
            if !new.contains(where: sent.isCopy) { enqueueOptimistic(sent, for: id) }
            await open(started: id)
            return nil
        } catch {
            return error.localizedDescription
        }
    }
}
