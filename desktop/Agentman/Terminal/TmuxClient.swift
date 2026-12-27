import Foundation

/// The tmux a terminal shows, as an agent's terminal does.
struct TmuxClient: Equatable {
    /// Which tmux server it is on: `-L agentman`.
    let server: [String]

    /// Reads it from the command that attaches: `tmux … attach-session -t =name`.
    init?(_ command: [String]?) {
        guard let command, let program = command.first, (program as NSString).lastPathComponent == "tmux",
              let attach = command.firstIndex(of: "attach-session") else { return nil }
        server = Array(command[1..<attach])
    }

    /// A shell waiting for typing in tmux.
    struct Shell {
        fileprivate let tmux: String
        fileprivate let server: [String]
        fileprivate let pane: String
        /// The keys tmux keeps for itself, as it names them: C-b.
        fileprivate let prefixes: [String]

        /// Whether tmux would take one of these as the start of a command of
        /// its own: ⌃A, for one who set that as its prefix.
        func tmuxTakes(_ keys: [UInt8]) -> Bool { keys.contains { prefixes.contains(Self.name($0)) } }

        /// Types them past tmux, straight into the shell.
        func type(_ keys: [UInt8]) {
            _ = TmuxClient.ask(tmux, server + ["send-keys", "-t", pane] + keys.map(Self.name))
        }

        /// ⌃A is 1, and C-a to tmux.
        private static func name(_ key: UInt8) -> String { "C-" + String(UnicodeScalar(key + 0x60)) }
    }

    private static let shells: Set<String> = ["zsh", "bash", "sh", "fish", "dash", "ksh", "tcsh", "csh", "nu"]

    /// The shell that has the keyboard in it; nil when an agent, vim or
    /// tmux's own history does. Asked of the tmux on screen, whose session
    /// may be another by now than the one it was started with. It answers in
    /// some 10 ms; one that takes much longer counts as no.
    func shell(client: pid_t) -> Shell? {
        // Until the login shell has become tmux, its program is the shell's.
        guard client > 0, let tmux = Self.program(of: client), (tmux as NSString).lastPathComponent == "tmux",
              let answer = Self.ask(tmux, server + ["list-clients", "-F", "#{client_pid} #{pane_in_mode} #{pane_id} #{prefix} #{prefix2} #{pane_current_command}"])
        else { return nil }
        for line in answer.split(separator: "\n") {
            let parts = line.split(separator: " ", maxSplits: 5).map(String.init)
            guard parts.count == 6, parts[0] == String(client) else { continue }
            guard parts[1] == "0", Self.shells.contains(parts[5]) else { return nil }
            return Shell(tmux: tmux, server: server, pane: parts[2], prefixes: [parts[3], parts[4]])
        }
        return nil
    }

    /// What tmux answers, or nil if it doesn't soon.
    private static func ask(_ tmux: String, _ arguments: [String]) -> String? {
        let ask = Process()
        ask.executableURL = URL(fileURLWithPath: tmux)
        ask.arguments = arguments
        ask.environment = ProcessInfo.processInfo.environment.filter { $0.key != "TMUX" && $0.key != "TMUX_PANE" }
        ask.standardInput = FileHandle.nullDevice
        ask.standardError = FileHandle.nullDevice
        let out = Pipe()
        ask.standardOutput = out
        let done = DispatchSemaphore(value: 0)
        ask.terminationHandler = { _ in done.signal() }
        guard (try? ask.run()) != nil else { return nil }
        guard done.wait(timeout: .now() + 0.3) == .success else {
            ask.terminate()
            return nil
        }
        return ask.terminationStatus == 0 ? String(decoding: out.fileHandleForReading.availableData, as: UTF8.self) : nil
    }

    /// The program a process runs.
    private static func program(of pid: pid_t) -> String? {
        var path = [UInt8](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = proc_pidpath(pid, &path, UInt32(path.count))
        return length > 0 ? String(decoding: path[..<Int(length)], as: UTF8.self) : nil
    }
}
