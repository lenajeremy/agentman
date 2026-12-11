import AppKit
import SwiftUI

/// Side chat drawer hosted inside `TaskPanel` for `/btw` and highlighted
/// passage questions. Keeps quick explorations isolated from the parent
/// thread while carrying its budgeted context.
struct SideChatPanel: View {
    @Environment(AgentsStore.self) private var store
    let parent: Session
    let bringToMain: (ReplyQuote) -> Void
    @State private var composingNew = false
    @State private var question = ""
    @State private var targetKind: String = ""
    @State private var starting = false
    @State private var problem: String?
    @State private var inputFocused = false
    @State private var switcherOpen = false
    @State private var agentPickerOpen = false

    private var sideChats: [Session] { store.sideChats(for: parent.id) }

    private var active: Session? {
        if composingNew || store.startingSideChat[parent.id] != nil { return nil }
        if let chosen = store.activeSideChat[parent.id],
           let match = sideChats.first(where: { $0.id == chosen }) {
            return match
        }
        return sideChats.first
    }

    private var panelGround: Color {
        Look.site ? Color(light: 0xFCFBF9, dark: 0x0B0A09) : Palette.paper
    }

    private var canAsk: Bool {
        !starting && !question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Rectangle().fill(AskInk.hairline).frame(height: 1)
            if let launching = store.startingSideChat[parent.id] {
                startingState(launching)
            } else if let side = active {
                AgentThreadView(session: side, inPanel: true, isSideChat: true)
                    .equatable()
                    .id(side.id)
                    .environment(\.flatThread, true)
                    .onAppear { store.showInPanel(side.id) }
                    .onDisappear { store.hideFromPanel(side.id) }
            } else {
                newSideChatComposer
            }
        }
        .background(panelGround)
        .onAppear {
            if targetKind.isEmpty { targetKind = parent.kind }
            consumePendingDraft()
        }
        .onChange(of: store.pendingSideChatDraft[parent.id]) { _, _ in
            consumePendingDraft()
        }
        .onChange(of: store.activeSideChat[parent.id]) { _, newId in
            if newId != nil { composingNew = false }
        }
    }

    private func consumePendingDraft() {
        guard let pending = store.pendingSideChatDraft[parent.id], !pending.isEmpty else { return }
        composingNew = true
        inputFocused = true
    }

    private var header: some View {
        HStack(spacing: 6) {
            if sideChats.count > 1, let side = active {
                DropMenu(open: $switcherOpen, edge: .leading, width: 268) {
                    HStack(spacing: 5) {
                        AgentMark(kind: side.kind, size: 12)
                        Text(side.name)
                            .font(Fonts.sans(12.5, .medium))
                            .foregroundStyle(Palette.text)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .frame(maxWidth: 200, alignment: .leading)
                            .fixedSize(horizontal: true, vertical: false)
                        VectorIcon(glyph: .chevronDown, size: 10, lineWidth: 1.5)
                            .foregroundStyle(switcherOpen ? (Look.site ? Palette.prompt : Palette.text) : Palette.faint)
                            .rotationEffect(.degrees(switcherOpen ? 180 : 0))
                            .animation(.spring(response: 0.2, dampingFraction: 0.85), value: switcherOpen)
                    }
                    .padding(.horizontal, 7)
                    .frame(height: 24)
                    .background(switcherOpen && Look.site ? Palette.cream : AskInk.chip.opacity(0.65), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(switcherOpen && Look.site ? Palette.edge : AskInk.wellEdge))
                    .contentShape(Rectangle())
                } header: {
                    DropMenuHeader(eyebrow: "Side Chats", title: "\(sideChats.count) threads")
                } content: {
                    ForEach(sideChats) { item in
                        DropMenuRow(
                            title: item.name,
                            checked: item.id == side.id,
                            icon: { AgentMark(kind: item.kind, size: 14) }
                        ) {
                            composingNew = false
                            store.activeSideChat[parent.id] = item.id
                        }
                    }
                    DropMenuDivider()
                    DropMenuRow("New Side Chat", glyph: .newChat) { startBlankComposer() }
                }
                .fixedSize()
            } else if let side = active {
                HStack(spacing: 5) {
                    AgentMark(kind: side.kind, size: 12)
                    Text(side.name)
                        .font(Fonts.sans(12.5, .medium))
                        .foregroundStyle(Palette.text)
                        .lineLimit(1)
                }
            } else {
                HStack(spacing: 6) {
                    VectorIcon(glyph: .sideChat, size: 15.5, weight: .duotone)
                        .foregroundStyle(Look.site ? Palette.prompt : Palette.working)
                    Text("New side chat")
                        .font(Fonts.sans(12.5, .medium))
                        .foregroundStyle(Palette.text)
                }
            }

            if !composingNew, active != nil {
                PanelToolButton(glyph: .plus, help: "New side chat (/btw)") {
                    startBlankComposer()
                }
            } else if composingNew, !sideChats.isEmpty {
                Button("Back") {
                    composingNew = false
                    store.pendingSideChatDraft.removeValue(forKey: parent.id)
                }
                .buttonStyle(.plain)
                .font(Fonts.sans(11.5, .medium))
                .foregroundStyle(Palette.muted)
                .padding(.horizontal, 6)
                .frame(height: 24)
            }

            Spacer(minLength: 4)

            if let side = active {
                if let latest = latestAssistantReply(for: side.id) {
                    PanelToolButton(glyph: .reply, help: "Add this answer to the main thread composer") {
                        bringToMain(ReplyQuote(text: latest, label: "Side chat", raw: false))
                    }
                }
                PanelToolButton(glyph: .externalLink, help: "Open as a full thread") {
                    store.selection = .agent(side.id)
                }
                if AgentThreadView.endable(side) {
                    PanelToolButton(glyph: .close, help: "End this side chat") {
                        let id = side.id
                        Task {
                            _ = await store.end(id)
                            if store.activeSideChat[parent.id] == id {
                                store.activeSideChat[parent.id] = store.sideChats(for: parent.id).first(where: { $0.id != id })?.id
                            }
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 36)
        .background(panelGround)
    }

    private func startBlankComposer() {
        composingNew = true
        problem = nil
        if targetKind.isEmpty { targetKind = parent.kind }
        inputFocused = true
    }

    private func latestAssistantReply(for sessionId: String) -> String? {
        guard let messages = store.messages[sessionId] else { return nil }
        for message in messages.reversed() where message.role == .assistant && message.tool == nil {
            let trimmed = (message.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        return nil
    }

    private func startingState(_ question: String) -> some View {
        VStack(spacing: 12) {
            Loader(size: 14)
            Text("Starting side chat…")
                .font(Fonts.heading(14, classic: Fonts.sans(13.5, .medium)))
                .foregroundStyle(Palette.text)
            if !question.isEmpty, question != "Starting side chat…" {
                Text(question)
                    .font(TextStyle.caption)
                    .foregroundStyle(Palette.muted)
                    .lineLimit(3)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 280)
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var newSideChatComposer: some View {
        let quoted = store.pendingSideChatDraft[parent.id]
        return VStack(alignment: .leading, spacing: 14) {
            Spacer(minLength: 16)
            VStack(alignment: .leading, spacing: 5) {
                Text("Ask a quick side question")
                    .font(Fonts.heading(15, classic: Fonts.sans(14.5, .semibold)))
                    .foregroundStyle(Palette.text)
                Text("Carries context from “\(parent.name)” without adding to its history.")
                    .font(TextStyle.caption)
                    .foregroundStyle(Palette.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let quoted, !quoted.isEmpty {
                HStack(alignment: .top, spacing: 8) {
                    RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                        .fill(Look.site ? Palette.prompt : Palette.faint)
                        .frame(width: 3)
                    Text(quoted)
                        .font(Fonts.sans(12.5))
                        .foregroundStyle(Palette.textSecondary)
                        .lineLimit(4)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button {
                        store.pendingSideChatDraft.removeValue(forKey: parent.id)
                    } label: {
                        VectorIcon(glyph: .close, size: 10, lineWidth: 1.6)
                            .foregroundStyle(Palette.muted)
                            .frame(width: 16, height: 16)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Remove quote")
                }
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(AskInk.well, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(AskInk.wellEdge))
            }

            VStack(alignment: .leading, spacing: 8) {
                MessageField(
                    text: $question,
                    placeholder: "What do you want to check?",
                    fontSize: 13.5,
                    enabled: !starting,
                    maxLines: 6,
                    focused: $inputFocused,
                    autofocus: parent.question == nil && !(store.pendingSideChatDraft[parent.id] ?? "").isEmpty,
                    onSubmit: submitNewSideChat
                )
                .fixedSize(horizontal: false, vertical: true)
                .frame(minHeight: 34, alignment: .topLeading)
                .padding(.horizontal, 3)

                HStack(spacing: 8) {
                    DropMenu(open: $agentPickerOpen, edge: .leading, preferredVerticalEdge: .top, width: 224) {
                        HStack(spacing: 5) {
                            AgentMark(kind: effectiveKind, size: 12)
                            Text(AgentName.of(effectiveKind))
                                .font(Fonts.sans(12, .medium))
                                .foregroundStyle(Palette.textSecondary)
                            VectorIcon(glyph: .chevronDown, size: 9.5, lineWidth: 1.5)
                                .foregroundStyle(agentPickerOpen ? (Look.site ? Palette.prompt : Palette.text) : Palette.faint)
                                .rotationEffect(.degrees(agentPickerOpen ? 180 : 0))
                                .animation(.spring(response: 0.2, dampingFraction: 0.85), value: agentPickerOpen)
                        }
                        .padding(.horizontal, 10)
                        .frame(height: 26)
                        .background(agentPickerOpen && Look.site ? Palette.cream : AskInk.chip, in: Capsule())
                        .overlay {
                            if agentPickerOpen && Look.site {
                                Capsule().strokeBorder(Palette.edge.opacity(0.6), lineWidth: 1)
                            }
                        }
                        .contentShape(Capsule())
                    } header: {
                        DropMenuHeader(eyebrow: "Side Chat Agent", title: AgentName.of(effectiveKind)) {
                            AgentMark(kind: effectiveKind, size: 16)
                        }
                    } content: {
                        ForEach(NewAgentView.kinds, id: \.self) { option in
                            DropMenuRow(
                                title: AgentName.of(option),
                                checked: option == effectiveKind,
                                icon: { AgentMark(kind: option, size: 14) }
                            ) {
                                targetKind = option
                            }
                        }
                    }
                    .fixedSize()

                    Spacer()

                    Button(action: submitNewSideChat) {
                        Group {
                            if starting {
                                ProgressView().controlSize(.small)
                            } else {
                                VectorIcon(glyph: .arrowUp, size: 15, weight: .bold)
                                    .foregroundStyle(canAsk ? Color.white : Palette.muted)
                            }
                        }
                        .frame(width: 28, height: 28)
                        .look {
                            $0.background {
                                Circle().hardShadowFill(
                                    canAsk ? Palette.flood : Palette.fillStrong,
                                    shadow: Palette.edge,
                                    depth: canAsk ? 2 : 0
                                )
                            }
                            .overlay(Circle().strokeBorder(canAsk ? Palette.edge : .clear, lineWidth: Palette.edgeWidth))
                        } classic: {
                            $0.background(canAsk ? Palette.working : Palette.fillStrong, in: Circle())
                        }
                    }
                    .buttonStyle(.plain)
                    .disabled(!canAsk)
                    .help("Ask in side chat (Return)")
                }
            }
            .padding(10)
            .edged(14, fill: Palette.surface, depth: 3)
            .classicShadow(color: .black.opacity(0.05), radius: 10, y: 3)

            if let problem {
                Text(problem)
                    .font(TextStyle.caption)
                    .foregroundStyle(Palette.errorText)
            }
            Spacer(minLength: 24)
        }
        .padding(.horizontal, 18)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var effectiveKind: String {
        let candidate = targetKind.isEmpty ? parent.kind : targetKind
        return NewAgentView.kinds.contains(candidate) ? candidate : (NewAgentView.kinds.first ?? "claude")
    }

    private func submitNewSideChat() {
        let trimmed = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !starting else { return }
        let quoted = store.pendingSideChatDraft[parent.id]
        let combined: String
        if let quoted, !quoted.isEmpty {
            let lines = quoted.split(separator: "\n", omittingEmptySubsequences: false).map { "> \($0)" }.joined(separator: "\n")
            combined = "\(lines)\n\n\(trimmed)"
        } else {
            combined = trimmed
        }
        starting = true
        problem = nil
        let chosenKind = effectiveKind
        Task {
            let result = await store.startSideChat(from: parent.id, question: combined, kind: chosenKind)
            starting = false
            switch result {
            case .success:
                question = ""
                store.pendingSideChatDraft.removeValue(forKey: parent.id)
                composingNew = false
            case .failure(let err):
                problem = err.message
            }
        }
    }
}

/// Compact 26×26 icon button styled identically to `ChromeButton` across both
/// the New (cream + warm ink edge) and Classic (subtle fill) themes.
struct PanelToolButton: View {
    let glyph: VectorGlyph
    let help: String
    var active = false
    var size: CGFloat = 15
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VectorIcon(glyph: glyph, size: size, weight: active ? .duotone : .bold)
                .foregroundStyle(active ? (Look.site ? Palette.prompt : Palette.working) : (hovering ? Palette.text : Palette.textSecondary))
                .frame(width: 26, height: 26)
                .background {
                    if !Look.site {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(active || hovering ? Palette.fill.opacity(0.65) : .clear)
                    } else if active || hovering {
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(active ? Palette.cream : Palette.surface)
                            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .strokeBorder(Palette.edge, lineWidth: 1.2))
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
        .onHover { hovering = $0 }
    }
}
