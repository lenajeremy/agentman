import SwiftUI

/// Agentman's settings: how it works, what it may approve, how it talks, the
/// notes it shares with agents, and the keys it hands out. Saved in the
/// daemon, so the phone sees the same Agentman.
struct SettingsView: View {
    @Environment(AgentsStore.self) private var store
    @AppStorage("settingsTab") private var page = "general"
    @State private var draft: ManagerSettings?

    var body: some View {
        HStack(spacing: 0) {
            // A page in the main window, as the board draws it: its pages
            // listed on the left under its name.
            VStack(alignment: .leading, spacing: 2) {
                Text("Settings")
                    .font(Fonts.heading(19, classic: Fonts.sans(19, .semibold)))
                    .foregroundStyle(Palette.text)
                    .padding(.leading, 10)
                    .padding(.bottom, 12)
                ForEach(SettingsPage.allCases) { item in
                    SettingsTab(page: item, selected: page == item.rawValue) { page = item.rawValue }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.top, 20)
            .frame(width: 210)
            Rectangle().fill(AskInk.hairline).frame(width: 1)

            VStack(spacing: 0) {
                switch SettingsPage(rawValue: page) ?? .general {
                case .general:
                    SettingsPageView(title: "General") { GeneralPage(draft: $draft) }
                case .permissions:
                    SettingsPageView(title: "Permissions") { PermissionsPage(draft: $draft) }
                case .personality:
                    SettingsPageView(title: "Personality") { PersonalityPage(draft: $draft) }
                case .notifications:
                    SettingsPageView(title: "Notifications") { NotificationsPage() }
                case .devices:
                    DevicesSettings()
                case .knowledge:
                    KnowledgeSettings()
                case .keys:
                    KeysSettings()
                case .languages:
                    LanguagesSettings()
                }
                if let draft, draft.editable != store.manager.settings?.editable,
                   [SettingsPage.general, .permissions, .personality].contains(SettingsPage(rawValue: page) ?? .general) {
                    SaveBar(draft: $draft)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Palette.surface)
        .onAppear { draft = store.manager.settings }
        .onChange(of: store.manager.settings) { _, settings in
            if draft == nil { draft = settings }
        }
        #if DEBUG
        // For comparisons: AGENTMAN_TEST_UNSAVED=1 makes a change, so the
        // save bar shows.
        .onChange(of: draft == nil, initial: true) { _, none in
            if !none, ProcessInfo.processInfo.environment["AGENTMAN_TEST_UNSAVED"] == "1", draft == store.manager.settings {
                draft?.briefs.toggle()
            }
        }
        #endif
    }
}

/// One page in the settings' sidebar.
private struct SettingsTab: View {
    let page: SettingsPage
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                let tint = VectorGlyph.accent(for: page.icon) ?? (selected ? Palette.text : Palette.textSecondary)
                AppIcon(symbol: page.icon, size: 17, weight: .duotone)
                    .foregroundStyle(selected ? tint : tint.opacity(0.82))
                    .frame(width: 19)
                Text(page.title)
                    .font(Fonts.sans(13.5, selected ? .medium : .regular))
                    .foregroundStyle(Palette.text)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .frame(height: 32)
            .background {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(selected ? AskInk.chip : hovering ? AskInk.chip.opacity(0.5) : .clear)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

enum SettingsPage: String, CaseIterable, Identifiable {
    case general, devices, notifications, permissions, personality, knowledge, keys, languages

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: "General"
        case .notifications: "Notifications"
        case .devices: "Your phone"
        case .permissions: "Permissions"
        case .personality: "Personality"
        case .knowledge: "Knowledge"
        case .keys: "Keys"
        case .languages: "Languages"
        }
    }

    var icon: String {
        switch self {
        case .general: "gearshape"
        case .notifications: "bell.badge"
        case .devices: "iphone"
        case .permissions: "checkmark.shield"
        case .personality: "text.bubble"
        case .knowledge: "book"
        case .keys: "key"
        case .languages: "curlybraces"
        }
    }
}

/// A settings page: its title, then its sections, scrolling.
struct SettingsPageView<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 30) {
                content
            }
            .frame(maxWidth: 560, alignment: .leading)
            .padding(.horizontal, 40)
            .padding(.vertical, 30)
            .frame(maxWidth: .infinity)
        }
        .accessibilityLabel(title)
    }
}

/// A group of rows on one panel, with a heading above.
struct SettingsSection<Content: View>: View {
    var title: String?
    var footer: String?
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let title {
                Text(title)
                    .font(Fonts.sans(15, .semibold))
                    .foregroundStyle(Palette.text)
            }
            VStack(spacing: 0) {
                content
            }
            if let footer {
                Text(footer)
                    .font(Fonts.sans(12))
                    .foregroundStyle(Palette.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// One setting: what it is and what it does on the left, its control on the
/// right.
struct SettingsRow<Control: View>: View {
    let title: String
    var detail: String?
    var divider = true
    @ViewBuilder var control: Control

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: 16) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(Fonts.sans(13.5, .medium))
                        .foregroundStyle(Palette.text)
                    if let detail {
                        Text(detail)
                            .font(Fonts.sans(12))
                            .foregroundStyle(Palette.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 12)
                control
            }
            .padding(.vertical, 12)
            if divider {
                Rectangle().fill(AskInk.hairline).frame(height: 1)
            }
        }
    }
}

private enum Choices {
    static let models: [(id: String, name: String)] = [
        ("claude-opus-5-5", "Claude Opus 5.5"),
        ("claude-sonnet-5-5", "Claude Sonnet 5.5"),
        ("claude-haiku-5-5", "Claude Haiku 5.5"),
        ("claude-fable-5-1", "Claude Fable 5.1"),
        ("gemini-4-argon", "Gemini 4 Argon"),
        ("gemini-3.8-flash", "Gemini 3.8 Flash"),
        ("gemini-3.1-pro-preview", "Gemini 3.1 Pro (preview)"),
        ("gemini-3.5-flash-lite", "Gemini 3.5 Flash-Lite"),
    ]
    static let efforts = ["low", "medium", "high", "xhigh", "max"]
    static let defaultStyle = "Calm and concise. Lead with what matters, in as few words as it takes. " +
        "No preamble, no filler, no exclamation marks. Name agents by name. " +
        "When nothing needs the user, say so in one line."
}

/// The keys Agentman runs on, and the models it uses.
private struct GeneralPage: View {
    @Environment(AgentsStore.self) private var store
    @Binding var draft: ManagerSettings?

    /// Whether this Mac has Kraken, whose files have settings of their own.
    @State private var hasKraken = false

    var body: some View {
        // Agentman's API keys are on the Keys page, with the agents' keys.
        AppearanceSection()

        if let binding = Binding($draft) {
            SettingsSection(title: "Agentman", footer: subscriptionFooter(binding.wrappedValue)) {
                SettingsRow(title: "Harness", detail: "Choose which installed agent CLI powers Agentman.", divider: false) {
                    ManagerHarnessMenu(draft: binding, style: .setting, edge: .trailing)
                }
            }
            if usingAPIKey(binding.wrappedValue) {
                SettingsSection(title: "Models", footer: missingKeyNote(binding.wrappedValue)) {
                    SettingsRow(title: "Conversation", detail: "Used for chatting with Agentman and managing your agents.") {
                        modelPicker(binding.chatModel)
                    }
                    SettingsRow(title: "Briefs", detail: "Summarizes each agent after a turn.") {
                        modelPicker(binding.briefModel)
                    }
                    SettingsRow(title: "Effort", detail: "Reasoning depth for the conversation model.", divider: false) {
                        Picker("", selection: binding.effort) {
                            ForEach(Choices.efforts, id: \.self) { Text($0 == "xhigh" ? "Extra high" : $0.capitalized).tag($0) }
                        }
                        .labelsHidden()
                        .fixedSize()
                    }
                }
            }
            SettingsSection(title: "Briefs") {
                SettingsRow(title: "Summarize agent turns",
                            detail: "Show a short summary after each turn so you don't have to read the full output.", divider: false) {
                    Toggle("", isOn: binding.briefs)
                        .toggleStyle(.appSwitch)
                        .labelsHidden()
                }
            }
        }
        NewTaskSection()
        EditorSection()
            .task { hasKraken = await Kraken.isInstalled() }
        if hasKraken { KrakenSection() }
        CommandLineSection()
        WelcomeAgainSection()
        about
    }

    @ViewBuilder private var about: some View {
        AboutSection()
    }

    private var subscriptionOptions: [SubscriptionOption] {
        store.manager.subscriptionOptions
    }

    private func effectiveSubscription(_ draft: ManagerSettings) -> String? {
        let choice = draft.subscription ?? ""
        if choice == "api_key" { return nil }
        if !choice.isEmpty {
            return subscriptionOptions.first(where: { $0.id == choice && $0.available })?.id
        }
        return store.manager.activeSubscription ?? subscriptionOptions.first(where: \.available)?.id
    }

    private func usingAPIKey(_ draft: ManagerSettings) -> Bool {
        effectiveSubscription(draft) == nil
    }

    private func subscriptionFooter(_ draft: ManagerSettings) -> String {
        let choice = draft.subscription ?? ""
        if choice == "api_key" {
            return "Using your own API key from Keys."
        }
        if let activeID = effectiveSubscription(draft),
           let opt = subscriptionOptions.first(where: { $0.id == activeID }) {
            if choice.isEmpty {
                return "Automatic mode is currently running on \(opt.name) (with failover). No API key needed."
            }
            return "Pinned to \(opt.name). No API key needed."
        }
        if !choice.isEmpty, let opt = subscriptionOptions.first(where: { $0.id == choice }), !opt.available {
            return "\(opt.name) isn't installed on this Mac. Pick another harness or use an API key."
        }
        return "No supported agent CLI detected yet. Install Claude Code, Codex, Antigravity, OpenCode, Kiro, Cursor, or Gemini CLI, or switch to API key."
    }

    /// A model on an engine without its key cannot run; say so under the
    /// pickers rather than when the first reply fails.
    private func missingKeyNote(_ draft: ManagerSettings) -> String? {
        guard usingAPIKey(draft) else { return nil }
        let settings = store.manager.settings
        let keys = ["anthropic": settings?.anthropicKeySet ?? settings?.keySet == true,
                    "gemini": settings?.geminiKeySet == true]
        let missing = Set([draft.chatModel, draft.briefModel].map(ManagerSettings.provider(of:))).filter { keys[$0] != true }
        guard let engine = missing.sorted().first else { return nil }
        return "Add your \(engine == "gemini" ? "Gemini" : "Anthropic") API key in Keys to use these models."
    }

    private func modelPicker(_ selection: Binding<String>) -> some View {
        Picker("", selection: selection) {
            Section("Claude") {
                ForEach(Choices.models.filter { !$0.id.hasPrefix("gemini-") }, id: \.id) { Text($0.name).tag($0.id) }
            }
            Section("Gemini") {
                ForEach(Choices.models.filter { $0.id.hasPrefix("gemini-") }, id: \.id) { Text($0.name).tag($0.id) }
            }
        }
        .labelsHidden()
        .fixedSize()
    }
}

/// One engine's API key: whether it is saved, and a field to save one.
struct KeySection: View {
    @Environment(AgentsStore.self) private var store
    let provider: String
    let saved: Bool
    @State private var key = ""
    @State private var message: String?

    private var gemini: Bool { provider == "gemini" }

    var body: some View {
        SettingsSection(title: gemini ? "Gemini API key" : "Anthropic API key",
                        footer: message ?? "Stored in your macOS Keychain and sent only to \(gemini ? "Google" : "Anthropic").") {
            SettingsRow(title: saved ? "Saved in your Keychain" : "Not set yet",
                        detail: saved ? "Paste a new key below to replace it."
                            : gemini ? "For running Agentman on Gemini models." : "For running Agentman on Claude models.") {
                if saved {
                    Button("Remove", role: .destructive) { save("") }
                }
            }
            SettingsRow(title: "Key", divider: false) {
                HStack(spacing: 8) {
                    SecureField("", text: $key, prompt: Text(gemini ? "Gemini API key" : "sk-ant-…"))
                        .textFieldStyle(.roundedBorder)
                        .font(TextStyle.code)
                        .frame(width: 240)
                        .onSubmit { save(key) }
                    Button("Save") { save(key) }
                        .disabled(key.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }

    private func save(_ value: String) {
        Task {
            if let problem = await store.manager.setKey(value.trimmingCharacters(in: .whitespaces), provider: provider) {
                message = problem
            } else {
                key = ""
                message = value.isEmpty ? "Key removed." : "Key saved."
            }
        }
    }
}

/// What Agentman may approve without asking.
private struct PermissionsPage: View {
    @Environment(AgentsStore.self) private var store
    @Binding var draft: ManagerSettings?
    @State private var adding = false

    var body: some View {
        if let binding = Binding($draft) {
            SettingsSection {
                SettingsRow(title: "Approve low-risk requests automatically",
                            detail: "Agentman approves these automatically and logs a one-line summary.", divider: false) {
                    Toggle("", isOn: binding.autoApprove)
                        .toggleStyle(.appSwitch)
                        .labelsHidden()
                }
            }
            SettingsSection(title: "Agentman may approve", footer: "Limited to the project folder; never includes keys or credentials.") {
                kindRow("Reading and searching files", \.reads)
                kindRow("Changing files", \.edits)
                kindRow("Tests, builds and read-only commands", \.commands)
                kindRow("“Continue?” prompts", \.continue, divider: false)
            }
            .disabled(!binding.wrappedValue.autoApprove)
            .opacity(binding.wrappedValue.autoApprove ? 1 : 0.5)

            // Autopilot's own switches, hidden with the Board it fed (its code
            // stays, to bring back): HiddenFeatures.autopilot.
            if HiddenFeatures.autopilot {
                SettingsSection(title: "When an agent asks",
                                footer: "Applies only in Handle folders (up to twice per request, never while you're viewing the thread). Logged under Handled. Pushing, deploying, and merging always require approval.") {
                    autopilotRow("Approve committing finished work", detail: "The agent is told not to push.", \.answersCommit)
                    autopilotRow("Approve installing on my phone or Mac", detail: "A finished build on your own device.", \.answersInstall, divider: false)
                }

                SettingsSection(title: "When an agent finishes",
                                footer: "Uses your API key to review changes against your prompt (up to \(Self.dailyReviews) reviews/day). In Handle folders, runs tests first and can send failures back to the agent.") {
                    autopilotRow("Suggest rules for repeated approvals", detail: "After 3 approvals of the same safe action. Never for pushes, deletes, deploys, or keys.", \.learnRules)
                    autopilotRow("Verify agent work", detail: "Shows verification status on the Board card.", \.verify)
                    autopilotRow("Send failing tests back to the agent", detail: "In Handle folders, up to twice per request while you aren't viewing the thread.", \.sendBack, divider: false)
                        .disabled(!(binding.wrappedValue.autopilot?.verify ?? false))
                        .opacity(binding.wrappedValue.autopilot?.verify == true ? 1 : 0.5)
                }

                SettingsSection(title: "While agents work",
                                footer: "Detected locally from transcripts without using your API key. Follow-up actions depend on each folder's trust level below.") {
                    autopilotRow("Notice stuck agents", detail: "Repeated failures, stalled sessions, full context, or usage limits.", \.unstick)
                    autopilotRow("Notice agents on the same files", detail: "Two agents editing the same file, or editing a file another agent read.", \.overlap)
                    autopilotRow("Suggest notes for repeated instructions", detail: "Once a day, using your API key. You approve each note.", \.learnNotes, divider: false)
                }

                SettingsSection(title: "Overnight",
                                footer: "Runs only tasks queued on the Board (one per folder at a time) and prepares a morning summary.") {
                    autopilotRow("Run my queue overnight", detail: nil, \.overnight)
                    hourRow("Starts", key: \.nightStart, fallback: "23:00", divider: true)
                    hourRow("Ends", key: \.nightEnd, fallback: "07:00", divider: false)
                }
            }

            SettingsSection(title: "Trust by folder",
                            footer: "Watch reports and asks you. Suggest highlights a recommended answer and waits. Handle auto-approves matching rules. Unlisted folders follow the global toggle above.") {
                let trust = binding.wrappedValue.trust ?? []
                ForEach(Array(trust.enumerated()), id: \.element.folder) { index, entry in
                    trustRow(entry, index: index, count: trust.count)
                }
                HStack {
                    Menu {
                        ForEach(store.folders.filter { folder in !trust.contains { $0.folder == folder.path } }.prefix(20)) { folder in
                            Button((folder.path as NSString).lastPathComponent) {
                                draft?.trust = trust + [FolderTrust(folder: folder.path, level: "suggest")]
                            }
                        }
                    } label: {
                        Label("Add Folder", systemImage: "plus")
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            }
            .task { await store.loadFolders() }

            SettingsSection(title: "Your rules",
                            footer: "“Always ask” rules take priority. Rules never allow accessing keys/credentials or running as root. Use * for anything and ? for one character.") {
                let rules = binding.wrappedValue.rules ?? []
                if rules.isEmpty {
                    HStack {
                        Text("No rules yet. Add a rule to auto-approve or always require confirmation for specific actions.")
                            .font(TextStyle.caption)
                            .foregroundStyle(Palette.muted)
                        Spacer()
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    Divider()
                }
                ForEach(Array(rules.enumerated()), id: \.offset) { index, rule in
                    PermissionRuleRow(rule: rule) {
                        draft?.rules?.remove(at: index)
                    }
                }
                HStack {
                    Button {
                        adding = true
                    } label: {
                        Label("Add Rule…", systemImage: "plus")
                    }
                    .buttonStyle(.link)
                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            }
            .sheet(isPresented: $adding) {
                NewRuleSheet { rule in
                    draft?.rules = (draft?.rules ?? []) + [rule]
                }
            }
            #if DEBUG
            // For comparisons: AGENTMAN_TEST_SHEET=rule opens the sheet.
            .onAppear { if ProcessInfo.processInfo.environment["AGENTMAN_TEST_SHEET"] == "rule" { adding = true } }
            #endif
        }

        TryPermission()

        SettingsSection(title: "Always requires approval", footer: "Unless matched by an Allow rule. Unrecognized actions also wait for your approval.") {
            ForEach(Array(Self.asked.enumerated()), id: \.offset) { index, item in
                RuleRow(icon: "hand.raised", tint: Palette.needsYou, text: item, divider: index < Self.asked.count - 1)
            }
        }
    }

    private static let dailyReviews = 30

    private func trustRow(_ entry: FolderTrust, index: Int, count: Int) -> some View {
        SettingsRow(title: (entry.folder as NSString).lastPathComponent, detail: entry.folder, divider: true) {
            HStack(spacing: 8) {
                Picker("", selection: Binding(
                    get: { entry.level },
                    set: { draft?.trust?[index].level = $0 }
                )) {
                    ForEach(FolderTrust.levels, id: \.id) { Text($0.title).tag($0.id) }
                }
                .labelsHidden()
                .fixedSize()
                Button {
                    draft?.trust?.remove(at: index)
                } label: {
                    Image(systemName: "minus.circle")
                }
                .buttonStyle(.plain)
                .foregroundStyle(Palette.muted)
                .help("Use default permission level")
            }
        }
    }

    private func hourRow(_ title: String, key: WritableKeyPath<Autopilot, String?>, fallback: String, divider: Bool) -> some View {
        SettingsRow(title: title, divider: divider) {
            Picker("", selection: Binding(
                get: { (draft?.autopilot ?? Autopilot())[keyPath: key] ?? fallback },
                set: { value in
                    var autopilot = draft?.autopilot ?? Autopilot()
                    autopilot[keyPath: key] = value
                    draft?.autopilot = autopilot
                }
            )) {
                ForEach(0..<24, id: \.self) { hour in
                    let value = String(format: "%02d:00", hour)
                    Text(value).tag(value)
                }
            }
            .labelsHidden()
            .fixedSize()
        }
    }

    private func autopilotRow(_ title: String, detail: String?, _ key: WritableKeyPath<Autopilot, Bool>, divider: Bool = true) -> some View {
        SettingsRow(title: title, detail: detail, divider: divider) {
            Toggle("", isOn: Binding(
                get: { (draft?.autopilot ?? Autopilot())[keyPath: key] },
                set: { on in
                    var autopilot = draft?.autopilot ?? Autopilot()
                    autopilot[keyPath: key] = on
                    draft?.autopilot = autopilot
                }
            ))
            .toggleStyle(.appSwitch)
            .labelsHidden()
        }
    }

    private func kindRow(_ title: String, _ key: WritableKeyPath<ApproveKinds, Bool>, divider: Bool = true) -> some View {
        SettingsRow(title: title, divider: divider) {
            Toggle("", isOn: Binding(
                get: { (draft?.approve ?? .all)[keyPath: key] },
                set: { on in
                    var kinds = draft?.approve ?? .all
                    kinds[keyPath: key] = on
                    draft?.approve = kinds
                }
            ))
            .toggleStyle(.appSwitch)
            .labelsHidden()
        }
    }

    static let asked = [
        "Deleting files",
        "Installing software",
        "Commits, pushes and anything else that changes git history",
        "Deploys and cloud changes",
        "Anything on the network",
        "Keys, tokens and credentials (no rule can allow these)",
        "Anything run as root (no rule can allow these)",
    ]
}

/// A rule as a line: what it does, to what, and where.
private struct PermissionRuleRow: View {
    let rule: PermissionRule
    let remove: () -> Void
    @State private var hovering = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text(rule.action == "allow" ? "Allow" : "Always ask")
                    .font(TextStyle.captionMedium)
                    .foregroundStyle(rule.action == "allow" ? Palette.ok : Palette.needsYouText)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(rule.action == "allow" ? Palette.ok.opacity(0.12) : Palette.needsYouWash, in: Capsule())
                Image(systemName: RuleKind.icon(rule.kind))
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.muted)
                    .help(RuleKind.title(rule.kind))
                Text(rule.pattern)
                    .font(Fonts.mono(12))
                    .foregroundStyle(Palette.text)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                Text(rule.folder.map { "in " + ($0 as NSString).lastPathComponent } ?? "everywhere")
                    .font(TextStyle.caption)
                    .foregroundStyle(Palette.faint)
                    .help(rule.folder ?? "Every agent")
                Spacer()
                Button(action: remove) {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(Palette.muted)
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .opacity(hovering ? 1 : 0)
                .help("Remove the rule")
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 9)
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
            Divider()
        }
    }
}

enum RuleKind {
    static let all = ["command", "edit", "read", "network", "any"]

    static func title(_ kind: String) -> String {
        switch kind {
        case "command": "Commands"
        case "edit": "Changing files"
        case "read": "Reading files"
        case "network": "Network"
        default: "Anything"
        }
    }

    static func icon(_ kind: String) -> String {
        switch kind {
        case "command": "terminal"
        case "edit": "pencil"
        case "read": "doc.text.magnifyingglass"
        case "network": "globe"
        default: "asterisk"
        }
    }

    static func placeholder(_ kind: String) -> String {
        switch kind {
        case "command": "npm run *"
        case "edit", "read": "docs/*"
        case "network": "https://api.example.com/*"
        default: "*.env"
        }
    }
}

/// Adding a rule: allow or always ask, for what, matching what, and where.
private struct NewRuleSheet: View {
    let add: (PermissionRule) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var action = "allow"
    @State private var kind = "command"
    @State private var pattern = ""
    @State private var folder: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("New Rule")
                .font(TextStyle.title)
                .foregroundStyle(Palette.text)
            Picker("", selection: $action) {
                Text("Allow").tag("allow")
                Text("Always ask").tag("ask")
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            VStack(alignment: .leading, spacing: 6) {
                Text("For")
                    .font(TextStyle.label)
                    .foregroundStyle(Palette.faint)
                Picker("", selection: $kind) {
                    ForEach(RuleKind.all, id: \.self) { Label(RuleKind.title($0), systemImage: RuleKind.icon($0)).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
            }
            VStack(alignment: .leading, spacing: 6) {
                Text(kind == "command" ? "Command" : kind == "network" ? "Address" : kind == "any" ? "Matching" : "Path")
                    .font(TextStyle.label)
                    .foregroundStyle(Palette.faint)
                TextField(RuleKind.placeholder(kind), text: $pattern)
                    .textFieldStyle(.roundedBorder)
                    .font(Fonts.mono(12.5))
                Text(hint)
                    .font(TextStyle.caption)
                    .foregroundStyle(problem == nil ? Palette.muted : Palette.errorText)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("Where")
                    .font(TextStyle.label)
                    .foregroundStyle(Palette.faint)
                HStack {
                    Text(folder.map { ($0 as NSString).abbreviatingWithTildeInPath } ?? "Every agent, in any folder")
                        .font(TextStyle.caption)
                        .foregroundStyle(Palette.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.head)
                    Spacer()
                    if folder != nil {
                        Button("Everywhere") { folder = nil }
                    }
                    Button("Choose a Folder…", action: chooseFolder)
                }
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .buttonStyle(.brandSecondary)
                    .keyboardShortcut(.cancelAction)
                Button("Add Rule") {
                    add(PermissionRule(action: action, kind: kind, pattern: pattern.trimmingCharacters(in: .whitespaces), folder: folder))
                    dismiss()
                }
                .buttonStyle(.brand)
                .keyboardShortcut(.defaultAction)
                .disabled(problem != nil)
            }
        }
        .padding(24)
        .frame(width: 460)
    }

    private var problem: String? {
        let trimmed = pattern.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { return "" }
        if action == "allow" && trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "*? ")).isEmpty {
            return "Pattern is too broad. Enter something more specific."
        }
        return nil
    }

    private var hint: String {
        if let problem, !problem.isEmpty { return problem }
        switch kind {
        case "command": return "Matched against each command: `npm run *` covers npm run build."
        case "edit", "read": return "Relative or full path, e.g. `docs/*` or `*.md`."
        case "network": return "URL the agent wants to access."
        default: return "Matches any command, path, or URL."
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.directoryURL = URL(fileURLWithPath: folder ?? NSHomeDirectory())
        panel.prompt = "Choose"
        if panel.runModal() == .OK, let url = panel.url { folder = url.path }
    }
}

/// "Try it": what Agentman would do with a command or path, under the
/// settings as saved.
private struct TryPermission: View {
    @Environment(AgentsStore.self) private var store
    @State private var kind = "command"
    @State private var target = ""
    @State private var folder = NSHomeDirectory()
    @State private var check: PermissionCheck?

    var body: some View {
        SettingsSection(title: "Test a rule", footer: "Tests against saved settings. Save your changes first.") {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Picker("", selection: $kind) {
                        ForEach(["command", "edit", "read", "network"], id: \.self) { Text(RuleKind.title($0)).tag($0) }
                    }
                    .labelsHidden()
                    .fixedSize()
                    TextField(kind == "command" ? "git push origin main" : kind == "network" ? "https://example.com" : "src/app.ts", text: $target)
                        .textFieldStyle(.roundedBorder)
                        .font(Fonts.mono(12))
                        .onSubmit(run)
                    Button("Check", action: run)
                        .disabled(target.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                HStack(spacing: 6) {
                    Text("For an agent in")
                        .font(TextStyle.caption)
                        .foregroundStyle(Palette.muted)
                    Menu((folder as NSString).abbreviatingWithTildeInPath) {
                        ForEach(store.folders.prefix(12)) { recent in
                            Button((recent.path as NSString).abbreviatingWithTildeInPath) { folder = recent.path }
                        }
                    }
                    .menuStyle(.button)
                    .buttonStyle(.plain)
                    .font(TextStyle.caption)
                    .foregroundStyle(Palette.textSecondary)
                    .fixedSize()
                }
                if let check {
                    Label {
                        Text(check.auto ? "Would auto-approve: \(check.summary)." : "Would ask you: \(check.reason ?? check.summary).")
                            .font(TextStyle.caption)
                            .foregroundStyle(Palette.text)
                    } icon: {
                        Image(systemName: check.auto ? "checkmark.circle.fill" : "hand.raised.fill")
                            .foregroundStyle(check.auto ? Palette.ok : Palette.needsYou)
                    }
                }
            }
            .padding(16)
        }
        .task { await store.loadFolders() }
    }

    private func run() {
        let target = target
        Task { check = await store.manager.checkPermission(kind: kind, target: target, folder: folder) }
    }
}

private struct RuleRow: View {
    let icon: String
    let tint: Color
    let text: String
    let divider: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(tint)
                    .frame(width: 16)
                Text(text)
                    .font(TextStyle.body)
                    .foregroundStyle(Palette.text)
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            if divider {
                Divider().padding(.leading, 42)
            }
        }
    }
}

/// How Agentman talks, and anything else it should know.
private struct PersonalityPage: View {
    @Binding var draft: ManagerSettings?

    var body: some View {
        if let binding = Binding($draft) {
            VStack(alignment: .trailing, spacing: 6) {
                SettingsSection(title: "Tone and style") {
                    editor(binding.style, height: 96)
                }
                Button("Reset to default style") { draft?.style = Choices.defaultStyle }
                    .buttonStyle(.link)
                    .font(TextStyle.caption)
            }
            SettingsSection(title: "Additional instructions",
                            footer: "Included in Agentman's prompt on every message. Put instructions for coding agents in Knowledge.") {
                editor(binding.instructions, height: 150)
            }
        }
    }

    private func editor(_ text: Binding<String>, height: CGFloat) -> some View {
        TextEditor(text: text)
            .font(TextStyle.body)
            .scrollContentBackground(.hidden)
            .padding(10)
            .frame(height: height)
    }
}

/// Appears when a page has changes, to save or undo them.
private struct SaveBar: View {
    @Environment(AgentsStore.self) private var store
    @Binding var draft: ManagerSettings?
    @State private var problem: String?
    @State private var saving = false

    var body: some View {
        HStack(spacing: 10) {
            Text(problem ?? "Unsaved changes")
                .font(TextStyle.caption)
                .foregroundStyle(problem == nil ? Palette.muted : Palette.errorText)
            Spacer()
            Button("Revert") { draft = store.manager.settings }
            Button("Save") {
                guard let draft else { return }
                saving = true
                Task {
                    problem = await store.manager.save(draft)
                    saving = false
                }
            }
            .keyboardShortcut("s", modifiers: .command)
            .buttonStyle(.brand)
            .disabled(saving)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }
}

/// Light, dark, or as the Mac is set; and the theme: today's, or the
/// website's look while it is being refined.
/// The look, as two small pictures of the window to pick from; light or
/// dark under them.
private struct AppearanceSection: View {
    @AppStorage("appearance") private var appearance = "system"

    var body: some View {
        @Bindable var choice = ThemeChoice.shared
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Theme").font(Fonts.sans(15, .semibold)).foregroundStyle(Palette.text)
                Text("Switch anytime without affecting your settings.").font(Fonts.sans(12)).foregroundStyle(Palette.muted)
            }
            HStack(spacing: 12) {
                LookCard(theme: .site, detail: "warm, bold borders", selected: choice.theme == .site) { choice.theme = .site }
                LookCard(theme: .classic, detail: "minimal, neutral grey", selected: choice.theme == .classic) { choice.theme = .classic }
            }
            SettingsRow(title: "Appearance", divider: false) {
                Segments(options: ["system", "light", "dark"], selection: $appearance) { Self.lookTitle($0) }
            }
        }
        .onChange(of: appearance) { _, now in Appearance.apply(now) }
    }

    private static func lookTitle(_ choice: String) -> String {
        switch choice {
        case "light": "Light"
        case "dark": "Dark"
        default: "Match System"
        }
    }
}

/// One look, drawn small: its sidebar and its page.
private struct LookCard: View {
    let theme: AppTheme
    let detail: String
    let selected: Bool
    let action: () -> Void

    var body: some View {
        let site = theme == .site
        Button(action: action) {
            VStack(alignment: .leading, spacing: 10) {
                ZStack(alignment: .topLeading) {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(site ? Color(light: 0xFCEFE4, dark: 0x2A2118) : Color(light: 0xF1F1F1, dark: 0x262626))
                    VStack(alignment: .leading, spacing: 4) {
                        RoundedRectangle(cornerRadius: 2).fill(Palette.text.opacity(0.85)).frame(width: 30, height: 5)
                        ForEach(0..<3, id: \.self) { _ in
                            RoundedRectangle(cornerRadius: 2).fill(Palette.text.opacity(0.12)).frame(width: 30, height: 4)
                        }
                    }
                    .padding(8)
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(Palette.surface)
                        .overlay {
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .strokeBorder(site ? Color(light: 0x3A332E, dark: 0xE8DDD2) : Palette.line, lineWidth: site ? 1.2 : 1)
                        }
                        .padding(.leading, 46)
                        .padding([.top, .trailing, .bottom], 6)
                }
                .frame(height: 76)
                HStack(spacing: 7) {
                    ZStack {
                        Circle().strokeBorder(selected ? Palette.text : Palette.faint, lineWidth: 1.2)
                        if selected {
                            Circle().fill(Palette.text)
                            Image(systemName: "checkmark").font(.system(size: 7, weight: .heavy)).foregroundStyle(Palette.surface)
                        }
                    }
                    .frame(width: 14, height: 14)
                    Text(theme.title).font(Fonts.sans(13, .semibold)).foregroundStyle(Palette.text)
                    Text(detail).font(Fonts.sans(12)).foregroundStyle(Palette.muted).lineLimit(1)
                }
            }
            .padding(8)
            .background(Palette.surface, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(selected ? Palette.text : AskInk.wellEdge, lineWidth: selected ? 1.6 : 1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(theme.title) look, \(detail)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// How a new task starts: which agent, and where it works.
private struct NewTaskSection: View {
    @AppStorage("newAgentKind") private var kind = "claude"
    @AppStorage("newTaskOnACopy") private var onACopy = false

    var body: some View {
        SettingsSection(title: "New tasks") {
            SettingsRow(title: "Default agent", detail: "Used when starting a new task unless you choose another.") {
                Menu {
                    ForEach(NewAgentView.kinds, id: \.self) { option in
                        Button(AgentName.of(option)) { kind = option }
                    }
                } label: {
                    HStack(spacing: 7) {
                        AgentMark(kind: kind, size: 13)
                        Text(AgentName.of(kind)).font(Fonts.sans(13)).foregroundStyle(Palette.text)
                        Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)).foregroundStyle(Palette.faint)
                    }
                    .padding(.horizontal, 10)
                    .frame(height: 28)
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(AskInk.wellEdge))
                    .contentShape(Rectangle())
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize()
            }
            SettingsRow(title: "Working directory", detail: "Worktree isolates changes on a separate branch until you commit.", divider: false) {
                Segments(options: [true, false], selection: $onACopy) { $0 ? "New worktree" : "Project folder" }
            }
        }
    }
}

enum Appearance {
    @MainActor static func apply(_ choice: String) {
        switch choice {
        case "light": NSApp.appearance = NSAppearance(named: .aqua)
        case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
        default: NSApp.appearance = nil
        }
    }
}

/// Voice prompts: Celery writes out what the user says. Agentman signs in to
/// their Celery account as a device of its own, with a code Celery emails;
/// the sign-in stays in the Mac's Keychain and never reaches the app.
struct VoiceSection: View {
    @Environment(AgentsStore.self) private var store
    @State private var account: VoiceAccount?
    @State private var email = ""
    @State private var code = ""
    @State private var requestId: String?
    @State private var busy = false
    @State private var problem: String?

    var body: some View {
        SettingsSection(title: "Voice input",
                        footer: "Use the mic button beside any message box on Mac or phone. Celery transcribes your speech and removes filler words without rephrasing.") {
            if account?.signedIn == true {
                SettingsRow(title: "Celery", detail: signedInDetail, divider: false) {
                    Button("Sign Out") { act(.voiceSignOut, nil) }
                        .disabled(busy)
                }
            } else if let requestId {
                SettingsRow(title: "Code", detail: "Celery emailed a code to \(email).", divider: false) {
                    HStack(spacing: 8) {
                        TextField("Code", text: $code)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 100)
                            .onSubmit { verify(requestId) }
                        Button("Sign In") { verify(requestId) }
                            .disabled(code.trimmingCharacters(in: .whitespaces).isEmpty || busy)
                        Button("Back") {
                            self.requestId = nil
                            code = ""
                        }
                        .buttonStyle(.link)
                    }
                }
            } else {
                SettingsRow(title: "Celery", detail: "Sign in to Celery to enable voice dictation.", divider: false) {
                    HStack(spacing: 8) {
                        // Verbatim: as a localized key, the example address
                        // became a mailto link.
                        TextField("", text: $email, prompt: Text(verbatim: "you@example.com"))
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 180)
                            .onSubmit(start)
                        Button("Send Code", action: start)
                            .disabled(!email.contains("@") || busy)
                    }
                }
            }
            if let problem {
                Text(problem)
                    .font(TextStyle.caption)
                    .foregroundStyle(Palette.errorText)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 18)
                    .padding(.bottom, 12)
            }
        }
        .task {
            if case .success(let found) = await store.voiceAccount() { account = found }
            #if DEBUG
            // For comparisons: AGENTMAN_TEST_VOICE=code or signedin.
            switch ProcessInfo.processInfo.environment["AGENTMAN_TEST_VOICE"] {
            case "code":
                email = "you@example.com"
                requestId = "test"
            case "signedin":
                account = VoiceAccount(signedIn: true, email: "you@example.com", plan: "pro")
            default:
                break
            }
            #endif
        }
    }

    private var signedInDetail: String {
        let who = account?.email.map { "Signed in as \($0)" } ?? "Signed in"
        guard let plan = account?.plan, !plan.isEmpty else { return who }
        return who + " · " + plan.capitalized + " plan"
    }

    private func start() {
        guard email.contains("@") else { return }
        act(.voiceSignInStart, VoiceSignIn(email: email.trimmingCharacters(in: .whitespaces)))
    }

    private func verify(_ requestId: String) {
        act(.voiceSignInVerify, VoiceSignIn(requestId: requestId, code: code.trimmingCharacters(in: .whitespaces)))
    }

    private func act(_ type: RequestType, _ step: VoiceSignIn?) {
        busy = true
        problem = nil
        Task {
            switch await store.voiceAccount(type, step) {
            case .success(let found):
                if let id = found.requestId, type == .voiceSignInStart {
                    requestId = id
                } else {
                    account = found
                    requestId = nil
                    code = ""
                }
            case .failure(let failure):
                problem = failure.message
            }
            busy = false
        }
    }
}

/// How the code editor takes keys.
struct EditorSection: View {
    @AppStorage("editorVim") private var vim = false
    @AppStorage(Autosave.key) private var autosaves = true
    @AppStorage("editorHints") private var hints = false
    /// Which kinds of file Agentman opens, as macOS says: Finder can change
    /// it too, so it is read again whenever the page shows.
    @State private var opens: Set<FileHandlers.Kind> = []
    @State private var problem: String?

    var body: some View {
        SettingsSection(title: "Editor",
                        footer: problem ?? "macOS will ask you to confirm each change. For other file types, set Agentman in Finder › Get Info › Open with › Change All.") {
            SettingsRow(title: "Save automatically",
                        detail: "A second after you stop typing, and when you leave the file or the window.") {
                Toggle("", isOn: $autosaves).toggleStyle(.appSwitch).labelsHidden()
            }
            SettingsRow(title: "Show types in the code",
                        detail: "Types and argument names you didn’t write, in grey. Double-click a type to add it. When this is off, hold ⌃⌥ to see them.") {
                Toggle("", isOn: $hints).toggleStyle(.appSwitch).labelsHidden()
            }
            SettingsRow(title: "Vim mode",
                        detail: "Enable Vim keybindings in the editor and file tree. Press ? in the tree for shortcuts.") {
                Toggle("", isOn: $vim).toggleStyle(.appSwitch).labelsHidden()
            }
            ForEach(FileHandlers.Kind.allCases) { kind in
                SettingsRow(title: kind.title, detail: kind.detail, divider: kind != FileHandlers.Kind.allCases.last) {
                    Toggle("", isOn: Binding(get: { opens.contains(kind) }, set: { set(kind, $0) }))
                        .toggleStyle(.appSwitch)
                        .labelsHidden()
                }
            }
        }
        .onAppear(perform: read)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in read() }
    }

    private func read() {
        opens = Set(FileHandlers.Kind.allCases.filter { FileHandlers.opens($0) })
    }

    private func set(_ kind: FileHandlers.Kind, _ on: Bool) {
        if on { opens.insert(kind) } else { opens.remove(kind) }
        Task {
            do {
                try await FileHandlers.set(kind, on: on)
                problem = nil
            } catch where FileHandlers.cancelled(error) {
                // No to macOS's question: the switch goes back as it was.
                problem = nil
            } catch {
                problem = "Couldn't set Agentman as the default app for \(kind == .markdown ? "Markdown" : "text") files: \(error.localizedDescription)"
            }
            read()
        }
    }
}

/// What happens to a Kraken file as it is saved. Only for a Mac that has
/// Kraken: to anyone else it says nothing.
struct KrakenSection: View {
    @AppStorage(Kraken.formatKey) private var formats = true
    @AppStorage(Kraken.importsKey) private var sortsImports = false

    var body: some View {
        SettingsSection(title: "Kraken", footer: "For .kr files. Runs when you press ⌘S, or leave a file that saves automatically. Never while you type.") {
            SettingsRow(title: "Format when saving",
                        detail: "Gives the code Kraken’s own style, as kraken fmt does.") {
                Toggle("", isOn: $formats).toggleStyle(.appSwitch).labelsHidden()
            }
            SettingsRow(title: "Sort imports when saving",
                        detail: "Also removes the imports nothing uses.", divider: false) {
                Toggle("", isOn: $sortsImports).toggleStyle(.appSwitch).labelsHidden()
            }
        }
    }
}

/// Which app and which am serve, and whether a newer one is out. The app
/// updates itself (AppUpdater), so its row says where that stands and checks
/// on request, and whether it updates to match a newer am serve without
/// asking (AppCatchUp); am serve's row (DaemonServeRow) says where the
/// daemon runs from and upgrades it.
struct AboutSection: View {
    private var updater: AppUpdater { .shared }
    @AppStorage(AppCatchUp.automaticKey) private var updateWithDaemon = false

    var body: some View {
        let app = Bundle.main.infoDictionary
        let version = (app?["CFBundleShortVersionString"] as? String) ?? "?"
        let build = (app?["CFBundleVersion"] as? String) ?? "?"
        SettingsSection(title: "About") {
            SettingsRow(title: "Agentman for Mac",
                        detail: AppUpdater.detail(updater.status, lastChecked: updater.lastChecked,
                                                  automatic: updater.checksAutomatically)) {
                HStack(spacing: 8) {
                    Text("\(version) (\(build))").font(TextStyle.caption).foregroundStyle(Palette.muted)
                    if updater.status != .off {
                        Button(AppUpdater.action(updater.status)) { updater.check() }
                            .disabled(!updater.canCheck)
                    }
                }
            }
            if updater.status != .off {
                SettingsRow(title: "Check for updates automatically",
                            detail: "Once a day, in the background.") {
                    Toggle("", isOn: Binding(get: { updater.checksAutomatically },
                                             set: { updater.checksAutomatically = $0 }))
                        .toggleStyle(.appSwitch)
                        .labelsHidden()
                }
                SettingsRow(title: "Update Agentman when am serve is newer",
                            detail: "Downloads matching updates automatically in the background and installs when you quit.") {
                    Toggle("", isOn: $updateWithDaemon)
                        .toggleStyle(.appSwitch)
                        .labelsHidden()
                }
            }
            DaemonServeRow()
        }
    }
}

/// When the Mac speaks up: which kinds, folders kept quiet, quiet hours,
/// and sound. The phone has its own, in its settings.
private struct NotificationsPage: View {
    @Environment(AgentsStore.self) private var store
    @AppStorage(NotificationPolicy.Key.finished) private var finished = true
    @AppStorage(NotificationPolicy.Key.needsYou) private var needsYou = true
    @AppStorage(NotificationPolicy.Key.agentman) private var agentman = true
    @AppStorage(NotificationPolicy.Key.notes) private var notes = true
    @AppStorage(NotificationPolicy.Key.sound) private var sound = true
    @AppStorage(NotificationPolicy.Key.quiet) private var quiet = false
    @AppStorage(NotificationPolicy.Key.quietStart) private var quietStart = NotificationPolicy.defaultQuietStart
    @AppStorage(NotificationPolicy.Key.quietEnd) private var quietEnd = NotificationPolicy.defaultQuietEnd
    @AppStorage(NotificationPolicy.Key.quietLetsNeedsYou) private var quietLetsNeedsYou = true
    @AppStorage(NotificationPolicy.Key.everyAgent) private var everyAgent = false
    @State private var muted: [String] = NotificationPolicy.mutedFolders()
    @AppStorage("awaySummary") private var awaySummary = true
    @AppStorage("awayMinutes") private var awayMinutes = 15.0

    var body: some View {
        SettingsSection(title: "Agentman") {
            toggle("Agentman messages", "Replies and summaries while you're away from the app.", $agentman)
            toggle("Note suggestions", "Silent notification when Agentman suggests a note.", $notes, divider: false)
        }
        SettingsSection(title: "Agents", footer: "Muted for the thread you're currently viewing. While Agentman is active, it filters agent updates—enable direct notifications below or per agent in the sidebar.") {
            toggle("Agent finishes", "Notify when an agent finishes a turn, showing its last message.", $finished)
            toggle("Agent needs input", "Notify when an agent waits for approval or a question.", $needsYou)
            toggle("Direct notifications from all agents", "Receive notifications directly from each agent in addition to Agentman.", $everyAgent, divider: false)
        }
        if !ProjectPrefs.shared.spaces.isEmpty {
            SettingsSection(title: "Spaces", footer: "When this is off, only agents in the space you're in notify you, on this Mac and on your phones. In All, every agent does.") {
                toggle("Notifications from every space", "Hear from agents in spaces you're not in.",
                       Binding(get: { ProjectPrefs.shared.notifyAllSpaces }, set: { ProjectPrefs.shared.setNotifyAllSpaces($0) }),
                       divider: false)
            }
        }
        SettingsSection(title: "Quiet hours", footer: "Other notifications are muted during quiet hours and stay available in the app.") {
            toggle("Use quiet hours", nil, $quiet)
            SettingsRow(title: "From", divider: true) {
                HStack(spacing: 8) {
                    timePicker($quietStart)
                    Text("to").font(TextStyle.caption).foregroundStyle(Palette.muted)
                    timePicker($quietEnd)
                }
            }
            .disabled(!quiet)
            .opacity(quiet ? 1 : 0.5)
            toggle("Still tell me when an agent needs me", nil, $quietLetsNeedsYou, divider: false)
                .disabled(!quiet)
                .opacity(quiet ? 1 : 0.5)
        }
        SettingsSection(title: "Muted folders", footer: "Agents working in these folders, or in folders inside them, don't notify. You can also mute a folder from its name in the sidebar.") {
            if muted.isEmpty {
                HStack {
                    Text("None")
                        .font(TextStyle.caption)
                        .foregroundStyle(Palette.muted)
                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 11)
                Divider()
            }
            ForEach(muted, id: \.self) { folder in
                VStack(spacing: 0) {
                    HStack(spacing: 10) {
                        Image(systemName: "bell.slash")
                            .font(.system(size: 11))
                            .foregroundStyle(Palette.muted)
                        Text((folder as NSString).abbreviatingWithTildeInPath)
                            .font(TextStyle.body)
                            .foregroundStyle(Palette.text)
                            .lineLimit(1)
                            .truncationMode(.head)
                        Spacer()
                        Button("Unmute") { setMuted(folder, false) }
                            .buttonStyle(.link)
                            .font(TextStyle.caption)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    Divider()
                }
            }
            HStack {
                Menu("Mute a Folder…") {
                    ForEach(store.folders.prefix(15).filter { !muted.contains($0.path) }) { folder in
                        Button((folder.path as NSString).abbreviatingWithTildeInPath) { setMuted(folder.path, true) }
                    }
                    Divider()
                    Button("Choose…") {
                        let panel = NSOpenPanel()
                        panel.canChooseDirectories = true
                        panel.canChooseFiles = false
                        panel.directoryURL = URL(fileURLWithPath: NSHomeDirectory())
                        panel.prompt = "Mute"
                        if panel.runModal() == .OK, let url = panel.url { setMuted(url.path, true) }
                    }
                }
                .menuStyle(.button)
                .fixedSize()
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
        }
        .task { await store.loadFolders() }
        SettingsSection(title: "While you were away", footer: "Show a summary of agent activity when you return after being away or waking your Mac.") {
            toggle("Show summary on return", nil, $awaySummary)
            SettingsRow(title: "After being away for", divider: false) {
                Picker("", selection: $awayMinutes) {
                    Text("10 minutes").tag(10.0)
                    Text("15 minutes").tag(15.0)
                    Text("30 minutes").tag(30.0)
                    Text("1 hour").tag(60.0)
                    Text("2 hours").tag(120.0)
                }
                .labelsHidden()
                .fixedSize()
            }
            .disabled(!awaySummary)
            .opacity(awaySummary ? 1 : 0.5)
        }
        SettingsSection(title: "Sound") {
            toggle("Play a sound", "Play a sound for notifications (except note suggestions).", $sound, divider: false)
        }
    }

    private func toggle(_ title: String, _ detail: String?, _ value: Binding<Bool>, divider: Bool = true) -> some View {
        SettingsRow(title: title, detail: detail, divider: divider) {
            Toggle("", isOn: value).toggleStyle(.appSwitch).labelsHidden()
        }
    }

    /// Minutes after midnight, as a time of day.
    private func timePicker(_ minutes: Binding<Int>) -> some View {
        DatePicker("", selection: Binding(
            get: { Calendar.current.startOfDay(for: Date()).addingTimeInterval(TimeInterval(minutes.wrappedValue * 60)) },
            set: { date in
                let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
                minutes.wrappedValue = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
            }
        ), displayedComponents: .hourAndMinute)
        .labelsHidden()
        .datePickerStyle(.field)
        .fixedSize()
    }

    private func setMuted(_ folder: String, _ on: Bool) {
        NotificationPolicy.setMuted(folder, on)
        muted = NotificationPolicy.mutedFolders()
    }
}

/// The first run's screens again, from the start: setting up runs only if
/// something needs it.
private struct WelcomeAgainSection: View {
    @Environment(AgentsStore.self) private var store
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        SettingsSection(title: "Welcome") {
            SettingsRow(title: "Replay welcome guide",
                        detail: "Walk through the onboarding screens again without changing your existing setup.", divider: false) {
                Button("Show") {
                    store.onboarding.begin(replaying: true)
                    openWindow(id: "main")
                }
                .buttonStyle(.brandSecondary)
            }
        }
    }
}

/// Parts of the app kept in its code but not shown: the Board and Autopilot,
/// hidden in the redesign (2026-11-30) because nobody used them.
enum HiddenFeatures {
    static let autopilot = false
}
