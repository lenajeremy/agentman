import SwiftUI
import XCTest
@testable import Agentman

/// The ask card for review, docked over a task's message box: a permission
/// in both looks, light and dark; an agent's own question with a suggested
/// answer and a line for one of your own; a form of several questions, its
/// choices ticked; and a long command. Runs with
/// TEST_RUNNER_AGENTMAN_SHOTS=<folder> set; skipped otherwise.
extension SiteShotsTests {
    func testRenderAskCard() throws {
        let shots = try out
        let theme = ThemeChoice.shared.theme
        defer { ThemeChoice.shared.theme = theme }
        let size = CGSize(width: 1440, height: 900)

        // Codex asking to run a command, as its app-server asks it.
        let install = Question(id: "q-npm", prompt: "$ npm install pdf-lib",
                               detail: "Would you like to run the following command?\n\nReason: PDF export needs a library to draw the pages.",
                               options: [
                                   QuestionOption(key: "1", label: "Yes, run it"),
                                   QuestionOption(key: "2", label: "Yes, and don't ask again for `npm install` here"),
                                   QuestionOption(key: "3", label: "No, and tell Codex what to do differently", withText: true),
                               ])
        for look in [AppTheme.site, .classic] {
            ThemeChoice.shared.theme = look
            for dark in [false, true] {
                try shootAsking(install, name: "ask-permission-\(look == .site ? "new" : "classic")-\(dark ? "dark" : "light")",
                                size: size, shots: shots, dark: dark)
            }
        }

        ThemeChoice.shared.theme = .site
        let pick = [
            QuestionOption(key: "1", label: "PNG, at 2× for sharp screens (Recommended)", description: "Best for sharing in chat. One image per page."),
            QuestionOption(key: "2", label: "PDF, with every page", description: "Best for sending a whole board as one file."),
        ]
        let asked = Question(id: "q-format", prompt: "Which format should boards export to by default?", title: "Format",
                             options: pick, custom: true, closable: true)
        try shootAsking(asked, name: "ask-question", size: size, shots: shots)

        let contents = [
            QuestionOption(key: "a", label: "Every page of the board", checked: true),
            QuestionOption(key: "b", label: "Page names as headings", checked: true),
            QuestionOption(key: "c", label: "Comments, in the margin"),
        ]
        let form = Question(id: "q-form-2", prompt: "What should an export include?", title: "Contents", options: contents,
                            multiple: true, steps: [QuestionStep(title: "Format", answered: true), QuestionStep(title: "Contents"),
                                                    QuestionStep(title: "File name")],
                            step: 2, reviewStep: true, closable: true)
        try shootAsking(form, name: "ask-form", size: size, shots: shots)
        // An answer whose words wrap, lit and suggested: its row grows
        // (it was cut off at its first line).
        let wraps = Question(id: "q-keys", prompt: "Selecting lines in the editor shows \"⌘L Ask · ⌘K Edit\" on the board. ⌘K already opens search everywhere else in the app. What should the second shortcut do?",
                             title: "Edit key", options: [
                                QuestionOption(key: "1", label: "Use ⌘I for Edit (Recommended)",
                                               description: "\"⌘L Ask · ⌘I Edit\": Edit puts the lines in the agent's message box with \"Change these lines:\" ready to finish. ⌘K stays search.",
                                               checked: true),
                                QuestionOption(key: "2", label: "Only ⌘L Ask",
                                               description: "One shortcut on a selection: the lines go to the agent's message box. No separate Edit."),
                             ], custom: true,
                             steps: [QuestionStep(title: "Change titles", answered: true), QuestionStep(title: "Edit key")],
                             step: 2, reviewStep: true, closable: true)
        try shootAsking(wraps, name: "ask-wraps", size: CGSize(width: 1280, height: 800), shots: shots)
        // The same card moving on to it from the form's first question, whose
        // answers took one line each: its rows grow for the new words.
        let first = Question(id: "q-keys", prompt: "How should each change be titled?", title: "Change titles", options: [
            QuestionOption(key: "1", label: "Agentman writes them (Recommended)", description: "A sentence per change."),
            QuestionOption(key: "2", label: "Line numbers only", description: "No AI."),
        ], custom: true, steps: [QuestionStep(title: "Change titles"), QuestionStep(title: "Edit key")], step: 1, reviewStep: true, closable: true)
        let moving = try world(fresh: true) { fixtures in
            fixtures.sessions = fixtures.sessions.map { session in
                var session = session
                if session.id == "c" { session.question = first }
                return session
            }
        }
        moving.store.selection = .agent("c")
        try shoot(ContentView(), size: CGSize(width: 1280, height: 800), dark: false, store: moving.store, prepare: { _ in
            var event = DaemonEvent(type: "sessions")
            event.sessions = moving.store.sessions.map { session in
                var session = session
                if session.id == "c" { session.question = wraps }
                return session
            }
            moving.store.apply(event)
        }, to: shots.appendingPathComponent("ask-wraps-moved.png"))
        // A narrow window: the steps give way to the one on screen, the keys
        // to the first two.
        try shootAsking(form, name: "ask-form-narrow", size: CGSize(width: 860, height: 760), shots: shots)

        let long = (1...30).map { "  migrate step \($0): ALTER TABLE orders ADD COLUMN c\($0) int;" }.joined(separator: "\n")
        let edit = Question(id: "q-edit", prompt: "Do you want to make this edit to migrate.sql?", title: "Edit file",
                            detail: long, options: [
                                QuestionOption(key: "1", label: "Yes"),
                                QuestionOption(key: "2", label: "Yes, allow all edits during this session"),
                                QuestionOption(key: "3", label: "No, and tell Claude what to do differently (esc)", withText: true),
                            ])
        try shootAsking(edit, name: "ask-long", size: size, shots: shots)

        let agMulti = Question(
            id: "q-ag-multi",
            prompt: "Run this command?",
            title: "Run command",
            detail: "Reason: Deletes and overwrites /Applications/Glassine.app outside the workspace, which pre-existed before this session began.\nrm -rf /Applications/Glassine.app &&\nditto build/Glassine.app /Applications/Glassine.app",
            options: [
                QuestionOption(key: "1", label: "Yes, run command", withText: true),
                QuestionOption(key: "2", label: "Yes, and always allow in this conversation for commands that start with 'rm -rf /Applications/Glassine.app'"),
                QuestionOption(key: "3", label: "Yes, and always allow for commands that start with 'rm -rf /Applications/Glassine.app' (Persist to settings.json)"),
                QuestionOption(key: "4", label: "No, cancel"),
            ]
        )
        try shootAsking(agMulti, name: "ask-antigravity-multiline", size: CGSize(width: 1100, height: 780), shots: shots)

        // An agent run in a terminal, only watched: the card over the bar
        // that takes it over.
        let watched = try world(fresh: true) { fixtures in
            fixtures.sessions = fixtures.sessions.map { session in
                var session = session
                if session.id == "c" {
                    session.inject = "none"
                    session.handoff = "agentman"
                }
                return session
            }
        }
        watched.store.selection = .agent("c")
        try shoot(ContentView(), size: size, dark: false, store: watched.store, to: shots.appendingPathComponent("ask-watched.png"))

        // At work: the step running, how long, Stop in the box.
        let working = try world(fresh: true) { fixtures in
            let now = Int64(Date().timeIntervalSince1970 * 1000)
            fixtures.sessions = fixtures.sessions.map { session in
                var session = session
                if session.id == "c" {
                    session.state = .busy
                    session.question = nil
                }
                return session
            }
            fixtures.messages["c", default: []].append(Message(id: "c7", sessionId: "c", role: .tool, ts: now - 48_000,
                                                               tool: ToolCall(name: "Bash", summary: "git push origin main", status: "running",
                                                                              title: "Pushing to main")))
        }
        working.store.selection = .agent("c")
        try shoot(ContentView(), size: size, dark: false, store: working.store, to: shots.appendingPathComponent("task-working.png"))

        // Today with an agent's question and a permission at once.
        let today = try world(fresh: true) { fixtures in
            fixtures.sessions = fixtures.sessions.map { session in
                var session = session
                if session.id == "a" {
                    session.state = .waitingInput
                    session.question = asked
                }
                return session
            }
        }
        today.store.selection = .manager
        try shoot(ContentView(), size: CGSize(width: 1440, height: 1100), dark: false, store: today.store,
                  to: shots.appendingPathComponent("ask-today.png"))
    }

    /// The agent "c" asking `question`, its task open.
    private func shootAsking(_ question: Question, name: String, size: CGSize, shots: URL, dark: Bool = false) throws {
        let world = try world(fresh: true) { fixtures in
            fixtures.sessions = fixtures.sessions.map { session in
                var session = session
                if session.id == "c" { session.question = question }
                return session
            }
        }
        world.store.selection = .agent("c")
        try shoot(ContentView(), size: size, dark: dark, store: world.store, to: shots.appendingPathComponent("\(name).png"))
    }
}
