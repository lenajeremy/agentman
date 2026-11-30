import SwiftUI
import XCTest
@testable import Agentman

/// The task's panel as drawn: ready to review, a file's changes, history,
/// closed with the bar above the box, and while the agent works.
extension SiteShotsTests {
    func testRenderTaskPanel() throws {
        let shots = try out
        let theme = ThemeChoice.shared.theme
        let keys = [RightPanel.openKey, RightPanel.tabKey, RightPanel.bottomTerminalKey]
        let saved = keys.map { ($0, UserDefaults.standard.object(forKey: $0)) }
        defer {
            ThemeChoice.shared.theme = theme
            AgentThreadView.pictureRoute = nil
            AgentThreadView.pictureMaximised = false
            AgentThreadView.pictureMenu = nil
            for (key, value) in saved { if let value { UserDefaults.standard.set(value, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) } }
        }
        UserDefaults.standard.set(false, forKey: RightPanel.bottomTerminalKey)
        let size = CGSize(width: 1440, height: 900)
        let now = Int64(Date().timeIntervalSince1970 * 1000)

        func commit(_ hash: String, _ subject: String, _ author: String, minutes: Double, files: Int) -> WorkspaceCommit {
            WorkspaceCommit(hash: hash, subject: subject, author: author, authoredAt: now - Int64(minutes * 60_000), files: files)
        }
        var commits = DaemonEvent(type: "workspace")
        commits.workspace = WorkspaceResult(kind: "commits", sessionId: "a", truncated: true, commits: [
            commit("a41f2c9e0b", "Add Apple Pay to the checkout sheet", "Jeremiah", minutes: 0.2, files: 5),
            commit("9c03be1d2a", "Receipt page: show the card's last four", "Jeremiah", minutes: 1500, files: 1),
            commit("71aa0d4f3c", "Cart totals in the cart's currency", "Claude Code", minutes: 2900, files: 4),
            commit("0e5d8a2b9d", "Checkout: one sheet for every payment", "Codex", minutes: 4400, files: 2),
        ], branch: "apple-pay")

        func shoot(_ name: String, open: Bool, tab: RightPanelTab = .diff, session: String = "a", look: AppTheme = .site, dark: Bool = false,
                   ahead: Int = 0) throws {
            ThemeChoice.shared.theme = look
            UserDefaults.standard.set(open, forKey: RightPanel.openKey)
            UserDefaults.standard.set(tab.rawValue, forKey: RightPanel.tabKey)
            let world = try world(fresh: true, customize: { $0.ahead["a"] = ahead }, more: { _ in ["list_commits|a": commits] })
            // Agentman's word on it, and its check, as the panel shows them.
            var brief = DaemonEvent(type: "manager_brief")
            brief.brief = Brief(sessionId: "a", name: "Add Apple Pay to checkout",
                                summary: "Apple Pay shows in the checkout sheet on devices that can pay. Cards still work everywhere else.",
                                done: ["Shows the Apple Pay button only where the device can pay.",
                                       "Falls back to the card form everywhere else, and charges the cart's total in its currency."],
                                updatedAt: now)
            world.store.manager.apply(brief)
            var check = DaemonEvent(type: "manager_verification")
            check.verification = Verification(sessionId: "a", state: "passed", summary: "52 tests pass, 4 of them new", updatedAt: now)
            world.store.manager.apply(check)
            world.store.selection = .agent(session)
            try self.shoot(ContentView(), size: size, dark: dark, store: world.store, wait: 2.2,
                           to: shots.appendingPathComponent("\(name).png"))
        }

        try shoot("task-panel-review", open: true)
        try shoot("task-panel-review-dark", open: true, dark: true)
        try shoot("task-panel-review-classic", open: true, look: .classic)
        try shoot("task-panel-closed", open: false)
        try shoot("task-panel-history", open: true, tab: .history, ahead: 1)
        try shoot("task-panel-files", open: true, tab: .files)
        try shoot("task-panel-working", open: true, session: "d")
        AgentThreadView.pictureRoute = .diff("src/checkout/CheckoutSheet.tsx")
        try shoot("task-panel-file", open: true)
        AgentThreadView.pictureMaximised = true
        try shoot("task-panel-file-expanded", open: true)
        AgentThreadView.pictureRoute = nil
        try shoot("task-panel-expanded", open: true)
        AgentThreadView.pictureMaximised = false
        AgentThreadView.pictureMenu = "openIn"
        try shoot("task-panel-open-in", open: true)
        try shoot("task-panel-open-in-dark", open: true, dark: true)
        AgentThreadView.pictureMenu = "branch"
        try shoot("task-panel-branch-menu", open: false)
        try shoot("task-panel-branch-menu-classic", open: false, look: .classic)
        AgentThreadView.pictureMenu = nil
        // The terminal under the conversation: the editor's flat one.
        UserDefaults.standard.set(true, forKey: RightPanel.bottomTerminalKey)
        let terminal = try world(fresh: true)
        let folder = try XCTUnwrap(terminal.store.session("a")).cwd
        let shells = EditorRegistry.shared.store(for: folder)
        editors.append(shells)
        shells.showAgentTerminal(SessionTerminal(name: "shots", argv: ["/bin/sleep", "600"]), title: "zsh")
        UserDefaults.standard.set(false, forKey: RightPanel.openKey)
        terminal.store.selection = .agent("a")
        try self.shoot(ContentView(), size: size, dark: false, store: terminal.store, wait: 2.5, prepare: { _ in
            shells.terminals.first?.view.feed(text: Self.testRun)
        }, to: shots.appendingPathComponent("task-terminal.png"))
        for shell in shells.terminals { shells.closeTerminal(shell) }
        UserDefaults.standard.set(false, forKey: RightPanel.bottomTerminalKey)
    }
}
