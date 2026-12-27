import Foundation
import Observation

/// A test written in a file: its name as its runner says it, the line it
/// starts at and the one it ends at, from 1.
struct CodeTest: Equatable, Sendable {
    var name: String
    var line: Int
    var end: Int
}

/// How a test went.
struct TestResult: Equatable, Sendable, Identifiable {
    struct Place: Equatable, Sendable {
        var path: String
        var line: Int
        var column: Int
    }

    var id = UUID()
    var name: String
    var passed: Bool
    var seconds: Double
    /// What went wrong, in the runner's words, or the ones the test gives.
    var message = ""
    /// Where, then what called that, up to the test.
    var places: [Place] = []
    /// What the test printed before it failed.
    var output: [String] = []
    /// The code changed since.
    var outdated = false
}

/// The tests in a file, and how each last went.
@MainActor @Observable
final class FileTests {
    /// Why none of the tests asked for ran: the code didn't build, say.
    struct Problem: Equatable, Identifiable {
        var id: UUID
        var message: String
        var place: TestResult.Place?
        var output: [String]
        /// The first of the tests that were to run.
        var name: String?
        var outdated = false
    }

    private(set) var found: [CodeTest] = []
    private(set) var results: [String: TestResult] = [:]
    /// Asked for, and not heard of yet.
    private(set) var waiting: Set<String> = []
    private(set) var problem: Problem?
    /// The cards closed with ×.
    private(set) var closed: Set<UUID> = []
    private(set) var session: TerminalSession?
    @ObservationIgnored private var reader = KrakenTestReader(path: "")
    @ObservationIgnored private var asked: [String: CodeTest] = [:]
    @ObservationIgnored private var problemID = UUID()
    /// Edited since its tests were started: how they go says nothing about
    /// the code as it is now.
    @ObservationIgnored private var editedMeanwhile = false

    var run: CommandRun? { session?.run }
    var isRunning: Bool { run?.isRunning == true }
    /// The path its runner calls the file by.
    var path: String { reader.path }
    var folder: String { run?.command.folder ?? "" }

    var failed: [CodeTest] { found.filter { results[$0.name]?.passed == false } }
    var passed: Int { found.count { results[$0.name]?.passed == true } }
    /// Every result is of the code as it was.
    var outdated: Bool {
        let shown = found.compactMap { results[$0.name]?.outdated }
        return !shown.isEmpty && shown.allSatisfy(\.self)
    }

    /// The tests that are there now. True when they are not the ones that were.
    func look(at tests: [CodeTest]) -> Bool {
        guard tests != found else { return false }
        found = tests
        return true
    }

    func begin(_ tests: [CodeTest], path: String, session: TerminalSession) {
        self.session = session
        reader = KrakenTestReader(path: path)
        asked = Dictionary(tests.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        waiting = Set(asked.keys)
        for name in asked.keys { results[name] = nil }
        problem = nil
        problemID = UUID()
        closed = []
        editedMeanwhile = false
    }

    func read(_ bytes: ArraySlice<UInt8>) { reader.read(bytes) }

    /// Takes what the runner has said so far.
    func update() {
        for var result in reader.results where asked[result.name] != nil {
            result.outdated = editedMeanwhile || results[result.name].map { $0.id == result.id && $0.outdated } == true
            if results[result.name] != result { results[result.name] = result }
        }
        let heard = Set(reader.results.map(\.name))
        guard let run, !run.isRunning else {
            let left = Set(asked.keys).subtracting(heard)
            if waiting != left { waiting = left }
            return
        }
        waiting = []
        let missing = asked.values.filter { !heard.contains($0.name) }.sorted { $0.line < $1.line }
        guard !missing.isEmpty, run.state != .stopped else { return problem = nil }
        var code: Int32?
        if case .failed(let status) = run.state { code = status }
        problem = reader.problem(id: problemID, code: code, first: missing.first?.name)
        problem?.outdated = editedMeanwhile
    }

    /// The code was edited. True when that changes what is shown.
    func codeChanged() -> Bool {
        if isRunning { editedMeanwhile = true }
        var changed = false
        for (name, result) in results where !result.outdated {
            results[name]?.outdated = true
            changed = true
        }
        if problem?.outdated == false {
            problem?.outdated = true
            changed = true
        }
        return changed
    }

    func close(card id: UUID) { closed.insert(id) }

    /// "38 ms", "2.04 s"
    nonisolated static func time(_ seconds: Double) -> String {
        seconds < 1 ? "\(Int((seconds * 1000).rounded())) ms" : String(format: "%.2f s", seconds)
    }

    /// Its file was closed, or is another now.
    func end() {
        session?.run?.onOutput = nil
        session?.run?.onBytes = nil
        session?.terminate()
        session = nil
        waiting = []
    }

    /// The line a failure is shown under: the one in the test itself, not in
    /// what it called. It is told from the test's own first line, which may
    /// have moved since the tests were started.
    func line(of result: TestResult) -> Int? {
        guard let test = found.first(where: { $0.name == result.name }) else { return nil }
        guard let was = asked[result.name],
              let place = result.places.first(where: { $0.path == path && $0.line >= was.line && $0.line <= was.end })
        else { return test.line }
        return min(test.line + place.line - was.line, test.end)
    }
}

/// Kraken's tests: `test "adds up" { … }` in any of its files.
enum KrakenTestFinder {
    /// The tests in a file's text.
    static func find(in text: String) -> [CodeTest] {
        guard text.utf8.count < 1 << 20, text.contains("test") else { return [] }
        var tests: [(test: CodeTest, indent: Substring)] = []
        var inBlock = false
        var number = 0
        // Swift takes a Windows line's end for one character.
        for line in text.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "\n" || $0 == "\r\n" || $0 == "\r" }) {
            number += 1
            let indent = line.prefix { $0 == " " || $0 == "\t" }
            let code = line.dropFirst(indent.count)
            if !inBlock {
                if let open = tests.last, open.test.end == 0, open.indent == indent, code.hasPrefix("}") { tests[tests.count - 1].test.end = number }
                if code.hasPrefix("test"), let name = name(code) {
                    let whole = read(line).braces == 0
                    tests.append((CodeTest(name: name, line: number, end: whole ? number : 0), indent))
                }
            }
            if line.utf8.contains(UInt8(ascii: "\"")) { inBlock = read(line, inBlock: inBlock).inBlock }
        }
        return tests.indices.map { index in
            var test = tests[index].test
            // Not closed yet, or not where it would be: up to the next one.
            if test.end == 0 { test.end = index + 1 < tests.count ? max(tests[index + 1].test.line - 1, test.line) : number }
            return test
        }
    }

    /// The name in `test "name" {`, without its escapes.
    private static func name(_ code: Substring) -> String? {
        var rest = code.dropFirst(4)
        guard let next = rest.first, next == " " || next == "\t" || next == "\"" else { return nil }
        rest = rest.drop { $0 == " " || $0 == "\t" }
        guard rest.first == "\"", !rest.hasPrefix("\"\"\"") else { return nil }
        rest = rest.dropFirst()
        var name = ""
        while let character = rest.popFirst() {
            switch character {
            case "\"":
                return rest.drop { $0 == " " || $0 == "\t" }.first.map { $0 == "{" } ?? true ? name : nil
            case "\\":
                guard let escape = rest.popFirst() else { return nil }
                switch escape {
                case "n": name.append("\n")
                case "r": name.append("\r")
                case "t": name.append("\t")
                case "0": name.append("\0")
                case "u":
                    guard rest.popFirst() == "{", let end = rest.firstIndex(of: "}"),
                          let scalar = UInt32(rest[..<end], radix: 16).flatMap(Unicode.Scalar.init) else { return nil }
                    name.unicodeScalars.append(scalar)
                    rest = rest[rest.index(after: end)...]
                default: name.append(escape)
                }
            default: name.append(character)
            }
        }
        return nil
    }

    /// Reads a line's code, past its texts and its comment: whether a `"""`
    /// text goes on after it, and how many more braces it opens than it
    /// closes, nil with none.
    private static func read(_ line: Substring, inBlock wasOpen: Bool = false) -> (inBlock: Bool, braces: Int?) {
        let bytes = Array(line.utf8), quote = UInt8(ascii: "\"")
        var inBlock = wasOpen, inString = false, braces: Int?, at = 0
        while at < bytes.count {
            let byte = bytes[at]
            if byte == quote {
                if !inString, at + 2 < bytes.count, bytes[at + 1] == quote, bytes[at + 2] == quote {
                    inBlock.toggle()
                    at += 3
                    continue
                }
                if !inBlock { inString.toggle() }
            } else if byte == UInt8(ascii: "\\"), inString || inBlock {
                at += 1
            } else if !inString, !inBlock {
                if byte == UInt8(ascii: "/"), at + 1 < bytes.count, bytes[at + 1] == byte { break }
                // A quote or a brace as a character: '"', '{'.
                if byte == UInt8(ascii: "'"), at + 2 < bytes.count, bytes[at + 2] == byte { at += 2 }
                if byte == UInt8(ascii: "{") { braces = (braces ?? 0) + 1 }
                if byte == UInt8(ascii: "}") { braces = (braces ?? 0) - 1 }
            }
            at += 1
        }
        return (inBlock, braces)
    }
}

/// Reads what `kraken test` prints for one file, as it prints it.
struct KrakenTestReader: Sendable {
    /// The file, as the command names it.
    let path: String
    private(set) var results: [TestResult] = []
    /// What isn't about a test: why the code didn't build, say.
    private(set) var rest: [String] = []

    private enum Escape { case none, start, control, title }
    private var escape = Escape.none
    private var bytes: [UInt8] = []
    /// The last failure's lines, without the space before them.
    private var details: [String]?
    /// The start of a line whose test has a line break in its name.
    private var begun: String?

    init(path: String) { self.path = path }

    mutating func read(_ new: ArraySlice<UInt8>) {
        for byte in new {
            switch escape {
            case .start: escape = byte == UInt8(ascii: "[") ? .control : byte == UInt8(ascii: "]") ? .title : .none
            case .control: if (0x40...0x7E).contains(byte) { escape = .none }
            case .title: if byte == 0x07 { escape = .none } else if byte == 0x1B { escape = .start }
            case .none:
                switch byte {
                case 0x1B: escape = .start
                case 0x0A:
                    read(line: String(decoding: bytes, as: UTF8.self))
                    bytes.removeAll(keepingCapacity: true)
                case 0x0D: break
                default: if bytes.count < 1 << 14 { bytes.append(byte) }
                }
            }
        }
        if let details, !results.isEmpty { Self.explain(&results[results.count - 1], details) }
    }

    private mutating func read(line: String) {
        if let start = begun {
            begun = nil
            let whole = start + "\n" + line
            if let result = Self.result(whole, path: path) { return add(result) }
            if whole.utf8.count < 2000 { begun = whole }
            return
        }
        if line.hasPrefix("  PASS  \(path) :: ") || line.hasPrefix("  FAIL  \(path) :: ") {
            if let result = Self.result(line, path: path) { add(result) } else { begun = line }
        } else if let count = details?.count, line.hasPrefix("        ") {
            // As much as anyone reads: its start, and its end, which says why.
            if count >= 1000 { details?.remove(at: 500) }
            details?.append(String(line.dropFirst(8)))
        } else {
            finish()
            if rest.count < 500 { rest.append(line) }
        }
    }

    /// The last failure said all it had to say.
    private mutating func finish() {
        if let details, !results.isEmpty { Self.explain(&results[results.count - 1], details) }
        details = nil
    }

    private mutating func add(_ result: TestResult) {
        finish()
        details = result.passed ? nil : []
        results.append(result)
    }

    /// "  PASS  src/main.kr :: adds up (206ms)"
    private static func result(_ line: String, path: String) -> TestResult? {
        let text = line.dropFirst("  PASS  \(path) :: ".count)
        guard text.hasSuffix(")"), let open = text.range(of: " (", options: .backwards) else { return nil }
        let time = text[open.upperBound...].dropLast()
        let seconds = time.hasSuffix("ms") ? Double(time.dropLast(2)).map { $0 / 1000 } : time.hasSuffix("s") ? Double(time.dropLast()) : nil
        guard let seconds else { return nil }
        return TestResult(name: String(text[..<open.lowerBound]), passed: line.hasPrefix("  PASS"), seconds: seconds)
    }

    /// What a failed test printed, and why it failed, which comes last:
    ///
    ///     kraken panic: assertion failed: one is not two
    ///       --> src/main.kr:18:28
    ///          in test "with words"
    private static func explain(_ result: inout TestResult, _ lines: [String]) {
        let panic = "kraken panic: "
        guard let start = lines.lastIndex(where: { $0.hasPrefix(panic) }) else {
            // It ended by itself, or was ended.
            if lines.count == 1, lines[0].hasPrefix("test process exited with ") || lines[0].hasPrefix("could not run ") {
                result.message = sentence(lines[0])
                result.output = []
            } else {
                result.message = "The test ended early"
                result.output = lines
            }
            return
        }
        result.output = Array(lines[..<start])
        var message = [String(lines[start].dropFirst(panic.count))]
        result.places = []
        for line in lines[(start + 1)...] {
            if let place = place(line) { result.places.append(place) } else if result.places.isEmpty { message.append(line) }
        }
        let whole = message.joined(separator: "\n"), assertion = "assertion failed: "
        // The test's own words stand by themselves.
        result.message = whole.hasPrefix(assertion) ? String(whole.dropFirst(assertion.count)) : sentence(whole)
    }

    private static func sentence(_ text: String) -> String { text.prefix(1).uppercased() + text.dropFirst() }

    /// "  --> src/main.kr:18:28", or "called by test "…" at src/main.kr:9:5".
    private static func place(_ line: String) -> TestResult.Place? {
        let text = line.drop { $0 == " " }
        let named: Substring
        if text.hasPrefix("--> ") {
            named = text.dropFirst(4)
        } else if text.hasPrefix("called by "), let at = text.range(of: " at ", options: .backwards) {
            named = text[at.upperBound...]
        } else { return nil }
        let parts = named.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count >= 3, let line = Int(parts[parts.count - 2]), let column = Int(parts[parts.count - 1]) else { return nil }
        return .init(path: parts.dropLast(2).joined(separator: ":"), line: line, column: column)
    }

    /// Why the tests that were to run didn't: the first mistake in the code,
    /// or what the shell or Kraken said instead.
    func problem(id: UUID, code: Int32?, first name: String?) -> FileTests.Problem {
        var said = rest
        while let last = said.last, last.isEmpty || last.firstMatch(of: #/^\d+ passed, \d+ failed\b/#) != nil { said.removeLast() }
        while said.first?.isEmpty == true { said.removeFirst() }
        if code == 127 {
            return .init(id: id, message: "Kraken isn’t installed, or your shell can’t find it.", place: nil, output: said, name: name)
        }
        guard let error = said.firstIndex(where: { $0.hasPrefix("error: ") || $0.hasPrefix("error[") }) else {
            return .init(id: id, message: "The tests didn’t run.", place: nil, output: said, name: name)
        }
        let words = said[error].drop { $0 != ":" }.dropFirst(2)
        let place = said[(error + 1)...].prefix(3).lazy.compactMap(Self.place).first
        return .init(id: id, message: "The tests didn’t build: \(words)", place: place, output: said, name: name)
    }
}
