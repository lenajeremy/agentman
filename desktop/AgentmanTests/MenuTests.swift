import AppKit
import SwiftUI
import XCTest
@testable import Agentman

@MainActor
final class MenuTests: XCTestCase {
    func testKeyboardNavigationSortsByVisualOrderAndSkipsDisabled() {
        let nav = MenuNavigationModel()
        var fired: [String] = []

        let third = UUID()
        let first = UUID()
        let disabled = UUID()
        let second = UUID()

        nav.register(MenuRegisteredItem(id: third, minY: 120, enabled: true, isSubmenu: false, trigger: { fired.append("third") }, openSubmenu: nil))
        nav.register(MenuRegisteredItem(id: first, minY: 20, enabled: true, isSubmenu: false, trigger: { fired.append("first") }, openSubmenu: nil))
        nav.register(MenuRegisteredItem(id: disabled, minY: 50, enabled: false, isSubmenu: false, trigger: { fired.append("disabled") }, openSubmenu: nil))
        nav.register(MenuRegisteredItem(id: second, minY: 80, enabled: true, isSubmenu: false, trigger: { fired.append("second") }, openSubmenu: nil))

        XCTAssertEqual(nav.orderedEnabledItems.map(\.id), [first, second, third])

        nav.moveSelection(delta: 1)
        XCTAssertEqual(nav.activeID, first)

        nav.moveSelection(delta: 1)
        XCTAssertEqual(nav.activeID, second)

        nav.moveSelection(delta: 1)
        XCTAssertEqual(nav.activeID, third)

        // Wraps cleanly back to the top.
        nav.moveSelection(delta: 1)
        XCTAssertEqual(nav.activeID, first)

        // Moving up wraps to the bottom.
        nav.moveSelection(delta: -1)
        XCTAssertEqual(nav.activeID, third)

        XCTAssertTrue(nav.activateSelected())
        XCTAssertEqual(fired, ["third"])
    }

    func testSubmenuActivationOpensSubmenu() {
        let nav = MenuNavigationModel()
        var opened = false
        let subID = UUID()

        nav.register(MenuRegisteredItem(
            id: subID,
            minY: 10,
            enabled: true,
            isSubmenu: true,
            trigger: {},
            openSubmenu: { opened = true }
        ))
        nav.moveSelection(delta: 1)
        XCTAssertTrue(nav.openSelectedSubmenu())
        XCTAssertTrue(opened)
    }

    func testShortcutDetectionDistinguishesKeycapsFromHints() {
        XCTAssertTrue(MenuKeyCaps.looksLikeShortcut("⌃`"))
        XCTAssertTrue(MenuKeyCaps.looksLikeShortcut("⌥⌘C"))
        XCTAssertTrue(MenuKeyCaps.looksLikeShortcut("⇧⌘E"))
        XCTAssertTrue(MenuKeyCaps.looksLikeShortcut("/btw"))

        XCTAssertFalse(MenuKeyCaps.looksLikeShortcut("opens panel"))
        XCTAssertFalse(MenuKeyCaps.looksLikeShortcut("3 active"))
        XCTAssertFalse(MenuKeyCaps.looksLikeShortcut("staged"))
    }

    func testPanelFrameFlipsAboveNearBottomEdgeAndClampsInsideScreen() {
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let lowAnchor = CGRect(x: 1300, y: 40, width: 80, height: 26)

        let frame = MenuPanelPresenter.computePanelFrame(
            anchorRect: lowAnchor,
            cardWidth: 300,
            cardHeight: 240,
            visibleScreen: screen,
            edge: .trailing,
            preferredVerticalEdge: .bottom,
            shift: 0,
            isContextMenu: false
        )

        let visibleCard = CGRect(
            x: frame.minX + MenuPanelPresenter.shadowInsetX,
            y: frame.minY + MenuPanelPresenter.shadowInsetBottom,
            width: frame.width - MenuPanelPresenter.shadowInsetX * 2,
            height: frame.height - MenuPanelPresenter.shadowInsetTop - MenuPanelPresenter.shadowInsetBottom
        )

        // Flipped above lowAnchor since there is not enough room below y=40.
        XCTAssertGreaterThanOrEqual(visibleCard.minY, lowAnchor.maxY)
        XCTAssertLessThanOrEqual(visibleCard.maxX, screen.maxX - 8)
        XCTAssertGreaterThanOrEqual(visibleCard.minX, screen.minX + 8)
    }

    func testComposerMenuOpensUpwardWhenPreferredTop() {
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let composerAnchor = CGRect(x: 700, y: 120, width: 140, height: 26)

        let frame = MenuPanelPresenter.computePanelFrame(
            anchorRect: composerAnchor,
            cardWidth: 274,
            cardHeight: 260,
            visibleScreen: screen,
            edge: .trailing,
            preferredVerticalEdge: .top,
            shift: 0,
            isContextMenu: false
        )

        let visibleCardMinY = frame.minY + MenuPanelPresenter.shadowInsetBottom
        XCTAssertGreaterThanOrEqual(visibleCardMinY, composerAnchor.maxY)
    }

    func testContextMenuFlipsLeftNearRightEdge() {
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let cursorAnchor = CGRect(x: 1400, y: 600, width: 1, height: 1)

        let frame = MenuPanelPresenter.computePanelFrame(
            anchorRect: cursorAnchor,
            cardWidth: 268,
            cardHeight: 300,
            visibleScreen: screen,
            edge: .leading,
            preferredVerticalEdge: .bottom,
            shift: 0,
            isContextMenu: true
        )

        let visibleCardMaxX = frame.maxX - MenuPanelPresenter.shadowInsetX
        XCTAssertLessThanOrEqual(visibleCardMaxX, cursorAnchor.minX)
    }

    func testSubmenuFlipsLeftNearRightEdge() {
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let parentCard = CGRect(x: 1150, y: 400, width: 268, height: 300)
        let rowRect = CGRect(x: 1156, y: 580, width: 256, height: 33)

        let frame = MenuPanelPresenter.computeSubmenuFrame(
            rowScreenRect: rowRect,
            parentCardRect: parentCard,
            cardWidth: 224,
            cardHeight: 200,
            visibleScreen: screen
        )

        let visibleSubMaxX = frame.maxX - MenuPanelPresenter.shadowInsetX
        XCTAssertLessThanOrEqual(visibleSubMaxX, parentCard.minX)
    }

    func testTerminalCommandMatchesSessionType() {
        let liveTmux = Session(
            id: "claude:abc-123",
            kind: "claude",
            name: "Checkout",
            cwd: "/Users/mac/Desktop/all/agentman",
            state: .idle,
            inject: "tmux",
            lastActivityAt: nil
        )
        XCTAssertEqual(AgentThreadView.terminalCommand(for: liveTmux), "am attach claude:abc-123")

        let endedCodex = Session(
            id: "codex:0199-thread",
            kind: "codex",
            name: "Refactor",
            cwd: "/Users/mac/My Projects/agent's repo",
            state: .ended,
            inject: "none",
            lastActivityAt: nil
        )
        XCTAssertEqual(
            AgentThreadView.terminalCommand(for: endedCodex),
            "cd '/Users/mac/My Projects/agent'\\''s repo' && am codex --resume 0199-thread"
        )

        let endedCursor = Session(
            id: "cursor-cli:cur-42",
            kind: "cursor-cli",
            name: "UI",
            cwd: "/tmp/app",
            state: .ended,
            inject: "none",
            lastActivityAt: nil
        )
        XCTAssertEqual(
            AgentThreadView.terminalCommand(for: endedCursor),
            "cd /tmp/app && am cursor --resume cur-42"
        )

        let muse = Session(
            id: "muse:550e8400-e29b-41d4-a716-446655440000",
            kind: "muse",
            name: "Plan",
            cwd: "/tmp/app",
            state: .idle,
            inject: "muse",
            lastActivityAt: nil
        )
        XCTAssertEqual(
            AgentThreadView.terminalCommand(for: muse),
            "cd /tmp/app && am muse resume 550e8400-e29b-41d4-a716-446655440000"
        )

        let opencode = Session(
            id: "opencode:oc-9",
            kind: "opencode",
            name: "Docs",
            cwd: "/tmp/app",
            state: .idle,
            inject: "opencode",
            lastActivityAt: nil
        )
        XCTAssertEqual(AgentThreadView.terminalCommand(for: opencode), "cd /tmp/app")
    }

    /// Renders a four-menu comparison board in New Light, New Dark, Classic
    /// Light, and Classic Dark when `TEST_RUNNER_AGENTMAN_SHOTS=<dir>` is set.
    func testRenderMenuShowcase() throws {
        guard let dir = ProcessInfo.processInfo.environment["AGENTMAN_SHOTS"] else {
            throw XCTSkip("Set TEST_RUNNER_AGENTMAN_SHOTS to render menu showcase PNGs")
        }
        let outDir = URL(fileURLWithPath: dir)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        let savedTheme = ThemeChoice.shared.theme
        defer { ThemeChoice.shared.theme = savedTheme }

        for (theme, themeName) in [(AppTheme.site, "new"), (AppTheme.classic, "classic")] {
            ThemeChoice.shared.theme = theme
            for dark in [false, true] {
                let filename = "menus-\(themeName)-\(dark ? "dark" : "light").png"
                try renderBoard(dark: dark, to: outDir.appendingPathComponent(filename))
            }
        }
    }

    private func renderBoard(dark: Bool, to file: URL) throws {
        let size = CGSize(width: 1320, height: 700)
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let view = MenuShowcaseCanvas()
            .frame(width: size.width, height: size.height)
            .environment(\.colorScheme, dark ? .dark : .light)

        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.appearance = appearance
        let host = NSHostingView(rootView: view)
        host.appearance = appearance
        host.frame = NSRect(origin: .zero, size: size)
        window.contentView = host
        window.layoutIfNeeded()

        RunLoop.current.run(until: Date().addingTimeInterval(0.35))
        window.displayIfNeeded()

        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
            XCTFail("Failed to allocate bitmap rep for menu showcase")
            return
        }
        host.cacheDisplay(in: host.bounds, to: rep)
        guard let png = rep.representation(using: .png, properties: [:]) else {
            XCTFail("Failed to encode PNG for menu showcase")
            return
        }
        try png.write(to: file)
        window.orderOut(nil)
    }
}

private struct MenuShowcaseCanvas: View {
    @State private var notifyOn = true
    @State private var folderAlertsOn = true

    var body: some View {
        ZStack {
            (Look.site ? Palette.sidebar : Palette.paper)
                .ignoresSafeArea()
            HStack(alignment: .top, spacing: 26) {
                // 1. Thread context menu (counterpart to Screenshot 1)
                DropMenuCard(
                    width: 276,
                    nav: MenuNavigationModel(initialHighlightIndex: 2),
                    inlineMode: true
                ) {
                    DropMenuHeader(eyebrow: "Antigravity", title: "Landing Page Copywriting") {
                        AgentMark(kind: "antigravity", size: 17)
                    } trailing: {
                        MenuHeaderPill.status(.busy)
                    }
                } content: {
                    DropMenuSection("Thread")
                    DropMenuRow("Rename…", glyph: .annotatePen) {}
                    DropMenuRow("Use agent's name", glyph: .undo, subtitle: "“Landing Page Copywriting”") {}
                    DropMenuRow("Fork Thread", glyph: .gitFork) {}
                    DropMenuSubmenu(title: "Switch Provider", glyph: .handoff, initiallyExpandedInline: true) {
                        DropMenuRow(title: "Claude Code", icon: { AgentMark(kind: "claude", size: 14) }) {}
                        DropMenuRow(title: "Codex", icon: { AgentMark(kind: "codex", size: 14) }) {}
                    }
                    DropMenuSection("Organize")
                    DropMenuRow("Unpin", glyph: .pin) {}
                    DropMenuRow("Archive", glyph: .stash) {}
                    DropMenuToggle(title: "Notify about this agent", glyph: .bell, isOn: $notifyOn)
                    DropMenuToggle(title: "Folder notifications", glyph: .bell, isOn: $folderAlertsOn)
                    DropMenuDivider()
                    DropMenuRow("End Session…", glyph: .xCircle, role: .destructive) {}
                }

                // 2. Open Workspace menu (counterpart to Screenshot 2 — consistent monochrome icons)
                DropMenuCard(
                    width: 312,
                    nav: MenuNavigationModel(initialHighlightIndex: 1),
                    inlineMode: true
                ) {
                    DropMenuHeader(eyebrow: "Open Workspace", title: "~/Desktop/all/agentman", mono: true)
                } content: {
                    DropMenuRow("Agentman's editor", glyph: .code) {}
                    DropMenuRow("Terminal", glyph: .terminal, shortcut: "⌃`") {}
                    DropMenuRow("Terminal, on the side", glyph: .panelRight) {}
                    DropMenuRow("Finder", glyph: .folder) {}
                    DropMenuRow(title: "Antigravity's own terminal", icon: { AgentMark(kind: "antigravity", size: 14) }) {}
                    DropMenuDivider()
                    DropMenuRow(
                        "Copy terminal command",
                        glyph: .copy,
                        subtitle: "am attach antigravity:09888b48",
                        subtitleMono: true,
                        shortcut: "⌥⌘C"
                    ) {}
                }

                // 3. Git Branch menu + destructive hover state
                DropMenuCard(
                    width: 296,
                    nav: MenuNavigationModel(initialHighlightIndex: 4),
                    inlineMode: true
                ) {
                    DropMenuHeader(eyebrow: "Git Branch", title: "feat/crafted-menus", subtitle: "4 files changed", mono: true) {
                        VectorIcon(glyph: .gitBranch, size: 15, weight: .bold)
                            .foregroundStyle(Look.site ? Palette.prompt : Palette.textSecondary)
                    } trailing: {
                        HStack(spacing: 4) {
                            Text("+184").foregroundStyle(Palette.ok)
                            Text("−42").foregroundStyle(Palette.errorText)
                        }
                        .font(Fonts.mono(10, .medium))
                        .padding(.horizontal, 7)
                        .frame(height: 19)
                        .background(Palette.surface, in: Capsule())
                        .overlay {
                            Capsule().strokeBorder(Look.site ? Palette.edge.opacity(0.28) : Palette.line, lineWidth: 1)
                        }
                        .fixedSize()
                    }
                } content: {
                    DropMenuSection("Changes")
                    DropMenuRow("Commit to feat/crafted-menus…", glyph: .checkCircle) {}
                    DropMenuRow("Commit and push…", glyph: .upload) {}
                    DropMenuRow("Create a pull request…", glyph: .gitPullRequest) {}
                    DropMenuRow("Push", glyph: .arrowUp, note: "nothing to push", enabled: false) {}
                    DropMenuSection("Workspace")
                    DropMenuRow("Work on a copy…", glyph: .layers, subtitle: "New git worktree") {}
                    DropMenuRow("Remove this copy…", glyph: .trash, role: .destructive) {}
                    DropMenuRow("History", glyph: .history, trailing: "opens panel") {}
                }

                // 4. Provider & Model menu
                DropMenuCard(
                    width: 268,
                    nav: MenuNavigationModel(initialHighlightIndex: 3),
                    inlineMode: true
                ) {
                    DropMenuHeader(eyebrow: "Active Model", title: "Opus 4.6") {
                        AgentMark(kind: "claude", size: 17)
                    }
                } content: {
                    DropMenuSection("Claude Code")
                    DropMenuRow("Opus 4.6", glyph: .sparkles, checked: true) {}
                    DropMenuRow("Sonnet 4.6", glyph: .sparkles) {}
                    DropMenuRow("Haiku 4.5", glyph: .sparkles) {}
                    DropMenuDivider()
                    DropMenuSection("Switch provider in thread")
                    DropMenuRow(title: "Codex", icon: { AgentMark(kind: "codex", size: 14) }) {}
                    DropMenuRow(title: "OpenCode", icon: { AgentMark(kind: "opencode", size: 14) }) {}
                    DropMenuRow(title: "Antigravity", icon: { AgentMark(kind: "antigravity", size: 14) }) {}
                }
            }
            .padding(32)
        }
    }

    // MARK: - One menu after another

    private final class Switch: ObservableObject { @Published var open = false }

    private struct Button: View {
        @ObservedObject var state: Switch
        var body: some View {
            DropMenu(open: $state.open) { Text("Options").frame(width: 90, height: 28) } content: { Text("One") }
                .frame(width: 300, height: 200)
        }
    }

    /// A right-click closes the button's menu and opens another at once. The
    /// button hears of the first only after, and used to close the second.
    func testAMenuOpenedOverAnotherStaysOpen() throws {
        let menus = MenuPanelPresenter.shared, state = Switch()
        let window = NSWindow(contentRect: NSRect(x: 200, y: 200, width: 300, height: 200), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: Button(state: state))
        window.orderFront(nil)
        defer { menus.dismiss(); window.close() }
        func settle() { RunLoop.main.run(until: Date().addingTimeInterval(0.2)) }
        settle()
        state.open = true
        settle()
        XCTAssertTrue(menus.isOpen, "The button's own")

        var closed = false
        menus.dismiss(notify: true)
        menus.showContextMenu(at: NSPoint(x: 300, y: 300), in: window, onClose: { closed = true }, header: { EmptyView() }, content: { Text("Two") })
        settle()
        XCTAssertFalse(state.open)
        XCTAssertTrue(menus.isOpen, "The second is still there")
        XCTAssertFalse(closed)

        menus.dismiss(notify: true)
        XCTAssertTrue(closed)
        // And the button still closes its own.
        state.open = true
        settle()
        XCTAssertTrue(menus.isOpen)
        state.open = false
        settle()
        XCTAssertFalse(menus.isOpen)
    }
}
