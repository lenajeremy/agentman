import AppKit
import CoreText

/// A diagram Mermaid drew, ready to put on screen at any size.
///
/// The Mac draws SVG files itself, but not text in the app's own font once it
/// is bold, nor lines of text set one under another. Mermaid's drawings are
/// made of a dozen kinds of shape, so they are read here and drawn directly.
struct SVGDrawing: @unchecked Sendable {
    /// Its size as drawn, before any zoom.
    let size: CGSize
    fileprivate let origin: CGPoint
    fileprivate let marks: [Mark]

    /// Everything written in it, in its own order: for VoiceOver.
    let words: [String]

    fileprivate enum Mark {
        case shape(CGPath, fill: Fill?, stroke: Stroke?)
        case text(CTLine, at: CGPoint, turned: CGAffineTransform)
    }

    fileprivate enum Fill {
        case colour(CGColor)
        case gradient(CGGradient, from: CGPoint, to: CGPoint)
    }

    fileprivate struct Stroke {
        var fill: Fill
        var width: CGFloat
        var dash: [CGFloat]
        var cap: CGLineCap
        var join: CGLineJoin
        var miter: CGFloat
    }

    init?(_ svg: String) {
        let reader = SVGReader()
        let parser = XMLParser(data: Data(svg.utf8))
        parser.delegate = reader
        guard parser.parse(), let box = reader.box, box.width > 0, box.height > 0, box.width < 1e6, box.height < 1e6 else { return nil }
        size = box.size
        origin = box.origin
        marks = reader.marks
        words = reader.words
    }

    /// Draws it into a rectangle whose origin is at the top left.
    func draw(in context: CGContext, rect: CGRect) {
        context.saveGState()
        context.translateBy(x: rect.minX, y: rect.minY)
        context.scaleBy(x: rect.width / size.width, y: rect.height / size.height)
        context.translateBy(x: -origin.x, y: -origin.y)
        for mark in marks {
            switch mark {
            case .shape(let path, let fill, let stroke):
                if let fill { Self.paint(path, fill, in: context) }
                if let stroke { Self.line(path, stroke, in: context) }
            case .text(let line, let place, let turned):
                context.saveGState()
                context.concatenate(turned)
                context.translateBy(x: place.x, y: place.y)
                context.scaleBy(x: 1, y: -1)
                context.textMatrix = .identity
                context.textPosition = .zero
                CTLineDraw(line, context)
                context.restoreGState()
            }
        }
        context.restoreGState()
    }

    private static func paint(_ path: CGPath, _ fill: Fill, in context: CGContext) {
        context.addPath(path)
        switch fill {
        case .colour(let colour):
            context.setFillColor(colour)
            context.fillPath()
        case .gradient(let gradient, let from, let to):
            context.saveGState()
            context.clip()
            context.drawLinearGradient(gradient, start: from, end: to, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
            context.restoreGState()
        }
    }

    private static func line(_ path: CGPath, _ stroke: Stroke, in context: CGContext) {
        context.setLineWidth(stroke.width)
        context.setLineCap(stroke.cap)
        context.setLineJoin(stroke.join)
        context.setMiterLimit(stroke.miter)
        context.setLineDash(phase: 0, lengths: stroke.dash)
        switch stroke.fill {
        case .colour(let colour):
            context.addPath(path)
            context.setStrokeColor(colour)
            context.strokePath()
        case .gradient:
            context.addPath(path)
            context.replacePathWithStrokedPath()
            guard let outline = context.path else { return }
            context.beginPath()
            paint(outline, stroke.fill, in: context)
        }
    }

    /// As a picture, for the full-window view and the pasteboard: drawn again
    /// at whatever size it is shown. One of the few that would fill several
    /// screens is made smaller, to spare the memory.
    func image(ground: NSColor? = nil, margin: CGFloat = 0, corners: CGFloat = 0, longest: CGFloat = 5000) -> NSImage {
        let scale = min(1, longest / max(size.width, size.height))
        let full = NSSize(width: size.width * scale + margin * 2, height: size.height * scale + margin * 2)
        return NSImage(size: full, flipped: true) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            if let ground {
                ground.setFill()
                let round = corners * rect.width / full.width
                NSBezierPath(roundedRect: rect, xRadius: round, yRadius: round).fill()
            }
            draw(in: context, rect: rect.insetBy(dx: margin * rect.width / full.width, dy: margin * rect.height / full.height))
            return true
        }
    }
}

/// Reads a drawing's shapes, each with the look it inherits.
private final class SVGReader: NSObject, XMLParserDelegate {
    private(set) var box: CGRect?
    private(set) var marks: [SVGDrawing.Mark] = []
    private(set) var words: [String] = []

    /// What an element passes on to those inside it.
    private struct Style {
        var values: [String: String] = [:]
        var opacity: CGFloat = 1
        var place = CGAffineTransform.identity
    }

    private var styles: [Style] = [Style()]
    /// Inside `defs` and the like, nothing is drawn where it is written.
    private var hidden = 0
    private var gradients: [String: Gradient] = [:]
    private var gradient: String?
    private var chunks: [Chunk] = []
    private var inText = 0

    private struct Gradient {
        var from: CGPoint, to: CGPoint
        var stops: [(CGFloat, CGColor)] = []
    }

    /// Text set from one place on, in one or more looks.
    private struct Chunk {
        var at: CGPoint
        var style: Style
        var text = NSMutableAttributedString()
    }

    private static let inherited: Set<String> = [
        "fill", "stroke", "stroke-width", "stroke-dasharray", "stroke-linecap", "stroke-linejoin", "stroke-miterlimit", "fill-opacity",
        "stroke-opacity", "font-size", "font-weight", "font-style", "font-family", "text-anchor", "dominant-baseline", "visibility", "color",
        "text-decoration",
    ]
    private static let unseen: Set<String> = ["defs", "clipPath", "mask", "marker", "pattern", "title", "desc", "style", "metadata", "symbol"]

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes raw: [String: String]) {
        var own = raw
        for part in (raw["style"] ?? "").split(separator: ";") {
            let pair = part.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if pair.count == 2 { own[pair[0]] = pair[1].replacingOccurrences(of: "!important", with: "").trimmingCharacters(in: .whitespaces) }
        }
        var style = styles.last!
        for (key, value) in own where Self.inherited.contains(key) && value != "inherit" { style.values[key] = value }
        style.opacity *= Self.number(own["opacity"]) ?? 1
        if let moved = own["transform"] { style.place = Self.transform(moved).concatenating(style.place) }
        styles.append(style)

        if Self.unseen.contains(name) { hidden += 1 }
        switch name {
        case "svg" where box == nil:
            let view = (own["viewBox"] ?? "").split { $0 == " " || $0 == "," }.compactMap { Double($0) }.map { CGFloat($0) }
            if view.count == 4 {
                box = CGRect(x: view[0], y: view[1], width: view[2], height: view[3])
            } else if let width = Self.number(own["width"]), let height = Self.number(own["height"]) {
                box = CGRect(x: 0, y: 0, width: width, height: height)
            }
        case "linearGradient":
            gradient = own["id"]
            let point = { (x: String, y: String, fallback: CGFloat) in
                CGPoint(x: Self.number(own[x]) ?? fallback, y: Self.number(own[y]) ?? 0).applying(style.place)
            }
            if let gradient { gradients[gradient] = Gradient(from: point("x1", "y1", 0), to: point("x2", "y2", 1)) }
        case "stop":
            guard let gradient, let colour = SVGColour.read(own["stop-color"] ?? "black") else { return }
            let offset = own["offset"].map { $0.hasSuffix("%") ? (Self.number(String($0.dropLast())) ?? 0) / 100 : Self.number($0) ?? 0 } ?? 0
            gradients[gradient]?.stops.append((offset, colour.copy(alpha: colour.alpha * (Self.number(own["stop-opacity"]) ?? 1)) ?? colour))
        case "text":
            inText += 1
            chunks = [Chunk(at: CGPoint(x: Self.number(own["x"], style) ?? 0, y: (Self.number(own["y"], style) ?? 0) + (Self.number(own["dy"], style) ?? 0)), style: style)]
        case "tspan":
            guard inText > 0, let last = chunks.last else { return }
            let x = Self.number(own["x"], style), y = Self.number(own["y"], style), down = Self.number(own["dy"], style) ?? 0
            if x != nil || y != nil || down != 0 {
                let line = Self.typeset(last.text)
                let after = last.at.x + (x == nil ? CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)) : 0)
                chunks.append(Chunk(at: CGPoint(x: x ?? after, y: (y ?? last.at.y) + down), style: style))
            }
        default:
            if hidden == 0, let path = Self.path(name, own) { add(path, style, closed: name != "line" && name != "polyline") }
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard inText > 0, hidden == 0, let style = styles.last, !chunks.isEmpty else { return }
        let text = string.replacingOccurrences(of: "\n", with: " ")
        chunks[chunks.count - 1].text.append(NSAttributedString(string: text, attributes: Self.attributes(style)))
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        styles.removeLast()
        if Self.unseen.contains(name) { hidden -= 1 }
        if name == "linearGradient" { gradient = nil }
        if name == "text" {
            inText -= 1
            if hidden == 0 { chunks.forEach(add) }
            let said = chunks.map(\.text.string).joined(separator: " ").split(whereSeparator: \.isWhitespace).joined(separator: " ")
            if !said.isEmpty { words.append(said) }
            chunks = []
        }
    }

    // MARK: Shapes

    private func add(_ path: CGPath, _ style: Style, closed: Bool) {
        guard style.values["visibility"] != "hidden", style.opacity > 0 else { return }
        var place = style.place
        guard let placed = path.copy(using: &place) else { return }
        let fill = closed ? paint(style.values["fill"] ?? "black", style, "fill-opacity") : nil
        var stroke: SVGDrawing.Stroke?
        // As wide as its scale makes it.
        let scale = sqrt(abs(place.a * place.d - place.b * place.c))
        let width = (Self.number(style.values["stroke-width"], style) ?? 1) * scale
        if width > 0, let colour = paint(style.values["stroke"] ?? "none", style, "stroke-opacity") {
            let dash = (style.values["stroke-dasharray"] ?? "").split { $0 == " " || $0 == "," }.compactMap { Self.number(String($0)) }.map { $0 * scale }
            stroke = SVGDrawing.Stroke(fill: colour, width: width, dash: dash.contains { $0 > 0 } ? dash : [],
                                       cap: style.values["stroke-linecap"] == "round" ? .round : style.values["stroke-linecap"] == "square" ? .square : .butt,
                                       join: style.values["stroke-linejoin"] == "round" ? .round : style.values["stroke-linejoin"] == "bevel" ? .bevel : .miter,
                                       miter: Self.number(style.values["stroke-miterlimit"]) ?? 4)
        }
        if fill != nil || stroke != nil { marks.append(.shape(placed, fill: fill, stroke: stroke)) }
    }

    private func paint(_ value: String, _ style: Style, _ opacity: String) -> SVGDrawing.Fill? {
        let alpha = style.opacity * (Self.number(style.values[opacity]) ?? 1)
        if value.hasPrefix("url(") {
            let id = value.dropFirst(4).prefix { $0 != ")" }.trimmingCharacters(in: CharacterSet(charactersIn: "#\"' "))
            guard let found = gradients[id], !found.stops.isEmpty else { return nil }
            let colours = found.stops.map { $0.1.copy(alpha: $0.1.alpha * alpha) ?? $0.1 }
            guard let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colours as CFArray, locations: found.stops.map(\.0)) else { return nil }
            return .gradient(gradient, from: found.from, to: found.to)
        }
        let named = value == "currentColor" ? style.values["color"] ?? "black" : value
        guard let colour = SVGColour.read(named), colour.alpha * alpha > 0 else { return nil }
        return .colour(colour.copy(alpha: colour.alpha * alpha) ?? colour)
    }

    private static func path(_ name: String, _ own: [String: String]) -> CGPath? {
        let n = { (key: String) in number(own[key]) ?? 0 }
        switch name {
        case "rect":
            let rect = CGRect(x: n("x"), y: n("y"), width: n("width"), height: n("height"))
            guard rect.width > 0, rect.height > 0 else { return nil }
            let rx = min(number(own["rx"]) ?? number(own["ry"]) ?? 0, rect.width / 2), ry = min(number(own["ry"]) ?? number(own["rx"]) ?? 0, rect.height / 2)
            return rx > 0 && ry > 0 ? CGPath(roundedRect: rect, cornerWidth: rx, cornerHeight: ry, transform: nil) : CGPath(rect: rect, transform: nil)
        case "circle":
            return CGPath(ellipseIn: CGRect(x: n("cx") - n("r"), y: n("cy") - n("r"), width: n("r") * 2, height: n("r") * 2), transform: nil)
        case "ellipse":
            return CGPath(ellipseIn: CGRect(x: n("cx") - n("rx"), y: n("cy") - n("ry"), width: n("rx") * 2, height: n("ry") * 2), transform: nil)
        case "line":
            let path = CGMutablePath()
            path.move(to: CGPoint(x: n("x1"), y: n("y1")))
            path.addLine(to: CGPoint(x: n("x2"), y: n("y2")))
            return path
        case "polygon", "polyline":
            let numbers = (own["points"] ?? "").split { $0 == " " || $0 == "," || $0 == "\n" }.compactMap { Double($0) }.map { CGFloat($0) }
            guard numbers.count >= 4 else { return nil }
            let path = CGMutablePath()
            path.addLines(between: stride(from: 0, to: numbers.count - 1, by: 2).map { CGPoint(x: numbers[$0], y: numbers[$0 + 1]) })
            if name == "polygon" { path.closeSubpath() }
            return path
        case "path":
            return own["d"].flatMap(SVGPath.read)
        default:
            return nil
        }
    }

    // MARK: Text

    private static func attributes(_ style: Style) -> [NSAttributedString.Key: Any] {
        let size = number(style.values["font-size"]) ?? 16
        let weight = style.values["font-weight"].map { $0 == "bold" || $0 == "bolder" ? 700 : Double($0) ?? 400 } ?? 400
        let mono = style.values["font-family"]?.lowercased().contains("mono") == true
        let weights: NSFont.Weight = weight >= 700 ? .bold : weight >= 600 ? .semibold : weight >= 500 ? .medium : .regular
        var font = mono ? NSFont.monospacedSystemFont(ofSize: size, weight: weights) : NSFont.systemFont(ofSize: size, weight: weights)
        if style.values["font-style"] == "italic" {
            font = NSFont(descriptor: font.fontDescriptor.withSymbolicTraits(font.fontDescriptor.symbolicTraits.union(.italic)), size: size) ?? font
        }
        let alpha = style.opacity * (number(style.values["fill-opacity"]) ?? 1)
        let colour = SVGColour.read(style.values["fill"] ?? "black") ?? .clear
        var found: [NSAttributedString.Key: Any] = [.font: font, NSAttributedString.Key(kCTForegroundColorAttributeName as String): colour.copy(alpha: colour.alpha * alpha) ?? colour]
        if style.values["text-decoration"]?.contains("underline") == true { found[NSAttributedString.Key(kCTUnderlineStyleAttributeName as String)] = 1 }
        return found
    }

    private static func typeset(_ text: NSAttributedString) -> CTLine { CTLineCreateWithAttributedString(text) }

    private func add(_ chunk: Chunk) {
        guard chunk.text.length > 0, chunk.style.values["visibility"] != "hidden" else { return }
        let line = Self.typeset(chunk.text)
        var up: CGFloat = 0, down: CGFloat = 0
        // Spaces at its end count for where it sits only as SVG has them.
        let width = CGFloat(CTLineGetTypographicBounds(line, &up, &down, nil))
        var at = chunk.at
        switch chunk.style.values["text-anchor"] {
        case "middle": at.x -= width / 2
        case "end": at.x -= width
        default: break
        }
        let font = chunk.text.attribute(.font, at: 0, effectiveRange: nil) as? NSFont
        switch chunk.style.values["dominant-baseline"] {
        case "middle": at.y += (font?.xHeight ?? 0) / 2
        case "central": at.y += (up - down) / 2
        case "hanging": at.y += font?.capHeight ?? up
        case "text-before-edge", "text-top": at.y += up
        case "text-after-edge", "text-bottom": at.y -= down
        default: break
        }
        marks.append(.text(line, at: at, turned: chunk.style.place))
    }

    // MARK: Numbers

    static func number(_ text: String?) -> CGFloat? {
        guard let text else { return nil }
        let digits = text.trimmingCharacters(in: .whitespaces).prefix { $0.isNumber || "+-.eE".contains($0) }
        // An `em` ends in a letter a number may hold.
        return Double(digits).map { CGFloat($0) } ?? Double(digits.dropLast()).map { CGFloat($0) }
    }

    /// One that may be in `em`s, of the text's own size.
    private static func number(_ text: String?, _ style: Style) -> CGFloat? {
        number(text).map { text!.hasSuffix("em") ? $0 * (number(style.values["font-size"]) ?? 16) : $0 }
    }

    static func transform(_ text: String) -> CGAffineTransform {
        var whole = CGAffineTransform.identity
        for match in text.matches(of: #/([a-zA-Z]+)\s*\(([^)]*)\)/#) {
            let n = match.2.split { $0 == "," || $0 == " " }.compactMap { Double($0) }.map { CGFloat($0) }
            var next = CGAffineTransform.identity
            switch (match.1, n.count) {
            case ("translate", 1...): next = CGAffineTransform(translationX: n[0], y: n.count > 1 ? n[1] : 0)
            case ("scale", 1...): next = CGAffineTransform(scaleX: n[0], y: n.count > 1 ? n[1] : n[0])
            case ("rotate", 3...): next = CGAffineTransform(translationX: n[1], y: n[2]).rotated(by: n[0] * .pi / 180).translatedBy(x: -n[1], y: -n[2])
            case ("rotate", 1...): next = CGAffineTransform(rotationAngle: n[0] * .pi / 180)
            case ("matrix", 6...): next = CGAffineTransform(a: n[0], b: n[1], c: n[2], d: n[3], tx: n[4], ty: n[5])
            default: break
            }
            whole = next.concatenating(whole)
        }
        return whole
    }
}

/// The path language: `M0,0L10,0A5,5 0 0,1 15,5Z`.
enum SVGPath {
    static func read(_ text: String) -> CGPath? {
        let path = CGMutablePath()
        var scan = Scan(Array(text.utf8))
        var at = CGPoint.zero, start = CGPoint.zero, handle: CGPoint?
        var command: UInt8 = 0, last: UInt8 = 0
        while let next = scan.command(after: command) {
            command = next
            let relative = command >= 97, kind = relative ? command - 32 : command
            func point() -> CGPoint? {
                guard let x = scan.number(), let y = scan.number() else { return nil }
                return relative ? CGPoint(x: at.x + x, y: at.y + y) : CGPoint(x: x, y: y)
            }
            /// The last curve's handle, turned over where they meet.
            func mirrored(_ kinds: String) -> CGPoint {
                guard let handle, kinds.utf8.contains(last) else { return at }
                return CGPoint(x: 2 * at.x - handle.x, y: 2 * at.y - handle.y)
            }
            // A path begins with a move, or it is none.
            if kind != 77, path.isEmpty { return nil }
            switch Character(UnicodeScalar(kind)) {
            case "M":
                guard let to = point() else { return done(path) }
                path.move(to: to)
                (at, start) = (to, to)
                // More points after a move are lines.
                command = relative ? 108 : 76
            case "L":
                guard let to = point() else { return done(path) }
                path.addLine(to: to)
                at = to
            case "H":
                guard let x = scan.number() else { return done(path) }
                at.x = relative ? at.x + x : x
                path.addLine(to: at)
            case "V":
                guard let y = scan.number() else { return done(path) }
                at.y = relative ? at.y + y : y
                path.addLine(to: at)
            case "C":
                guard let one = point(), let two = point(), let to = point() else { return done(path) }
                path.addCurve(to: to, control1: one, control2: two)
                (at, handle) = (to, two)
            case "S":
                let one = mirrored("CS")
                guard let two = point(), let to = point() else { return done(path) }
                path.addCurve(to: to, control1: one, control2: two)
                (at, handle) = (to, two)
            case "Q":
                guard let one = point(), let to = point() else { return done(path) }
                path.addQuadCurve(to: to, control: one)
                (at, handle) = (to, one)
            case "T":
                let one = mirrored("QT")
                guard let to = point() else { return done(path) }
                path.addQuadCurve(to: to, control: one)
                (at, handle) = (to, one)
            case "A":
                guard let rx = scan.number(), let ry = scan.number(), let turn = scan.number(), let large = scan.flag(), let sweep = scan.flag(), let to = point() else { return done(path) }
                arc(path, from: at, to: to, rx: abs(rx), ry: abs(ry), turn: turn * .pi / 180, large: large, sweep: sweep)
                at = to
            case "Z":
                path.closeSubpath()
                at = start
            default:
                return done(path)
            }
            last = kind
        }
        return done(path)
    }

    private static func done(_ path: CGMutablePath) -> CGPath? { path.isEmpty ? nil : path }

    /// SVG gives an arc by its ends; it is drawn from its middle.
    private static func arc(_ path: CGMutablePath, from: CGPoint, to: CGPoint, rx: CGFloat, ry: CGFloat, turn: CGFloat, large: Bool, sweep: Bool) {
        guard rx > 0, ry > 0, from != to else { return path.addLine(to: to) }
        let half = CGPoint(x: (from.x - to.x) / 2, y: (from.y - to.y) / 2)
        let p = CGPoint(x: cos(turn) * half.x + sin(turn) * half.y, y: -sin(turn) * half.x + cos(turn) * half.y)
        // Too small to reach, it grows until it does.
        let grow = max(1, sqrt(p.x * p.x / (rx * rx) + p.y * p.y / (ry * ry)))
        let (rx, ry) = (rx * grow, ry * grow)
        let below = rx * rx * p.y * p.y + ry * ry * p.x * p.x
        let k = (large == sweep ? -1 : 1) * sqrt(max(0, (rx * rx * ry * ry - below) / below))
        let c = CGPoint(x: k * rx * p.y / ry, y: -k * ry * p.x / rx)
        let middle = CGPoint(x: cos(turn) * c.x - sin(turn) * c.y + (from.x + to.x) / 2, y: sin(turn) * c.x + cos(turn) * c.y + (from.y + to.y) / 2)
        let begin = atan2((p.y - c.y) / ry, (p.x - c.x) / rx), end = atan2((-p.y - c.y) / ry, (-p.x - c.x) / rx)
        var angle = end - begin
        if sweep, angle < 0 { angle += 2 * .pi }
        if !sweep, angle > 0 { angle -= 2 * .pi }
        let place = CGAffineTransform(translationX: middle.x, y: middle.y).rotated(by: turn).scaledBy(x: rx, y: ry)
        path.addRelativeArc(center: .zero, radius: 1, startAngle: begin, delta: angle, transform: place)
    }

    private struct Scan {
        private let bytes: [UInt8]
        private var i = 0

        init(_ bytes: [UInt8]) { self.bytes = bytes }

        private mutating func skip() {
            while i < bytes.count, bytes[i] == 32 || bytes[i] == 44 || (9...13).contains(bytes[i]) { i += 1 }
        }

        /// The next command, or the one before again when more numbers follow.
        mutating func command(after last: UInt8) -> UInt8? {
            skip()
            guard i < bytes.count else { return nil }
            let byte = bytes[i]
            if (65...90).contains(byte) || (97...122).contains(byte) {
                i += 1
                return byte
            }
            return last == 0 || last == 90 || last == 122 ? nil : last
        }

        mutating func number() -> CGFloat? {
            skip()
            let from = i
            if i < bytes.count, bytes[i] == 43 || bytes[i] == 45 { i += 1 }
            var dot = false
            while i < bytes.count, (48...57).contains(bytes[i]) || (bytes[i] == 46 && !dot) {
                if bytes[i] == 46 { dot = true }
                i += 1
            }
            if i < bytes.count, i > from, bytes[i] == 101 || bytes[i] == 69 {
                i += 1
                if i < bytes.count, bytes[i] == 43 || bytes[i] == 45 { i += 1 }
                while i < bytes.count, (48...57).contains(bytes[i]) { i += 1 }
            }
            return Double(String(decoding: bytes[from..<i], as: UTF8.self)).map { CGFloat($0) }
        }

        /// A 0 or 1, which may touch what comes after it.
        mutating func flag() -> Bool? {
            skip()
            guard i < bytes.count, bytes[i] == 48 || bytes[i] == 49 else { return nil }
            i += 1
            return bytes[i - 1] == 49
        }
    }
}

/// The colours a diagram may name.
enum SVGColour {
    static func read(_ text: String) -> CGColor? {
        let value = text.trimmingCharacters(in: .whitespaces).lowercased()
        if value == "none" { return nil }
        if value == "transparent" { return CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0) }
        if value.hasPrefix("#") {
            var hex = String(value.dropFirst())
            if hex.count < 6 { hex = hex.map { "\($0)\($0)" }.joined() }
            guard hex.count == 6 || hex.count == 8, let number = UInt64(hex, radix: 16) else { return nil }
            let rgb = hex.count == 8 ? number >> 8 : number
            return CGColor(srgbRed: CGFloat(rgb >> 16 & 255) / 255, green: CGFloat(rgb >> 8 & 255) / 255, blue: CGFloat(rgb & 255) / 255,
                           alpha: hex.count == 8 ? CGFloat(number & 255) / 255 : 1)
        }
        if let match = value.wholeMatch(of: #/(rgb|hsl)a?\(([^)]*)\)/#) {
            let parts = match.2.split { ", /".contains($0) }.map(String.init)
            guard parts.count >= 3 else { return nil }
            let part = { (i: Int, whole: CGFloat) -> CGFloat in
                let n = SVGReader.number(parts[i]) ?? 0
                return parts[i].hasSuffix("%") ? n / 100 : n / whole
            }
            let alpha = parts.count > 3 ? part(3, 1) : 1
            guard match.1 == "hsl" else { return CGColor(srgbRed: part(0, 255), green: part(1, 255), blue: part(2, 255), alpha: alpha) }
            let (h, s, l) = ((SVGReader.number(parts[0]) ?? 0) / 30, part(1, 100), part(2, 100))
            let channel = { (n: CGFloat) -> CGFloat in
                let k = (n + h).truncatingRemainder(dividingBy: 12)
                return l - s * min(l, 1 - l) * max(-1, min(k - 3, 9 - k, 1))
            }
            return CGColor(srgbRed: channel(0), green: channel(8), blue: channel(4), alpha: alpha)
        }
        return names[value].flatMap { read("#" + $0) }
    }

    /// CSS's names for colours.
    private static let names: [String: String] = Dictionary(uniqueKeysWithValues: """
    aliceblue f0f8ff antiquewhite faebd7 aqua 00ffff aquamarine 7fffd4 azure f0ffff beige f5f5dc bisque ffe4c4 black 000000 blanchedalmond ffebcd blue 0000ff blueviolet 8a2be2 brown a52a2a burlywood deb887 cadetblue 5f9ea0 chartreuse 7fff00 chocolate d2691e coral ff7f50 cornflowerblue 6495ed cornsilk fff8dc crimson dc143c cyan 00ffff darkblue 00008b darkcyan 008b8b darkgoldenrod b8860b darkgray a9a9a9 darkgreen 006400 darkgrey a9a9a9 darkkhaki bdb76b darkmagenta 8b008b darkolivegreen 556b2f darkorange ff8c00 darkorchid 9932cc darkred 8b0000 darksalmon e9967a darkseagreen 8fbc8f darkslateblue 483d8b darkslategray 2f4f4f darkslategrey 2f4f4f darkturquoise 00ced1 darkviolet 9400d3 deeppink ff1493 deepskyblue 00bfff dimgray 696969 dimgrey 696969 dodgerblue 1e90ff firebrick b22222 floralwhite fffaf0 forestgreen 228b22 fuchsia ff00ff gainsboro dcdcdc ghostwhite f8f8ff gold ffd700 goldenrod daa520 gray 808080 green 008000 greenyellow adff2f grey 808080 honeydew f0fff0 hotpink ff69b4 indianred cd5c5c indigo 4b0082 ivory fffff0 khaki f0e68c lavender e6e6fa lavenderblush fff0f5 lawngreen 7cfc00 lemonchiffon fffacd lightblue add8e6 lightcoral f08080 lightcyan e0ffff lightgoldenrodyellow fafad2 lightgray d3d3d3 lightgreen 90ee90 lightgrey d3d3d3 lightpink ffb6c1 lightsalmon ffa07a lightseagreen 20b2aa lightskyblue 87cefa lightslategray 778899 lightslategrey 778899 lightsteelblue b0c4de lightyellow ffffe0 lime 00ff00 limegreen 32cd32 linen faf0e6 magenta ff00ff maroon 800000 mediumaquamarine 66cdaa mediumblue 0000cd mediumorchid ba55d3 mediumpurple 9370db mediumseagreen 3cb371 mediumslateblue 7b68ee mediumspringgreen 00fa9a mediumturquoise 48d1cc mediumvioletred c71585 midnightblue 191970 mintcream f5fffa mistyrose ffe4e1 moccasin ffe4b5 navajowhite ffdead navy 000080 oldlace fdf5e6 olive 808000 olivedrab 6b8e23 orange ffa500 orangered ff4500 orchid da70d6 palegoldenrod eee8aa palegreen 98fb98 paleturquoise afeeee palevioletred db7093 papayawhip ffefd5 peachpuff ffdab9 peru cd853f pink ffc0cb plum dda0dd powderblue b0e0e6 purple 800080 rebeccapurple 663399 red ff0000 rosybrown bc8f8f royalblue 4169e1 saddlebrown 8b4513 salmon fa8072 sandybrown f4a460 seagreen 2e8b57 seashell fff5ee sienna a0522d silver c0c0c0 skyblue 87ceeb slateblue 6a5acd slategray 708090 slategrey 708090 snow fffafa springgreen 00ff7f steelblue 4682b4 tan d2b48c teal 008080 thistle d8bfd8 tomato ff6347 turquoise 40e0d0 violet ee82ee wheat f5deb3 white ffffff whitesmoke f5f5f5 yellow ffff00 yellowgreen 9acd32
    """.split(whereSeparator: \.isWhitespace).map(String.init).pairs())
}

private extension Array {
    func pairs() -> [(Element, Element)] { stride(from: 0, to: count - 1, by: 2).map { (self[$0], self[$0 + 1]) } }
}
