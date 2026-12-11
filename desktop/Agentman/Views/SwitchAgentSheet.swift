import SwiftUI

/// Cross-provider mid-thread handoff sheet: continue an active session on
/// another agent CLI (e.g. Claude -> Codex) with budgeted transcript context.
struct SwitchAgentSheet: View {
    @Environment(AgentsStore.self) private var store
    let session: Session
    let close: () -> Void

    @State private var targetKind: String
    @State private var instruction = ""
    @State private var switching = false
    @State private var problem: String?
    @FocusState private var instructionFocused: Bool

    init(session: Session, close: @escaping () -> Void) {
        self.session = session
        self.close = close
        let defaultTarget = NewAgentView.kinds.first { $0 != session.kind } ?? session.kind
        _targetKind = State(initialValue: defaultTarget)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                HStack(spacing: 6) {
                    AgentMark(kind: session.kind, size: 17)
                    VectorIcon(glyph: .arrowRight, size: 12.5)
                        .foregroundStyle(Palette.faint)
                    AgentMark(kind: targetKind, size: 17)
                }
                .padding(.horizontal, 9)
                .frame(height: 32)
                .background(AskInk.well, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(AskInk.wellEdge))

                VStack(alignment: .leading, spacing: 2) {
                    Text("Switch agent")
                        .font(TextStyle.title)
                        .foregroundStyle(Palette.text)
                    Text("Hand off “\(session.name)” in the same workspace with carried context.")
                        .font(TextStyle.caption)
                        .foregroundStyle(Palette.muted)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("Continue with")
                    .eyebrow(Palette.muted, classic: TextStyle.captionMedium)
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                    ForEach(NewAgentView.kinds, id: \.self) { kind in
                        agentOption(kind)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Next instruction (optional)")
                    .eyebrow(Palette.muted, classic: TextStyle.captionMedium)
                TextField("Leave blank to transfer context and wait, or say what to do next", text: $instruction, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(TextStyle.body)
                    .foregroundStyle(Palette.text)
                    .lineLimit(2...4)
                    .focused($instructionFocused)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(Palette.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Palette.edge, lineWidth: Palette.edgeWidth))
            }

            Text("Transfers the original goal, recent conversation turns, and current git branch and working tree changes automatically.")
                .font(TextStyle.caption)
                .foregroundStyle(Palette.muted)
                .fixedSize(horizontal: false, vertical: true)

            if let problem {
                Text(problem)
                    .font(TextStyle.caption)
                    .foregroundStyle(Palette.errorText)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 8) {
                if switching {
                    Loader(size: 11)
                    Text("Starting \(AgentName.of(targetKind))…")
                        .font(TextStyle.caption)
                        .foregroundStyle(Palette.muted)
                }
                Spacer()
                Button("Cancel", action: close)
                    .buttonStyle(.brandSecondary)
                    .keyboardShortcut(.cancelAction)
                    .disabled(switching)
                Button("Switch to \(AgentName.of(targetKind))") {
                    submit()
                }
                .buttonStyle(.brand)
                .keyboardShortcut(.defaultAction)
                .disabled(switching)
            }
            .controlSize(.large)
        }
        .padding(22)
        .frame(width: 480)
        .background(Palette.paper)
        .onAppear { instructionFocused = true }
    }

    private func agentOption(_ kind: String) -> some View {
        let selected = targetKind == kind
        let current = session.kind == kind
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        return Button {
            targetKind = kind
        } label: {
            HStack(spacing: 8) {
                AgentMark(kind: kind, size: 15)
                Text(AgentName.of(kind))
                    .font(Fonts.sans(13, selected ? .semibold : .regular))
                    .foregroundStyle(Palette.text)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if current {
                    Text("now")
                        .font(Fonts.mono(10))
                        .foregroundStyle(Palette.faint)
                } else if selected {
                    VectorIcon(glyph: .check, size: 12, lineWidth: 1.8)
                        .foregroundStyle(Look.site ? Palette.prompt : Palette.working)
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 34)
            .background {
                if Look.site {
                    shape.hardShadowFill(
                        selected ? Palette.cream : Palette.surface,
                        shadow: selected ? Palette.edge : .clear,
                        depth: selected ? 2 : 0
                    )
                } else {
                    shape.fill(selected ? Palette.workingWash : Palette.surface)
                }
            }
            .overlay {
                if Look.site {
                    shape.strokeBorder(selected ? Palette.edge : AskInk.wellEdge, lineWidth: selected ? 1.5 : 1)
                } else {
                    shape.strokeBorder(selected ? Palette.working.opacity(0.65) : Palette.line, lineWidth: selected ? 1.5 : 1)
                }
            }
            .padding(.bottom, Look.site ? 2 : 0)
            .contentShape(shape)
        }
        .buttonStyle(.plain)
    }

    private func submit() {
        guard !switching else { return }
        switching = true
        problem = nil
        let target = targetKind
        let prompt = instruction
        Task {
            if let error = await store.switchAgent(from: session.id, to: target, prompt: prompt) {
                problem = error
                switching = false
            } else {
                switching = false
                close()
            }
        }
    }
}
