import SwiftUI

/// A Mermaid block in a reply or a document: the diagram it describes, with
/// its code a button away. What can't be drawn is shown as code, with why.
struct DiagramBlock: View {
    let code: String
    @Environment(\.colorScheme) private var scheme
    @Environment(\.lightboxPlace) private var lightboxPlace
    @Environment(AgentsStore.self) private var store: AgentsStore?
    /// The last drawing: it stays up while the text is edited, in a
    /// document's preview, through the moments it makes no sense.
    @State private var last: SVGDrawing?
    /// Why the text as it stands isn't the drawing above it.
    @State private var trouble: String?
    @State private var asCode = false

    private struct Wanted: Equatable {
        let code: String
        let look: DiagramLook
    }

    var body: some View {
        let look = DiagramLook(dark: scheme == .dark, site: Look.site)
        let now = Diagrams.shared.known(code, look)
        content(drawing: Self.drawing(now) ?? last, look: look)
            .task(id: Wanted(code: code, look: look)) { await draw(look) }
    }

    @ViewBuilder private func content(drawing: SVGDrawing?, look: DiagramLook) -> some View {
        if let drawing {
            if asCode {
                MarkdownCodeBlock(language: "mermaid", code: code, note: trouble,
                                  actions: [.init(title: "Show diagram", symbol: "point.3.connected.trianglepath.dotted") { asCode = false }])
            } else {
                BlockCard(label: "diagram", spoken: "Diagram") {
                    DiagramPicture(drawing: drawing) { open(drawing, look) }
                        .padding(.top, 8)
                        .padding(.bottom, 14)
                    if let trouble { BlockNote(text: trouble) }
                }
                .contextMenu {
                    Button("Open Larger") { open(drawing, look) }
                    Button("Copy Image") { ImageClipboard.copy(drawing.image(ground: look.ground, margin: 24)) }
                    Button("Show Code") { asCode = true }
                }
                .modifier(HoverButtons(text: code, actions: [
                    .init(title: "Open larger", symbol: "arrow.up.left.and.arrow.down.right") { open(drawing, look) },
                    .init(title: "Show code", symbol: "chevron.left.forwardslash.chevron.right") { asCode = true },
                ]))
            }
        } else if let trouble {
            MarkdownCodeBlock(language: "mermaid", code: code, note: trouble)
        } else {
            // Being drawn, which takes a moment the first time.
            BlockCard(label: "diagram", spoken: "Diagram") { Color.clear.frame(height: 120) }
        }
    }

    private func draw(_ look: DiagramLook) async {
        // Not at every letter typed.
        if last != nil, Diagrams.shared.known(code, look) == nil {
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
        }
        let outcome = await Diagrams.shared.draw(code, look)
        guard !Task.isCancelled else { return }
        if let drawing = Self.drawing(outcome) {
            last = drawing
            trouble = nil
        } else if last != nil {
            // Said once the typing pauses, not while a line is half written.
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            trouble = Self.trouble(outcome)
        } else {
            trouble = Self.trouble(outcome)
        }
    }

    private func open(_ drawing: SVGDrawing, _ look: DiagramLook) {
        store?.lightbox = Lightbox(image: drawing.image(ground: look.ground, margin: 24, corners: 12), title: "Diagram", place: lightboxPlace)
    }

    private static func drawing(_ outcome: Diagrams.Outcome?) -> SVGDrawing? {
        if case .drawn(let drawing) = outcome { drawing } else { nil }
    }

    static func trouble(_ outcome: Diagrams.Outcome?) -> String? {
        guard case .problem(let why, let line) = outcome else { return nil }
        return "This diagram can't be drawn. " + (line.map { "Line \($0): " } ?? "") + why
    }
}

/// A diagram as wide as it is drawn, or as there is room for: made smaller
/// until its words would be hard to read, and from there it scrolls sideways.
struct DiagramPicture: View {
    let drawing: SVGDrawing
    let open: () -> Void

    var body: some View {
        DiagramRoom(size: drawing.size) {
            GeometryReader { room in
                let width = room.size.width - DiagramRoom.margin * 2
                let shown = DiagramRoom.shown(drawing.size, in: width)
                if shown.width <= width + 0.5 {
                    picture(shown).frame(maxWidth: .infinity)
                } else {
                    // Out to the card's own edges, as a long line of code is.
                    ScrollView(.horizontal, showsIndicators: true) {
                        picture(shown).padding(.horizontal, DiagramRoom.margin)
                    }
                }
            }
        }
    }

    private func picture(_ size: CGSize) -> some View {
        Button(action: open) {
            Canvas { context, size in
                context.withCGContext { drawing.draw(in: $0, rect: CGRect(origin: .zero, size: size)) }
            }
            .frame(width: size.width, height: size.height)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointerStyle(.zoomIn)
        .accessibilityLabel("Diagram: " + drawing.words.joined(separator: ", "))
        .accessibilityHint("Opens it larger")
    }
}

/// Takes the height a diagram needs at the width there is.
struct DiagramRoom: Layout {
    let size: CGSize
    /// Kept clear at each side.
    static let margin: CGFloat = 14
    /// Its 14-point words are 8.4 here: any smaller and they can't be read.
    static let smallest: CGFloat = 0.6
    /// Taller than this it is made smaller however small that is, as one
    /// more than three times too wide is: such a one is read full window.
    static let tallest: CGFloat = 1200

    /// How large a diagram is shown in this much width.
    static func shown(_ size: CGSize, in width: CGFloat) -> CGSize {
        guard width > 0, width.isFinite else { return size }
        let scale = min(max(min(1, width / size.width), smallest), width * 3 / size.width, tallest / size.height)
        return CGSize(width: size.width * scale, height: size.height * scale)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let whole = size.width + Self.margin * 2
        let width = proposal.width.map { $0.isFinite ? $0 : whole } ?? whole
        return CGSize(width: width, height: Self.shown(size, in: width - Self.margin * 2).height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}
