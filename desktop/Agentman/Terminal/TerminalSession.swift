import AppKit
import Observation
import SwiftTerm

/// One shell in the terminal panel: the user's login shell on a real pty,
/// started in the folder, with an emulator view that keeps its screen and
/// scrollback while the panel is hidden or the window is closed.
@MainActor @Observable
final class TerminalSession: Identifiable, @preconcurrency LocalProcessTerminalViewDelegate {
    nonisolated let id = UUID()
    let folder: URL
    @ObservationIgnored let view: AgentmanTerminalView
    /// Everywhere showing this shell, the latest last: the main window and
    /// the editor can both have it open. See TerminalContainer.
    @ObservationIgnored var hosts: [TerminalHostReference] = []
    /// The shell's name, or the title a program in it sets.
    private(set) var title: String
    /// The shell's exit code once it has ended.
    private(set) var exitCode: Int32?
    private(set) var exited = false
    /// What runs instead of a plain shell: an agent's terminal, attached to
    /// the tmux session it runs in. Closing this leaves the agent running.
    let command: [String]?
    /// The project's command this tab is for, in place of a shell. Its tab
    /// stays when it ends, with what it printed.
    let run: CommandRun?
    /// Shown without being given the keyboard: a command started from the
    /// editor's bar leaves it in the code.
    @ObservationIgnored var staysOutOfTheWay = false
    /// Fired when the shell process exits on its own (e.g. `exit` or Ctrl+D).
    @ObservationIgnored var onExit: (() -> Void)?

    convenience init(folder: URL, number: Int, command: [String]? = nil, title: String? = nil) {
        let shell = (Self.shell as NSString).lastPathComponent
        self.init(folder: folder, command: command, run: nil, title: title ?? (number > 1 ? "\(shell) \(number)" : shell))
    }

    /// A tab for one of the project's commands, started in its folder.
    convenience init(project: URL, run: CommandRun) {
        let folder = run.command.folder
        self.init(folder: folder.isEmpty ? project : project.appendingPathComponent(folder), command: nil, run: run, title: run.command.title)
    }

    /// Puts the keyboard in the shell, in the window being used.
    func takeKeyboard() {
        let places = hosts.compactMap(\.container).filter { $0.window != nil && !$0.isHidden }
        (places.last { $0.window?.isKeyWindow == true } ?? places.last(where: \.owns))?.bringHere()
    }

    private init(folder: URL, command: [String]?, run: CommandRun?, title: String) {
        self.folder = folder
        self.command = command
        self.run = run
        self.title = title
        view = AgentmanTerminalView(frame: NSRect(x: 0, y: 0, width: 640, height: 240))
        view.processDelegate = self
        view.pane = TmuxClient(command)
        view.onClear = { [weak self] in self?.clear() }
        if let run { view.onOutput = { [weak run] in run?.read($0) } }
        start()
    }

    /// What a new shell runs instead of the user's own shell, for tests:
    /// a test that opens a terminal must not start the user's shell and
    /// its startup files.
    nonisolated(unsafe) static var testCommand: [String]?

    /// The user's shell, as the system knows it.
    static var shell: String {
        if let entry = getpwuid(getuid()), let shell = entry.pointee.pw_shell {
            let path = String(cString: shell)
            if FileManager.default.isExecutableFile(atPath: path) { return path }
        }
        return ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
    }

    /// The app's environment, with what a terminal says about itself, and
    /// without what would confuse a shell started outside tmux.
    static var environment: [String] { environment(ProcessInfo.processInfo.environment) }

    private static func environment(_ own: [String: String]) -> [String] {
        var values = own
        values["TERM"] = "xterm-256color"
        values["COLORTERM"] = "truecolor"
        values["TERM_PROGRAM"] = "Agentman"
        // As other terminals do, so a shell can tell this one from older ones:
        // from this version on, a Nerd Font's icons draw (see fontDescriptor).
        values["TERM_PROGRAM_VERSION"] = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        values["LANG"] = values["LANG"] ?? "en_US.UTF-8"
        for key in ["TMUX", "TMUX_PANE", "AGENTMAN_OPEN", "AGENTMAN_SOCKET"] { values[key] = nil }
        return values.map { "\($0.key)=\($0.value)" }
    }

    @ObservationIgnored private var exitWatch: DispatchSourceProcess?

    func start() {
        exited = false
        exitCode = nil
        if let run { return start(run) }
        let shell = Self.shell
        // A leading dash makes it a login shell, as Terminal starts one. A
        // command runs in one too, so it is found on the user's own PATH.
        let args = command.map { ["-c", "exec " + $0.map(Self.quoted).joined(separator: " ")] } ?? []
        view.startProcess(executable: shell, args: args, environment: Self.environment,
                          execName: "-" + (shell as NSString).lastPathComponent,
                          currentDirectory: folder.path)
        watchExit()
    }

    /// Runs the project's command as if typed in the user's own terminal,
    /// saying first what it is.
    private func start(_ run: CommandRun) {
        let line = String(String.UnicodeScalarView(run.command.command.unicodeScalars.filter { $0 == "\n" || !CharacterSet.controlCharacters.contains($0) }))
        view.feed(text: "\u{1b}[2m❯\u{1b}[0m " + line.replacingOccurrences(of: "\n", with: "\r\n  ") + "\r\n")
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isFolder), isFolder.boolValue else {
            view.feed(text: "There is no folder \(run.command.folder) in this project.\r\n")
            exited = true
            return run.ended(nil)
        }
        let shell = AgentmanApp.underTests ? "/bin/sh" : Self.shell
        Task { [weak self] in
            let own = await UserEnvironment.values(in: self?.folder ?? URL(fileURLWithPath: "/"), shell: shell)
            // Closed or stopped before it began.
            guard let self, run.isRunning, !self.exited else { return }
            let name = (shell as NSString).lastPathComponent
            // The environment is the user's already, so the shell reads no
            // profile over it; without it, a login shell is the next best.
            self.view.startProcess(executable: shell, args: ["-c", run.command.command],
                                   environment: Self.environment(own ?? ProcessInfo.processInfo.environment),
                                   execName: own == nil && !AgentmanApp.underTests ? "-" + name : name, currentDirectory: self.folder.path)
            guard let pid = self.view.process?.shellPid, pid > 0 else {
                self.view.feed(text: "It couldn't be started.\r\n")
                self.exited = true
                return run.ended(nil)
            }
            run.started(group: pid)
            self.watchExit()
        }
    }

    /// Hears of the shell ending from the system itself. SwiftTerm watches
    /// for it too, but drops its watch when the shell's output ends: with the
    /// app busy that came first, and the tab stayed open after `exit`.
    private func watchExit() {
        exitWatch?.cancel()
        exitWatch = nil
        guard let pid = view.process?.shellPid, pid > 0 else { return }
        let watch = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .main)
        watch.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.view.process?.shellPid == pid else { return }
                self.exitWatch?.cancel()
                self.exitWatch = nil
                guard !self.exited else { return }
                // Nothing else reaps it once SwiftTerm's watch is gone.
                var status: Int32 = 0
                let reaped = waitpid(pid, &status, WNOHANG) == pid
                self.processTerminated(source: self.view, exitCode: reaped ? status : nil)
            }
        }
        exitWatch = watch
        watch.activate()
    }

    /// A word as a shell reads it back unchanged.
    nonisolated static func quoted(_ word: String) -> String {
        "'" + word.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// A fresh shell in place of one that ended.
    func restart() {
        view.feed(text: "\u{1b}[2J\u{1b}[3J\u{1b}[H")
        start()
    }

    func terminate() {
        if let run {
            // What it started may outlive it, a server left in the background
            // or one slow to go.
            exitWatch?.cancel()
            exitWatch = nil
            let wasRunning = run.isRunning
            run.ended(128 + SIGTERM)
            if let group = run.group { Task.detached { await ProcessGroup.end(group, reaping: wasRunning) } }
            exited = true
            return
        }
        if !exited { view.terminate() }
    }

    /// Clears the screen and scrollback, and has the shell draw its prompt
    /// again.
    func clear() {
        view.feed(text: "\u{1b}[2J\u{1b}[3J\u{1b}[H")
        if !exited { view.send(txt: "\u{0c}") }
    }

    // MARK: LocalProcessTerminalViewDelegate

    func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}

    func setTerminalTitle(source: LocalProcessTerminalView, title: String) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        // A command's tab keeps the command's name, whatever npm calls itself.
        if !trimmed.isEmpty, run == nil { self.title = trimmed }
    }

    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}

    func processTerminated(source: TerminalView, exitCode: Int32?) {
        guard !exited else { return }
        exited = true
        let exitCode = exitCode.map(CommandRun.exitCode)
        self.exitCode = exitCode
        if let run {
            run.ended(exitCode)
        } else if let onExit {
            self.onExit = nil
            DispatchQueue.main.async { onExit() }
        } else {
            view.feed(text: "\r\n\u{1b}[2m[Process exited\(exitCode.map { $0 == 0 ? "" : " with code \($0)" } ?? ""). Restart from the terminal panel.]\u{1b}[0m\r\n")
        }
    }
}

/// The emulator view, in the app's colours and code font, following the
/// Mac between light and dark.
final class AgentmanTerminalView: LocalProcessTerminalView {
    override init(frame: CGRect) {
        super.init(frame: frame)
        // Option types characters, as it does everywhere else on a Mac.
        optionAsMetaKey = false
        applyTheme()
        Self.watchScrolling
        Self.watchKeys
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// Moved into a new window or a panel shown again, the view passes
    /// through a zero size; a terminal resized to that cuts every line it
    /// holds, so those sizes are passed over.
    override func setFrameSize(_ newSize: NSSize) {
        guard newSize.width >= 40, newSize.height >= 20 else { return }
        super.setFrameSize(newSize)
    }

    /// What the program prints, beside showing it.
    var onOutput: ((ArraySlice<UInt8>) -> Void)?

    override func dataReceived(slice: ArraySlice<UInt8>) {
        super.dataReceived(slice: slice)
        onOutput?(slice)
    }

    /// Cmd-K clears the screen and scrollback while the terminal has the
    /// keyboard, as it does in Terminal.
    var onClear: (() -> Void)?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if window?.firstResponder === self,
           event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
           event.charactersIgnoringModifiers == "k", let onClear {
            onClear()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    /// What the Mac's keys for a line do: ⌘← and Home go to its start, ⌘→
    /// and End to its end, ⌘⌫ clears it. Nil for every other key.
    ///
    /// SwiftTerm drops ⌘⌫ and takes ⌘← for a word back. Home and End it sends
    /// as xterm does, which a shell often has no binding for: zsh leaves them
    /// unbound, or bound only to the codes of a mode it doesn't turn on. At a
    /// prompt they go as ⌃A and ⌃E, which every line editor knows. A program
    /// that has the whole screen, or asked for its own key codes, gets the
    /// real keys: in vim, ⌃A would change a number.
    func lineKey(_ event: NSEvent) -> (() -> Void)? {
        enum Move { case start, end, clear }
        let home: UInt16 = 115, endKey: UInt16 = 119, left: UInt16 = 123, right: UInt16 = 124, delete: UInt16 = 51
        let move: Move
        switch (event.keyCode, event.modifierFlags.intersection([.command, .option, .control, .shift])) {
        case (left, .command), (home, []): move = .start
        case (right, .command), (endKey, []): move = .end
        case (delete, .command): move = .clear
        default: return nil
        }
        let terminal = getTerminal()
        let application = terminal.applicationCursor
        // tmux has the whole screen, whatever runs in it: it is asked.
        let shell = pane?.shell(client: process.shellPid)
        let atPrompt = pane == nil ? !terminal.isCurrentBufferAlternate && !application && terminal.keyboardEnhancementFlags.isEmpty : shell != nil
        let keys: [UInt8] = switch move {
        case .start: atPrompt ? [0x01] : application ? EscapeSequences.moveHomeApp : EscapeSequences.moveHomeNormal
        case .end: atPrompt ? [0x05] : application ? EscapeSequences.moveEndApp : EscapeSequences.moveEndNormal
        // ⌃U clears the whole line in zsh, but in bash only what is before
        // the cursor, so the cursor goes to the end first.
        case .clear: atPrompt ? [0x05, 0x15] : [0x15]
        }
        if let shell, shell.tmuxTakes(keys) { return { shell.type(keys) } }
        return { [self] in send(keys) }
    }

    /// The tmux shown here, in an agent's terminal.
    var pane: TmuxClient?

    /// Does with those keys as `lineKey` says. SwiftTerm's own keyDown can't
    /// be overridden, so the app's keys pass through here first. Once, for
    /// every terminal. Text still being composed keeps its keys.
    @MainActor static let watchKeys: Void = {
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard let terminal = event.window?.firstResponder as? AgentmanTerminalView,
                  !terminal.hasMarkedText(), let act = terminal.lineKey(event) else { return event }
            terminal.selectNone()
            act()
            return nil
        }
    }()

    /// The wheel and the trackpad. A program that takes the mouse, as tmux
    /// does in an agent's terminal, gets the wheel and scrolls its own
    /// history; SwiftTerm only ever moved its own scrollback, which tmux's
    /// screen doesn't have, so an agent's terminal didn't scroll. A full
    /// screen program that doesn't take the mouse, such as less, gets the
    /// arrow keys, as in Terminal. A trackpad's small movements add up to
    /// whole lines rather than each counting as one or more.
    ///
    /// SwiftTerm's own scrollWheel can't be overridden, so the app's events
    /// pass through here first (see `watchScrolling`).
    func scroll(with event: NSEvent) {
        let terminal = getTerminal()
        let rows = max(terminal.rows, 1)
        let lineHeight = max(bounds.height / CGFloat(rows), 1)
        let reports = allowMouseReporting && terminal.mouseMode != .off
        // tmux scrolls five lines for each wheel report, so a report goes
        // for every few lines of movement.
        let unit: CGFloat = reports ? Self.linesPerReport : 1
        if event.hasPreciseScrollingDeltas {
            if event.phase == .began { wheel = 0 }
            wheel += event.scrollingDeltaY / lineHeight / unit
        } else {
            wheel += event.deltaY == 0 ? 0 : max(abs(event.deltaY) / unit, 1) * (event.deltaY > 0 ? 1 : -1)
        }
        let steps = Int(wheel)
        wheel -= CGFloat(steps)
        guard steps != 0 else { return }
        let count = min(abs(steps), max(rows, 1))
        if reports {
            let point = convert(event.locationInWindow, from: nil)
            let column = min(max(Int(point.x / max(bounds.width / CGFloat(max(terminal.cols, 1)), 1)), 0), terminal.cols - 1)
            let fromTop = isFlipped ? point.y : bounds.height - point.y
            let row = min(max(Int(fromTop / lineHeight), 0), rows - 1)
            // The wheel is buttons 4 (up) and 5 (down), as in X11.
            let flags = terminal.encodeButton(button: steps > 0 ? 4 : 5, release: false, shift: false, meta: false, control: false)
            for _ in 0..<count { terminal.sendEvent(buttonFlags: flags, x: column, y: row) }
        } else if terminal.isCurrentBufferAlternate {
            let key = steps > 0
                ? (terminal.applicationCursor ? EscapeSequences.moveUpApp : EscapeSequences.moveUpNormal)
                : (terminal.applicationCursor ? EscapeSequences.moveDownApp : EscapeSequences.moveDownNormal)
            for _ in 0..<count { send(data: key[...]) }
        } else if steps > 0 {
            scrollUp(lines: count)
        } else {
            scrollDown(lines: count)
        }
    }

    /// Lines of movement for each wheel report to a program that takes the
    /// mouse.
    static let linesPerReport: CGFloat = 3

    /// Sends scrolling over a terminal to `scroll(with:)` instead of
    /// SwiftTerm's handling. Once, for every terminal.
    @MainActor static let watchScrolling: Void = {
        NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
            guard let window = event.window,
                  let terminal = terminal(at: event.locationInWindow, in: window) else { return event }
            terminal.scroll(with: event)
            return nil
        }
    }()

    /// The terminal under a point in a window, if any.
    ///
    /// `hitTest` takes a point in the coordinates of the view's superview,
    /// not its own. The content view is a flipped `NSHostingView` under an
    /// unflipped frame view, so a point in its own coordinates comes out
    /// upside down: scrolling at the top of the editor found the terminal
    /// at the bottom of the window and scrolled that instead.
    @MainActor static func terminal(at locationInWindow: NSPoint, in window: NSWindow) -> AgentmanTerminalView? {
        guard let content = window.contentView else { return nil }
        let point = content.superview?.convert(locationInWindow, from: nil) ?? locationInWindow
        var view = content.hitTest(point)
        while let current = view, !(current is AgentmanTerminalView) { view = current.superview }
        return view as? AgentmanTerminalView
    }
    /// Movement not yet a whole line (or report), carried to the next event.
    private var wheel: CGFloat = 0

    /// Under an editor's code, whose colour it takes.
    var inEditor = false {
        didSet { if inEditor != oldValue { applyTheme() } }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyTheme()
    }

    func applyTheme() {
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        font = NSFont(descriptor: Self.fontDescriptor, size: 12.5 * Fonts.scale)
            ?? .monospacedSystemFont(ofSize: 12.5, weight: .regular)
        // The ground it is on: in the New look and in an editor the code's,
        // in Classic's main window black.
        nativeBackgroundColor = NSColor(rgb: dark ? (Look.site ? 0x1A1816 : inEditor ? 0x0D0D0D : 0x000000) : 0xFFFFFF)
        nativeForegroundColor = NSColor(rgb: dark ? 0xE6E7EA : 0x1E2025)
        caretColor = NSColor(rgb: dark ? 0x6B80FF : 0x2E4BFF)
        selectedTextBackgroundColor = NSColor(rgb: dark ? 0x6B80FF : 0x2E4BFF).withAlphaComponent(0.3)
        installColors((dark ? Self.dark : Self.light).map(Self.color))
    }

    /// Google Sans Code, with a Nerd Font for the characters it doesn't have.
    /// Prompts and `ls` that show icons, and Powerline-style arrows, take them
    /// from a Nerd Font's private-use characters; without one they draw as
    /// empty boxes. Any installed Nerd Font will do, preferring a Mono one,
    /// whose icons fit a single cell. Bold and italic keep the fallback.
    static let fontDescriptor: NSFontDescriptor = {
        var attributes: [NSFontDescriptor.AttributeName: Any] = [.family: "Google Sans Code"]
        let nerd = NSFontManager.shared.availableFontFamilies.filter { $0.contains("Nerd Font") }
        if let icons = nerd.first(where: { $0.hasPrefix("Symbols Nerd Font Mono") })
            ?? nerd.first(where: { $0.hasSuffix("Nerd Font Mono") }) ?? nerd.first {
            attributes[.cascadeList] = [NSFontDescriptor(fontAttributes: [.family: icons])]
        }
        return NSFontDescriptor(fontAttributes: attributes)
    }()

    /// The 16 ANSI colours, quiet enough for the page and readable on it.
    static let dark: [UInt32] = [
        0x2A2C31, 0xFF6B70, 0x2BC784, 0xE2B45C, 0x6B80FF, 0xD19AF5, 0x5CC8D8, 0xD2D4D9,
        0x6E717A, 0xFF8A8E, 0x4FDB9C, 0xF2C879, 0x9DAAFF, 0xE0B8FF, 0x7FDCEA, 0xF2F3F5,
    ]
    static let light: [UInt32] = [
        0x1E2025, 0xC4343A, 0x0E8A57, 0xA8690F, 0x1F35C7, 0x8E3BB8, 0x0F7C8C, 0x6A6D75,
        0x9C9EA5, 0xE5484D, 0x12A66A, 0xB7791F, 0x2E4BFF, 0xA855D6, 0x1B98AB, 0x34363B,
    ]

    static func color(_ rgb: UInt32) -> SwiftTerm.Color {
        SwiftTerm.Color(red: UInt16((rgb >> 16) & 0xFF) * 257, green: UInt16((rgb >> 8) & 0xFF) * 257, blue: UInt16(rgb & 0xFF) * 257)
    }
}
