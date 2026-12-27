import AppKit
import Darwin
import Network
import Observation

/// A project's command running in a tab of its own, and how it ended.
@MainActor @Observable
final class CommandRun {
    enum State: Equatable {
        case running
        case passed
        case failed(Int32)
        /// Ended by the user, which is neither.
        case stopped
    }

    let command: ProjectCommand
    private(set) var state = State.running
    /// Asked to stop, and not gone yet.
    private(set) var stopping = false
    /// The page it serves, once it says where, for as long as it runs.
    private(set) var page: URL?
    /// The code changed since it ended: its tick or cross says nothing about
    /// the code as it is now.
    private(set) var outdated = false
    /// The project was looked at once since it ended. What it wrote itself
    /// (a build, a snapshot) is in that look, and doesn't make it outdated.
    @ObservationIgnored var settled = false
    /// The process group it leads: itself, and what it started.
    @ObservationIgnored private(set) var group: pid_t?
    /// Told the page's address, the first time it is known.
    @ObservationIgnored var onPage: ((URL) -> Void)?
    @ObservationIgnored private var finder = PageFinder()
    /// What it printed, for a file's run, which shows it under the code. A
    /// command's is in its tab.
    @ObservationIgnored private var output = RunOutput()
    @ObservationIgnored private var unread: [UInt8] = []
    @ObservationIgnored private var telling = false
    /// Given what it prints as it comes, for one that reads it itself.
    @ObservationIgnored var onBytes: ((ArraySlice<UInt8>) -> Void)?
    /// Told, at most a few times a second, that there is more to show.
    @ObservationIgnored var onOutput: (() -> Void)?
    @ObservationIgnored private var began: Date?
    /// Its output was taken away from under the code.
    @ObservationIgnored var cleared = false
    /// How long it ran.
    @ObservationIgnored private(set) var took: TimeInterval?
    @ObservationIgnored let id = UUID()

    init(_ command: ProjectCommand) { self.command = command }

    var isRunning: Bool { state == .running }

    /// How it ended, while that is still so of the code as it is.
    var result: State? { state == .running || state == .stopped || outdated ? nil : state }

    func started(group: pid_t) {
        self.group = group
        began = Date()
    }

    /// How long it has run, or ran.
    var elapsed: TimeInterval { took ?? began.map { Date().timeIntervalSince($0) } ?? 0 }

    /// What it printed, up to now.
    func printed() -> RunOutput {
        if unread.count > Self.mostUnread {
            // Faster than anyone reads: only the end of it, from a line's
            // start. Its terminal has more.
            output.skip()
            let end = unread.suffix(Self.mostUnread / 2)
            unread = Array(end[((end.firstIndex(of: 0x0A) ?? end.startIndex - 1) + 1)...])
        }
        output.read(unread)
        unread.removeAll(keepingCapacity: true)
        return output
    }

    private static let mostUnread = 1 << 18

    private func tell() {
        guard onOutput != nil, !telling else { return }
        telling = true
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(80))
            self?.telling = false
            self?.onOutput?()
        }
    }

    func read(_ bytes: ArraySlice<UInt8>) {
        if command.isFile {
            unread += bytes
            // Kept short while nobody looks, too.
            if unread.count > Self.mostUnread * 4 { _ = printed() }
            tell()
        } else if let onBytes {
            onBytes(bytes)
            tell()
        }
        guard isRunning, let found = finder.read(bytes), found != page else { return }
        let first = page == nil
        page = found
        if first { onPage?(found) }
    }

    /// The code was edited, here or by an agent.
    func codeChanged() {
        if state != .running { outdated = true }
    }

    /// Stops it, and waits until all of it is gone.
    func stopped() async {
        stop()
        // What it left running after it ended, too.
        if !isRunning, let group { await ProcessGroup.end(group) }
        while isRunning || group.map(ProcessGroup.isAlive) == true {
            try? await Task.sleep(for: .milliseconds(40))
        }
    }

    /// Asks it to stop as ⌃C does, then less and less politely. Everything it
    /// started stops with it: a dev server is usually npm's child, and would
    /// keep its port.
    func stop() {
        guard isRunning, !stopping else { return }
        stopping = true
        onOutput?()
        guard let group else { return ended(nil) }
        Task { await ProcessGroup.end(group) }
    }

    /// Its shell ended, with this exit code.
    func ended(_ code: Int32?) {
        guard isRunning else { return }
        page = nil
        took = began.map { Date().timeIntervalSince($0) }
        defer { onOutput?() }
        // ⌃C in its terminal is the user stopping it too.
        if stopping || code == 128 + SIGINT || code == 128 + SIGTERM {
            state = .stopped
        } else {
            state = code == 0 ? .passed : .failed(code ?? -1)
        }
        stopping = false
        guard let group else { return }
        // Its number is its own only while something is left in the group;
        // after that the system may give it to a stranger.
        Task { [weak self] in
            while ProcessGroup.isAlive(group) { try? await Task.sleep(for: .milliseconds(500)) }
            self?.group = nil
        }
    }

    /// What an exit status, as the system gives it, says: the code the
    /// program ended with, or, as shells count it, 128 and the signal that
    /// ended it.
    nonisolated static func exitCode(_ status: Int32) -> Int32 {
        let signal = status & 0x7F
        return signal == 0 ? (status >> 8) & 0xFF : 128 + signal
    }
}

/// A command and everything it started.
enum ProcessGroup {
    static func isAlive(_ group: pid_t) -> Bool { group > 1 && (kill(-group, 0) == 0 || errno == EPERM) }

    /// Interrupts it, then terminates it, then kills it, waiting in between
    /// for it to go by itself. Returns once it is gone.
    static func end(_ group: pid_t, reaping: Bool = false) async {
        guard group > 1 else { return }
        for (signal, patience) in [(SIGINT, 1.5), (SIGTERM, 3.5), (SIGKILL, 1.0)] {
            guard isAlive(group) else { break }
            kill(-group, signal)
            let until = Date().addingTimeInterval(patience)
            while Date() < until {
                if reaping { reap(group) }
                if !isAlive(group) { return }
                try? await Task.sleep(for: .milliseconds(40))
            }
        }
        if reaping { reap(group) }
    }

    /// Clears away a shell that ended with nobody waiting for it.
    private static func reap(_ pid: pid_t) {
        var status: Int32 = 0
        waitpid(pid, &status, WNOHANG)
    }
}

/// Finds, in what a command prints, the address of the page it serves.
struct PageFinder {
    private enum Escape { case none, start, control, title }

    private var escape = Escape.none
    private var line: [UInt8] = []
    /// How sure the address found so far is; a surer one takes its place.
    private var sureness = 0

    /// Reads on, and returns an address surer than the last.
    mutating func read(_ bytes: ArraySlice<UInt8>) -> URL? {
        var found: URL?
        for byte in bytes {
            switch escape {
            case .start:
                escape = byte == UInt8(ascii: "[") ? .control : byte == UInt8(ascii: "]") ? .title : .none
            case .control:
                if (0x40...0x7E).contains(byte) { escape = .none }
            case .title:
                if byte == 0x07 { escape = .none } else if byte == 0x1B { escape = .start }
            case .none:
                if byte == 0x1B {
                    escape = .start
                } else if byte == 0x0A || byte == 0x0D {
                    // Whole lines only: "localhost:51" may be the start of 5173.
                    if !line.isEmpty, let page = Self.page(in: String(decoding: line, as: UTF8.self)), page.sureness > sureness {
                        sureness = page.sureness
                        found = page.url
                    }
                    line.removeAll(keepingCapacity: true)
                } else if line.count < 2000 {
                    line.append(byte)
                }
            }
        }
        return found
    }

    /// The address in a line: a full one beside a word saying it is being
    /// served, a full one, then a bare "localhost:8080" or "port 3000".
    static func page(in line: String) -> (url: URL, sureness: Int)? {
        guard !line.contains("ws://"), !line.contains("wss://") else { return nil }
        let serving = line.firstMatch(of: #/(?i)\b(local|listening|running|serving|started|ready|available|server)\b/#) != nil
        if let match = line.firstMatch(of: #/(?i)\b(https?)://(localhost|127\.0\.0\.1|0\.0\.0\.0|\[::1?\])(:\d{2,5})?(?![\w\-:]|\.\w)(/[^\s"'<>()\[\]]*)?/#) {
            let path = String(match.4 ?? "").trimmingCharacters(in: CharacterSet(charactersIn: ".,;"))
            guard let url = URL(string: "\(match.1.lowercased())://\(host(match.2))\(match.3 ?? "")\(path)") else { return nil }
            return (url, serving ? 3 : 2)
        }
        guard serving else { return nil }
        if let match = line.firstMatch(of: #/(?i)(?:^|[\s"'(])(localhost|127\.0\.0\.1|0\.0\.0\.0|\[::1?\]|):(\d{4,5})(?![\w:]|\.\w)/#),
           let port = Int(match.2), isWeb(port) {
            return URL(string: "http://\(host(match.1)):\(port)").map { ($0, 1) }
        }
        if let match = line.firstMatch(of: #/(?i)\bon port:? (\d{4,5})\b/#), let port = Int(match.1), isWeb(port) {
            return URL(string: "http://localhost:\(port)").map { ($0, 1) }
        }
        return nil
    }

    /// Every address of this Mac is reached as localhost.
    private static func host(_ said: Substring) -> String { said == "127.0.0.1" ? "127.0.0.1" : "localhost" }

    /// Not where databases and debuggers listen.
    private static func isWeb(_ port: Int) -> Bool { port <= 65535 && ![3306, 5432, 6379, 9229, 11211, 27017].contains(port) }
}

/// Opening the page a command serves.
@MainActor
enum LocalPage {
    /// Where a page goes: the user's browser, or a test.
    static var open: (URL) -> Void = { NSWorkspace.shared.open($0) }

    /// "localhost:5173".
    static func label(_ page: URL) -> String { (page.host ?? "") + (page.port.map { ":\($0)" } ?? "") }

    /// Waits until something answers there: some servers say where they are a
    /// moment before they are. False when it ends first, or never does.
    static func answers(_ page: URL, while running: () -> Bool, patience: TimeInterval = 30) async -> Bool {
        guard let host = page.host, let port = NWEndpoint.Port(rawValue: UInt16(page.port ?? (page.scheme == "https" ? 443 : 80))) else { return false }
        let until = Date().addingTimeInterval(patience)
        while running(), Date() < until {
            if await connects(NWEndpoint.Host(host), port) { return true }
            try? await Task.sleep(for: .milliseconds(200))
        }
        return false
    }

    private nonisolated static func connects(_ host: NWEndpoint.Host, _ port: NWEndpoint.Port) async -> Bool {
        let connection = NWConnection(host: host, port: port, using: .tcp)
        defer { connection.cancel() }
        let states = AsyncStream<NWConnection.State> { stream in
            connection.stateUpdateHandler = { stream.yield($0) }
            connection.start(queue: .global(qos: .utility))
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 2) { stream.finish() }
        }
        for await state in states {
            switch state {
            case .ready: return true
            case .waiting, .failed, .cancelled: return false
            default: continue
            }
        }
        return false
    }
}

/// What the user's own terminal has set, for a command run without one being
/// open: PATH above all. Tools such as nvm set themselves up only in a shell
/// a person is at, so one is started, asked, and gone.
@MainActor
enum UserEnvironment {
    private struct Known {
        let values: [String: String]
        let at: Date
    }

    private static var known: [String: Known] = [:]
    private static var reading: [String: Task<[String: String]?, Never>] = [:]

    /// The environment a shell opened in this folder has; nil when the shell
    /// didn't say. Read the first time and kept; one read a while ago is
    /// used, and read again for the next.
    static func values(in folder: URL, shell: String) async -> [String: String]? {
        if AgentmanApp.underTests { return nil }
        let key = folder.path
        if let kept = known[key] {
            if kept.at.timeIntervalSinceNow < -120 { _ = read(folder, shell) }
            return kept.values
        }
        return await read(folder, shell).value
    }

    private static func read(_ folder: URL, _ shell: String) -> Task<[String: String]?, Never> {
        let key = folder.path
        if let already = reading[key] { return already }
        let task = Task { @MainActor in
            let values = await ask(shell, in: folder, timeout: 10)
            if let values { known[key] = Known(values: values, at: Date()) }
            reading[key] = nil
            return values
        }
        reading[key] = task
        return task
    }

    private nonisolated static let marker = "AGENTMAN_ENVIRONMENT_FOLLOWS"

    /// Starts the shell as a terminal would, with nobody at it, and has it
    /// print its environment.
    nonisolated static func ask(_ shell: String, in folder: URL, timeout: TimeInterval) async -> [String: String]? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: shell)
                process.arguments = ["-l", "-i", "-c", "printf '\\0\(marker)\\0'; exec /usr/bin/env -0"]
                process.currentDirectoryURL = folder
                process.standardInput = FileHandle.nullDevice
                process.standardError = FileHandle.nullDevice
                let out = Pipe()
                process.standardOutput = out
                guard (try? process.run()) != nil else { return continuation.resume(returning: nil) }
                // One waiting for an answer nobody will give is killed; a shell
                // a person is at pays no heed to anything gentler.
                let pid = process.processIdentifier
                let late = DispatchWorkItem { kill(pid, SIGKILL) }
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: late)
                let data = out.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                late.cancel()
                continuation.resume(returning: parse(data))
            }
        }
    }

    nonisolated static func parse(_ data: Data) -> [String: String]? {
        guard let start = data.range(of: Data("\0\(marker)\0".utf8)) else { return nil }
        var values: [String: String] = [:]
        for entry in data[start.upperBound...].split(separator: 0) {
            guard let equals = entry.firstIndex(of: UInt8(ascii: "=")) else { continue }
            values[String(decoding: entry[..<equals], as: UTF8.self)] = String(decoding: entry[entry.index(after: equals)...], as: UTF8.self)
        }
        // About the shell that was asked, not the one that will run.
        for name in ["PWD", "OLDPWD", "SHLVL", "_"] { values[name] = nil }
        return values["PATH"] == nil ? nil : values
    }
}
