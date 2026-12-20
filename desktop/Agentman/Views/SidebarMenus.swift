import SwiftUI

/// A project's right-click menu, the same on its name in the sidebar and on
/// its tile in the rail: a task there, its name and picture, its space, its
/// notifications, hiding it, and taking it off.
@MainActor
struct ProjectMenu {
    static let width: CGFloat = 262
    let group: ProjectGroup
    let store: AgentsStore
    /// Its name, typed where it shows.
    let rename: () -> Void
    /// Taking it off while it holds paused sessions, which go with it: the
    /// caller asks first (`removeProjectDialog`).
    let confirmRemove: (ProjectGroup) -> Void

    var header: some View {
        DropMenuHeader(
            eyebrow: "Project",
            title: group.name,
            subtitle: (group.folder as NSString).abbreviatingWithTildeInPath
        ) {
            ProjectTile(group: group, size: 22)
        } trailing: {
            MenuHeaderPill(text: Self.tasks(group))
        }
    }

    @ViewBuilder var content: some View {
        let prefs = ProjectPrefs.shared
        DropMenuRow("New Task in \(group.name)", glyph: .newChat) { store.newAgent(in: group.folder) }
        DropMenuSection("Appearance")
        DropMenuRow("Rename…", glyph: .annotatePen) { rename() }
        DropMenuRow("Choose Picture…", glyph: .image) { prefs.choosePicture(for: group.id) }
        if prefs.icons[group.id] != nil {
            DropMenuRow("Remove Picture", glyph: .trash, role: .destructive) { prefs.removePicture(of: group.id) }
        }
        if !prefs.spaces.isEmpty {
            DropMenuSection("Space")
            ForEach(prefs.spaces) { space in
                DropMenuRow(title: space.name, checked: prefs.spaceOf[group.id] == space.id, icon: {
                    SpaceMark(space: space, size: 13)
                }) { prefs.move(group.id, to: space.id) }
            }
            DropMenuRow("No Space", symbol: "circle.dashed", checked: prefs.spaceOf[group.id] == nil) { prefs.move(group.id, to: "") }
        }
        DropMenuSection("Visibility")
        DropMenuToggle(
            title: "Folder notifications",
            glyph: .bell,
            isOn: Binding(
                get: { !NotificationPolicy.isMuted(group.folder) },
                set: { on in NotificationPolicy.setMuted(group.folder, !on) }
            )
        )
        if prefs.hidden.contains(group.id) {
            DropMenuRow("Show Project", glyph: .eye) { withAnimation(.easeOut(duration: 0.15)) { prefs.setHidden(group.id, false) } }
        } else {
            DropMenuRow("Hide Project", glyph: .eyeOff) { withAnimation(.easeOut(duration: 0.15)) { prefs.setHidden(group.id, true) } }
        }
        // Saved until it is removed. Not with an agent running in it, which
        // would keep it there.
        if store.library?.projects.contains(where: { $0.id == group.id }) == true, group.sessions.allSatisfy(\.isPaused) {
            DropMenuRow("Remove from Sidebar", glyph: .trash, role: .destructive) {
                if group.sessions.isEmpty { Task { await store.removeProject(group.id) } } else { confirmRemove(group) }
            }
        }
    }

    static func tasks(_ group: ProjectGroup) -> String {
        group.sessions.isEmpty ? "No tasks" : group.sessions.count == 1 ? "1 task" : "\(group.sessions.count) tasks"
    }
}

/// An agent's right-click menu, the same on its row in the sidebar and in
/// the rail's list beside a project: its thread, where it is kept, and its
/// notifications.
@MainActor
struct AgentMenu {
    static let width: CGFloat = 268
    let session: Session
    let store: AgentsStore
    /// Its name, typed where it shows.
    let rename: () -> Void

    var header: some View {
        DropMenuHeader(
            eyebrow: AgentName.of(session.kind),
            title: session.name
        ) {
            AgentMark(kind: session.kind, size: 17)
        } trailing: {
            if session.isPaused { MenuHeaderPill(text: "Paused") } else { MenuHeaderPill.status(session.state) }
        }
    }

    @ViewBuilder var content: some View {
        DropMenuSection("Thread")
        if store.revivable(session) {
            DropMenuRow("Resume", glyph: .history) {
                Task {
                    store.selection = .agent(session.id)
                    store.actionError[session.id] = await store.resume(session.id)
                }
            }
        }
        DropMenuRow("Rename…", glyph: .annotatePen) { rename() }
        if let own = session.originalName {
            DropMenuRow("Reset name", glyph: .undo, subtitle: "“\(own)”") {
                Task { await store.rename(session.id, to: "") }
            }
        }
        DropMenuRow("Fork Thread", glyph: .gitFork) {
            Task { _ = await store.forkSession(session.id) }
        }
        DropMenuSubmenu(title: "Switch Provider", glyph: .handoff, width: 224) {
            DropMenuSection("Continue thread on")
            ForEach(NewAgentView.kinds.filter { $0 != session.kind }, id: \.self) { kind in
                DropMenuRow(title: AgentName.of(kind), icon: { AgentMark(kind: kind, size: 14) }) {
                    store.selection = .agent(session.id)
                    store.stageProviderSwitch(for: session.id, to: kind)
                }
            }
        }
        DropMenuSection("Organize")
        // One that closed is in neither list until it is resumed.
        if store.sidebarSessions.contains(where: { $0.id == session.id }) {
            if store.isPinned(session.id) {
                DropMenuRow("Unpin", glyph: .pin) { store.unpin(session.id) }
            } else {
                DropMenuRow("Pin", glyph: .pin) { store.pin(session.id) }
            }
            if store.isArchived(session) {
                DropMenuRow("Unarchive", glyph: .stash) { store.unarchive(session.id) }
            } else {
                DropMenuRow("Archive", glyph: .stash) { store.archive(session.id) }
            }
        }
        // Agentman speaks for the agents while it is on; this one can speak
        // for itself as well.
        if store.manager.on, session.state != .ended {
            DropMenuToggle(
                title: "Notify about this agent",
                glyph: .bell,
                isOn: Binding(
                    get: { session.alerts == true },
                    set: { on in Task { await store.setAlerts(session.id, on) } }
                )
            )
        }
        DropMenuToggle(
            title: "Folder notifications",
            glyph: .bell,
            isOn: Binding(
                get: { !NotificationPolicy.isMuted(session.cwd) },
                set: { on in NotificationPolicy.setMuted(session.cwd, !on) }
            )
        )
        if session.isPaused {
            DropMenuDivider()
            DropMenuRow("Close Session", glyph: .xCircle) { Task { store.actionError[session.id] = await store.end(session.id) } }
        }
        if AgentThreadView.endable(session) {
            DropMenuDivider()
            DropMenuRow("End Session…", glyph: .xCircle, role: .destructive) { store.confirmEnd = session.id }
        }
    }
}

extension View {
    /// Asks before a project is taken off the sidebar with paused sessions
    /// in it, which go with it.
    func removeProjectDialog(_ removing: Binding<ProjectGroup?>, store: AgentsStore) -> some View {
        confirmationDialog(
            removing.wrappedValue.map { "Remove \($0.name) from the sidebar?" } ?? "",
            isPresented: Binding(get: { removing.wrappedValue != nil }, set: { if !$0 { removing.wrappedValue = nil } })
        ) {
            Button("Remove", role: .destructive) {
                if let id = removing.wrappedValue?.id { Task { await store.removeProject(id) } }
                removing.wrappedValue = nil
            }
            Button("Cancel", role: .cancel) { removing.wrappedValue = nil }
        } message: {
            Text("Its paused sessions go with it. Their conversations and the folder stay on your Mac, and the project comes back when you start a task there.")
        }
    }
}
