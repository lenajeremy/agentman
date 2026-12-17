import Foundation

/// Which changes a diff or review shows: uncommitted working-tree edits vs HEAD,
/// or all changes on the current branch vs its base branch (including uncommitted).
enum DiffScope: String, CaseIterable, Hashable, Sendable {
    case uncommitted
    case branch
}

/// Reading an agent's folder: what changed, its files, their diffs, and its
/// git history. Each call is one request to the daemon, which keeps every
/// read inside the agent's own folder.
extension AgentsStore {
    struct WorkspaceError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    func workspace(_ type: RequestType, session: String, path: String = "",
                   offset: Int? = nil, commit: String? = nil, ref: String? = nil,
                   scope: DiffScope? = nil,
                   ignoreWhitespace: Bool = false, withFile: Bool = false) async throws -> WorkspaceResult {
        var request = DaemonRequest(type, sessionId: session)
        request.path = path
        request.offset = offset
        request.commit = commit
        request.ref = ref
        if let scope, scope != .uncommitted { request.scope = scope.rawValue }
        request.ignoreWhitespace = ignoreWhitespace ? true : nil
        request.withFile = withFile ? true : nil
        let reply = try await client.request(request)
        if reply.type == "error" {
            let message = (reply.error ?? "Couldn't load workspace data.")
                .replacingOccurrences(of: "^(daemon|source|workspace): ", with: "", options: .regularExpression)
            throw WorkspaceError(message: message.prefix(1).uppercased() + message.dropFirst())
        }
        guard let result = reply.workspace else { throw WorkspaceError(message: "Couldn't load workspace data.") }
        return result
    }

    /// A git action in an agent's folder, or in the folder named, as the
    /// editor asks; with .gitStatus, where its branch stands. A push or a
    /// pull request can take a while.
    func git(_ type: RequestType, session: String? = nil, folder: String? = nil, message: String? = nil,
             paths: [String]? = nil) async throws -> GitState {
        var request = DaemonRequest(type, sessionId: session)
        request.path = folder
        request.text = message
        request.paths = paths
        let reply = try await client.request(request, timeout: type == .gitStatus ? 20 : 150)
        if reply.type == "error" {
            let message = (reply.error ?? "Git command failed.")
                .replacingOccurrences(of: "^(daemon|workspace): ", with: "", options: .regularExpression)
            throw WorkspaceError(message: message.prefix(1).uppercased() + message.dropFirst())
        }
        guard let state = reply.git else { throw WorkspaceError(message: "Update am serve to commit and push from here.") }
        return state
    }

    /// Shares a dev server through the relay and returns its public link.
    func shareServer(_ session: String, port: Int) async throws -> String {
        var request = DaemonRequest(.openServer, sessionId: session)
        request.port = port
        let reply = try await client.request(request, timeout: 45)
        guard reply.type != "error", let link = reply.link else {
            throw WorkspaceError(message: (reply.error ?? "Couldn't create share link.").replacingOccurrences(of: "^daemon: ", with: "", options: .regularExpression))
        }
        return link
    }

    /// Stops sharing a dev server; the link stops working at once.
    func unshareServer(_ session: String, port: Int) {
        var request = DaemonRequest(.closeServer, sessionId: session)
        request.port = port
        client.send(request)
    }

    /// Ends the process listening on a port. Returns the problem, if any.
    func stopServer(_ session: String, port: Int) async -> String? {
        var request = DaemonRequest(.stopServer, sessionId: session)
        request.port = port
        guard let reply = try? await client.request(request) else { return "Couldn't reach am serve." }
        return reply.type == "error" ? (reply.error ?? "Couldn't stop server.").replacingOccurrences(of: "^daemon: ", with: "", options: .regularExpression) : nil
    }

    /// The documents a session's agent wrote, newest first.
    func artifacts(_ session: String) async throws -> [Artifact] {
        let reply = try await client.request(DaemonRequest(.listArtifacts, sessionId: session))
        if reply.type == "error" { throw WorkspaceError(message: reply.error ?? "Couldn't list artifacts.") }
        return (reply.artifacts ?? []).sorted { $0.updatedAt > $1.updatedAt }
    }

    /// Approves a document, or asks for changes to it, with a comment.
    /// Returns the problem, if any.
    func review(_ session: String, artifact: String, approve: Bool, comment: String) async -> String? {
        var request = DaemonRequest(.reviewArtifact, sessionId: session)
        request.path = artifact
        request.approve = approve
        request.text = comment
        request.clientId = "mac-review-\(UUID().uuidString)"
        do {
            let reply = try await client.request(request)
            if reply.type == "error" || reply.status == .failed {
                return (reply.error ?? "Couldn't send review.").replacingOccurrences(of: "^(daemon|source): ", with: "", options: .regularExpression)
            }
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    /// Agentman's sentence over each change in a file's diff, in order; nil
    /// when it can't say (no key, offline, a daemon from before).
    func changeTitles(path: String, diff: String) async -> [String]? {
        var request = DaemonRequest(.changeTitles, sessionId: nil)
        request.path = path
        request.text = diff
        guard let reply = try? await client.request(request, timeout: 60), reply.type == "change_titles" else { return nil }
        return reply.titles
    }

    /// Structured Linear-style Guided Review for a session's uncommitted or
    /// branch diff, cached in the daemon by diff hash.
    func reviewGuide(session: String, scope: DiffScope = .uncommitted, force: Bool = false) async throws -> ReviewGuide {
        var request = DaemonRequest(.reviewGuide, sessionId: session)
        if scope != .uncommitted { request.scope = scope.rawValue }
        if force { request.force = true }
        let reply = try await client.request(request, timeout: 95)
        if reply.type == "error" {
            let message = (reply.error ?? "Couldn't build the review guide.")
                .replacingOccurrences(of: "^(daemon|workspace): ", with: "", options: .regularExpression)
            throw WorkspaceError(message: message.prefix(1).uppercased() + message.dropFirst())
        }
        guard let guide = reply.reviewGuide else {
            throw WorkspaceError(message: "Update am serve for Guided Review.")
        }
        return guide
    }

    /// Reverts a single diff hunk in a file via the daemon.
    func undoChange(session: String, path: String, undo: UndoChange) async throws {
        var request = DaemonRequest(.undoChange, sessionId: session)
        request.path = path
        request.undo = undo
        let reply = try await client.request(request, timeout: 20)
        if reply.type == "error" {
            let message = (reply.error ?? "That change couldn't be undone.")
                .replacingOccurrences(of: "^(daemon|workspace): ", with: "", options: .regularExpression)
            throw WorkspaceError(message: message.prefix(1).uppercased() + message.dropFirst())
        }
    }

    /// Discards all uncommitted changes to a single file via the daemon.
    func undoFile(session: String, path: String) async throws {
        var request = DaemonRequest(.undoFile, sessionId: session)
        request.path = path
        let reply = try await client.request(request, timeout: 20)
        if reply.type == "error" {
            let message = (reply.error ?? "That file couldn't be reverted.")
                .replacingOccurrences(of: "^(daemon|workspace): ", with: "", options: .regularExpression)
            throw WorkspaceError(message: message.prefix(1).uppercased() + message.dropFirst())
        }
    }
}
