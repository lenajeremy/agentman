import SwiftUI

/// The relay this Mac reaches its phones through: Agentman's, or the user's
/// own, switched to here. It is the Mac's to choose, as the codes it shows
/// point to it. Switching lets every paired phone go, as a pairing lives on
/// its relay, and the daemon starts again on the new one.
struct RelayCard: View {
    @Environment(AgentsStore.self) private var store
    @State private var editing: Bool
    @State private var address: String
    /// The last answer, and the address it was for.
    @State private var checked: RelayInfo?
    @State private var checkedAddress: String
    @State private var checkAttempt = 0
    @State private var switching = false
    @State private var confirmingBack = false
    @State private var problem: String?
    @FocusState private var focused: Bool
    /// False for pictures, which hold what they show.
    private let asks: Bool

    private struct CheckKey: Equatable {
        var address: String
        var attempt: Int
    }

    init(editing address: String? = nil, checked: RelayInfo? = nil, problem: String? = nil) {
        _editing = State(initialValue: address != nil)
        _address = State(initialValue: address ?? "")
        _checked = State(initialValue: checked)
        _checkedAddress = State(initialValue: checked == nil ? "" : address ?? "")
        _problem = State(initialValue: problem)
        asks = address == nil && checked == nil && problem == nil
    }

    var body: some View {
        if let relay = store.relay {
            PhoneCard {
                if editing { form(relay) } else { row(relay) }
            }
            .onChange(of: relay) { _, updated in
                if editing, updated.fixedBy != nil || updated.off == true {
                    close()
                }
            }
        }
    }

    // MARK: The row

    private func row(_ relay: RelayInfo) -> some View {
        HStack(alignment: .center, spacing: 12) {
            glyph
            VStack(alignment: .leading, spacing: 2) {
                Text("Relay server")
                    .font(Fonts.sans(13.5, .semibold))
                    .foregroundStyle(Palette.text)
                Text(problem ?? Self.detail(relay))
                    .font(Fonts.sans(12))
                    .foregroundStyle(problem == nil ? Palette.muted : Palette.errorText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if switching {
                Loader(size: 11)
            } else if relay.fixedBy == nil, relay.off != true {
                if relay.isDefault == true {
                    SmallButton(title: "Use custom…") { open(prefill: "") }
                } else {
                    HStack(spacing: 8) {
                        SmallButton(title: "Use default…") { confirmingBack = true }
                        SmallButton(title: "Change…") { open(prefill: relay.url) }
                    }
                }
            }
        }
        .padding(14)
        .confirmationDialog("Switch to the default relay?", isPresented: $confirmingBack) {
            Button("Use Default Relay", role: .destructive) { Task { await switchTo("") } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(Self.goingBack(phones: phones))
        }
    }

    // MARK: The form

    private func form(_ relay: RelayInfo) -> some View {
        HStack(alignment: .top, spacing: 12) {
            glyph
            VStack(alignment: .leading, spacing: 0) {
                Text(relay.isOwn ? "Change relay server" : "Use a custom relay")
                    .font(Fonts.sans(13.5, .semibold))
                    .foregroundStyle(Palette.text)
                Text(relay.isOwn
                    ? "Connect phones through a different relay server."
                    : "Connect phones through your own relay server instead of Agentman's.")
                    .font(Fonts.sans(12))
                    .foregroundStyle(Palette.muted)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 2)
                Text("Server URL")
                    .font(Fonts.sans(12, .medium))
                    .foregroundStyle(Palette.text)
                    .padding(.top, 14)
                // Verbatim: as a localized key, the example URL renders as a blue underlined link.
                TextField("", text: $address, prompt: Text(verbatim: "https://relay.example.com").foregroundStyle(Palette.faint))
                    .textFieldStyle(.plain)
                    .font(Fonts.mono(13))
                    .foregroundStyle(Palette.text)
                    .focused($focused)
                    .disabled(switching)
                    .onSubmit { if canSwitch(relay) { Task { await switchTo(address) } } }
                    .padding(.horizontal, 11)
                    .frame(height: 34)
                    .background(Palette.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(focused || !asks ? Palette.text.opacity(0.75) : Palette.edge, lineWidth: focused || !asks ? 1.2 : Palette.edgeWidth)
                    )
                    .padding(.top, 6)
                checkLine(relay)
                    .padding(.top, 8)
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.circle")
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.muted)
                        .padding(.top, 1)
                    Text(checked?.isDefault == true ? Self.goingBack(phones: phones) : Self.warning(phones: phones))
                        .font(Fonts.sans(12))
                        .foregroundStyle(Palette.textSecondary)
                        .lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(Palette.fill.opacity(0.45), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .padding(.top, 12)
                HStack(spacing: 8) {
                    if let problem {
                        Text(problem)
                            .font(TextStyle.caption)
                            .foregroundStyle(Palette.errorText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 8)
                    if switching {
                        Loader(size: 11)
                        Text("Switching…").font(TextStyle.caption).foregroundStyle(Palette.muted)
                    } else {
                        SmallButton(title: "Cancel") { close() }
                        SmallButton(title: "Switch relay", primary: true) { Task { await switchTo(address) } }
                            .disabled(!canSwitch(relay))
                            .opacity(canSwitch(relay) ? 1 : 0.5)
                    }
                }
                .padding(.top, 14)
            }
        }
        .padding(14)
        .onAppear { if asks { focused = true } }
        .onChange(of: address) { _, next in
            problem = nil
            checkAttempt = 0
            if next.trimmingCharacters(in: .whitespaces).isEmpty {
                checked = nil
                checkedAddress = ""
            }
        }
        .task(id: CheckKey(address: address.trimmingCharacters(in: .whitespaces), attempt: checkAttempt)) {
            await check()
        }
    }

    /// What asking the address said: nothing until there is one, then
    /// checking, then whether it answers.
    @ViewBuilder private func checkLine(_ relay: RelayInfo) -> some View {
        let typed = address.trimmingCharacters(in: .whitespaces)
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            if typed.isEmpty {
                Text("Enter the public URL of your relay server.")
                    .foregroundStyle(Palette.faint)
                    .fixedSize(horizontal: false, vertical: true)
            } else if let checked, checkedAddress == typed {
                if checked.ok == true {
                    Image(systemName: "checkmark").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(Palette.ok)
                    Text(Self.answer(checked, current: relay))
                        .foregroundStyle(Palette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Image(systemName: "xmark").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(Palette.errorText)
                    Text(checked.error ?? "Couldn't reach this server.")
                        .foregroundStyle(Palette.errorText)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    if !switching {
                        Button("Try again") {
                            self.checked = nil
                            checkedAddress = ""
                            checkAttempt += 1
                        }
                        .buttonStyle(.plain)
                        .font(Fonts.sans(12, .medium))
                        .foregroundStyle(Palette.textSecondary)
                        .underline()
                        .fixedSize()
                    }
                }
            } else {
                Loader(size: 9)
                Text("Checking…").foregroundStyle(Palette.muted)
            }
        }
        .font(Fonts.sans(12))
        .frame(minHeight: 16, alignment: .leading)
    }

    private var glyph: some View {
        Image(systemName: "globe")
            .font(.system(size: 14))
            .foregroundStyle(Palette.muted)
            .frame(width: 30, height: 30)
            .background(AskInk.chip, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
    }

    private var phones: Int { store.devices?.count ?? 0 }

    private func canSwitch(_ relay: RelayInfo) -> Bool {
        guard !switching, let checked, checked.ok == true,
              checkedAddress == address.trimmingCharacters(in: .whitespaces) else { return false }
        return checked.url.lowercased() != relay.url.lowercased()
    }

    // MARK: Doing

    private func open(prefill: String) {
        address = prefill
        checked = nil
        checkedAddress = ""
        checkAttempt = 0
        problem = nil
        editing = true
    }

    private func close() {
        editing = false
        address = ""
        checked = nil
        checkedAddress = ""
        checkAttempt = 0
        problem = nil
    }

    /// Asks the address once typing pauses (or immediately on an explicit retry).
    private func check() async {
        guard asks else { return }
        let typed = address.trimmingCharacters(in: .whitespaces)
        guard !typed.isEmpty else { return }
        if checkAttempt == 0 {
            try? await Task.sleep(for: .milliseconds(450))
            guard !Task.isCancelled else { return }
        }
        let answer = await store.checkRelay(typed)
        guard !Task.isCancelled else { return }
        checked = answer
        checkedAddress = typed
    }

    private func switchTo(_ target: String) async {
        switching = true
        problem = nil
        do {
            try await store.switchRelay(to: target.trimmingCharacters(in: .whitespaces))
            close()
        } catch {
            problem = error.localizedDescription
        }
        switching = false
    }

    // MARK: Words

    static func detail(_ relay: RelayInfo) -> String {
        if relay.off == true {
            if let fixedBy = relay.fixedBy {
                return "Off (set by \(fixedBy)). Phones can't connect without a relay."
            }
            return "Off. Phones can't connect without a relay."
        }
        if let fixedBy = relay.fixedBy {
            return "\(relay.host) (set by \(fixedBy)). Change it there to switch."
        }
        if relay.isDefault == true {
            return "Default Agentman relay."
        }
        return "\(relay.host) (custom). Scan a QR code above to pair a phone."
    }

    static func answer(_ checked: RelayInfo, current: RelayInfo) -> String {
        if checked.url.lowercased() == current.url.lowercased() {
            return "Connected. Already using this relay."
        }
        if checked.isDefault == true {
            return "Connected. This is the default Agentman relay."
        }
        // Show release versions; skip "dev" or commit hashes.
        guard let version = checked.version, version.range(of: #"^v?\d+\.\d+"#, options: .regularExpression) != nil else {
            return "Connected. Valid Agentman relay."
        }
        return "Connected. Agentman relay \(version.hasPrefix("v") ? String(version.dropFirst()) : version)."
    }

    static func warning(phones: Int) -> String {
        let typing = "Manual code entry only works with the default relay. Custom relays require scanning the QR code."
        switch phones {
        case 0: return typing
        case 1: return "Your phone will be disconnected until you scan the new QR code. " + typing
        default: return "Your \(phones) phones will be disconnected until you scan the new QR code. " + typing
        }
    }

    static func goingBack(phones: Int) -> String {
        switch phones {
        case 0: return "Phones will connect through Agentman's default relay."
        case 1: return "Your phone will be disconnected and will need to pair again."
        default: return "Your \(phones) phones will be disconnected and will need to pair again."
        }
    }
}
