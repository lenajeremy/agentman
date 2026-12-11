import CoreImage.CIFilterBuiltins
import SwiftUI

/// The phones and tablets that reach this Mac, and pairing another, laid out
/// as T3 Code's Connections page: a one-time code made on the page, shown as
/// a QR to scan beside the digits to type, and each device below with how it
/// is connected.
struct DevicesSettings: View {
    @Environment(AgentsStore.self) private var store
    @State private var pairing: Bool
    /// What the pairing panel and the relay show in pictures of the page.
    private let shown: PairingPanel?
    private let relay: RelayCard?

    init(pairing: PairingPanel? = nil, relay: RelayCard? = nil) {
        _pairing = State(initialValue: pairing != nil)
        shown = pairing
        self.relay = relay
    }

    var body: some View {
        SettingsPageView(title: "Your phone") {
            VStack(alignment: .leading, spacing: 4) {
                Text("Your phone").font(Fonts.sans(15, .semibold)).foregroundStyle(Palette.text)
                Text("See and answer your agents from anywhere. Only this Mac and your phones can read what they say.")
                    .font(Fonts.sans(12))
                    .foregroundStyle(Palette.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            VStack(spacing: 14) {
                // The phones paired with this Mac.
                if let devices = store.devices, !devices.isEmpty {
                    PhoneCard {
                        ForEach(Array(devices.enumerated()), id: \.element.id) { index, device in
                            DeviceRow(device: device, divider: index < devices.count - 1)
                        }
                    }
                } else if store.devices == nil {
                    PhoneCard {
                        HStack(spacing: 10) {
                            Loader(size: 11)
                            Text("Looking…").font(TextStyle.caption).foregroundStyle(Palette.muted)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(14)
                    }
                }
                // Adding one: its code, when asked for.
                PhoneCard {
                    HStack(alignment: .center, spacing: 16) {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(AskInk.wellEdge)
                            .frame(width: 64, height: 64)
                            .overlay { Image(systemName: "qrcode").font(.system(size: 28, weight: .light)).foregroundStyle(Palette.muted) }
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Add a phone").font(Fonts.sans(13.5, .semibold)).foregroundStyle(Palette.text)
                            Text(store.relay?.isOwn == true
                                ? "Open the Agentman app on your phone and scan the code this shows."
                                : "Open the Agentman app on your phone and scan the code this shows, or type the numbers under it.")
                                .font(Fonts.sans(12))
                                .foregroundStyle(Palette.muted)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 8)
                        if pairing {
                            SmallButton(title: "Cancel") { pairing = false }
                        } else {
                            SmallButton(title: "Show a code", symbol: "qrcode") { pairing = true }
                        }
                    }
                    .padding(14)
                    if pairing {
                        Rectangle().fill(AskInk.hairline).frame(height: 1)
                        (shown ?? PairingPanel(onDone: { pairing = false }))
                            .padding(14)
                    }
                }
                relay ?? RelayCard()
                ResetPairingsRow()
            }
        }
        .task(id: store.status) {
            guard shown == nil, relay == nil, store.status == .connected else { return }
            await store.loadDevices()
            await store.loadRelay()
        }
        .onChange(of: store.relay?.url) { old, new in
            // A QR code minted before a relay switch points at the old relay
            // and identity; close it so the next scan uses a fresh code.
            if shown == nil, old != nil, old != new { pairing = false }
        }
        .onAppear { takeRequest(store.pairingRequested) }
        .onChange(of: store.pairingRequested) { _, requested in takeRequest(requested) }
    }

    /// The palette's Connect a Device opens the page pairing.
    private func takeRequest(_ requested: Bool) {
        guard requested else { return }
        store.pairingRequested = false
        pairing = true
    }
}

/// How a device is named and drawn: its own name where it gave one.
enum DeviceLabel {
    static func name(_ device: Device) -> String {
        if let name = device.name, !name.isEmpty { return name }
        if let model = device.model, !model.isEmpty { return model }
        return device.platform == "android" ? "Android phone" : "Phone"
    }

    static func symbol(_ device: Device) -> String {
        if device.model?.localizedCaseInsensitiveContains("ipad") == true { return "ipad" }
        if device.platform == "ios" || device.model?.localizedCaseInsensitiveContains("iphone") == true { return "iphone" }
        return "smartphone"
    }

    /// "Connected", or when it last was, and when it was added.
    static func detail(_ device: Device, now: Date = .now) -> String {
        let added = "Added " + date(device.firstSeen).formatted(.dateTime.day().month(.abbreviated))
        if device.connected == true { return "Connected · " + added }
        let seen = Relative.short(date(device.lastSeen), now: now)
        return (seen == "now" ? "Last connected just now" : "Last connected \(seen) ago") + " · " + added
    }

    private static func date(_ millis: Int64) -> Date { Date(timeIntervalSince1970: Double(millis) / 1000) }
}

/// A card on the phone page: white, with a light line around it.
struct PhoneCard<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        VStack(spacing: 0) { content }
            .background(Palette.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(AskInk.wellEdge))
    }
}

/// Whether what a device and this Mac say to each other is sealed from the
/// relay: a phone with an app from before sealing isn't, until it updates.
private struct EncryptionLabel: View {
    let encrypted: Bool

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: encrypted ? "lock.fill" : "lock.open")
                .font(.system(size: 9.5, weight: .semibold))
            Text(encrypted ? "End-to-end encrypted" : "Not encrypted · update Agentman on it")
                .font(TextStyle.caption)
        }
        .foregroundStyle(encrypted ? Palette.muted : Palette.needsYouText)
        .help(encrypted
            ? "What it and this Mac say to each other, the relay between them can't read."
            : "Its app is from before encryption, so the relay can read what it and this Mac say. It's encrypted once it updates.")
    }
}

private struct DeviceRow: View {
    @Environment(AgentsStore.self) private var store
    let device: Device
    var divider: Bool
    @State private var confirming = false
    @State private var removing = false
    @State private var problem: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: DeviceLabel.symbol(device))
                    .font(.system(size: 14))
                    .foregroundStyle(Palette.muted)
                    .frame(width: 30, height: 30)
                    .background(AskInk.chip, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(DeviceLabel.name(device))
                            .font(TextStyle.bodyMedium)
                            .foregroundStyle(Palette.text)
                        if let model = device.model, device.name != nil, model != device.name {
                            Text(model)
                                .font(.system(size: 10.5))
                                .foregroundStyle(Palette.muted)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1.5)
                                .background(Palette.fill.opacity(0.6), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Palette.line))
                        }
                    }
                    HStack(spacing: 6) {
                        Circle()
                            .fill(device.connected == true ? Palette.ok : Palette.faint.opacity(0.6))
                            .frame(width: 6, height: 6)
                        Text(DeviceLabel.detail(device))
                            .font(TextStyle.caption)
                            .foregroundStyle(Palette.muted)
                    }
                    EncryptionLabel(encrypted: device.encrypted == true)
                    if let problem {
                        Text(problem)
                            .font(TextStyle.caption)
                            .foregroundStyle(Palette.errorText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 8)
                if removing {
                    Loader(size: 11)
                } else {
                    SmallButton(title: "Remove…") { confirming = true }
                        .help("Cut \(DeviceLabel.name(device)) off from this Mac")
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 11)
            .confirmationDialog("Remove \(DeviceLabel.name(device))?", isPresented: $confirming) {
                Button("Remove", role: .destructive) { Task { await remove() } }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("It loses access to this Mac's agents at once, and its notifications stop. To use it again, pair it again.")
            }
            if divider {
                Rectangle().fill(Palette.line).frame(height: 1).padding(.leading, 50)
            }
        }
    }
}

extension DeviceRow {
    private func remove() async {
        removing = true
        problem = nil
        do {
            try await store.removeDevice(device.id)
        } catch {
            problem = error.localizedDescription
        }
        removing = false
    }
}

/// Cutting off every device at once: for a phone that was lost before this
/// Mac could see it again, which can't be removed by itself, or whenever in
/// doubt.
private struct ResetPairingsRow: View {
    @Environment(AgentsStore.self) private var store
    @State private var confirming = false
    @State private var resetting = false
    @State private var problem: String?

    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Lost a phone?")
                    .font(Fonts.sans(13.5, .medium))
                    .foregroundStyle(Palette.text)
                Text(problem ?? "Disconnect every phone at once. You'll scan again on the ones you keep.")
                    .font(TextStyle.caption)
                    .foregroundStyle(problem == nil ? Palette.muted : Palette.errorText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if resetting {
                Loader(size: 11)
            } else {
                Button("Reset all phones…") { confirming = true }
                    .buttonStyle(.plain)
                    .font(Fonts.sans(12.5, .medium))
                    .foregroundStyle(Palette.needsYouText)
                    .padding(.horizontal, 10)
                    .frame(height: 26)
                    .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Palette.needsYouEdge))
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 13)
        .confirmationDialog("Reset all pairings?", isPresented: $confirming) {
            Button("Reset All Pairings", role: .destructive) { Task { await reset() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Every device paired with this Mac loses access to its agents at once, and its notifications stop. You'll need to pair each one you want again.")
        }
    }

    private func reset() async {
        resetting = true
        problem = nil
        do {
            try await store.resetPairings()
        } catch {
            problem = error.localizedDescription
        }
        resetting = false
    }
}

/// Pairing, on the page: the code as a QR beside the digits to type, a new
/// one as each runs out, until a device comes in.
struct PairingPanel: View {
    @Environment(AgentsStore.self) private var store
    @State private var code: PairCode?
    @State private var problem: String?
    @State private var connected: Device?
    /// The devices connected when pairing began: one connecting after is the
    /// one just paired.
    @State private var before: Set<String>?
    @State private var copied: String?
    var onDone: () -> Void = {}
    /// False for pictures, which hold what they show.
    private let asks: Bool

    init(showing code: PairCode? = nil, connected: Device? = nil, problem: String? = nil, onDone: @escaping () -> Void = {}) {
        _code = State(initialValue: code)
        _connected = State(initialValue: connected)
        _problem = State(initialValue: problem)
        self.onDone = onDone
        asks = code == nil && connected == nil && problem == nil
    }

    var body: some View {
        Group {
            if let connected {
                HStack(spacing: 10) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 18))
                        .foregroundStyle(Palette.ok)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(DeviceLabel.name(connected)) is connected")
                            .font(TextStyle.bodyMedium)
                            .foregroundStyle(Palette.text)
                        Text("Agentman tells it when an agent finishes or needs you.")
                            .font(TextStyle.caption)
                            .foregroundStyle(Palette.muted)
                    }
                    Spacer(minLength: 8)
                    SmallButton(title: "Done", primary: true, action: onDone)
                }
            } else if let code {
                codeView(code)
            } else if let problem {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 13))
                        .foregroundStyle(Palette.needsYouText)
                    Text(problem)
                        .font(TextStyle.caption)
                        .foregroundStyle(Palette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    SmallButton(title: "Try again", symbol: "arrow.clockwise") { Task { await fetch() } }
                }
            } else {
                HStack(spacing: 10) {
                    Loader(size: 11)
                    Text("Making a code…").font(TextStyle.caption).foregroundStyle(Palette.muted)
                    Spacer()
                }
                .frame(height: 28)
            }
        }
        .task {
            guard asks else { return }
            before = Set((store.devices ?? []).filter { $0.connected == true }.map(\.id))
            await fetch()
        }
        .task(id: code?.code) {
            // A new code just before this one runs out, while pairing waits.
            guard asks, let expires = code?.expires else { return }
            let wait = expires.timeIntervalSinceNow - 1
            if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
            if !Task.isCancelled, connected == nil { await fetch() }
        }
        .onChange(of: store.devices) { _, devices in
            guard asks, connected == nil, let before else { return }
            if let device = devices?.first(where: { $0.connected == true && !before.contains($0.id) }) {
                connected = device
            }
        }
    }

    private func codeView(_ code: PairCode) -> some View {
        HStack(alignment: .top, spacing: 18) {
            QRCode(text: code.url)
                .frame(width: 132, height: 132)
                .padding(10)
                .background(Color.white, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Palette.edge, lineWidth: Palette.edgeWidth))
                .accessibilityLabel("QR code. Scan it with the Agentman app to pair.")
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Scan with the Agentman app")
                        .font(TextStyle.bodyMedium)
                        .foregroundStyle(Palette.text)
                    Text(ownRelay
                        ? "On the phone, tap Scan QR code. Typing the code only works with Agentman's relay."
                        : "On the phone, tap Scan QR code, or Enter the code instead and type it.")
                        .font(TextStyle.caption)
                        .foregroundStyle(Palette.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                // The buttons beside the code, or under it when narrow; with
                // the user's own relay, only the link, as the digits can't
                // be typed.
                if ownRelay {
                    SmallButton(title: copied == "link" ? "Copied" : "Copy link", symbol: copied == "link" ? "checkmark" : "link") {
                        copy(code.url, as: "link")
                    }
                } else {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 8) {
                            codePill(code)
                            copyButtons(code)
                        }
                        VStack(alignment: .leading, spacing: 8) {
                            codePill(code)
                            HStack(spacing: 8) { copyButtons(code) }
                        }
                    }
                }
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    // Pictures hold it 42 seconds from running out.
                    let now = asks ? context.date : code.expires.addingTimeInterval(-42)
                    let left = Int(max(0, code.expires.timeIntervalSince(now)).rounded(.up))
                    Text("Works for 0:\(String(format: "%02d", left)) · a new one follows")
                        .font(TextStyle.caption)
                        .foregroundStyle(Palette.faint)
                        .monospacedDigit()
                }
            }
            Spacer(minLength: 0)
        }
        .onChange(of: code.code) { _, _ in copied = nil }
    }

    private var ownRelay: Bool { store.relay?.isOwn == true }

    private func codePill(_ code: PairCode) -> some View {
        Text(Self.grouped(code.code))
            .font(Fonts.mono(14, .medium))
            .foregroundStyle(Palette.text)
            .textSelection(.enabled)
            .fixedSize()
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(Palette.fill.opacity(0.45), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Palette.edge, lineWidth: Palette.edgeWidth))
    }

    @ViewBuilder private func copyButtons(_ code: PairCode) -> some View {
        SmallButton(title: copied == "code" ? "Copied" : "Copy code", symbol: copied == "code" ? "checkmark" : "doc.on.doc") {
            copy(code.code, as: "code")
        }
        SmallButton(title: copied == "link" ? "Copied" : "Copy link", symbol: copied == "link" ? "checkmark" : "link") {
            copy(code.url, as: "link")
        }
    }

    private func copy(_ text: String, as what: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copied = what
    }

    private func fetch() async {
        do {
            code = try await store.pairCode()
            problem = nil
        } catch is CancellationError {
        } catch {
            code = nil
            problem = error.localizedDescription
        }
    }

    /// "0123456789" as "01234 56789", easier to read across a room.
    static func grouped(_ code: String) -> String {
        guard code.count == 10 else { return code }
        return String(code.prefix(5)) + " " + String(code.suffix(5))
    }
}

/// A small outlined button with an optional symbol, as T3 Code's settings
/// use; the primary one filled.
struct SmallButton: View {
    let title: String
    var symbol: String?
    var primary = false
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let symbol {
                    Image(systemName: symbol).font(.system(size: 10.5, weight: .medium))
                }
                Text(title).font(Fonts.sans(12, .medium))
            }
            .foregroundStyle(primary ? Palette.onInverse : Palette.text)
            .padding(.horizontal, 10)
            .frame(height: 26)
            // The site's buttons: ink with a hard shadow, or edged white
            // with one.
            .background(
                RoundedRectangle(cornerRadius: Look.site ? 8 : 7, style: .continuous).hardShadowFill(primary ? Palette.inverse.opacity(hovering ? 0.85 : 1) : hovering ? Palette.fill : Palette.surface, shadow: primary ? Palette.inverseShadow : Palette.edge, depth: 2)
            )
            .overlay(
                RoundedRectangle(cornerRadius: Look.site ? 8 : 7, style: .continuous)
                    .strokeBorder(primary ? Color.clear : Palette.edge, lineWidth: Palette.edgeWidth)
            )
            .padding(.bottom, Look.site ? 2 : 0)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .fixedSize()
    }
}

/// A QR code, drawn sharp at any size.
struct QRCode: View {
    let text: String

    var body: some View {
        if let image = Self.image(text) {
            Image(nsImage: image)
                .resizable()
                .interpolation(.none)
                .scaledToFit()
        } else {
            Color.clear
        }
    }

    static func image(_ text: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        // Each module drawn as a 12-pixel square, so the code stays sharp
        // however it is scaled down.
        guard let output = filter.outputImage?.samplingNearest().transformed(by: CGAffineTransform(scaleX: 12, y: 12)),
              let cgImage = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return NSImage(cgImage: cgImage, size: NSSize(width: output.extent.width / 12, height: output.extent.height / 12))
    }
}
