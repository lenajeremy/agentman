import AppKit
import SwiftUI

/// The first run, over the whole window: a welcome, the agents found on
/// this Mac, setting up (am setup's own steps, said in three rows), a first
/// task, and staying in the loop. Words and the one thing to do on the
/// left; on the right, a panel that shows what the words say. Shown again
/// from Settings, it sets nothing up that is already right.
struct OnboardingView: View {
    @Environment(AgentsStore.self) private var store

    private var onboarding: Onboarding { store.onboarding }

    var body: some View {
        GeometryReader { geometry in
            let left = min(max(geometry.size.width * 0.42, 420), 560)
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 0) {
                    // The window's buttons sit here.
                    Color.clear.frame(height: 52)
                    page
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
                .padding(.horizontal, 56)
                .padding(.bottom, 32)
                .frame(width: left)
                OnboardingArt(page: onboarding.page)
                    .padding(.vertical, 20)
                    .padding(.trailing, 20)
            }
        }
        .background(Palette.paper)
        .ignoresSafeArea()
        .task {
            await store.setup.lookAtShell()
            onboarding.lookForAgents(path: store.setup.shellTools?.path ?? [])
        }
        .animation(.easeOut(duration: 0.2), value: onboarding.page)
    }

    @ViewBuilder private var page: some View {
        switch onboarding.page {
        case .welcome: WelcomePage()
        case .agents: AgentsPage()
        case .setup: SetupPage()
        case .firstTask: FirstTaskPage()
        case .loop: LoopPage()
        }
    }
}

// MARK: - Pages

private struct WelcomePage: View {
    @Environment(AgentsStore.self) private var store
    @Bindable private var theme = ThemeChoice.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Spacer(minLength: 24)
            Text("Agentman for Mac")
                .eyebrow(Palette.muted, classic: Fonts.sans(13, .medium))
                .padding(.bottom, 16)
            OnboardingHeadline(text: "All your coding agents.")
            Text("One calm place.")
                .font(OnboardingHeadline.font)
                .tracking(OnboardingHeadline.tracking)
                .foregroundStyle(Look.site ? Palette.flood : Palette.faint)
                .padding(.bottom, 20)
            OnboardingBody(text: "Agentman monitors Claude Code, Codex, and your other agents while they work, alerts you when one needs input, and lets you reply from your Mac or phone.")
                .padding(.bottom, 32)
            HStack(spacing: 18) {
                OnboardingButton(title: "Get started", symbol: "arrow.right") { store.onboarding.next() }
                    .keyboardShortcut(.defaultAction)
                Text("About a minute. Nothing to configure.")
                    .font(Fonts.sans(13.5))
                    .foregroundStyle(Palette.muted)
            }
            Spacer(minLength: 24)
            if store.setup.welcomed || !store.sessions.isEmpty {
                Label("Already using Agentman? Your existing agents and settings carry over automatically.", systemImage: "checkmark")
                    .font(Fonts.sans(13))
                    .foregroundStyle(Palette.muted)
                    .padding(.bottom, 16)
            }
            HStack(spacing: 12) {
                Text("Theme").font(Fonts.sans(13)).foregroundStyle(Palette.muted)
                Picker("Theme", selection: $theme.theme) {
                    Text("Classic").tag(AppTheme.classic)
                    Text("New").tag(AppTheme.site)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                Text("You can change this anytime in Settings")
                    .font(Fonts.sans(12.5))
                    .foregroundStyle(Palette.faint)
            }
        }
    }
}

private struct AgentsPage: View {
    @Environment(AgentsStore.self) private var store

    private var onboarding: Onboarding { store.onboarding }
    /// Set up already and nothing wrong: a replay only walks on.
    private var alreadyFine: Bool { onboarding.replaying && store.setup.reasons.isEmpty }

    var body: some View {
        let found = onboarding.found
        VStack(alignment: .leading, spacing: 0) {
            OnboardingSteps(current: 1).padding(.bottom, 40)
            if !onboarding.looked {
                OnboardingHeadline(text: "Scanning for installed agents…")
            } else if found.isEmpty {
                OnboardingHeadline(text: "No agents found yet.").padding(.bottom, 14)
                OnboardingBody(text: "Works with Claude Code, Codex, Cursor, OpenCode, Kiro, Antigravity, and Muse. New agents appear automatically once installed.")
            } else {
                OnboardingHeadline(text: found.count == 1 ? "We found 1 agent on this Mac." : "We found \(found.count) agents on this Mac.")
                    .padding(.bottom, 14)
                OnboardingBody(text: "Agentman connects to them so it can see when they're working, waiting for you, or done. How they run doesn't change.")
                    .padding(.bottom, 24)
                OnboardingCard {
                    ForEach(Array(found.enumerated()), id: \.element) { index, kind in
                        if index > 0 { Rectangle().fill(Palette.line).frame(height: 1) }
                        HStack(spacing: 12) {
                            AgentMark(kind: kind, size: 18)
                                .frame(width: 32, height: 32)
                                .background(Palette.fill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(AgentName.of(kind)).font(Fonts.sans(14.5, .semibold)).foregroundStyle(Palette.text)
                                Text("On this Mac").font(Fonts.sans(12.5)).foregroundStyle(Palette.muted)
                            }
                            Spacer()
                            Image(systemName: "checkmark.circle.fill").font(.system(size: 16)).foregroundStyle(Palette.ok)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, found.count > 4 ? 7 : 11)
                    }
                }
                if !onboarding.missing.isEmpty {
                    Text("Works with \(Self.list(onboarding.missing.map(AgentName.of))) too, once they're installed.")
                        .font(Fonts.sans(13))
                        .foregroundStyle(Palette.muted)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 14)
                }
            }
            Spacer(minLength: 24)
            HStack {
                OnboardingLink(title: "Back", symbol: "chevron.left") { onboarding.back() }
                Spacer()
                OnboardingButton(title: buttonTitle(found.count), shortcut: "⌘↩", enabled: onboarding.looked) { connect() }
                    .keyboardShortcut(.return, modifiers: .command)
            }
        }
    }

    private func buttonTitle(_ found: Int) -> String {
        if alreadyFine { return "Continue" }
        if found == 0 { return "Set up anyway" }
        return found == 1 ? "Connect 1 agent" : "Connect \(found) agents"
    }

    /// Sets up, unless a replay finds it already right; on to the steps.
    private func connect() {
        if !alreadyFine, !store.setup.running {
            Task { await store.setup.run() }
        }
        onboarding.next()
    }

    /// "A, B and C".
    static func list(_ names: [String]) -> String {
        guard names.count > 1 else { return names.first ?? "" }
        return names.dropLast().joined(separator: ", ") + " and " + (names.last ?? "")
    }
}

private struct SetupPage: View {
    @Environment(AgentsStore.self) private var store
    @State private var details = false

    private var setup: DaemonSetup { store.setup }
    private var alreadyFine: Bool { store.onboarding.replaying && setup.reasons.isEmpty && setup.phase == .ready }

    var body: some View {
        let progress = SetupProgress(steps: setup.steps, running: setup.running, alreadyFine: alreadyFine, phase: setup.phase,
                                     known: store.onboarding.found)
        VStack(alignment: .leading, spacing: 0) {
            OnboardingSteps(current: 2).padding(.bottom, 40)
            OnboardingHeadline(text: progress.headline).padding(.bottom, 14)
            OnboardingBody(text: progress.subtitle).padding(.bottom, 28)
            VStack(alignment: .leading, spacing: 18) {
                ForEach(progress.rows) { row in
                    OnboardingCheckRow(row: row)
                }
            }
            if case .failed(let failure) = setup.phase {
                FailureNote(failure: failure).padding(.top, 20)
            }
            Spacer(minLength: 24)
            HStack {
                Button { details = true } label: {
                    (Text("Want details? ").foregroundStyle(Palette.muted) + Text("See what setup changes").underline().foregroundStyle(Palette.textSecondary))
                        .font(Fonts.sans(13))
                }
                .buttonStyle(.plain)
                .popover(isPresented: $details, arrowEdge: .top) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("What setup changes").font(TextStyle.bodyMedium).foregroundStyle(Palette.text)
                        SetupSteps(setup: setup)
                    }
                    .padding(16)
                    .frame(width: 420)
                }
                Spacer()
                if case .failed = setup.phase {
                    OnboardingLink(title: "Continue anyway", symbol: nil) { store.onboarding.next() }
                    OnboardingButton(title: "Try again", symbol: "arrow.clockwise") { Task { await setup.run() } }
                } else {
                    OnboardingButton(title: "Continue", enabled: progress.done) { store.onboarding.next() }
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
    }
}

/// am setup's steps, said as three rows a person cares about: the helper
/// in the background, the agents connected, starting with the Mac.
struct SetupProgress {
    enum State: Equatable { case pending, running, done, failed }

    struct Row: Identifiable, Equatable {
        let id: String
        var title: String
        var detail: String
        var state: State
    }

    let steps: [SetupLine]
    let running: Bool
    let alreadyFine: Bool
    let phase: DaemonSetup.Phase
    /// The agents found on this Mac: connected already, on a replay.
    var known: [String] = []

    private var said: [String: SetupLine] { Dictionary(steps.map { ($0.step, $0) }, uniquingKeysWith: { _, last in last }) }
    /// The step am setup is on.
    private var current: String? { running ? SetupStepName.order.first { said[$0] == nil } : nil }

    var done: Bool {
        if alreadyFine { return true }
        if case .finished = phase { return true }
        return false
    }

    var failed: Bool {
        if case .failed = phase { return true }
        return false
    }

    var headline: String {
        if done { return "Your agents are connected." }
        if failed { return "Setup didn't finish." }
        return "Connecting your agents…"
    }

    var subtitle: String {
        if done { return "Agentman keeps watching in the background, even with this window closed." }
        if failed { return "Completed steps were saved. Review the error below and try again." }
        return "A few seconds. Anything already running keeps running."
    }

    func state(_ names: [String]) -> State {
        if alreadyFine { return .done }
        if names.contains(where: { said[$0]?.didFail == true }) { return .failed }
        if names.allSatisfy({ said[$0] != nil }) { return .done }
        if let current, names.contains(current) { return .running }
        return .pending
    }

    /// The agents the hooks step connected, and those it couldn't.
    var connected: [String] {
        if alreadyFine, said["hooks"] == nil { return known }
        return (said["hooks"]?.agents ?? []).filter { $0.status != "failed" && $0.status != "skipped" }.map(\.agent)
    }
    var notConnected: [SetupLine.AgentChange] { (said["hooks"]?.agents ?? []).filter { $0.status == "failed" } }

    var rows: [Row] {
        let agents = state(["hooks", "tools"])
        let names = connected.map(AgentName.of)
        var agentTitle = "Connecting your agents"
        var agentDetail = "Almost there."
        if agents == .done || agents == .failed {
            agentTitle = names.isEmpty ? "Your agents connect as they're installed"
                : names.count == 1 ? "\(names[0]) is connected"
                : names.count > 3 ? "\(names[0]), \(names[1]) and \(names.count - 2) more are connected"
                : "\(AgentsPage.list(names)) are connected"
            agentDetail = "They'll show up the moment they start working."
        }
        if let first = notConnected.first {
            agentDetail = "Couldn't connect \(AgentName.of(first.agent)): \(DaemonSetup.plain(first.error ?? "unknown error"))"
        }
        return [
            Row(id: "background", title: "Runs quietly in the background",
                detail: "Continues monitoring agents when this window is closed.", state: state(["config", "binary"])),
            Row(id: "agents", title: agentTitle, detail: agentDetail, state: agents),
            // macOS posts its own "Background Items Added" notice for this
            // step: said here first, so it is no surprise.
            Row(id: "login", title: "Starts at login",
                detail: "Monitors your agents when you log in. macOS shows a “Background Items Added” notice for this.",
                state: state(["service", "daemon"])),
        ]
    }
}

private struct FirstTaskPage: View {
    @Environment(AgentsStore.self) private var store
    @State private var folder: String?
    @State private var kind: String?
    @State private var words = ""
    @State private var focused = true
    @State private var starting = false
    @State private var problem: String?

    private static let suggestions = ["Explain how this project is laid out", "Review my last commit", "Tidy up the README"]

    var body: some View {
        let agents = store.onboarding.found.isEmpty ? NewAgentView.kinds : store.onboarding.found
        let chosenKind = kind ?? agents.first ?? "claude"
        VStack(alignment: .leading, spacing: 0) {
            OnboardingSteps(current: 3).padding(.bottom, 40)
            OnboardingHeadline(text: "What should an agent work on first?").padding(.bottom, 14)
            OnboardingBody(text: "Choose a project and describe a task. Agentman will notify you when the agent needs input.")
                .padding(.bottom, 24)
            projects.padding(.bottom, 12)
            VStack(alignment: .leading, spacing: 10) {
                MessageField(text: $words, placeholder: "Describe the task", fontSize: 15, enabled: !starting, focused: $focused,
                             onSubmit: { start(chosenKind) })
                    .frame(minHeight: 44, alignment: .topLeading)
                Menu {
                    ForEach(agents, id: \.self) { option in
                        Button(AgentName.of(option)) { kind = option }
                    }
                } label: {
                    Pill {
                        AgentMark(kind: chosenKind, size: 14)
                        Text(AgentName.of(chosenKind))
                    }
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize()
            }
            .padding(14)
            .background {
                RoundedRectangle(cornerRadius: 16, style: .continuous).hardShadowFill(Palette.surface, shadow: Palette.edge, depth: 3)
            }
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Palette.edge, lineWidth: Palette.edgeWidth))
            FlowLayout(spacing: 8) {
                ForEach(Self.suggestions, id: \.self) { suggestion in
                    Button { words = suggestion } label: {
                        Text(suggestion)
                            .font(Fonts.sans(13))
                            .foregroundStyle(Palette.textSecondary)
                            .padding(.horizontal, 12)
                            .frame(height: 30)
                            .background { Capsule().strokeBorder(Palette.line) }
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.top, 12)
            if let problem {
                Text(problem).font(TextStyle.caption).foregroundStyle(Palette.errorText).padding(.top, 10)
            }
            Spacer(minLength: 24)
            HStack {
                OnboardingLink(title: "Skip for now", symbol: nil) { store.onboarding.next() }
                Spacer()
                OnboardingButton(title: starting ? "Starting…" : "Start the agent", shortcut: "⌘↩",
                                 enabled: folder != nil && !starting) { start(chosenKind) }
                    .keyboardShortcut(.return, modifiers: .command)
            }
        }
        .task {
            await store.loadFolders()
            if folder == nil { folder = store.folders.first?.path }
        }
    }

    /// The projects worked in last, and any other folder.
    private var projects: some View {
        HStack(spacing: 8) {
            ForEach(store.folders.prefix(3)) { recent in
                let chosen = folder == recent.path
                Button { folder = recent.path } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Label((recent.path as NSString).lastPathComponent, systemImage: "folder")
                            .font(Fonts.sans(13.5, .semibold))
                            .foregroundStyle(Palette.text)
                            .lineLimit(1)
                        Text(recent.lastActivityAt.map { Relative.short(Date(timeIntervalSince1970: TimeInterval($0) / 1000)) + " ago" } ?? " ")
                            .font(Fonts.sans(12))
                            .foregroundStyle(Palette.muted)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(chosen ? Palette.needsYouWash : Palette.surface)
                            .overlay {
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(chosen ? Palette.edge : Palette.line, lineWidth: chosen ? Palette.edgeWidth : 1)
                            }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            Button(action: choose) {
                Label(store.folders.isEmpty ? "Choose a project…" : "Other…", systemImage: "folder.badge.plus")
                    .font(Fonts.sans(13))
                    .foregroundStyle(Palette.textSecondary)
                    .padding(.horizontal, 12)
                    .frame(height: 46)
                    .background { RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Palette.line) }
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.directoryURL = URL(fileURLWithPath: folder ?? NSHomeDirectory())
        panel.message = "Choose a project for the first task"
        panel.prompt = "Choose"
        if panel.runModal() == .OK, let url = panel.url { folder = url.path }
    }

    private func start(_ kind: String) {
        guard let folder, !starting else { return }
        starting = true
        problem = nil
        Task {
            problem = await store.startAgent(kind: kind, folder: folder, message: words)
            starting = false
            if problem == nil {
                if case .agent(let id) = store.selection { store.onboarding.startedTask = id }
                store.onboarding.next()
            }
        }
    }
}

private struct LoopPage: View {
    @Environment(AgentsStore.self) private var store
    @State private var notifications: Bool?
    @State private var asking = false
    @State private var pairing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Label("All set up", systemImage: "checkmark")
                    .font(Fonts.sans(12.5, .semibold))
                    .foregroundStyle(Palette.ok)
                    .padding(.horizontal, 10)
                    .frame(height: 26)
                    .background { Capsule().strokeBorder(Palette.line) }
                Text("One more thing, if you like").font(Fonts.sans(13)).foregroundStyle(Palette.muted)
            }
            .padding(.bottom, 40)
            OnboardingHeadline(text: "Know the moment an agent needs you.").padding(.bottom, 14)
            OnboardingBody(text: "Get notified when an agent is waiting for input while you're away.")
                .padding(.bottom, 24)
            OnboardingCard {
                HStack(spacing: 14) {
                    tile("desktopcomputer")
                    VStack(alignment: .leading, spacing: 3) {
                        Text("On this Mac").font(Fonts.sans(15, .semibold)).foregroundStyle(Palette.text)
                        Text("A notification when an agent asks something or finishes.")
                            .font(Fonts.sans(13)).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 10)
                    notificationState
                }
                .padding(16)
            }
            .padding(.bottom, 12)
            OnboardingCard {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 14) {
                        tile("iphone")
                        VStack(alignment: .leading, spacing: 3) {
                            Text("On your phone").font(Fonts.sans(15, .semibold)).foregroundStyle(Palette.text)
                            Text("Answer from anywhere with the Agentman app.")
                                .font(Fonts.sans(13)).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 10)
                        if let devices = store.devices, !devices.isEmpty {
                            AllowedChip(text: devices.count == 1 ? "1 connected" : "\(devices.count) connected")
                        } else if !pairing {
                            Button("Show code") { pairing = true }.buttonStyle(.brandSecondary)
                        }
                    }
                    if pairing, store.devices?.isEmpty ?? true {
                        PairingPanel()
                    }
                    Label("End-to-end encrypted", systemImage: "lock.fill")
                        .font(Fonts.sans(12))
                        .foregroundStyle(Palette.ok)
                }
                .padding(16)
            }
            Spacer(minLength: 24)
            HStack {
                OnboardingLink(title: "Maybe later", symbol: nil) { done() }
                Spacer()
                OnboardingButton(title: "Open Agentman") { done() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .task { notifications = await store.notifier.permission() }
    }

    @ViewBuilder private var notificationState: some View {
        switch notifications {
        case true?:
            AllowedChip(text: "Allowed")
        case false?:
            Button("Turn On in Settings") {
                if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
                    NSWorkspace.shared.open(url)
                }
            }
            .buttonStyle(.brandSecondary)
        case nil:
            Button(asking ? "Requesting…" : "Allow") {
                asking = true
                Task {
                    _ = await store.notifier.askPermission()
                    notifications = await store.notifier.permission()
                    asking = false
                }
            }
            .buttonStyle(.brandSecondary)
            .disabled(asking)
        }
    }

    private func tile(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 15))
            .foregroundStyle(Palette.textSecondary)
            .frame(width: 38, height: 38)
            .background(Palette.fill, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    private func done() {
        let first = !store.onboarding.replaying
        store.onboarding.finish()
        if first { store.setup.showsScreen = false }
        if store.onboarding.startedTask == nil { store.selection = .manager }
    }
}

// MARK: - Parts

/// The headline: the site's display type in New, the Mac's bold in Classic.
private struct OnboardingHeadline: View {
    let text: String
    static var font: Font { Look.site ? Fonts.display(42) : Fonts.sans(38, .bold) }
    static var tracking: CGFloat { Look.site ? -1 : -1.2 }

    var body: some View {
        Text(text)
            .font(Self.font)
            .tracking(Self.tracking)
            .foregroundStyle(Palette.text)
            .lineSpacing(-2)
            .fixedSize(horizontal: false, vertical: true)
    }
}

private struct OnboardingBody: View {
    let text: String

    var body: some View {
        Text(text)
            .font(Fonts.sans(16))
            .foregroundStyle(Palette.textSecondary)
            .lineSpacing(4)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// A white card with the page's edge.
private struct OnboardingCard<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                RoundedRectangle(cornerRadius: 14, style: .continuous).hardShadowFill(Palette.surface, shadow: Palette.edge, depth: Look.site ? 3 : 0)
            }
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Look.site ? Palette.edge : Palette.line, lineWidth: Look.site ? Palette.edgeWidth : 1)
            }
            .classicShadow(color: .black.opacity(0.05), radius: 10, y: 3)
    }
}

/// The page's one thing to do: the site's orange in New, ink in Classic.
private struct OnboardingButton: View {
    let title: String
    var symbol: String? = nil
    var shortcut: String? = nil
    var enabled = true
    let action: () -> Void
    @State private var pressed = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Text(title).font(Look.site ? Fonts.heading(16) : Fonts.sans(15, .semibold))
                if let symbol { Image(systemName: symbol).font(.system(size: 12, weight: .bold)) }
                if let shortcut { Text(shortcut).font(Fonts.sans(12.5)).opacity(0.7) }
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 24)
            .frame(height: 48)
            .background {
                let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
                if Look.site {
                    shape.hardShadowFill(Palette.flood, shadow: Palette.edge, depth: 3)
                        .overlay(shape.strokeBorder(Palette.edge, lineWidth: Palette.edgeWidth))
                } else {
                    shape.fill(Palette.inverse)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.45)
    }
}

private struct OnboardingLink: View {
    let title: String
    let symbol: String?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let symbol { Image(systemName: symbol).font(.system(size: 11, weight: .semibold)) }
                Text(title)
            }
            .font(Fonts.sans(14.5))
            .foregroundStyle(Palette.muted)
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct AllowedChip: View {
    let text: String

    var body: some View {
        Label(text, systemImage: "checkmark")
            .font(Fonts.sans(13, .semibold))
            .foregroundStyle(Palette.ok)
            .padding(.horizontal, 12)
            .frame(height: 30)
            .background(Palette.ok.opacity(0.12), in: Capsule())
    }
}

/// "1 · Your agents — 2 · Set up — 3 · First task": done ticked, now ink.
private struct OnboardingSteps: View {
    let current: Int
    private let names = ["Your agents", "Set up", "First task"]

    var body: some View {
        HStack(spacing: 8) {
            ForEach(Array(names.enumerated()), id: \.offset) { index, name in
                let number = index + 1
                if index > 0 { Rectangle().fill(Palette.line).frame(width: 12, height: 1) }
                Group {
                    if number < current {
                        Label(name, systemImage: "checkmark").foregroundStyle(Palette.ok)
                    } else {
                        Text("\(number) · \(name)").foregroundStyle(number == current ? Palette.onInverse : Palette.muted)
                    }
                }
                .font(Fonts.sans(12.5, .semibold))
                .padding(.horizontal, 10)
                .frame(height: 26)
                .background {
                    if number == current {
                        Capsule().fill(Palette.inverse)
                    } else {
                        Capsule().strokeBorder(Palette.line)
                    }
                }
            }
        }
    }
}

private struct OnboardingCheckRow: View {
    let row: SetupProgress.Row

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            mark.frame(width: 24, height: 24)
            VStack(alignment: .leading, spacing: 3) {
                Text(row.title)
                    .font(Fonts.sans(15.5, .semibold))
                    .foregroundStyle(row.state == .pending ? Palette.faint : Palette.text)
                Text(row.detail)
                    .font(Fonts.sans(13.5))
                    .foregroundStyle(row.state == .failed ? Palette.errorText : (row.state == .pending ? Palette.faint : Palette.muted))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var mark: some View {
        switch row.state {
        case .done:
            Image(systemName: "checkmark.circle.fill").font(.system(size: 22)).foregroundStyle(Palette.ok)
        case .running:
            Loader(size: 14)
        case .failed:
            Image(systemName: "xmark.circle.fill").font(.system(size: 22)).foregroundStyle(Palette.error)
        case .pending:
            Circle().strokeBorder(Palette.line, lineWidth: 1.5).frame(width: 22, height: 22)
        }
    }
}

// MARK: - The panel on the right

/// What the page is about, drawn: the site's orange with its dots in New,
/// a quiet grey with dots in Classic.
private struct OnboardingArt: View {
    @Environment(AgentsStore.self) private var store
    let page: Onboarding.Page

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
        ZStack {
            shape.fill(Look.site ? Palette.flood : Palette.fill.opacity(0.55))
            Dots().clipShape(shape)
            switch page {
            case .welcome: WelcomeArt()
            case .agents, .setup: HubArt(page: page)
            case .firstTask: PeekArt()
            case .loop: LoopArt()
            }
        }
        .overlay(shape.strokeBorder(Look.site ? Palette.edge : Palette.line, lineWidth: Look.site ? Palette.edgeWidth : 1))
        .accessibilityHidden(true)
    }
}

private struct Dots: View {
    var body: some View {
        Canvas { context, size in
            let colour = Look.site ? Color.white.opacity(0.28) : Palette.faint.opacity(0.35)
            var y: CGFloat = 8
            while y < size.height {
                var x: CGFloat = 8
                while x < size.width {
                    context.fill(Path(ellipseIn: CGRect(x: x, y: y, width: 1.6, height: 1.6)), with: .color(colour))
                    x += 16
                }
                y += 16
            }
        }
    }
}

/// A card an agent might show, in the illustrations.
private struct ArtCard<Content: View>: View {
    var width: CGFloat = 340
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) { content }
            .padding(16)
            .frame(width: width, alignment: .leading)
            .background {
                RoundedRectangle(cornerRadius: 14, style: .continuous).hardShadowFill(Palette.surface, shadow: Palette.edge, depth: Look.site ? 4 : 0)
            }
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Look.site ? Palette.edge : Palette.line, lineWidth: Look.site ? Palette.edgeWidth : 1)
            }
            .shadow(color: .black.opacity(Look.site ? 0 : 0.08), radius: 14, y: 6)
    }
}

private struct ArtHeader: View {
    let kind: String
    let project: String
    let state: String
    let tint: Color

    var body: some View {
        HStack(spacing: 10) {
            AgentMark(kind: kind, size: 16)
                .frame(width: 30, height: 30)
                .background(Palette.fill, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            VStack(alignment: .leading, spacing: 1) {
                Text(AgentName.of(kind)).font(Fonts.sans(14, .semibold)).foregroundStyle(Palette.text)
                Text(project).font(Fonts.sans(12)).foregroundStyle(Palette.muted)
            }
            Spacer(minLength: 8)
            Label(state, systemImage: "circle.fill")
                .labelStyle(DotLabel())
                .font(Fonts.sans(12, .semibold))
                .foregroundStyle(tint)
                .padding(.horizontal, 9)
                .frame(height: 22)
                .background(tint.opacity(0.12), in: Capsule())
        }
    }
}

private struct DotLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 5) {
            configuration.icon.font(.system(size: 5))
            configuration.title
        }
    }
}

private struct WelcomeArt: View {
    var body: some View {
        GeometryReader { geometry in
            let w = geometry.size.width, h = geometry.size.height
            ZStack(alignment: .topLeading) {
                ArtCard {
                    ArtHeader(kind: "claude", project: "agentman", state: "Needs you", tint: Palette.needsYouText)
                    Text("Can I run `npm install` to add the encryption library?").font(Fonts.sans(14)).foregroundStyle(Palette.text)
                    HStack(spacing: 8) {
                        Text("Allow").font(Fonts.sans(13, .semibold)).foregroundStyle(Palette.onInverse)
                            .padding(.horizontal, 14).frame(height: 30).background(Palette.inverse, in: Capsule())
                        Text("Deny").font(Fonts.sans(13)).foregroundStyle(Palette.text)
                            .padding(.horizontal, 14).frame(height: 30).background { Capsule().strokeBorder(Palette.line) }
                    }
                }
                .offset(x: w * 0.1, y: h * 0.13)
                ArtCard(width: 320) {
                    ArtHeader(kind: "codex", project: "glassine", state: "Working", tint: Palette.workingText)
                    Text("Writing the PDF exporter").font(Fonts.sans(14)).foregroundStyle(Palette.text)
                    Capsule().fill(Palette.workingWash).frame(height: 5)
                        .overlay(alignment: .leading) { Capsule().fill(Palette.working).frame(width: 180, height: 5) }
                }
                .offset(x: w * 0.25, y: h * 0.4)
                ArtCard(width: 310) {
                    ArtHeader(kind: "cursor-cli", project: "site", state: "Done", tint: Palette.ok)
                    Text("Fixed the Download button on the pricing page.").font(Fonts.sans(14)).foregroundStyle(Palette.text)
                    (Text("2 files · ").foregroundStyle(Palette.muted) + Text("+18 ").foregroundStyle(Palette.ok) + Text("−6").foregroundStyle(Palette.errorText))
                        .font(Fonts.sans(12))
                }
                .offset(x: w * 0.14, y: h * 0.62)
                if Look.site {
                    Sticker(name: .mascot, size: 150)
                        .offset(x: w - 190, y: h - 190)
                }
            }
        }
    }
}

/// Agentman in the middle, the agents found around it (dashed, those not
/// installed), connected as setting up goes.
struct HubArt: View {
    @Environment(AgentsStore.self) private var store
    let page: Onboarding.Page

    var body: some View {
        let onboarding = store.onboarding
        let found = onboarding.found
        let missing = Array(onboarding.missing.prefix(max(0, 6 - found.count)))
        let progress = SetupProgress(steps: store.setup.steps, running: store.setup.running,
                                     alreadyFine: onboarding.replaying && store.setup.reasons.isEmpty && store.setup.phase == .ready,
                                     phase: store.setup.phase)
        let nodes = found.map { ($0, true) } + missing.map { ($0, false) }
        GeometryReader { geometry in
            let centre = CGPoint(x: geometry.size.width / 2, y: geometry.size.height / 2 - 10)
            let radius = CGSize(width: geometry.size.width * 0.32, height: geometry.size.height * 0.32)
            let points = Self.angles(count: nodes.count).map { angle in
                CGPoint(x: centre.x + radius.width * CGFloat(cos(angle)), y: centre.y + radius.height * CGFloat(sin(angle)))
            }
            ZStack {
                Canvas { context, _ in
                    for (index, node) in nodes.enumerated() {
                        var line = Path()
                        line.move(to: centre)
                        line.addLine(to: points[index])
                        let solid = page == .setup && node.1 && state(node.0, progress) == "Connected"
                        let colour: Color = Look.site ? .white.opacity(node.1 ? 0.95 : 0.5) : Palette.faint.opacity(node.1 ? 0.9 : 0.45)
                        context.stroke(line, with: .color(colour), style: StrokeStyle(lineWidth: 2, dash: solid ? [] : [5, 5]))
                    }
                }
                AgentmanBadge(size: 150)
                    .position(centre)
                ForEach(Array(nodes.enumerated()), id: \.offset) { index, node in
                    Group {
                        if node.1 {
                            HStack(spacing: 10) {
                                AgentMark(kind: node.0, size: 15)
                                    .frame(width: 28, height: 28)
                                    .background(Palette.fill, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(AgentName.of(node.0)).font(Fonts.sans(14, .semibold)).foregroundStyle(Palette.text)
                                    let said = page == .setup ? state(node.0, progress) : "Found"
                                    Text(said).font(Fonts.sans(12, .medium))
                                        .foregroundStyle(said == "Connected" ? Palette.ok : said == "Connecting…" ? Palette.workingText
                                                         : said == "Couldn't connect" ? Palette.errorText : Palette.muted)
                                }
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 9)
                            .background {
                                RoundedRectangle(cornerRadius: 12, style: .continuous).hardShadowFill(Palette.surface, shadow: Palette.edge, depth: Look.site ? 3 : 0)
                            }
                            .overlay {
                                RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Look.site ? Palette.edge : Palette.line, lineWidth: Look.site ? Palette.edgeWidth : 1)
                            }
                        } else {
                            Text("\(AgentName.of(node.0)) · not installed")
                                .font(Fonts.sans(12.5, .medium))
                                .foregroundStyle(Look.site ? Color.white.opacity(0.9) : Palette.muted)
                                .padding(.horizontal, 12)
                                .frame(height: 30)
                                .background {
                                    Capsule().strokeBorder(Look.site ? Color.white.opacity(0.6) : Palette.faint.opacity(0.6),
                                                           style: StrokeStyle(lineWidth: 1.2, dash: [4, 3]))
                                }
                        }
                    }
                    .fixedSize()
                    .position(points[index])
                }
                Text(caption(found: found.count, progress: progress))
                    .eyebrow(Look.site ? .white.opacity(0.9) : Palette.muted, classic: Fonts.sans(13))
                    .position(x: geometry.size.width / 2, y: geometry.size.height - 34)
            }
        }
    }

    /// Where each agent sits around Agentman: evenly round the whole
    /// circle, clockwise in the list's order. An odd number starts at the
    /// top; an even number is turned half a step, so the two sides mirror.
    nonisolated static func angles(count: Int) -> [Double] {
        guard count > 0 else { return [] }
        let step = 2 * Double.pi / Double(count)
        let start = -Double.pi / 2 + (count.isMultiple(of: 2) ? step / 2 : 0)
        return (0..<count).map { start + Double($0) * step }
    }

    private func state(_ kind: String, _ progress: SetupProgress) -> String {
        if progress.connected.contains(kind) || progress.done { return "Connected" }
        if progress.notConnected.contains(where: { $0.agent == kind }) { return "Couldn't connect" }
        return store.setup.running ? "Connecting…" : "Found"
    }

    private func caption(found: Int, progress: SetupProgress) -> String {
        if page == .setup {
            if progress.done { return found == 1 ? "1 agent connected" : "\(found) agents connected" }
            if store.setup.running { return "Connecting · a few seconds" }
        }
        return found == 1 ? "1 agent · on this Mac" : "\(found) agents · on this Mac"
    }
}

/// A peek at what comes next: a task at work, and Agentman's word.
private struct PeekArt: View {
    var body: some View {
        GeometryReader { geometry in
            let w = geometry.size.width, h = geometry.size.height
            ZStack(alignment: .topLeading) {
                ArtCard(width: min(w - 90, 560)) {
                    HStack {
                        Text("Fix failing tests").font(Fonts.sans(14.5, .semibold)).foregroundStyle(Palette.text)
                        Text("agentman · Claude Code").font(Fonts.sans(12)).foregroundStyle(Palette.muted)
                        Spacer()
                        Label("Working", systemImage: "circle.fill").labelStyle(DotLabel())
                            .font(Fonts.sans(12, .semibold)).foregroundStyle(Palette.workingText)
                    }
                    Divider()
                    HStack {
                        Spacer()
                        Text("Find out why the tests are failing on CI and fix them")
                            .font(Fonts.sans(13.5)).foregroundStyle(Palette.text)
                            .padding(10).background(Palette.fill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    ForEach(["Read the CI log", "Found 1 failing test in internal/lsp"], id: \.self) { step in
                        Label(step, systemImage: "checkmark").font(Fonts.sans(12.5)).foregroundStyle(Palette.textSecondary)
                            .padding(.horizontal, 10).frame(height: 26).background(Palette.fill, in: Capsule())
                    }
                    HStack(spacing: 6) {
                        Loader(size: 10)
                        Text("Running it locally…").font(Fonts.sans(12.5)).foregroundStyle(Palette.workingText)
                    }
                    .padding(.horizontal, 10).frame(height: 26).background(Palette.workingWash, in: Capsule())
                }
                .offset(x: 45, y: h * 0.12)
                ArtCard(width: 320) {
                    HStack(spacing: 12) {
                        AgentmanBadge(size: 34)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("You'll get notified").font(Fonts.sans(14, .semibold)).foregroundStyle(Palette.text)
                            Text("when it needs input or finishes.").font(Fonts.sans(12.5)).foregroundStyle(Palette.muted)
                        }
                    }
                }
                .offset(x: w - 360, y: h * 0.74)
            }
        }
    }
}

/// Notifications arriving, and the phone.
private struct LoopArt: View {
    var body: some View {
        GeometryReader { geometry in
            let w = geometry.size.width, h = geometry.size.height
            ZStack(alignment: .topLeading) {
                note("Claude Code needs you", "Can I run npm install in agentman?", "now")
                    .offset(x: w * 0.1, y: h * 0.13)
                if Look.site {
                    Sticker(name: .phone, size: 230)
                        .offset(x: w / 2 - 115, y: h / 2 - 130)
                }
                note("Codex finished", "Wrote the PDF exporter in glassine. Ready to check.", "2m ago")
                    .offset(x: w * 0.36, y: h * 0.72)
            }
        }
    }

    private func note(_ title: String, _ text: String, _ when: String) -> some View {
        ArtCard(width: 370) {
            HStack(alignment: .top, spacing: 12) {
                AgentmanBadge(size: 36)
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text(title).font(Fonts.sans(14, .semibold)).foregroundStyle(Palette.text)
                        Spacer()
                        Text(when).font(Fonts.sans(12)).foregroundStyle(Palette.muted)
                    }
                    Text(text).font(Fonts.sans(13)).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

// MARK: - After

/// "You're all set", over the first task's conversation, once.
struct AllSetNote: View {
    let agent: String
    let dismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            AgentmanBadge(size: 34)
            VStack(alignment: .leading, spacing: 3) {
                Text("You're all set").font(Fonts.sans(14.5, .semibold)).foregroundStyle(Palette.text)
                Text("\(agent) is working on it. You can close this window—Agentman will notify you when it finishes or needs input.")
                    .font(Fonts.sans(13.5))
                    .foregroundStyle(Palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Button("Dismiss", action: dismiss)
                .buttonStyle(.plain)
                .font(Fonts.sans(12.5))
                .foregroundStyle(Palette.muted)
        }
        .padding(14)
        .background {
            RoundedRectangle(cornerRadius: 14, style: .continuous).hardShadowFill(Palette.needsYouWash, shadow: Palette.edge, depth: Look.site ? 3 : 0)
        }
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Look.site ? Palette.edge : Palette.line, lineWidth: Look.site ? Palette.edgeWidth : 1)
        }
    }
}

/// After the first run, at the sidebar's foot: a few things to try, each
/// ticked as it's done; gone once they all are, or when closed.
struct GettingStarted: View {
    @Environment(AgentsStore.self) private var store
    @State private var notifications = false
    @State private var closed = false

    var body: some View {
        let onboarding = store.onboarding
        let items = Onboarding.checklist(connected: store.setup.welcomed || store.status == .connected,
                                         startedATask: !store.sessions.isEmpty,
                                         notifications: notifications,
                                         phone: !(store.devices?.isEmpty ?? true),
                                         metAgentman: onboarding.metAgentman || !store.manager.entries.isEmpty)
        let done = items.filter(\.done).count
        if onboarding.finishedBefore, !onboarding.checklistClosed, !closed, done < items.count {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Getting started").font(Fonts.sans(13.5, .semibold)).foregroundStyle(Palette.text)
                    Spacer()
                    Text("\(done) of \(items.count)").font(Fonts.sans(12)).monospacedDigit().foregroundStyle(Palette.muted)
                    Button {
                        onboarding.checklistClosed = true
                        closed = true
                    } label: {
                        Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(Palette.faint)
                    }
                    .buttonStyle(.plain)
                    .help("Hide this")
                }
                GeometryReader { geometry in
                    Capsule().fill(Palette.fill)
                        .overlay(alignment: .leading) {
                            Capsule().fill(Look.site ? Palette.flood : Palette.ok)
                                .frame(width: geometry.size.width * CGFloat(done) / CGFloat(items.count))
                        }
                }
                .frame(height: 5)
                ForEach(items) { item in
                    Button { go(item) } label: {
                        HStack(spacing: 7) {
                            Image(systemName: item.done ? "checkmark" : "circle")
                                .font(.system(size: item.done ? 9 : 8, weight: .bold))
                                .foregroundStyle(item.done ? Palette.ok : Palette.faint)
                                .frame(width: 12)
                            Text(item.title)
                                .font(Fonts.sans(12.5))
                                .foregroundStyle(item.done ? Palette.muted : Palette.text)
                                .strikethrough(false)
                            Spacer(minLength: 0)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(item.done)
                }
            }
            .padding(12)
            .background {
                RoundedRectangle(cornerRadius: 12, style: .continuous).hardShadowFill(Palette.surface, shadow: Palette.edge, depth: Look.site ? 3 : 0)
            }
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Look.site ? Palette.edge : Palette.line, lineWidth: Look.site ? Palette.edgeWidth : 1)
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 8)
            .task { notifications = await store.notifier.permission() == true }
        }
    }

    /// Where each thing is done.
    private func go(_ item: Onboarding.Item) {
        switch item.id {
        case "task": store.selection = .newAgent
        case "notify":
            Task {
                _ = await store.notifier.askPermission()
                notifications = await store.notifier.permission() == true
            }
        case "phone":
            store.pairingRequested = true
            store.settingsRequested = SettingsPage.devices.rawValue
        case "agentman": store.openAgentmanChat()
        default: break
        }
    }
}
