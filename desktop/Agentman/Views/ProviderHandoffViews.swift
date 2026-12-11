import SwiftUI

/// Inline timeline divider marking where an in-place cross-provider handoff
/// switched the active agent inside a single canonical thread.
struct HandoffTimelineDivider: View {
    let text: String
    let handoff: HandoffNotice?

    var body: some View {
        HStack(spacing: 10) {
            hairline
            HStack(spacing: 6) {
                if let handoff {
                    AgentMark(kind: handoff.fromKind, size: 12)
                    VectorIcon(glyph: .arrowRight, size: 10, lineWidth: 1.6)
                        .foregroundStyle(Palette.faint)
                    AgentMark(kind: handoff.toKind, size: 12)
                } else {
                    VectorIcon(glyph: .handoff, size: 12)
                        .foregroundStyle(Palette.muted)
                }
                Text(text)
                    .font(Fonts.sans(11.5, .medium))
                    .foregroundStyle(Palette.textSecondary)
                    .lineLimit(1)
                if handoff?.mode == "delta" {
                    Text("· delta")
                        .font(Fonts.mono(10.5))
                        .foregroundStyle(Palette.faint)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 4)
            .background(
                Look.site ? Palette.surface : Palette.toolCard,
                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Look.site ? Palette.edge.opacity(0.28) : Palette.toolCardEdge, lineWidth: 1)
            )
            .fixedSize(horizontal: true, vertical: false)
            .layoutPriority(1)
            hairline
        }
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(text)
    }

    private var hairline: some View {
        Rectangle()
            .fill(Palette.line)
            .frame(height: 1)
            .frame(maxWidth: .infinity)
    }
}

/// Discreet chip above a handoff user message allowing inspection of the
/// carried or delta context delivered to the new provider.
struct SentHandoffChip: View {
    let handoff: SentHandoffContext
    @State private var open = false

    var body: some View {
        Button {
            open.toggle()
        } label: {
            HStack(spacing: 5) {
                VectorIcon(glyph: .handoff, size: 11.5)
                    .foregroundStyle(Palette.muted)
                Text(handoff.label)
                    .font(Fonts.sans(11.5, .medium))
                    .foregroundStyle(Palette.muted)
                    .lineLimit(1)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(Palette.toolCard, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(Palette.toolCardEdge, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .help("Inspect carried handoff context")
        .popover(isPresented: $open, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    if !handoff.fromKind.isEmpty {
                        AgentMark(kind: handoff.fromKind, size: 12)
                        VectorIcon(glyph: .arrowRight, size: 10, lineWidth: 1.5)
                            .foregroundStyle(Palette.faint)
                    }
                    if !handoff.toKind.isEmpty {
                        AgentMark(kind: handoff.toKind, size: 12)
                    }
                    Text(handoff.label)
                        .font(Fonts.sans(13, .semibold))
                        .foregroundStyle(Palette.text)
                    Spacer(minLength: 8)
                    Text(modeBadge)
                        .font(Fonts.mono(10.5))
                        .foregroundStyle(Palette.faint)
                }
                Divider()
                ScrollView {
                    Text(handoff.body)
                        .font(Fonts.mono(11.5))
                        .foregroundStyle(Palette.text)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 280)
            }
            .padding(12)
            .frame(width: 440)
        }
    }

    private var modeBadge: String {
        switch handoff.mode {
        case "delta": "delta"
        case "side": "side chat"
        case "fork": "fork"
        default: "full"
        }
    }
}

/// Inline composer banner shown while another provider is staged for lazy
/// in-place handoff on the next message send.
struct StagedProviderBanner: View {
    let currentKind: String
    let target: PendingProviderSwitch
    let cancel: () -> Void

    private var accent: Color { Look.site ? Palette.prompt : Palette.working }

    var body: some View {
        HStack(spacing: 7) {
            HStack(spacing: 4) {
                AgentMark(kind: currentKind, size: 12)
                VectorIcon(glyph: .arrowRight, size: 10, lineWidth: 1.6)
                    .foregroundStyle(accent.opacity(0.8))
                AgentMark(kind: target.kind, size: 13)
            }
            Text(headline)
                .font(Fonts.sans(12, .medium))
                .foregroundStyle(Palette.text)
                .lineLimit(1)
            Text("· Context carries over")
                .font(Fonts.sans(11.5))
                .foregroundStyle(Palette.muted)
                .lineLimit(1)
            Spacer(minLength: 6)
            Button(action: cancel) {
                VectorIcon(glyph: .close, size: 11, lineWidth: 1.8)
                    .foregroundStyle(Palette.muted)
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Cancel provider switch")
        }
        .padding(.horizontal, 9)
        .frame(height: 28)
        .background(
            Look.site ? Palette.cream : Palette.workingWash,
            in: RoundedRectangle(cornerRadius: 9, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(Look.site ? Palette.edge.opacity(0.35) : Palette.working.opacity(0.3), lineWidth: 1)
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel(headline)
    }

    private var headline: String {
        if let model = target.model, !model.isEmpty {
            return "Next message continues on \(AgentName.of(target.kind)) · \(SessionLabels.model(model))"
        }
        return "Next message continues on \(AgentName.of(target.kind))"
    }
}

/// Unified inline provider + model menu in the thread composer:
/// switches models within the current provider immediately, or stages another
/// provider for lazy in-place handoff on the next message send.
struct ProviderModelMenu: View {
    let session: Session
    let enabled: Bool
    let staged: PendingProviderSwitch?
    let allowProviderSwitch: Bool
    let selectModel: (String) -> Void
    let stageProvider: (String?) -> Void

    private var models: [String] {
        session.modelScope == nil ? [] : (session.models ?? [])
    }

    private var effectiveKind: String {
        staged?.kind ?? session.kind
    }

    private var effectiveTitle: String {
        if let staged {
            if let model = staged.model, !model.isEmpty {
                return "\(AgentName.of(staged.kind)) · \(SessionLabels.model(model))"
            }
            return AgentName.of(staged.kind)
        }
        return session.model.map(SessionLabels.model) ?? AgentName.of(session.kind)
    }

    private var accent: Color { Look.site ? Palette.prompt : Palette.working }

    var body: some View {
        Menu {
            Section(AgentName.of(session.kind)) {
                if !models.isEmpty {
                    ForEach(models, id: \.self) { value in
                        Button {
                            stageProvider(nil)
                            if value != session.model { selectModel(value) }
                        } label: {
                            if staged == nil && value == session.model {
                                Label(SessionLabels.model(value), systemImage: "checkmark")
                            } else {
                                Text(SessionLabels.model(value))
                            }
                        }
                    }
                } else {
                    Button {
                        stageProvider(nil)
                    } label: {
                        if staged == nil {
                            Label(AgentName.of(session.kind), systemImage: "checkmark")
                        } else {
                            Text(AgentName.of(session.kind))
                        }
                    }
                }
            }
            if allowProviderSwitch {
                Divider()
                Section("Switch provider in thread") {
                    ForEach(NewAgentView.kinds.filter { $0 != session.kind }, id: \.self) { kind in
                        Button {
                            stageProvider(kind)
                        } label: {
                            if staged?.kind == kind {
                                Label(AgentName.of(kind), systemImage: "checkmark")
                            } else {
                                Text(AgentName.of(kind))
                            }
                        }
                    }
                }
            }
        } label: {
            HStack(spacing: 5) {
                AgentMark(kind: effectiveKind, size: 13.5)
                Text(effectiveTitle)
                    .lineLimit(1)
                VectorIcon(glyph: .chevronDown, size: 10, lineWidth: 1.5)
                    .foregroundStyle(staged != nil ? accent : Palette.faint)
            }
            .font(TextStyle.caption)
            .foregroundStyle(staged != nil ? Palette.text : Palette.textSecondary)
            .padding(.horizontal, staged != nil ? 8 : 6)
            .frame(height: 26)
            .background {
                if staged != nil {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Look.site ? Palette.cream : Palette.workingWash)
                }
            }
            .overlay {
                if staged != nil {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(Look.site ? Palette.edge.opacity(0.45) : Palette.working.opacity(0.4), lineWidth: 1)
                }
            }
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(!enabled)
        .help(staged != nil
              ? "Next message will switch to \(AgentName.of(effectiveKind)) in place"
              : "Switch model or continue this thread on another provider")
    }
}
