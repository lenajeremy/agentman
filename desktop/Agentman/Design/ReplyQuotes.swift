import AppKit
import SwiftUI

/// A passage of what an agent said, quoted in the reply to it.
struct ReplyQuote: Identifiable, Equatable {
    let id = UUID()
    let text: String
    /// A short name on its chip in place of its words: lines of a file,
    /// "CheckoutSheet.tsx:15–22".
    var label: String? = nil
    /// Sent as it is (fenced code, already said where it's from), not as a
    /// quote.
    var raw = false
}

/// How a quoted passage travels: as a Markdown quote ahead of the words,
/// which every agent reads as what the message is about, and which comes
/// back in the transcript as it went.
nonisolated enum ReplyQuotes {
    /// Agentman's own place among the quotes kept by session.
    static let agentman = "agentman"

    static func message(_ quotes: [String], words: String) -> String {
        (quotes.map(block) + (words.isEmpty ? [] : [words])).joined(separator: "\n\n")
    }

    /// The same, with lines of a file going as they are.
    static func message(quotes: [ReplyQuote], words: String) -> String {
        (quotes.map { $0.raw ? $0.text : block($0.text) } + (words.isEmpty ? [] : [words])).joined(separator: "\n\n")
    }

    private static func block(_ quote: String) -> String {
        quote.split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.isEmpty ? ">" : "> " + $0 }
            .joined(separator: "\n")
    }

    /// The quotes a message opens with and the words after them. Quotes end
    /// at a blank line; anything else leaves the message as it is.
    static func split(_ message: String) -> (quotes: [String], words: String) {
        let lines = message.components(separatedBy: "\n")
        var quotes: [String] = []
        var current: [String] = []
        var index = 0
        while index < lines.count {
            let line = lines[index]
            if line == ">" || line.hasPrefix("> ") {
                current.append(line == ">" ? "" : String(line.dropFirst(2)))
                index += 1
            } else if line.isEmpty, !current.isEmpty {
                quotes.append(current.joined(separator: "\n"))
                current = []
                index += 1
            } else {
                break
            }
        }
        if !current.isEmpty, index == lines.count {
            quotes.append(current.joined(separator: "\n"))
            current = []
        }
        guard current.isEmpty, !quotes.isEmpty else { return ([], message) }
        return (quotes, lines[index...].joined(separator: "\n"))
    }
}

// MARK: - Offering to quote what's selected

/// Text selected in what an agent said, and where to offer to quote it.
struct QuoteOffer: Equatable {
    let text: String
    let origin: CGPoint
}

extension View {
    /// Marks an agent's message as text that can be quoted.
    func quotable() -> some View {
        background(QuotableMarker())
    }

    /// Offers to quote text selected in the `quotable` messages within, and
    /// optionally ask about the selection in an isolated side chat.
    func offersQuotes(when enabled: Bool, add: ((String) -> Void)?, askSideChat: ((String) -> Void)? = nil) -> some View {
        modifier(QuoteOffering(enabled: enabled && (add != nil || askSideChat != nil), add: add, askSideChat: askSideChat))
    }
}

/// Reaches the watcher's view from the button over it.
@MainActor
private final class WatcherHandle {
    weak var view: SelectionWatcherView?
}

private struct QuoteOffering: ViewModifier {
    let enabled: Bool
    let add: ((String) -> Void)?
    var askSideChat: ((String) -> Void)?
    @State private var offer: QuoteOffer?
    @State private var watcher = WatcherHandle()

    private var barSize: CGSize {
        switch (add != nil, askSideChat != nil) {
        case (true, true): QuoteButton.dualSize
        case (false, true): QuoteButton.sideOnlySize
        default: QuoteButton.size
        }
    }

    func body(content: Content) -> some View {
        content
            .background(SelectionWatcher(enabled: enabled, barSize: barSize, handle: watcher) { offer = $0 })
            .overlay(alignment: .topLeading) {
                ZStack(alignment: .topLeading) {
                    if let offer {
                        QuoteButton(
                            reply: add.map { handler in
                                {
                                    handler(offer.text)
                                    watcher.view?.dismiss()
                                }
                            },
                            sideChat: askSideChat.map { handler in
                                {
                                    handler(offer.text)
                                    watcher.view?.dismiss()
                                }
                            }
                        )
                        .offset(x: offer.origin.x, y: offer.origin.y)
                        .transition(.opacity)
                    }
                }
                .animation(.easeOut(duration: 0.1), value: offer)
            }
    }
}

/// The small chip that floats under a selection, in the look of the
/// Board's, optionally paired with "Side chat".
struct QuoteButton: View {
    static let size = CGSize(width: 68, height: 24)
    static let sideOnlySize = CGSize(width: 88, height: 24)
    static let dualSize = CGSize(width: 156, height: 24)
    private static let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
    var reply: (() -> Void)?
    var sideChat: (() -> Void)?
    @State private var hoveringReply = false
    @State private var hoveringSide = false

    var body: some View {
        HStack(spacing: 0) {
            if let reply {
                Button(action: reply) {
                    HStack(spacing: 5) {
                        VectorIcon(glyph: .reply, size: 11.5)
                            .foregroundStyle(Palette.muted)
                        Text("Reply")
                            .font(Fonts.sans(12))
                            .foregroundStyle(hoveringReply ? Palette.text : Palette.textSecondary)
                    }
                    .frame(width: Self.size.width, height: Self.size.height)
                    .background(hoveringReply ? AskInk.chip : .clear)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { hoveringReply = $0 }
                .help("Quote in reply")
            }

            if reply != nil, sideChat != nil {
                Rectangle().fill(AskInk.hairline).frame(width: 1, height: 14)
            }

            if let sideChat {
                Button(action: sideChat) {
                    HStack(spacing: 5) {
                        VectorIcon(glyph: .sideChat, size: 11.5)
                            .foregroundStyle(Palette.muted)
                        Text("Side chat")
                            .font(Fonts.sans(12))
                            .foregroundStyle(hoveringSide ? Palette.text : Palette.textSecondary)
                    }
                    .frame(width: reply == nil ? Self.sideOnlySize.width : Self.dualSize.width - Self.size.width - 1,
                           height: Self.size.height)
                    .background(hoveringSide ? AskInk.chip : .clear)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { hoveringSide = $0 }
                .help("Ask about this passage in a side chat")
            }
        }
        .clipShape(Self.shape)
        .edged(6, fill: Palette.surface, depth: 2)
        .classicShadow(color: .black.opacity(0.07), radius: 4, y: 1)
    }
}

private struct QuotableMarker: NSViewRepresentable {
    func makeNSView(context: Context) -> QuotableMarkerView { QuotableMarkerView() }
    func updateNSView(_ view: QuotableMarkerView, context: Context) {}
}

/// An empty view behind an agent's message: what says a selection is in one.
final class QuotableMarkerView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private struct SelectionWatcher: NSViewRepresentable {
    let enabled: Bool
    let barSize: CGSize
    let handle: WatcherHandle
    let offered: (QuoteOffer?) -> Void

    func makeNSView(context: Context) -> SelectionWatcherView {
        let view = SelectionWatcherView()
        view.barSize = barSize
        handle.view = view
        return view
    }

    func updateNSView(_ view: SelectionWatcherView, context: Context) {
        view.enabled = enabled
        view.barSize = barSize
        view.offered = offered
    }
}

/// Watches the window for a selection ending. SwiftUI's selectable text
/// says nothing about its selection, but the view holding it is the first
/// responder and answers as any text does to accessibility, which leaves
/// the clipboard alone.
final class SelectionWatcherView: NSView {
    var enabled = true {
        didSet { if oldValue, !enabled { show(nil) } }
    }
    var barSize: CGSize = QuoteButton.size
    var offered: (QuoteOffer?) -> Void = { _ in }
    private(set) var offer: QuoteOffer?
    private var monitor: Any?
    private var selectionObserver: NSObjectProtocol?

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        if let selectionObserver { NotificationCenter.default.removeObserver(selectionObserver) }
        selectionObserver = nil
        guard window != nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp, .scrollWheel, .keyDown, .keyUp]) { [weak self] event in
            self?.handle(event)
            return event
        }
        selectionObserver = NotificationCenter.default.addObserver(
            forName: MarkdownTextView.selectionFinishedNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let point = (note.userInfo?["point"] as? NSValue)?.pointValue
            let sourceView = note.object as? NSView
            MainActor.assumeIsolated {
                guard let self, self.enabled, let window = self.window, sourceView?.window === window else { return }
                self.read(near: point)
            }
        }
    }

    func handle(_ event: NSEvent) {
        guard enabled, event.window === window else { return }
        switch event.type {
        case .leftMouseDown:
            if !overButton(event) { show(nil) }
        case .leftMouseUp:
            guard !overButton(event) else { return }
            // Once the text has had the mouse up, and its selection is final.
            let point = event.locationInWindow
            DispatchQueue.main.async { [weak self] in self?.read(near: point) }
        case .scrollWheel, .keyDown:
            show(nil)
        case .keyUp where !event.modifierFlags.isDisjoint(with: [.shift, .command]):
            DispatchQueue.main.async { [weak self] in self?.read(near: nil) }
        default:
            break
        }
    }

    /// Takes the offer back, once it has been used.
    func dismiss() {
        show(nil)
    }

    /// Offers the selection, if there is one in a message here.
    func read(near point: NSPoint?) {
        guard let window, let selected = Self.selection(in: window) else { return show(nil) }
        let source = selected.view.convert(selected.view.bounds, to: nil)
        guard source.intersects(convert(bounds, to: nil)), Self.isQuotable(source, in: window) else { return show(nil) }
        let anchor = point.map { convert($0, from: nil) }
            ?? convert(NSPoint(x: source.midX, y: source.minY), from: nil)
        show(QuoteOffer(text: selected.text, origin: origin(below: anchor)))
    }

    /// What is selected in the window, wherever that is: never what is
    /// being typed.
    static func selection(in window: NSWindow) -> (text: String, view: NSView)? {
        guard let view = window.firstResponder as? NSView else { return nil }
        if let field = view as? NSTextView, field.isEditable { return nil }
        let text = (view.accessibilitySelectedText() ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : (text, view)
    }

    private static func isQuotable(_ source: NSRect, in window: NSWindow) -> Bool {
        guard let root = window.contentView else { return false }
        var stack = [root]
        while let view = stack.popLast() {
            if view is QuotableMarkerView, view.convert(view.bounds, to: nil).intersects(source) { return true }
            stack.append(contentsOf: view.subviews)
        }
        return false
    }

    /// Under the point, so what is being read above it stays in view; over
    /// it only where there is no room below.
    private func origin(below point: NSPoint) -> CGPoint {
        let size = barSize
        let x = min(max(point.x - size.width / 2, 8), max(bounds.width - size.width - 8, 8))
        let y = point.y + 14
        return CGPoint(x: x, y: y + size.height > bounds.height - 4 ? point.y - size.height - 12 : y)
    }

    private func overButton(_ event: NSEvent) -> Bool {
        guard let offer else { return false }
        return NSRect(origin: offer.origin, size: barSize)
            .insetBy(dx: -4, dy: -4)
            .contains(convert(event.locationInWindow, from: nil))
    }

    private func show(_ next: QuoteOffer?) {
        guard next != offer else { return }
        offer = next
        offered(next)
    }
}

// MARK: - Showing a quote

/// A quote's rule, the same one a quote in an agent's message has.
private struct QuoteRule: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 1.5)
            .fill(Palette.faint)
            .frame(width: 3)
    }
}

/// The passages waiting above the words in a message box.
struct QuoteStrip: View {
    @Binding var quotes: [ReplyQuote]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(quotes) { row($0) }
        }
    }

    @ViewBuilder private func row(_ quote: ReplyQuote) -> some View {
        if let label = quote.label {
            chip(quote, label: label)
        } else {
            passage(quote)
        }
    }

    /// Lines of a file: their name and span on a small chip.
    private func chip(_ quote: ReplyQuote, label: String) -> some View {
        let filenamePart = label.split(separator: " ", maxSplits: 1).first.map(String.init) ?? label
        let hasFileExt = filenamePart.contains(".")
        return HStack(spacing: 6) {
            if hasFileExt {
                ReviewFileDot.dot(filenamePart, size: 6)
            }
            Text(label)
                .font(Fonts.mono(11.5, .medium))
                .foregroundStyle(GuideInk.orangeText)
                .lineLimit(1)
            Button {
                withAnimation(.easeOut(duration: 0.12)) { quotes.removeAll { $0.id == quote.id } }
            } label: {
                VectorIcon(glyph: .close, size: 8.5, lineWidth: 1.6)
                    .foregroundStyle(GuideInk.orangeText.opacity(0.85))
                    .frame(width: 12, height: 12)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Remove")
        }
        .padding(.horizontal, 9)
        .frame(height: 24)
        .background(GuideInk.orangePillBg, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(GuideInk.orangePillEdge, lineWidth: 1))
        .fixedSize()
        .help(quote.text)
        .accessibilityLabel("About \(label)")
    }

    private func passage(_ quote: ReplyQuote) -> some View {
        HStack(alignment: .top, spacing: 8) {
            QuoteRule()
            Text(quote.text)
                .font(Fonts.sans(12.5))
                .foregroundStyle(Palette.textSecondary)
                .lineLimit(2)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
                .help(quote.text)
            Button {
                withAnimation(.easeOut(duration: 0.12)) {
                    quotes.removeAll { $0.id == quote.id }
                }
            } label: {
                VectorIcon(glyph: .close, size: 9.5, lineWidth: 1.6)
                    .foregroundStyle(Palette.muted)
                    .frame(width: 16, height: 16)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Remove")
            .accessibilityLabel("Remove quote")
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.leading, 8)
        .padding(.trailing, 5)
        .padding(.vertical, 7)
        .background(Palette.fill.opacity(0.7), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Replying to: \(quote.text)")
    }
}

/// A sent message: the passages it quotes, set apart, over its words.
struct QuotedMessage<Words: View>: View {
    let text: String
    @ViewBuilder let words: (String) -> Words

    var body: some View {
        let reply = ReplyQuotes.split(text)
        if reply.quotes.isEmpty {
            words(text)
        } else {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(Array(reply.quotes.enumerated()), id: \.offset) { _, quote in
                    SentQuote(text: quote)
                }
                if !reply.words.isEmpty {
                    words(reply.words)
                }
            }
        }
    }
}

private struct SentQuote: View {
    let text: String
    @State private var open = false

    private var long: Bool { text.count > 260 || text.filter(\.isNewline).count > 3 }

    var body: some View {
        HStack(alignment: .top, spacing: 9) {
            QuoteRule()
            VStack(alignment: .leading, spacing: 3) {
                Text(text)
                    .font(Fonts.sans(13))
                    .foregroundStyle(Palette.muted)
                    .lineSpacing(3)
                    .lineLimit(long && !open ? 4 : nil)
                    .textSelection(.enabled)
                if long {
                    Button(open ? "Show less" : "Show more") {
                        withAnimation(.easeOut(duration: 0.15)) { open.toggle() }
                    }
                    .buttonStyle(.link)
                    .font(TextStyle.caption)
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Replying to: \(text)")
    }
}
