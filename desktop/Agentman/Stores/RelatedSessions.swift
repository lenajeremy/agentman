import Foundation

/// Target provider (and optional model) staged in a thread's composer for
/// lazy in-place handoff on the next message send.
struct PendingProviderSwitch: Equatable, Hashable, Sendable {
    var kind: String
    var model: String?
}

extension AgentsStore {
    /// Side chats attached to `parentId`, newest first.
    func sideChats(for parentId: String) -> [Session] {
        var seen: Set<String> = []
        var list: [Session] = []
        for s in sessions where s.isSideChat && s.parentSessionId == parentId {
            if seen.insert(s.id).inserted { list.append(s) }
        }
        for s in pastSessions where s.isSideChat && s.parentSessionId == parentId {
            if seen.insert(s.id).inserted { list.append(s) }
        }
        return list.sorted { ($0.lastActivityAt ?? $0.startedAt ?? 0) > ($1.lastActivityAt ?? $1.startedAt ?? 0) }
    }

    /// Starts an isolated side chat (/btw) from `parentId` without changing the
    /// main window selection.
    func startSideChat(from parentId: String, question: String, kind: String? = nil) async -> Result<String, TerminalProblem> {
        let trimmed = question.trimmingCharacters(in: .whitespacesAndNewlines)
        startingSideChat[parentId] = trimmed.isEmpty ? "Starting side chat…" : trimmed
        defer { startingSideChat.removeValue(forKey: parentId) }
        var request = DaemonRequest(.startSideChat, sessionId: parentId)
        request.kind = kind
        request.text = trimmed
        request.clientId = "mac-side-\(UUID().uuidString)"
        do {
            let reply = try await client.request(request, timeout: 45)
            guard reply.type != "error", let id = reply.sessionId else {
                return .failure(TerminalProblem(message: Self.plainProblem(reply.error, or: "Couldn't start a side chat.")))
            }
            for _ in 0..<40 where sessions.first(where: { $0.id == id }) == nil {
                try? await Task.sleep(for: .milliseconds(250))
            }
            activeSideChat[parentId] = id
            return .success(id)
        } catch {
            return .failure(TerminalProblem(message: error.localizedDescription))
        }
    }

    /// Forks a session into a new independent thread carrying budgeted context.
    func forkSession(_ parentId: String, prompt: String = "") async -> String? {
        var request = DaemonRequest(.forkSession, sessionId: parentId)
        request.text = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        request.clientId = "mac-fork-\(UUID().uuidString)"
        do {
            let reply = try await client.request(request, timeout: 45)
            guard reply.type != "error", let id = reply.sessionId else {
                return Self.plainProblem(reply.error, or: "Couldn't fork that thread.")
            }
            await open(started: id)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    /// Hands off an active thread in-place to another provider (e.g. Claude ->
    /// Codex) on the next send, keeping one canonical thread in the sidebar and
    /// stitching the unified conversation timeline.
    func switchAgent(
        from parentId: String,
        to kind: String,
        model: String? = nil,
        prompt: String = "",
        images: [InlineImage] = [],
        references: [MentionRef] = []
    ) async -> String? {
        let trimmedPrompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        var request = DaemonRequest(.switchAgent, sessionId: parentId)
        request.kind = kind
        request.model = model
        request.text = trimmedPrompt
        request.images = images.isEmpty ? nil : images
        request.references = references.isEmpty ? nil : references
        request.clientId = "mac-handoff-agent-\(UUID().uuidString)"
        do {
            let reply = try await client.request(request, timeout: 45)
            guard reply.type != "error", let id = reply.sessionId else {
                return Self.plainProblem(reply.error, or: "Couldn't switch providers.")
            }
            pendingProviderSwitch.removeValue(forKey: parentId)
            transferThreadUIState(from: parentId, to: id)
            for _ in 0..<40 where sessions.first(where: { $0.id == id }) == nil {
                try? await Task.sleep(for: .milliseconds(250))
            }
            await prefetchFirstPage(of: id)
            // Show the user's message immediately beneath the switch divider
            // while the newly launched provider boots and writes USER_INPUT.
            if !trimmedPrompt.isEmpty || !images.isEmpty {
                let loaded = messages[id] ?? []
                let afterDivider: ArraySlice<Message> = if let divIdx = loaded.lastIndex(where: { $0.notice == "handoff" }) {
                    loaded[(divIdx + 1)...]
                } else {
                    []
                }
                let pending = QueuedMessage(
                    words: trimmedPrompt,
                    images: images.count,
                    after: loaded.last?.id,
                    note: "Handing off context…"
                )
                if !afterDivider.contains(where: { pending.isCopy($0) }) {
                    enqueueOptimistic(pending, for: id)
                }
            }
            selection = .agent(id)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    /// Pull requests in a session's repository (or a launch folder) for `#`
    /// composer mentions.
    func listPRs(sessionId: String?, folder: String?, query: String) async -> [PullRequest] {
        var request = DaemonRequest(.listPRs, sessionId: sessionId)
        request.text = query
        if sessionId == nil, let folder {
            let home = NSHomeDirectory()
            if folder == home || folder.hasPrefix(home + "/") {
                request.path = String(folder.dropFirst(home.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            } else {
                return []
            }
        }
        guard let reply = try? await client.request(request, timeout: 12), reply.type != "error" else {
            return []
        }
        return reply.prs ?? []
    }

    /// Uploads a file attachment for either a live session or a pre-launch folder.
    func keepDraftFile(_ url: URL, for sessionId: String?, folder: String?) async -> Result<String, TerminalProblem> {
        if let sessionId {
            return await keepFile(url, for: sessionId)
        }
        guard let folder else {
            return .failure(TerminalProblem(message: "Choose a folder first."))
        }
        let home = NSHomeDirectory()
        guard folder == home || folder.hasPrefix(home + "/") else {
            return .failure(TerminalProblem(message: "Folder must be inside your home folder."))
        }
        let relative = String(folder.dropFirst(home.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let data = try? Data(contentsOf: url) else {
            return .failure(TerminalProblem(message: "\(url.lastPathComponent) couldn't be read."))
        }
        let base64 = data.base64EncodedString()
        let size = 96_000
        let parts = max(1, (base64.count + size - 1) / size)
        let id = "mac-" + UUID().uuidString.prefix(8)
        let bytes = Array(base64.utf8)
        for part in 0..<parts {
            let slice = bytes[min(part * size, bytes.count)..<min((part + 1) * size, bytes.count)]
            var request = DaemonRequest(.attachFile)
            request.path = relative
            request.file = FilePart(id: String(id), part: part, parts: parts, name: url.lastPathComponent,
                                    data: String(decoding: slice, as: UTF8.self))
            do {
                let reply = try await client.request(request, timeout: 60)
                if let attached = reply.attached {
                    if attached.done, let path = attached.path { return .success(path) }
                } else {
                    return .failure(TerminalProblem(message: Self.plainProblem(reply.error, or: "\(url.lastPathComponent) couldn't be sent.")))
                }
            } catch {
                return .failure(TerminalProblem(message: error.localizedDescription))
            }
        }
        return .failure(TerminalProblem(message: "\(url.lastPathComponent) didn't reach the daemon."))
    }
}
