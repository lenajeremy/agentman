import SwiftUI
import XCTest
@testable import Agentman

/// Mermaid diagrams in replies and documents: what is drawn, what is shown
/// while one is written or can't be, and how large.
@MainActor
final class DiagramTests: XCTestCase {
    private let dark = DiagramLook(dark: true, site: false)

    private func drawing(_ code: String, _ look: DiagramLook? = nil, file: StaticString = #filePath, line: UInt = #line) async throws -> SVGDrawing {
        switch await Diagrams.shared.draw(code, look ?? dark) {
        case .drawn(let drawing): return drawing
        case .problem(let why, let at):
            XCTFail("line \(at ?? 0): \(why)", file: file, line: line)
            throw CancellationError()
        }
    }

    func testAFlowchartIsDrawnWithItsWords() async throws {
        let drawing = try await drawing("flowchart LR\n  A[Start] -->|go on| B{Really?}\n  B --> C[End]")
        XCTAssertEqual(Set(drawing.words), ["Start", "go on", "Really?", "End"])
        XCTAssertGreaterThan(drawing.size.width, drawing.size.height)
    }

    // Every kind an agent is likely to write comes back as a drawing.
    func testEveryKindOfDiagramIsDrawn() async throws {
        for (kind, code) in Self.kinds {
            guard case .drawn(let drawing) = await Diagrams.shared.draw(code, dark) else {
                XCTFail("\(kind): \(DiagramBlock.trouble(await Diagrams.shared.draw(code, dark)) ?? "")")
                continue
            }
            XCTAssertFalse(drawing.words.isEmpty, kind)
        }
    }

    func testAMistakeSaysWhichLineItIsOn() async {
        let outcome = await Diagrams.shared.draw("flowchart LR\n  A --> B\n  B -->", dark)
        let said = DiagramBlock.trouble(outcome) ?? ""
        XCTAssertTrue(said.hasPrefix("This diagram can't be drawn. Line 3: "), said)
    }

    func testOneTooLongIsRefusedRatherThanDrawn() async {
        let outcome = await Diagrams.shared.draw("flowchart TD\n" + String(repeating: "  a --> b\n", count: 6000), dark)
        XCTAssertNotNil(DiagramBlock.trouble(outcome))
    }

    // Drawn once for each look, and there at once the next time.
    func testADrawingIsKeptForItsLook() async throws {
        let code = "flowchart LR\n  Kept --> Once"
        XCTAssertNil(Diagrams.shared.known(code, dark))
        _ = try await drawing(code)
        XCTAssertNotNil(Diagrams.shared.known(code, dark))
        XCTAssertNil(Diagrams.shared.known(code, DiagramLook(dark: false, site: false)))
        XCTAssertEqual(Set([true, false].flatMap { dark in [true, false].map { DiagramLook(dark: dark, site: $0) } }).count, 4)
    }

    // Its thread stops when nothing has come for a while, and says so, so
    // the next diagram starts another.
    func testTheEngineStopsAfterAQuietSpell() async throws {
        let engine = DiagramEngine(idle: 0.2)
        let outcome = await withCheckedContinuation { waiting in
            XCTAssertTrue(engine.take(.init(code: "flowchart LR\n  A --> B", look: dark) { waiting.resume(returning: $0) }))
        }
        guard case .drawn = outcome else { return XCTFail("not drawn") }
        try await Task.sleep(for: .milliseconds(900))
        XCTAssertFalse(engine.take(.init(code: "", look: dark) { _ in }))
    }

    // Mermaid sizes a box by the app's font: words fit in what it was given.
    func testTheFontsWidthsAreTheAppsOwn() throws {
        let table = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(DiagramLook.font.utf8)) as? [String: Any])
        let regular = try XCTUnwrap(table["regular"] as? String)
        XCTAssertEqual(regular.count, (95 + 96) * 2)
        let at = regular.index(regular.startIndex, offsetBy: (Int(UInt8(ascii: "M")) - 0x20) * 2)
        let wide = try XCTUnwrap(Int(regular[at..<regular.index(at, offsetBy: 2)], radix: 36))
        let real = NSAttributedString(string: "M", attributes: [.font: NSFont.systemFont(ofSize: 14)]).size().width
        XCTAssertEqual(CGFloat(wide) * 14 / 1000, real, accuracy: 0.02)
    }

    // MARK: In Markdown

    private func unfinished(_ source: String) -> [Bool] {
        func all(_ blocks: [MarkdownBlock]) -> [Bool] {
            blocks.flatMap { block -> [Bool] in
                switch block.kind {
                case .code: return [block.unfinished]
                case .quote(let inside): return all(inside)
                case .list(_, _, let items): return items.flatMap(all)
                default: return []
                }
            }
        }
        return all(MarkdownView(source).blocks)
    }

    // A reply still being written ends in a block nothing has closed yet.
    func testABlockStillBeingWrittenIsUnfinished() {
        XCTAssertEqual(unfinished("```mermaid"), [true])
        XCTAssertEqual(unfinished("```mermaid\n"), [true])
        XCTAssertEqual(unfinished("```mermaid\nflowchart LR"), [true])
        XCTAssertEqual(unfinished("```mermaid\nflowchart LR\n  A --> B\n"), [true])
        XCTAssertEqual(unfinished("```mermaid\nflowchart LR\n  A --> B\n``"), [true])
        XCTAssertEqual(unfinished("```mermaid\nflowchart LR\n  A --> B\n```"), [false])
        XCTAssertEqual(unfinished("Look:\n\n```mermaid\nflowchart LR\n  A --> B\n```\n\nAnd so on."), [false])
        XCTAssertEqual(unfinished("~~~mermaid\nflowchart LR\n~~~\n\n```mermaid\nflowchart"), [false, true])
        XCTAssertEqual(unfinished("````mermaid\nflowchart LR\n````"), [false])
        XCTAssertEqual(unfinished("1. First\n\n   ```mermaid\n   flowchart LR\n   ```\n2. Second"), [false])
        XCTAssertEqual(unfinished("> ```mermaid\n> flowchart LR\n> ```"), [false])
        XCTAssertEqual(unfinished("```mermaid\r\nflowchart LR\r\n```\r\n"), [false])
    }

    // Lines that look like a closing fence and are still code, as Markdown
    // has it: a shorter one, the other mark, one with words after it, and
    // one too far in.
    func testAFenceThatDoesNotCloseABlockLeavesItUnfinished() {
        XCTAssertEqual(unfinished("````mermaid\nflowchart LR\n```"), [true])
        XCTAssertEqual(unfinished("```mermaid\nflowchart LR\n~~~"), [true])
        XCTAssertEqual(unfinished("~~~mermaid\nflowchart LR\n```"), [true])
        XCTAssertEqual(unfinished("```mermaid\nflowchart LR\n``` no"), [true])
        XCTAssertEqual(unfinished("```mermaid\nflowchart LR\n    ```"), [true])
        XCTAssertEqual(unfinished("```mermaid\nflowchart LR\n\t```"), [true])
        XCTAssertEqual(unfinished("- ```mermaid\n  flowchart LR\n      ```"), [true])
        XCTAssertEqual(unfinished("> ```mermaid\n> flowchart LR\n>     ```"), [true])
        XCTAssertEqual(unfinished("```mermaid\nflowchart LR\n\n\n"), [true])
        XCTAssertEqual(unfinished("```mermaid\r\nflowchart LR\r\n~~~\r\n"), [true])
        // And ones that do.
        XCTAssertEqual(unfinished("```mermaid\nflowchart LR\n`````"), [false])
        XCTAssertEqual(unfinished("```mermaid\nflowchart LR\n   ```"), [false])
        XCTAssertEqual(unfinished("```mermaid\nflowchart LR\n```  \t"), [false])
        XCTAssertEqual(unfinished("  ```mermaid\n  flowchart LR\n```"), [false])
        XCTAssertEqual(unfinished("- ```mermaid\n  flowchart LR\n  ```"), [false])
        XCTAssertEqual(unfinished(">```mermaid\n>flowchart LR\n>```"), [false])
        XCTAssertEqual(unfinished(">```mermaid\n>flowchart LR\n>    ```"), [false])
        XCTAssertEqual(unfinished("```mermaid\n```"), [false])
        XCTAssertEqual(unfinished("```mermaid\nflowchart LR\n\n\n```"), [false])
        XCTAssertEqual(unfinished("> 1. ```mermaid\n>    flowchart LR\n>    ```\n\nDone."), [false])
    }

    // MARK: How large

    func testADiagramFitsAndThenScrolls() {
        let small = CGSize(width: 300, height: 200)
        XCTAssertEqual(DiagramRoom.shown(small, in: 700), small)
        XCTAssertEqual(DiagramRoom.shown(CGSize(width: 1000, height: 500), in: 700).width, 700, accuracy: 0.01)
        // No smaller than its words can be read: it scrolls from there.
        XCTAssertEqual(DiagramRoom.shown(CGSize(width: 2000, height: 500), in: 700).width, 1200, accuracy: 0.01)
        // One of a size nobody reads in place is brought within reach.
        XCTAssertEqual(DiagramRoom.shown(CGSize(width: 9000, height: 500), in: 700).width, 2100, accuracy: 0.01)
        XCTAssertEqual(DiagramRoom.shown(CGSize(width: 200, height: 48000), in: 700).height, 1200, accuracy: 0.01)
        XCTAssertEqual(DiagramRoom.shown(small, in: 0), small)
    }

    /// What the block is given, changed as a document is typed in.
    @Observable final class Typed {
        var code: String
        init(_ code: String) { self.code = code }
    }

    private struct Page: View {
        let typed: Typed
        var body: some View { DiagramBlock(code: typed.code).frame(width: 600).fixedSize(horizontal: false, vertical: true) }
    }

    private func height(of view: NSView, settling seconds: TimeInterval) -> CGFloat {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
        view.layoutSubtreeIfNeeded()
        return view.fittingSize.height
    }

    // While its text is edited the last drawing stays up, with why the text
    // isn't one under it once the typing stops; put right, the note goes.
    func testTheLastDrawingStaysWhileItsTextIsEdited() throws {
        let typed = Typed("flowchart LR\n  A[One] --> B[Two]")
        let view = NSHostingView(rootView: Page(typed: typed))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 500), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = view
        window.orderFrontRegardless()
        defer { window.close() }
        let drawn = height(of: view, settling: 1)
        guard case .drawn(let picture) = Diagrams.shared.known(typed.code, DiagramLook(dark: false, site: Look.site)) else { return XCTFail("not drawn") }
        let expected = picture.size.height
        XCTAssertEqual(drawn, expected + 45, accuracy: 8, "the drawing at its own size, under its name")
        typed.code += "\n  B -->"
        XCTAssertEqual(height(of: view, settling: 0.3), drawn, accuracy: 0.5, "nothing moves in the middle of a line")
        XCTAssertGreaterThan(height(of: view, settling: 1.2), drawn + 20, "why, under the drawing")
        typed.code += " C[Three]"
        XCTAssertEqual(height(of: view, settling: 0.8), drawn, accuracy: 2, "the note goes")
        // One that can't be drawn from the start is code, with why.
        let wrong = NSHostingView(rootView: Page(typed: Typed("flowchart LR\n  A -->")))
        window.contentView = wrong
        let code = NSHostingView(rootView: MarkdownCodeBlock(language: "mermaid", code: "flowchart LR\n  A -->").frame(width: 600).fixedSize(horizontal: false, vertical: true))
        XCTAssertGreaterThan(height(of: wrong, settling: 1), code.fittingSize.height + 20, "the code, and why under it")
    }

    // A click opens it larger, over the window it is in and no other.
    func testAClickOpensItLargerInItsOwnWindow() throws {
        let store = AgentsStore()
        let code = "flowchart LR\n  A[Click] --> B[Me]"
        let view = NSHostingView(rootView: DiagramBlock(code: code).frame(width: 600).fixedSize(horizontal: false, vertical: true)
            .environment(\.lightboxPlace, "/a/folder").environment(store))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 140), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = view
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        _ = height(of: view, settling: 1)
        XCTAssertNil(store.lightbox)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            window.sendEvent(NSEvent.mouseEvent(with: type, location: NSPoint(x: 300, y: 60), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!)
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        }
        let opened = try XCTUnwrap(store.lightbox)
        XCTAssertEqual(opened.place, "/a/folder")
        XCTAssertEqual(opened.pictures.count, 1)
    }

    // MARK: Drawings

    func testShapesAreReadWhereTheyAre() throws {
        XCTAssertEqual(SVGPath.read("M10,10h20v10h-20z")?.boundingBox, CGRect(x: 10, y: 10, width: 20, height: 10))
        // Numbers run together, and an arc's flags with them.
        XCTAssertEqual(SVGPath.read("M0 0l10-5.5.5.5")?.currentPoint, CGPoint(x: 10.5, y: -5))
        let half = try XCTUnwrap(SVGPath.read("M0,0A5,5 0 0110,0")).boundingBox
        XCTAssertEqual(half.minY, -5, accuracy: 0.01)
        XCTAssertEqual(half.width, 10, accuracy: 0.01)
        XCTAssertNil(SVGPath.read("nonsense"))
    }

    func testColoursAreReadAsAPageWould() {
        func parts(_ text: String) -> [Int]? { SVGColour.read(text)?.components?.map { Int(($0 * 255).rounded()) } }
        XCTAssertEqual(parts("#f80"), [255, 136, 0, 255])
        XCTAssertEqual(parts("#11223380"), [17, 34, 51, 128])
        XCTAssertEqual(parts("rgb(10, 20, 30)"), [10, 20, 30, 255])
        XCTAssertEqual(parts("hsl(120, 100%, 50%)"), [0, 255, 0, 255])
        XCTAssertEqual(parts("Teal"), [0, 128, 128, 255])
        XCTAssertNil(SVGColour.read("none"))
        XCTAssertNil(SVGColour.read("notacolour"))
    }

    func testWhatIsNoDrawingIsRefused() {
        XCTAssertNil(SVGDrawing(""))
        XCTAssertNil(SVGDrawing("<svg"))
        XCTAssertNil(SVGDrawing("<svg viewBox=\"0 0 0 0\"/>"))
        XCTAssertNil(SVGDrawing("<svg viewBox=\"0 0 nan 5\"/>"))
        XCTAssertNotNil(SVGDrawing("<svg viewBox=\"0 0 5 5\"/>"))
    }

    static let kinds: [(String, String)] = [
        ("flowchart", "flowchart TD\n  A([Round]) --> B[(Data)]\n  B -.-> C((Dot))\n  subgraph One\n    C ==> D{{Six}}\n  end"),
        ("sequence", "sequenceDiagram\n  actor U as User\n  participant A as App\n  U->>+A: Press\n  Note over U,A: A note\n  loop every second\n    A-->>-U: Done\n  end"),
        ("class", "classDiagram\n  Animal <|-- Dog\n  Animal : +String name\n  Animal : +speak() void"),
        ("state", "stateDiagram-v2\n  [*] --> Idle\n  Idle --> Busy : start\n  Busy --> [*]"),
        ("er", "erDiagram\n  CUSTOMER ||--o{ ORDER : places\n  CUSTOMER {\n    string name PK\n  }"),
        ("gantt", "gantt\n  title Plan\n  dateFormat YYYY-MM-DD\n  section Editor\n  Run file :done, a, 2026-12-20, 3d\n  Tests :after a, 4d"),
        ("pie", "pie title Files\n  \"Swift\" : 45\n  \"Go\" : 30"),
        ("mindmap", "mindmap\n  root((Kraken))\n    Compiler\n      Parser\n    Tools"),
        ("git", "gitGraph\n  commit\n  branch feature\n  commit\n  checkout main\n  merge feature"),
        ("timeline", "timeline\n  title History\n  2025 : Start\n  2026 : Editor"),
        ("quadrant", "quadrantChart\n  x-axis Low --> High\n  y-axis Low --> High\n  A: [0.3, 0.6]"),
        ("chart", "xychart-beta\n  x-axis [a, b, c]\n  bar [30, 60, 90]\n  line [20, 50, 80]"),
        ("journey", "journey\n  title My day\n  section Work\n    Make tea: 5: Me"),
        ("block", "block-beta\n  columns 2\n  a b"),
        ("architecture", "architecture-beta\n  service db(database)[Database]\n  service api(server)[Server]\n  api:R -- L:db"),
    ]
}
