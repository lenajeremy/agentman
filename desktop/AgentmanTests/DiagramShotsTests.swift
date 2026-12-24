import SwiftUI
import XCTest
@testable import Agentman

/// Pictures of diagrams in a conversation and in a document's preview:
/// TEST_RUNNER_AGENTMAN_SHOTS=<folder>.
extension SiteShotsTests {
    private static let plan = """
    Here is the order I'd build it in. Each step only needs the ones before it:

    ```mermaid
    flowchart LR
        A["Stage 6 Core<br/>(Methods, Generics, Modules, fn values)"] --> B["Phase 1: Core std + Test"]
        B --> C["Phase 2: Projects & Packages<br/>(kraken.toml, lockfile, #line debug info)"]
        C --> D["Phase 3: Backend std + Scheduler<br/>(M:N tasks, channels, select, TCP, JSON, HTTP/1)"]
        C --> E["Editors & Distribution<br/>(VS Code, Neovim, Zed, Homebrew, install.sh)"]
        D --> F["Milestone A<br/>Kraken Web Framework (packages/web)"]
        F --> G["Milestone B<br/>Docs + Playground Server (site/) on Pier"]
        F --> H["Phase 6: Package Registry<br/>(built in Kraken, hosted on Pier)"]
    ```

    The web framework is the first thing people can use, so I'd start there.
    """
    private static let checkout = """
    # How checkout works

    A payment goes through three steps. The button only appears when the browser says Apple Pay is set up.

    ```mermaid
    sequenceDiagram
        actor B as Buyer
        participant S as Storefront
        participant A as API
        participant P as Payments
        B->>S: Tap Apple Pay
        S->>+A: Create payment
        A->>+P: Authorise
        alt Approved
            P-->>-A: Token
            A-->>S: Paid
            S-->>B: Thank you
        else Declined
            P-->>A: Reason
            A-->>-S: Try another card
        end
    ```

    ## Orders

    ```mermaid
    stateDiagram-v2
        direction LR
        [*] --> Open
        Open --> Paid : token
        Paid --> Shipped
        Paid --> Refunded
        Shipped --> [*]
        Refunded --> [*]
    ```

    ## Being written

    ```mermaid
    flowchart LR
        Cart --> Checkout
        Checkout -->
    ```
    """

    private func inTheme(_ theme: AppTheme, _ body: () throws -> Void) rethrows {
        let before = ThemeChoice.shared.theme
        ThemeChoice.shared.theme = theme
        defer { ThemeChoice.shared.theme = before }
        try body()
    }

    func testDiagramPictures() throws { try pictures(.classic) }

    func testDiagramPicturesInNew() throws { try pictures(.site) }

    private func pictures(_ theme: AppTheme) throws {
        guard let out = ProcessInfo.processInfo.environment["AGENTMAN_SHOTS"] else { throw XCTSkip("for screenshots") }
        let folder = URL(fileURLWithPath: out)
        for dark in [true, false] {
            let name = (theme == .site ? "new-" : "") + (dark ? "dark" : "light")
            try inTheme(theme) {
                let talk = try world(fresh: true) { fixtures in
                    var messages = Array((fixtures.messages["a"] ?? []).prefix(1))
                    let now = Int64(Date().timeIntervalSince1970 * 1000)
                    messages.append(Message(id: "plan", sessionId: "a", role: .assistant, ts: now - 60_000, text: Self.plan))
                    fixtures.messages["a"] = messages
                }
                talk.store.selection = .agent("a")
                _ = try shoot(ContentView(), size: CGSize(width: 1280, height: 860), dark: dark, store: talk.store, wait: 2.4,
                              to: folder.appendingPathComponent("diagram-chat-\(name).png"))

                // Its code, with the way back in sight and no pointer near.
                _ = try shoot(MarkdownCodeBlock(language: "mermaid", code: "flowchart LR\n    Cart --> Checkout\n    Checkout --> Paid",
                                                actions: [.init(title: "Show diagram", symbol: "point.3.connected.trianglepath.dotted") {}])
                                .padding(20).frame(width: 640).background(Palette.paper),
                              size: CGSize(width: 640, height: 170), dark: dark, store: talk.store, wait: 0.5,
                              to: folder.appendingPathComponent("diagram-as-code-\(name).png"))

                let root = talk.folders["storefront"]!
                try Data(Self.checkout.utf8).write(to: root.appendingPathComponent("CHECKOUT.md"))
                let editor = EditorRegistry.shared.store(for: root.path)
                editors.append(editor)
                editor.showAgentPanel = false
                editor.open("CHECKOUT.md")
                editor.active?.previewing = true
                _ = try shoot(EditorWindow(folder: root.path, client: talk.store.client), size: CGSize(width: 1280, height: 1500), dark: dark,
                              store: talk.store, wait: 3.0, titled: false, webPages: false,
                              to: folder.appendingPathComponent("diagram-editor-\(name).png"))
            }
        }
    }

    /// Opened larger, over the window it is in.
    func testADiagramOpensLarger() throws {
        let talk = try world(fresh: true) { fixtures in
            fixtures.messages["a"] = [Message(id: "plan", sessionId: "a", role: .assistant, ts: 1, text: Self.plan)]
        }
        talk.store.selection = .agent("a")
        let window = normalWindow(ContentView(), size: CGSize(width: 1280, height: 860), store: talk.store, wait: 2.0)
        defer { window.orderOut(nil) }
        XCTAssertNil(talk.store.lightbox)
        let look = DiagramLook(dark: true, site: false)
        var drawing: SVGDrawing?
        let drawn = expectation(description: "drawn")
        let code = MarkdownView(Self.plan).blocks.compactMap { block -> String? in
            if case .code(_, let code) = block.kind { code } else { nil }
        }[0]
        Task {
            if case .drawn(let found) = await Diagrams.shared.draw(code, look) { drawing = found }
            drawn.fulfill()
        }
        wait(for: [drawn], timeout: 5)
        let picture = try XCTUnwrap(drawing).image(ground: look.ground, margin: 24, corners: 12)
        XCTAssertEqual(picture.size.width, try XCTUnwrap(drawing).size.width + 48, accuracy: 0.01)
        talk.store.lightbox = Lightbox(image: picture, title: "Diagram")
        guard let out = ProcessInfo.processInfo.environment["AGENTMAN_SHOTS"] else { return }
        window.appearance = NSAppearance(named: .darkAqua)
        settle(0.8)
        try capture(window, size: CGSize(width: 1280, height: 860), to: URL(fileURLWithPath: out).appendingPathComponent("diagram-larger.png"))
    }
}
