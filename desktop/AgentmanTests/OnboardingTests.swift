import SwiftUI
import XCTest
@testable import Agentman

/// The first run: which agents are found, how setup's steps read, the
/// things to try after; and pictures of every page.
@MainActor
final class OnboardingTests: XCTestCase {
    private func line(_ step: String, _ status: String = "changed", agents: [SetupLine.AgentChange]? = nil) -> SetupLine {
        SetupLine(step: step, status: status, agents: agents)
    }

    // An agent is found by any of its programs' names, in any folder.
    func testAgentsAreFoundByTheirPrograms() {
        let present: Set<String> = ["/opt/homebrew/bin/claude", "/x/cursor-agent", "/x/agy"]
        let result = Onboarding.installed(in: ["/opt/homebrew/bin", "/x"]) { name, folders in
            folders.contains { present.contains($0 + "/" + name) }
        }
        XCTAssertEqual(result.found, ["claude", "cursor-cli", "antigravity"])
        XCTAssertEqual(result.missing, ["codex", "opencode", "kiro", "muse"])
        // The usual folders are looked in too, once each.
        let folders = Onboarding.folders(path: ["/usr/local/bin", "/a"], home: "/h")
        XCTAssertEqual(folders.filter { $0 == "/usr/local/bin" }.count, 1)
        XCTAssertTrue(folders.contains("/h/.local/bin"))
    }

    // Setup's six steps read as three rows, each done, on, waiting or
    // failed; the agents connected are named.
    func testSetupReadsAsThreeRows() {
        let partway = SetupProgress(steps: [line("config"), line("binary"), line("hooks", agents: [
            .init(agent: "claude", status: "changed"), .init(agent: "codex", status: "unchanged"), .init(agent: "kiro", status: "failed", error: "no config"),
        ])], running: true, alreadyFine: false, phase: .running)
        XCTAssertEqual(partway.rows.map(\.state), [.done, .running, .pending])
        XCTAssertEqual(partway.headline, "Connecting your agents…")

        let finished = SetupProgress(steps: ["config", "binary", "hooks", "tools", "service", "daemon"].map { line($0) }
                                        + [line("hooks", agents: [.init(agent: "claude", status: "changed"), .init(agent: "codex", status: "changed")])],
                                     running: false, alreadyFine: false, phase: .finished(SetupLine(step: "summary")))
        XCTAssertEqual(finished.rows.map(\.state), [.done, .done, .done])
        XCTAssertEqual(finished.rows[1].title, "Claude Code and Codex are connected")
        XCTAssertTrue(finished.done)

        let broken = SetupProgress(steps: [line("config"), line("binary", "failed")], running: false, alreadyFine: false,
                                   phase: .failed(DaemonSetup.Failure(message: "x", log: "")))
        XCTAssertEqual(broken.rows.first?.state, .failed)
        XCTAssertEqual(broken.headline, "Setup didn't finish.")

        let replay = SetupProgress(steps: [], running: false, alreadyFine: true, phase: .ready,
                                   known: ["claude", "codex", "cursor-cli", "opencode"])
        XCTAssertEqual(replay.rows.map(\.state), [.done, .done, .done])
        XCTAssertEqual(replay.rows[1].title, "Claude Code, Codex and 2 more are connected")
    }

    // The agents sit evenly round Agentman, the sides mirroring: an odd
    // number from the top, an even one turned half a step.
    func testTheAgentsAreSpacedEvenly() {
        for count in 1...7 {
            let angles = HubArt.angles(count: count)
            XCTAssertEqual(angles.count, count)
            // Evenly round: the points balance out.
            if count > 1 {
                XCTAssertEqual(angles.map(cos).reduce(0, +), 0, accuracy: 1e-9, "\(count) lean sideways")
                XCTAssertEqual(angles.map(sin).reduce(0, +), 0, accuracy: 1e-9, "\(count) lean up or down")
            }
            // Left and right mirror each other.
            let xs = angles.map { (cos($0) * 1e6).rounded() / 1e6 }.sorted()
            XCTAssertEqual(xs, xs.map { -$0 }.sorted(), "\(count) aren't mirrored")
        }
        XCTAssertEqual(HubArt.angles(count: 7)[0], -Double.pi / 2, accuracy: 1e-9)
    }

    func testTheChecklistTicksWhatIsDone() {
        let items = Onboarding.checklist(connected: true, startedATask: true, notifications: false, phone: false, metAgentman: true)
        XCTAssertEqual(items.map(\.done), [true, true, false, false, true])
    }
}

extension SiteShotsTests {
    /// Every page of the first run in both looks, and the first look after.
    func testRenderOnboarding() throws {
        let shots = try out
        let theme = ThemeChoice.shared.theme
        let keys = [Onboarding.finishedKey, Onboarding.checklistClosedKey, Onboarding.metAgentmanKey]
        let saved = keys.map { ($0, UserDefaults.standard.object(forKey: $0)) }
        defer {
            ThemeChoice.shared.theme = theme
            for (key, value) in saved { if let value { UserDefaults.standard.set(value, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) } }
        }
        let names: [Onboarding.Page: String] = [.welcome: "1-welcome", .agents: "2-agents", .setup: "3-setup", .firstTask: "4-first-task", .loop: "5-loop"]
        for look in [AppTheme.site, .classic] {
            ThemeChoice.shared.theme = look
            for page in Onboarding.Page.allCases {
                let world = try world()
                world.store.onboarding.begin(replaying: true)
                world.store.onboarding.page = page
                try shoot(ContentView(), size: CGSize(width: 1240, height: 800), dark: false, store: world.store, wait: 2.0,
                          to: shots.appendingPathComponent("onboarding-\(look == .site ? "new" : "classic")-\(names[page] ?? "")-light.png"))
            }
        }
        // After: the first task with its note, and the checklist.
        ThemeChoice.shared.theme = .site
        UserDefaults.standard.set(true, forKey: Onboarding.finishedKey)
        UserDefaults.standard.set(false, forKey: Onboarding.checklistClosedKey)
        UserDefaults.standard.set(false, forKey: Onboarding.metAgentmanKey)
        let after = try world()
        after.store.onboarding.startedTask = "d"
        after.store.selection = .agent("d")
        try shoot(ContentView(), size: CGSize(width: 1240, height: 800), dark: false, store: after.store, wait: 2.0,
                  to: shots.appendingPathComponent("onboarding-new-6-first-look-light.png"))
    }
}
