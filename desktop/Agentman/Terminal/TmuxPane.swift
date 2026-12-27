import Foundation

/// The tmux session a terminal is attached to, as an agent's terminal is.
struct TmuxPane: Equatable {
    /// Which tmux server it is on: `-L agentman`.
    let server: [String]
    let session: String

    /// Reads it from the command that attaches: `tmux … attach-session -t =name`.
    init?(_ command: [String]?) {
        guard let command, let program = command.first, (program as NSString).lastPathComponent == "tmux",
              let attach = command.firstIndex(of: "attach-session"), command.count == attach + 3, command[attach + 1] == "-t" else { return nil }
        server = Array(command[1..<attach])
        session = command[attach + 2]
    }

    private static let shells: Set<String> = ["zsh", "bash", "sh", "fish", "dash", "ksh", "tcsh", "csh", "nu"]

    /// Whether a shell has the keyboard in it, rather than an agent, vim or
    /// tmux's own history. Asked of the tmux that shows it, which answers in
    /// some 10 ms; one that takes much longer counts as no.
    func showsShell(client: pid_t) -> Bool {
        // Until the login shell has become tmux, its program is the shell's.
        guard client > 0, let tmux = Self.program(of: client), (tmux as NSString).lastPathComponent == "tmux" else { return false }
        let ask = Process()
        ask.executableURL = URL(fileURLWithPath: tmux)
        ask.arguments = server + ["display-message", "-p", "-t", session + ":", "#{pane_in_mode} #{pane_current_command}"]
        ask.environment = ProcessInfo.processInfo.environment.filter { $0.key != "TMUX" && $0.key != "TMUX_PANE" }
        ask.standardInput = FileHandle.nullDevice
        ask.standardError = FileHandle.nullDevice
        let out = Pipe()
        ask.standardOutput = out
        let done = DispatchSemaphore(value: 0)
        ask.terminationHandler = { _ in done.signal() }
        guard (try? ask.run()) != nil else { return false }
        guard done.wait(timeout: .now() + 0.3) == .success else {
            ask.terminate()
            return false
        }
        let answer = String(decoding: out.fileHandleForReading.availableData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return answer.hasPrefix("0 ") && Self.shells.contains(String(answer.dropFirst(2)))
    }

    /// The program a process runs.
    private static func program(of pid: pid_t) -> String? {
        var path = [UInt8](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = proc_pidpath(pid, &path, UInt32(path.count))
        return length > 0 ? String(decoding: path[..<Int(length)], as: UTF8.self) : nil
    }
}
