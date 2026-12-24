import AppKit
import JavaScriptCore

/// Draws the Mermaid diagrams agents write in their replies and people keep
/// in their documents.
///
/// Mermaid is JavaScript. It is run here by itself, on a thread of its own,
/// with no web page: it is given a diagram's text and hands back a drawing
/// (SVG), which SVGDrawing puts on screen. Nothing it is given can reach the
/// network, a file or the rest of the app.
@MainActor
final class Diagrams {
    static let shared = Diagrams()

    /// A diagram drawn, or why it can't be.
    enum Outcome: Sendable {
        case drawn(SVGDrawing)
        /// What is wrong, and the line of the diagram it is on, from 1.
        case problem(String, line: Int?)
    }

    private final class Kept {
        let outcome: Outcome
        init(_ outcome: Outcome) { self.outcome = outcome }
    }

    /// Drawn before, by look and text: a conversation is laid out often and
    /// its diagrams never change.
    private let kept: NSCache<NSString, Kept> = {
        let cache = NSCache<NSString, Kept>()
        cache.countLimit = 80
        return cache
    }()
    private var engine: DiagramEngine?

    private static func key(_ code: String, _ look: DiagramLook) -> NSString { "\(look.colours)\n\(code)" as NSString }

    /// This diagram, when it has been drawn before in this look.
    func known(_ code: String, _ look: DiagramLook) -> Outcome? {
        kept.object(forKey: Self.key(code, look))?.outcome
    }

    func draw(_ code: String, _ look: DiagramLook) async -> Outcome {
        if let known = known(code, look) { return known }
        let outcome = await withCheckedContinuation { waiting in
            let job = DiagramEngine.Job(code: code, look: look) { waiting.resume(returning: $0) }
            if engine?.take(job) != true {
                // The first, or the one before has stopped after a quiet spell.
                let started = DiagramEngine()
                _ = started.take(job)
                engine = started
            }
        }
        kept.setObject(Kept(outcome), forKey: Self.key(code, look))
        return outcome
    }
}

/// Mermaid, loaded on a thread of its own and let go again when no diagram
/// has come for a while: loaded, it takes tens of megabytes.
final class DiagramEngine: @unchecked Sendable {
    struct Job: Sendable {
        let code: String
        let look: DiagramLook
        let done: @Sendable (Diagrams.Outcome) -> Void
    }

    private let door = NSCondition()
    private var jobs: [Job] = []
    private var started = false
    private var ended = false
    private let idle: TimeInterval

    init(idle: TimeInterval = 60) { self.idle = idle }

    /// Takes a diagram to draw, unless it has stopped.
    func take(_ job: Job) -> Bool {
        door.lock()
        defer { door.unlock() }
        guard !ended else { return false }
        jobs.append(job)
        door.signal()
        if !started {
            started = true
            let thread = Thread { self.run() }
            thread.name = "Diagrams"
            thread.qualityOfService = .userInitiated
            // As deep as the main thread's: laying out nested groups calls
            // itself, and a side thread's half a megabyte runs out.
            thread.stackSize = 8 << 20
            thread.start()
        }
        return true
    }

    private func next() -> Job? {
        door.lock()
        defer { door.unlock() }
        let until = Date().addingTimeInterval(idle)
        while jobs.isEmpty {
            guard door.wait(until: until) || !jobs.isEmpty else {
                ended = true
                return nil
            }
        }
        return jobs.removeFirst()
    }

    private func run() {
        let mermaid = autoreleasepool { Self.load() }
        while let job = next() {
            autoreleasepool { job.done(Self.draw(job, with: mermaid)) }
        }
    }

    private static func load() -> JSContext? {
        guard let file = Bundle.main.resourceURL?.appendingPathComponent("EditorWeb/mermaid.js"),
              let source = try? String(contentsOf: file, encoding: .utf8),
              let context = JSContext() else { return nil }
        context.evaluateScript(source, withSourceURL: file)
        return context
    }

    /// What the script hands back.
    private struct Reply: Decodable {
        var svg: String?
        var problem: String?
        var line: Int?
    }

    private static func draw(_ job: Job, with context: JSContext?) -> Diagrams.Outcome {
        guard let context, let script = context.objectForKeyedSubscript("agentmanDiagram"), !script.isUndefined else {
            return .problem("Agentman's drawing script is missing.", line: nil)
        }
        nonisolated(unsafe) var said: String?
        let done: @convention(block) (String) -> Void = { said = $0 }
        // It answers before the call returns: a promise's next step runs as
        // soon as the script has nothing else to do.
        script.call(withArguments: [job.code, job.look.colours, DiagramLook.font, unsafeBitCast(done, to: AnyObject.self)])
        guard let said, let reply = try? JSONDecoder().decode(Reply.self, from: Data(said.utf8)) else {
            return .problem("It couldn't be read.", line: nil)
        }
        if let svg = reply.svg, let drawing = SVGDrawing(svg) { return .drawn(drawing) }
        return .problem(reply.problem ?? "It couldn't be read.", line: reply.line)
    }
}

/// The colours a diagram is drawn in, as the script takes them, and the
/// widths of the app's font.
struct DiagramLook: Hashable, Sendable {
    let colours: String
    /// What it sits on, for a picture of it by itself.
    var ground: NSColor { SVGColour.read(shade).flatMap(NSColor.init(cgColor:)) ?? .black }
    private let shade: String

    init(dark: Bool, site: Bool) {
        let colours = Self.colours(dark: dark, site: site)
        self.colours = Self.json(colours)
        shade = colours["ground"] as? String ?? ""
    }

    /// Set on a code block's own ground, in the app's greys, with the edges
    /// of the site's cards in New. The accents tell things apart: a chart's
    /// slices, branches, tasks.
    private static func colours(dark: Bool, site: Bool) -> [String: Any] {
        var colours: [String: Any] = dark
            ? ["ground": "#202020", "node": "#2e2e2e", "edge": "#5c5c5c", "text": "#f2f2f2", "soft": "#d0d0d0", "line": "#9a9a9a",
               "group": "#262626", "groupEdge": "#3d3d3d", "note": "#3a3320", "noteEdge": "#6e5f2e",
               "accents": ["#6d9bff", "#3ccb8f", "#f2a867", "#b79cf7", "#6ccbda", "#f2879f", "#d9c06a", "#9fb2c8"]]
            : ["ground": "#efefef", "node": "#ffffff", "edge": "#bdbdbd", "text": "#101010", "soft": "#3c3c3c", "line": "#6e6e6e",
               "group": "#e7e7e7", "groupEdge": "#d2d2d2", "note": "#fff6d6", "noteEdge": "#e3cb7c",
               "accents": ["#3268f5", "#12935f", "#c2691a", "#7c5cd6", "#16808f", "#d0426b", "#9a7710", "#5b6b82"]]
        if site {
            colours.merge(dark
                ? ["ground": "#0d0d0d", "node": "#1f1814", "edge": "#a69b92", "line": "#a69b92", "group": "#14100d", "groupEdge": "#4a4039"]
                : ["ground": "#ffffff", "node": "#fff7ec", "edge": "#4a423c", "line": "#4a423c", "group": "#fffbf5", "groupEdge": "#cfc4b8"]) { $1 }
        }
        colours["dark"] = dark
        return colours
    }

    private static func json(_ object: [String: Any]) -> String {
        (try? JSONSerialization.data(withJSONObject: object, options: .sortedKeys)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }

    /// How wide the app's font sets each letter, in thousandths of its size
    /// as two base-36 digits: space to ~, then the letters of Western
    /// Europe. Mermaid sizes its boxes by it.
    static let font: String = {
        let size: CGFloat = 14
        func widths(_ font: NSFont) -> String {
            (Array(UInt8(0x20)...0x7E) + Array(0xA0...0xFF)).map { code in
                let width = NSAttributedString(string: String(UnicodeScalar(code)), attributes: [.font: font]).size().width
                let digits = String(min(1295, Int((width / size * 1000).rounded())), radix: 36)
                return digits.count < 2 ? "0" + digits : digits
            }.joined()
        }
        let regular = NSFont.systemFont(ofSize: size)
        return json(["format": 1, "family": "agentman", "aliases": [String](), "lineGap": 0,
                     "ascent": Int(regular.ascender / size * 1000), "descent": Int(-regular.descender / size * 1000),
                     "regular": widths(regular), "bold": widths(.systemFont(ofSize: size, weight: .bold))])
    }()
}
