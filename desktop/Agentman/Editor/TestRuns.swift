import Foundation

/// Running the tests in a file, from beside them.
extension EditorStore {
    /// Runs a file's tests, saved first, or only the one named. Those running
    /// are stopped, and gone, before others start. False with none to run.
    @discardableResult
    func runTests(_ document: EditorDocument, only name: String? = nil) -> Bool {
        let tests = document.tests
        // As they are now: one may have been typed a moment ago.
        if Kraken.isCode(document.path), document.kind == .text, !document.readOnly { _ = tests.look(at: KrakenTestFinder.find(in: document.text)) }
        let wanted = tests.found.filter { name == nil || $0.name == name }
        guard !wanted.isEmpty else { return false }
        saveForRunning()
        guard !document.isDirty, !document.deletedOnDisk else {
            document.sayNotRun()
            return true
        }
        if document.previewing { document.previewing = false }
        let before = tests.run
        let how = FileRunner.krakenTests(document.path, in: root)
        let command = how.command + (name.map { " --filter=\(FileRunner.word($0)) --exact" } ?? "")
        let run = CommandRun(ProjectCommand(id: "tests:" + document.path, name: document.name, command: command, icon: .test,
                                            folder: how.folder, given: document.name))
        let start = { [weak self, weak document] in
            guard let self, let document else { return }
            let tests = document.tests
            run.onBytes = { [weak tests, weak run] bytes in if let run, tests?.run === run { tests?.read(bytes) } }
            run.onOutput = { [weak self, weak document, weak run] in
                guard let document, let run, document.tests.run === run else { return }
                document.tests.update()
                self?.monaco?.showTests(of: document)
            }
            let session = TerminalSession(project: self.root, run: run)
            tests.begin(wanted, path: how.path, session: session)
            tests.update()
            self.monaco?.showTests(of: document)
        }
        guard let before, before.isRunning || before.group != nil else {
            start()
            return true
        }
        startingTests[document.id] = run.id
        Task { [weak self, weak document] in
            await before.stopped()
            // Asked for others, stopped or closed meanwhile.
            guard let self, let document, self.startingTests[document.id] == run.id else { return }
            self.startingTests[document.id] = nil
            if self.documents.contains(where: { $0.id == document.id }) { start() }
        }
        return true
    }

    func stopTests(_ document: EditorDocument) {
        startingTests[document.id] = nil
        document.tests.run?.stop()
    }

    /// The test the cursor is in.
    func testAtCursor(_ document: EditorDocument) -> CodeTest? {
        document.tests.found.last { $0.line <= document.line && document.line <= $0.end }
    }

    /// Goes to the first test that failed, or the next one after the cursor.
    func showFailure(in document: EditorDocument) {
        let lines = document.tests.failed.compactMap { document.tests.results[$0.name].flatMap(document.tests.line(of:)) }.sorted()
        guard let line = lines.first(where: { $0 > document.line }) ?? lines.first else { return }
        monaco?.reveal(document.id, line: line, column: 1, length: 0)
    }

    /// Hands a failure to the agent beside the code, its message begun.
    func fixTest(_ card: UUID, in document: EditorDocument) {
        let tests = document.tests
        showAgentPanel = true
        if let result = tests.results.values.first(where: { $0.id == card }) {
            let line = tests.line(of: result) ?? 1
            let message = Self.failureMessage(result, path: document.path, line: line)
            linesForAgent = LinesForAgent(label: "\(document.name):\(line)", text: message, edit: false, ask: "Fix this failing test.")
        } else if let problem = tests.problem, problem.id == card {
            var text = "`\(document.path)` has tests that don't run:\n" + Self.fenced(problem.output.isEmpty ? [problem.message] : problem.output)
            if let place = problem.place { text += "\nAt \(place.path):\(place.line)" }
            linesForAgent = LinesForAgent(label: document.name, text: text, edit: false, ask: "Fix this.")
        }
    }

    /// A failure as the agent reads it: the test, where it failed, why, and
    /// the end of what it printed.
    nonisolated static func failureMessage(_ result: TestResult, path: String, line: Int) -> String {
        var text = "The test \"\(result.name)\" in `\(path)` fails at line \(line):\n" + fenced(result.message.components(separatedBy: "\n"))
        if let first = result.places.first, result.places.count > 1 { text += "\nIt failed in \(first.path):\(first.line), called from there." }
        if !result.output.isEmpty { text += "\nIt printed:\n" + fenced(Array(result.output.suffix(60))) }
        return text
    }

    private nonisolated static func fenced(_ lines: [String]) -> String {
        let text = lines.joined(separator: "\n")
        let fence = text.contains("```") ? "````" : "```"
        return "\(fence)\n\(text)\n\(fence)"
    }
}
