import AppKit
import SwiftUI

/// Stashed composer drafts (text + quotes + attachments), toggled with `⌘S`
/// (or `⇧⌘S` inside the Editor's agent panel). Persisted under
/// `~/.agentman/prompt-stash.json`, up to 100 entries, newest first.
@MainActor @Observable
final class PromptStash {
    static let shared = PromptStash()
    static let maxEntries = 100

    struct StashedQuote: Codable, Equatable {
        var text: String
        var label: String?
        var raw: Bool
    }

    struct StashedAttachment: Codable, Equatable {
        var mime: String
        var dataBase64: String?
        var filePath: String?
    }

    struct Entry: Codable, Identifiable, Equatable {
        var id: UUID
        var createdAt: Date
        var sessionId: String?
        var text: String
        var quotes: [StashedQuote]
        var attachments: [StashedAttachment]

        var preview: String {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return trimmed.replacingOccurrences(of: "\n", with: " ")
            }
            if let q = quotes.first {
                return q.label ?? q.text.replacingOccurrences(of: "\n", with: " ")
            }
            if let path = attachments.first?.filePath {
                return (path as NSString).lastPathComponent
            }
            return "\(attachments.count) image\(attachments.count == 1 ? "" : "s")"
        }
    }

    private(set) var entries: [Entry] = []
    @ObservationIgnored private let storageURL: URL?

    init(storageURL: URL? = PromptStash.defaultURL()) {
        self.storageURL = storageURL
        load()
    }

    private static func defaultURL() -> URL {
        URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent(".agentman/prompt-stash.json")
    }

    @discardableResult
    func stash(text: String, attachments: [Attachment], quotes: [ReplyQuote], sessionId: String?) -> Entry? {
        let hasText = !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        guard hasText || !attachments.isEmpty || !quotes.isEmpty else { return nil }
        let savedQuotes = quotes.map { StashedQuote(text: $0.text, label: $0.label, raw: $0.raw) }
        let savedAttachments = attachments.map { item -> StashedAttachment in
            if let file = item.file {
                return StashedAttachment(mime: item.mime, dataBase64: nil, filePath: file.path)
            }
            return StashedAttachment(mime: item.mime, dataBase64: item.data.base64EncodedString(), filePath: nil)
        }
        let entry = Entry(
            id: UUID(),
            createdAt: .now,
            sessionId: sessionId,
            text: text,
            quotes: savedQuotes,
            attachments: savedAttachments
        )
        entries.insert(entry, at: 0)
        if entries.count > Self.maxEntries {
            entries = Array(entries.prefix(Self.maxEntries))
        }
        save()
        return entry
    }

    func pop(_ id: UUID? = nil) -> (text: String, attachments: [Attachment], quotes: [ReplyQuote])? {
        let index: Int?
        if let id {
            index = entries.firstIndex { $0.id == id }
        } else {
            index = entries.isEmpty ? nil : 0
        }
        guard let index else { return nil }
        let entry = entries.remove(at: index)
        save()
        let restoredQuotes = entry.quotes.map { ReplyQuote(text: $0.text, label: $0.label, raw: $0.raw) }
        let restoredAttachments: [Attachment] = entry.attachments.compactMap { saved in
            if let path = saved.filePath {
                let url = URL(fileURLWithPath: path)
                guard FileManager.default.fileExists(atPath: path) else { return nil }
                return Attachment(image: NSWorkspace.shared.icon(forFile: path), data: Data(), mime: saved.mime, file: url)
            }
            guard let b64 = saved.dataBase64, let data = Data(base64Encoded: b64), let image = NSImage(data: data) else {
                return nil
            }
            return Attachment(image: image, data: data, mime: saved.mime)
        }
        return (entry.text, restoredAttachments, restoredQuotes)
    }

    func remove(_ id: UUID) {
        entries.removeAll { $0.id == id }
        save()
    }

    private func load() {
        guard let storageURL, let data = try? Data(contentsOf: storageURL),
              let decoded = try? JSONDecoder().decode([Entry].self, from: data) else { return }
        entries = Array(decoded.prefix(Self.maxEntries))
    }

    private func save() {
        guard let storageURL else { return }
        let dir = storageURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        guard let data = try? JSONEncoder().encode(entries) else { return }
        try? data.write(to: storageURL, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: storageURL.path)
    }
}

/// Compact picker shown when restoring from multiple stashed prompts.
struct PromptStashPopover: View {
    let stash: PromptStash
    let restore: (PromptStash.Entry) -> Void
    let dismiss: () -> Void
    @State private var hoveringId: UUID?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text("Stashed prompts")
                    .eyebrow(Palette.faint, classic: TextStyle.label)
                Spacer()
                Text("⌘S")
                    .font(Fonts.mono(10))
                    .foregroundStyle(Palette.faint)
            }
            .padding(.horizontal, 8)
            .padding(.top, 5)
            .padding(.bottom, 3)

            if stash.entries.isEmpty {
                Text("No stashed prompts.")
                    .font(Fonts.sans(12.5))
                    .foregroundStyle(Palette.muted)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 8)
            } else if stash.entries.count <= 5 {
                stashRows
            } else {
                ScrollView {
                    stashRows
                }
                .frame(height: 240)
            }
        }
        .padding(5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .edged(12, fill: Palette.surface, depth: 3)
        .classicShadow(color: .black.opacity(0.12), radius: 14, y: 4)
    }

    private var stashRows: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(stash.entries.prefix(20)) { entry in
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.preview)
                            .font(Fonts.sans(12.5))
                            .foregroundStyle(Palette.text)
                            .lineLimit(1)
                        HStack(spacing: 6) {
                            Text(entry.createdAt, style: .relative)
                                .font(Fonts.sans(10.5))
                                .foregroundStyle(Palette.faint)
                            if !entry.attachments.isEmpty {
                                HStack(spacing: 3) {
                                    VectorIcon(glyph: .paperclip, size: 11)
                                    Text("\(entry.attachments.count)").font(Fonts.mono(10))
                                }
                                .foregroundStyle(Palette.muted)
                            }
                            if !entry.quotes.isEmpty {
                                HStack(spacing: 3) {
                                    VectorIcon(glyph: .quote, size: 10.5)
                                    Text("\(entry.quotes.count)").font(Fonts.mono(10))
                                }
                                .foregroundStyle(Palette.muted)
                            }
                        }
                    }
                    Spacer(minLength: 4)
                    Button {
                        stash.remove(entry.id)
                        if stash.entries.isEmpty { dismiss() }
                    } label: {
                        VectorIcon(glyph: .close, size: 10, lineWidth: 1.6)
                            .foregroundStyle(Palette.muted)
                            .frame(width: 18, height: 18)
                    }
                    .buttonStyle(.plain)
                    .opacity(hoveringId == entry.id ? 1 : 0.35)
                    .help("Delete stashed prompt")
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(hoveringId == entry.id ? AskInk.chip : .clear,
                            in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .contentShape(Rectangle())
                .onTapGesture {
                    restore(entry)
                    dismiss()
                }
                .onHover { hoveringId = $0 ? entry.id : (hoveringId == entry.id ? nil : hoveringId) }
            }
        }
    }
}
