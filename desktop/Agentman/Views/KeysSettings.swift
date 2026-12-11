import AppKit
import SwiftUI

/// The API keys Agentman hands to agents: their names, what they are for,
/// and when Agentman may give one without asking. Values go into the
/// Keychain and are never shown again.
struct KeysSettings: View {
    @Environment(AgentsStore.self) private var store
    @State private var editing: KeyDraft?

    private var manager: ManagerStore { store.manager }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Keys")
                            .font(TextStyle.display)
                            .foregroundStyle(Palette.text)
                        Text("API keys for Agentman and secrets shared with your agents. Stored in macOS Keychain and never displayed again.")
                            .font(TextStyle.caption)
                            .foregroundStyle(Palette.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 16)
                    Button {
                        editing = KeyDraft()
                    } label: {
                        Label("Add key", systemImage: "plus")
                    }
                }

                // Harness powering Agentman (API keys below are optional while using a harness).
                let settings = manager.settings
                SettingsSection(
                    title: "Agentman",
                    footer: manager.selectedSubscription == "api_key"
                        ? "Agentman is set to API key mode and uses the key below."
                        : "Agentman is powered by \(manager.activeHarnessLabel). API keys below are optional."
                ) {
                    SettingsRow(title: "Harness", detail: "Pick which installed agent CLI powers Agentman, or switch to an API key.", divider: false) {
                        ManagerHarnessMenu(style: .setting, edge: .trailing)
                    }
                }
                KeySection(provider: "anthropic", saved: settings?.anthropicKeySet ?? settings?.keySet == true)
                KeySection(provider: "gemini", saved: settings?.geminiKeySet == true)

                Text("For your agents")
                    .font(TextStyle.captionMedium)
                    .foregroundStyle(Palette.muted)
                    .padding(.leading, 4)
                    .padding(.bottom, -10)
                if manager.keys.isEmpty {
                    Text("No keys yet")
                        .font(TextStyle.caption)
                        .foregroundStyle(Palette.muted)
                        .frame(maxWidth: .infinity, minHeight: 120)
                        .edged(12, depth: 2)
                } else {
                    SettingsSection {
                        ForEach(Array(manager.keys.enumerated()), id: \.element.id) { index, key in
                            SettingsRow(title: key.name,
                                        detail: [key.description, Self.ruleText(key)].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "),
                                        divider: index < manager.keys.count - 1) {
                                HStack(spacing: 10) {
                                    if !key.set {
                                        Text("No value")
                                            .font(TextStyle.caption)
                                            .foregroundStyle(Palette.needsYouText)
                                    }
                                    Button("Edit") { editing = KeyDraft(key) }
                                }
                            }
                        }
                    }
                }
                Text("Agents can request keys through Agentman. Keys are written to the project's .env file only if git ignores it.")
                    .font(TextStyle.caption)
                    .foregroundStyle(Palette.muted)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 4)
                    .padding(.top, -10)

                // Agentman's own sign-in for voice prompts, apart from the
                // keys it hands to agents.
                VoiceSection()
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 26)
        }
        .task {
            await manager.loadKeys()
            #if DEBUG
            // For comparisons: AGENTMAN_TEST_SHEET=key, or key:<NAME> to edit one.
            if let sheet = ProcessInfo.processInfo.environment["AGENTMAN_TEST_SHEET"] {
                if sheet == "key" {
                    editing = KeyDraft()
                } else if sheet.hasPrefix("key:"), let key = manager.keys.first(where: { $0.name == sheet.dropFirst(4) }) {
                    editing = KeyDraft(key)
                }
            }
            #endif
        }
        .sheet(item: $editing) { draft in
            KeyEditor(draft: draft)
        }
    }

    static func ruleText(_ key: Key) -> String {
        switch key.rule {
        case "ask": "Ask every time"
        case "projects":
            "Only " + (key.projects ?? []).map { ($0 as NSString).lastPathComponent }.joined(separator: ", ")
        default: "Any agent"
        }
    }
}

/// A key being added or edited.
private struct KeyDraft: Identifiable {
    var id = UUID()
    var name = ""
    var value = ""
    var description = ""
    var rule = "auto"
    var projects: [String] = []
    var original: Key?

    init() {}

    init(_ key: Key) {
        name = key.name
        description = key.description ?? ""
        rule = key.rule
        projects = key.projects ?? []
        original = key
    }

    var key: Key {
        Key(name: name, description: description, rule: rule, projects: rule == "projects" ? projects : nil,
            set: original?.set ?? false, updatedAt: 0)
    }
}

private struct KeyEditor: View {
    @Environment(AgentsStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State var draft: KeyDraft
    @State private var problem: String?
    @State private var busy = false

    var body: some View {
        Form {
            LabeledContent("Name") {
                TextField("", text: $draft.name, prompt: Text("ELEVENLABS_API_KEY"))
                    .font(TextStyle.code)
                    .multilineTextAlignment(.trailing)
                    .disabled(draft.original != nil)
            }
            LabeledContent("Value") {
                SecureField("", text: $draft.value,
                            prompt: Text(draft.original?.set == true ? "Leave blank to keep existing value" : "Paste key"))
                    .font(TextStyle.code)
                    .multilineTextAlignment(.trailing)
            }
            TextField("Description", text: $draft.description, prompt: Text("Voices for the launch videos"))
            Picker("Access", selection: $draft.rule) {
                Text("Any agent").tag("auto")
                Text("Specific folders only").tag("projects")
                Text("Ask every time").tag("ask")
            }
            if draft.rule == "projects" {
                ForEach(draft.projects, id: \.self) { folder in
                    HStack {
                        Text(folder).font(TextStyle.caption).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Button {
                            draft.projects.removeAll { $0 == folder }
                        } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(.borderless)
                    }
                }
                Button("Add a folder…", action: addFolder)
            }
            if let problem {
                Text(problem)
                    .font(TextStyle.caption)
                    .foregroundStyle(Palette.errorText)
            }
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .toolbar {
            if let original = draft.original {
                ToolbarItem(placement: .destructiveAction) {
                    Button("Delete", role: .destructive) {
                        act { await store.manager.delete(original) }
                    }
                }
            }
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { dismiss() }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    act { await store.manager.save(draft.key, value: draft.value.trimmingCharacters(in: .whitespacesAndNewlines)) }
                }
                .disabled(busy || draft.name.isEmpty || (draft.original == nil && draft.value.isEmpty))
            }
        }
    }

    private func addFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        if panel.runModal() == .OK {
            for url in panel.urls where !draft.projects.contains(url.path) {
                draft.projects.append(url.path)
            }
        }
    }

    private func act(_ work: @escaping () async -> String?) {
        busy = true
        Task {
            problem = await work()
            busy = false
            if problem == nil { dismiss() }
        }
    }
}
