import SwiftUI
import WebKit
import XCTest
@testable import Agentman

/// A file open in the editor's own page, in a window nobody sees.
@MainActor
class EditorPageCase: XCTestCase {
    var root: URL!
    var editor: EditorStore!
    var window: NSWindow!
    private let opens = LocalPage.open

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("card-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        LocalPage.open = opens
        window?.orderOut(nil)
        for document in editor?.documents ?? [] { editor.close(document) }
        for session in editor?.terminals ?? [] { editor.closeTerminal(session) }
        try? FileManager.default.removeItem(at: root)
    }

    func settle(_ seconds: TimeInterval = 0.3) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }

    func wait(_ what: String, _ seconds: TimeInterval = 10, line: UInt = #line, _ ready: () -> Bool) {
        let end = Date().addingTimeInterval(seconds)
        // Asked once each time: true now, it may not be a moment later, as
        // when a card in view grows a line.
        var happened = ready()
        while !happened, Date() < end { settle(0.05); happened = ready() }
        XCTAssertTrue(happened, "Never happened: \(what)", line: line)
    }

    /// What some of the page's own code answers.
    @discardableResult
    func page(_ code: String, line: UInt = #line) -> String {
        var answer: String?
        editor.monaco?.webView.callAsyncJavaScript("return String(await (async () => { \(code) })())", arguments: [:], in: nil, in: .page) { result in
            switch result {
            case .success(let value): answer = value as? String ?? "nothing"
            case .failure(let error): answer = "failed: \(error)"
            }
        }
        let end = Date().addingTimeInterval(5)
        while answer == nil, Date() < end { settle(0.02) }
        XCTAssertFalse(answer?.hasPrefix("failed") ?? true, answer ?? "No answer", line: line)
        return answer ?? ""
    }

    func text(_ selector: String) -> String { page("return document.querySelector('\(selector)')?.innerText ?? 'none'") }
    func click(_ selector: String) { page("document.querySelector('\(selector)').click()"); settle(0.1) }

    /// As the mouse does it, where Monaco listens.
    func press(_ selector: String) {
        page("""
        const at = document.querySelector('\(selector)'), box = at.getBoundingClientRect()
        const where = { bubbles: true, cancelable: true, clientX: box.x + box.width / 2, clientY: box.y + box.height / 2, button: 0, buttons: 1, pointerId: 1, view: window }
        at.dispatchEvent(new PointerEvent('pointerdown', where)); at.dispatchEvent(new MouseEvent('mousedown', where))
        at.dispatchEvent(new PointerEvent('pointerup', where)); at.dispatchEvent(new MouseEvent('mouseup', where)); at.dispatchEvent(new MouseEvent('click', where))
        """)
        settle(0.1)
    }

    func show(_ name: String, _ text: String, height: CGFloat = 700, runs: Bool = true) throws -> EditorDocument {
        try Data(text.utf8).write(to: root.appendingPathComponent(name))
        editor = EditorRegistry.shared.store(for: root.path)
        editor.showAgentPanel = false
        editor.open(name)
        let agents = AgentsStore()
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: height), styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.contentView = NSHostingView(rootView: EditorWindow(folder: root.path, client: agents.client).environment(agents))
        window.orderFrontRegardless()
        let document = try XCTUnwrap(editor.active)
        wait("the web view") { self.editor.monaco?.webView.window != nil }
        // A page nobody can see draws nothing, unless told not to look.
        let web = try XCTUnwrap(editor.monaco?.webView), occlusion = NSSelectorFromString("_setWindowOcclusionDetectionEnabled:")
        if web.responds(to: occlusion) {
            typealias Setter = @convention(c) (AnyObject, Selector, Bool) -> Void
            unsafeBitCast(web.method(for: occlusion), to: Setter.self)(web, occlusion, false)
            web.isHidden = true
            settle(0.2)
            web.isHidden = false
        }
        if runs { wait("it can be run") { document.runnable != nil } }
        wait("the page") { self.page("return document.querySelectorAll('.view-line').length") != "0" }
        return document
    }
}
