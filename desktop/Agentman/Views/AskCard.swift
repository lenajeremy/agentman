import SwiftUI

/// What an agent is blocked on, answerable in place: a permission, a
/// question of its own, or a form of several. One card wherever it shows:
/// docked over a task's message box (taking its place until answered), and
/// on Today.
///
/// Who is asking and what comes first, in words; a command or what it is
/// about under that; then the choices as numbered rows, one under another,
/// the likely one lit while the card has the keyboard. A row that takes
/// words (an answer of your own, or "No, and tell it what to do instead")
/// is a line to type on, in its place among the others.
///
/// Keys: ↑ ↓ choose, Return answers, a number picks at once, Space ticks
/// when several may be, ← → move through a form, Escape closes it for later
/// where the agent allows that.
struct AskCard: View {
    enum Place { case thread, today }

    @Environment(AgentsStore.self) private var store
    let session: Session
    let question: Question
    var place: Place = .thread

    @State private var lit = 0
    @State private var hovered: Int?
    @State private var texts: [Int: String] = [:]
    @State private var checked: Set<String> = []
    @State private var busy = false
    /// The question a move was asked for, until the form shows it.
    @State private var moving: Int?
    @State private var closing = false
    @FocusState private var focus: AskFocus?

    private var rows: [AskRow] { AskRow.make(question) }
    private var agent: String { AskCard.shortName(session.kind) }
    /// The agent's own question, not a permission: its words are the heading.
    private var asked: Bool {
        question.isReview || (!question.isApproval && (question.detail ?? "").isEmpty && !question.prompt.isEmpty)
    }

    private var keyed: Bool { focus != nil }

    var body: some View {
        let rows = rows
        VStack(spacing: 9) {
            VStack(alignment: .leading, spacing: 0) {
                top
                if !rows.isEmpty {
                    VStack(spacing: 0) {
                        ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                            Rectangle().fill(AskInk.hairline).frame(height: 1)
                            rowView(row, at: index, of: rows)
                        }
                        if question.multiple == true {
                            Rectangle().fill(AskInk.hairline).frame(height: 1)
                            submitBar
                        }
                    }
                    // Built afresh for each question of a form, so a row sized
                    // for the last question's words isn't kept for these.
                    .id("\(question.id ?? "")·\(question.step ?? 0)·\(question.prompt.hashValue)")
                    // The form is moving to another question: these are going.
                    .opacity(moving == nil && !closing ? 1 : 0.45)
                    .disabled(moving != nil || closing || busy)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .clipShape(Self.shape)
            .look {
                $0.background(Self.shape.hardShadowFill(Palette.surface, shadow: Palette.edge, depth: 3))
                    .overlay(Self.shape.strokeBorder(Palette.edge, lineWidth: Palette.edgeWidth))
                    .padding(.bottom, 3)
            } classic: {
                $0.background(
                    Self.shape.fill(Palette.surface)
                        .shadow(color: .black.opacity(0.06), radius: 12, y: 3)
                )
                    .overlay(Self.shape.strokeBorder(Palette.line))
            }
            .focusable()
            .focused($focus, equals: .card)
            .focusEffectDisabled()
            .onKeyPress(phases: .down) { press in key(press, rows: rows) }
            if place == .thread {
                hints(rows)
            }
        }
        .onAppear {
            lit = AskRow.likely(question, in: rows, suggested: suggested)
            checked = Set(question.options.filter { $0.checked == true }.map(\.key))
            // In a task the card takes the message box's place, and its
            // keyboard with it.
            if place == .thread {
                DispatchQueue.main.async { if focus == nil { focus = .card } }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(accessibilityTitle)
    }

    private static var shape: RoundedRectangle { RoundedRectangle(cornerRadius: 16, style: .continuous) }

    // MARK: - Who asks, and what

    @ViewBuilder private var top: some View {
        VStack(alignment: .leading, spacing: 10) {
            whoLine
            if place == .today || asked {
                (Text(inlineMarkdown(words.heading))
                    + Text(question.multiple == true ? "   Pick any" : "").font(Fonts.sans(13)).foregroundStyle(Palette.faint))
                    .font(Fonts.heading(place == .today ? 15.5 : 16.5, classic: Fonts.sans(place == .today ? 15.5 : 16.5, .semibold)))
                    .foregroundStyle(Palette.text)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            if question.isReview, let detail = question.detail, let answers = ReviewAnswers(detail: detail) {
                answers
            } else {
                if let command = words.command {
                    DetailBox(text: command, command: true, folder: ProjectGroups.project(of: session.cwd).name,
                              tall: place == .thread ? 240 : 160)
                }
                if let code = words.code {
                    DetailBox(text: code, command: false, folder: "", tall: place == .thread ? 240 : 160)
                }
            }
            QuestionNotice(question: question)
            ForEach(Array(words.notes.enumerated()), id: \.offset) { _, line in
                Text(AskInk.chipped(line))
                    .font(Fonts.sans(13.5))
                    .foregroundStyle(Palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
        }
        .padding(.leading, 18)
        .padding(.trailing, 12)
        .padding(.top, 13)
        .padding(.bottom, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        // A click on the card, not on a choice, gives it the keyboard.
        .contentShape(Rectangle())
        .onTapGesture { if focus != .card { focus = .card } }
    }

    private var whoLine: some View {
        HStack(spacing: 8) {
            AgentMark(kind: session.kind, size: place == .today ? 14 : 16)
            if place == .today {
                Text(session.name)
                    .font(Fonts.sans(14, .semibold))
                    .foregroundStyle(Palette.text)
                    .lineLimit(1)
                Text(ProjectGroups.project(of: session.cwd).name)
                    .font(Fonts.sans(13))
                    .foregroundStyle(Palette.faint)
                    .lineLimit(1)
            } else if question.isForm, question.namesSteps, let steps = question.steps {
                // Every question's name, or, too many for the width, the one
                // on screen.
                ViewThatFits(in: .horizontal) {
                    QuestionSteps(steps: steps, review: question.reviewStep == true, current: moving ?? question.step ?? 0, move: move)
                    Text(currentStepTitle(steps))
                        .font(TextStyle.captionMedium)
                        .foregroundStyle(Palette.muted)
                        .lineLimit(1)
                }
            } else if asked {
                Text("\(agent) is asking")
                    .font(Fonts.sans(13, .medium))
                    .foregroundStyle(Palette.muted)
                    .lineLimit(1)
            } else {
                Text(words.heading)
                    .font(Fonts.heading(15, classic: Fonts.sans(15, .semibold)))
                    .foregroundStyle(Palette.text)
                    .lineLimit(2)
            }
            Spacer(minLength: 8)
            if let since = session.lastActivity {
                Text(Self.waiting(since))
                    .font(Fonts.sans(12.5))
                    .monospacedDigit()
                    .foregroundStyle(Palette.faint)
                    .lineLimit(1)
                    .fixedSize()
            }
            if question.isForm, let steps = question.steps {
                StepPager(current: moving ?? question.step ?? 1, count: steps.count, last: question.lastStep, move: move)
                    .disabled(moving != nil || closing)
            }
            if place == .today {
                ChromeButton(symbol: "arrow.up.right", help: "Open \(session.name)") {
                    store.selection = .agent(session.id)
                }
            }
            if question.closable == true {
                ChromeButton(symbol: "xmark", help: "Dismiss question — \(session.name) will wait for a message") {
                    close()
                }
                .disabled(closing)
            }
        }
        .frame(minHeight: 26)
    }

    /// The request's words, as the card shows them: the agent's question,
    /// or what it wants leave for, with its command and reasons.
    private var words: AskWords {
        if asked {
            let detail = (question.detail ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return AskWords(heading: question.prompt, code: detail.isEmpty || question.isReview ? nil : detail)
        }
        return AskWords.make(question, agent: agent)
    }

    private var accessibilityTitle: String {
        asked ? "\(session.name) asks: \(question.prompt)" : "\(session.name): \(words.heading)"
    }

    private func currentStepTitle(_ steps: [QuestionStep]) -> String {
        let step = moving ?? question.step ?? 0
        return step >= 1 && step <= steps.count ? steps[step - 1].title : "Review"
    }

    // MARK: - The choices

    @ViewBuilder private func rowView(_ row: AskRow, at index: Int, of rows: [AskRow]) -> some View {
        let on = keyed && lit == index
        switch row {
        case .choice(let option):
            ChoiceRow(number: index + 1, option: option, lit: on, hovered: hovered == index,
                      suggestedBy: suggester(of: option), chosen: option.checked == true) {
                activate(index, rows: rows)
            }
            .onHover { hovered = $0 ? index : (hovered == index ? nil : hovered) }
        case .tick(let option):
            TickRow(option: option, ticked: checked.contains(option.key), lit: on, hovered: hovered == index) {
                lit = index
                toggle(option)
            }
            .onHover { hovered = $0 ? index : (hovered == index ? nil : hovered) }
        case .typing(let option, let placeholder, let needsWords):
            TypingRow(number: index + 1, placeholder: placeholder, text: binding(index), lit: on, busy: busy,
                      focus: $focus, index: index, sendsEmpty: !needsWords,
                      move: { step in moveLight(step, from: index, rows: rows) }) {
                sendTyped(at: index, option: option, needsWords: needsWords)
            }
        }
    }

    /// Several may be ticked: how many are, and the button that sends them.
    private var submitBar: some View {
        HStack(spacing: 12) {
            Text(checked.isEmpty ? "Select one or more" : checked.count == 1 ? "1 selected" : "\(checked.count) selected")
                .font(Fonts.sans(13))
                .foregroundStyle(Palette.muted)
            Spacer(minLength: 8)
            Button(action: submitTicked) {
                HStack(spacing: 7) {
                    Text(question.isForm && (question.step ?? 0) < question.lastStep ? "Next" : "Submit")
                    if keyed { Image(systemName: "return").font(.system(size: 10, weight: .semibold)).opacity(0.6) }
                }
            }
            .buttonStyle(.brand)
            .disabled(checked.isEmpty)
        }
        .padding(.leading, 18)
        .padding(.trailing, 12)
        .padding(.vertical, 9)
    }

    /// What the keys do here, under the card in a task.
    private func hints(_ rows: [AskRow]) -> some View {
        let count = rows.count
        var parts: [String] = []
        if question.multiple == true {
            parts = ["↑ ↓ move", "Space select", question.isForm ? "⏎ next question" : "⏎ send"]
        } else if count > 0 {
            parts = ["↑ ↓ move", "⏎ answer"]
            if count > 1 { parts.append("1–\(min(count, 9)) choose") }
        }
        if question.isForm { parts.append("← → switch questions") }
        if question.closable == true { parts.append("Esc dismiss") }
        // All of them where there's room; in a narrow panel, the first two.
        return ViewThatFits(in: .horizontal) {
            hintRow(parts)
            hintRow(Array(parts.prefix(2)))
        }
        .opacity(keyed ? 1 : 0.6)
        .accessibilityHidden(true)
    }

    private func hintRow(_ parts: [String]) -> some View {
        HStack(spacing: 14) {
            ForEach(parts, id: \.self) { part in
                Text(part)
                    .font(Fonts.sans(12))
                    .foregroundStyle(Palette.faint)
                    .fixedSize()
            }
        }
    }

    private func binding(_ index: Int) -> Binding<String> {
        Binding(get: { texts[index] ?? "" }, set: { texts[index] = $0 })
    }

    /// Who suggests an option: Agentman, from its card about the question,
    /// or the agent, which marks its own pick "(Recommended)".
    private func suggester(of option: QuestionOption) -> String? {
        if option.key == suggested { return "Agentman" }
        if AskRow.recommends(option.label) { return agent }
        return nil
    }

    private var suggested: String? {
        let card = store.manager.openCards.first { $0.sessionId == session.id && ($0.kind == "question" || $0.kind == "needs_you") }
        return card?.questionId == question.id ? card?.suggested : nil
    }

    // MARK: - Keys

    private func key(_ press: KeyPress, rows: [AskRow]) -> KeyPress.Result {
        guard focus == .card, !busy, moving == nil, !closing else { return .ignored }
        guard press.modifiers.isDisjoint(with: [.command, .control, .option]) else { return .ignored }
        switch press.key {
        case .upArrow:
            moveLight(-1, from: lit, rows: rows)
            return .handled
        case .downArrow:
            moveLight(1, from: lit, rows: rows)
            return .handled
        case .leftArrow where question.isForm:
            move(to: (question.step ?? 1) - 1)
            return .handled
        case .rightArrow where question.isForm:
            move(to: (question.step ?? 1) + 1)
            return .handled
        case .return:
            if question.multiple == true {
                submitTicked()
            } else {
                activate(lit, rows: rows)
            }
            return .handled
        case .space where question.multiple == true:
            if case .tick(let option)? = rows[safe: lit] { toggle(option) }
            return .handled
        case .escape where question.closable == true:
            close()
            return .handled
        default:
            break
        }
        if let digit = press.characters.first?.wholeNumberValue, digit >= 1, digit <= rows.count {
            lit = digit - 1
            if case .tick(let option) = rows[digit - 1] {
                toggle(option)
            } else {
                activate(digit - 1, rows: rows)
            }
            return .handled
        }
        return .ignored
    }

    /// Lights the row `step` away, and gives a row you type on the keyboard.
    private func moveLight(_ step: Int, from index: Int, rows: [AskRow]) {
        guard !rows.isEmpty else { return }
        let next = min(max(index + step, 0), rows.count - 1)
        lit = next
        if case .typing = rows[next] {
            focus = .typing(next)
        } else {
            focus = .card
        }
    }

    private func activate(_ index: Int, rows: [AskRow]) {
        guard let row = rows[safe: index] else { return }
        lit = index
        switch row {
        case .choice(let option):
            send(QuestionReply(optionKey: option.key))
        case .tick(let option):
            toggle(option)
        case .typing:
            focus = .typing(index)
        }
    }

    private func toggle(_ option: QuestionOption) {
        if checked.contains(option.key) { checked.remove(option.key) } else { checked.insert(option.key) }
    }

    private func submitTicked() {
        guard !checked.isEmpty else { return }
        // In the order they are listed, not the order ticked.
        send(QuestionReply(optionKeys: question.options.map(\.key).filter(checked.contains)))
    }

    /// Words typed on a row: an answer of the agent's own asking, or the
    /// note going with an option ("No, and tell Claude…"), which goes even
    /// with none.
    private func sendTyped(at index: Int, option: QuestionOption?, needsWords: Bool) {
        let text = (texts[index] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if needsWords, text.isEmpty { return }
        if let option {
            send(QuestionReply(optionKey: option.key, text: text.isEmpty ? nil : text))
        } else if !text.isEmpty {
            send(QuestionReply(text: text))
        }
    }

    private func send(_ reply: QuestionReply) {
        guard !busy else { return }
        busy = true
        Task {
            if await store.answer(session.id, question: question, reply: reply) {
                texts = [:]
            }
            busy = false
        }
    }

    private func move(to step: Int) {
        guard moving == nil, step >= 1, step <= question.lastStep, step != question.step else { return }
        moving = step
        let shown = question.id
        Task {
            let moved = await store.moveQuestion(session.id, question: question, to: step)
            // The next look at the agent shows where it went; if it never
            // does, the choices come back rather than staying greyed.
            try? await Task.sleep(for: .seconds(moved ? 4 : 0))
            if question.id == shown { moving = nil }
        }
    }

    private func close() {
        guard !closing else { return }
        closing = true
        let shown = question.id
        Task {
            let closed = await store.closeQuestion(session.id, question: question)
            try? await Task.sleep(for: .seconds(closed ? 4 : 0))
            if question.id == shown { closing = false }
        }
    }

    // MARK: - Words

    /// "waiting 12m": how long it has been waiting.
    static func waiting(_ since: Date, now: Date = .now) -> String {
        let ago = Relative.short(since, now: now)
        return ago == "now" ? "just asked" : "waiting \(ago)"
    }

    /// The agent's name in a sentence: "Claude", not "Claude Code".
    static func shortName(_ kind: String) -> String {
        switch kind {
        case "claude": "Claude"
        case "cursor", "cursor-cli": "Cursor"
        default: AgentName.of(kind)
        }
    }

    /// A question that only asks to go ahead, which the heading already
    /// does: "Do you want to proceed?", Codex's "Would you like to run the
    /// following command?", OpenCode's "Allow bash?".
    static func saysOnlyProceed(_ prompt: String) -> Bool {
        let words = prompt.lowercased().trimmingCharacters(in: .punctuationCharacters.union(.whitespaces))
        if ["do you want to proceed", "proceed", "allow", "allow this", "allow this action", "continue", "do you want to continue",
            "run this command", "run command",
            "would you like to proceed", "would you like to run the following command",
            "would you like to make the following edits"].contains(words) { return true }
        // "Allow bash", "Allow edit": a word for the kind of thing.
        let parts = words.split(separator: " ")
        return parts.count == 2 && parts[0] == "allow"
    }
}

/// A permission's words, read the way each agent writes them, in the
/// card's order: what it wants, as a sentence; the command it would run;
/// anything else as written (a change, a scope); and its reasons, in plain
/// words. Claude names the kind ("Bash command") over the command and a
/// line saying what it does; Codex puts "$ command" where the question goes
/// and its reason under it; OpenCode titles it "Permission" and lists the
/// scope; Muse's title is the ask and its prompt the reviewer's reason.
struct AskWords: Equatable {
    var heading: String
    var command: String?
    var code: String?
    var notes: [String] = []

    enum Kind { case command, change, web, tool, other }

    static func make(_ question: Question, agent: String) -> AskWords {
        let title = (question.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        var prompt = question.prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let detail = (question.detail ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        var command: String?
        // Codex: the command where the question goes, "$ npm install".
        if prompt.hasPrefix("$ ") {
            command = String(prompt.dropFirst(2)).trimmingCharacters(in: .whitespaces)
            prompt = ""
        }
        let kind = Self.kind(title: title, prompt: question.prompt)
        var codes: [String] = []
        var notes: [String] = []
        for paragraph in detail.components(separatedBy: "\n\n") {
            let text = paragraph.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            let lines = text.components(separatedBy: "\n")
            // "Requested scope:" over what it names.
            if lines.count > 1, let label = lines.first, label.hasSuffix(":"), isProse(label) {
                let named = label.lowercased()
                if kind == .command, command == nil, named.contains("scope") || named.contains("command") {
                    command = lines.dropFirst().joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                } else {
                    codes.append(text)
                }
                continue
            }
            // A sentence: a reason, or the question again.
            if lines.count == 1, isProse(text), !(kind == .command && command == nil) {
                if !AskCard.saysOnlyProceed(text) { notes.append(text) }
                continue
            }
            // Claude: the command, and a line under it saying what it does.
            // Antigravity: a leading "Reason: …" line over the command itself.
            if kind == .command, command == nil {
                if lines.count > 1, let first = lines.first,
                   first.trimmingCharacters(in: .whitespaces).lowercased().hasPrefix("reason:") {
                    notes.append(first.trimmingCharacters(in: .whitespaces))
                    command = lines.dropFirst().joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                } else if lines.count > 1, let last = lines.last, isProse(last), let first = lines.first, !isProse(first) {
                    command = lines.dropLast().joined(separator: "\n")
                    notes.append(last)
                } else {
                    command = text
                }
                continue
            }
            codes.append(text)
        }
        let heading = Self.heading(kind, title: title, prompt: question.prompt, agent: agent)
        // The question's own sentence, when it adds to the heading and to
        // what is shown: "Do you want to make this edit to migrate.sql?".
        if !prompt.isEmpty, prompt != heading, !AskCard.saysOnlyProceed(prompt), !question.promptRepeatsDetail,
           !(command.map { prompt.contains($0) } ?? false) {
            notes.append(prompt)
        }
        return AskWords(heading: heading, command: command, code: codes.isEmpty ? nil : codes.joined(separator: "\n\n"), notes: notes)
    }

    static func kind(title: String, prompt: String) -> Kind {
        let words = (title + " " + prompt).lowercased()
        if prompt.hasPrefix("$ ") || ["command", "bash", "shell", "terminal", "exec"].contains(where: words.contains) { return .command }
        if ["edit", "write", "create file", "patch", "file change", "apply"].contains(where: words.contains) { return .change }
        if ["fetch", "web", "url", "browse"].contains(where: words.contains) { return .web }
        if title.lowercased().contains("tool") { return .tool }
        return .other
    }

    static func heading(_ kind: Kind, title: String, prompt: String, agent: String) -> String {
        switch kind {
        case .command: return "\(agent) wants to run a command"
        case .change:
            let many = prompt.lowercased().contains("edits") || prompt.lowercased().contains("files")
            return many ? "\(agent) wants to change files" : "\(agent) wants to change a file"
        case .web: return "\(agent) wants to open a web page"
        case .tool: return "\(agent) wants to use a tool"
        case .other:
            let lower = title.lowercased()
            if lower.contains("trust"), !prompt.isEmpty { return prompt }
            if title.isEmpty || ["permission", "approval", "confirm", "allow"].contains(lower) {
                return prompt.hasSuffix("?") && !AskCard.saysOnlyProceed(prompt) ? prompt : "\(agent) needs approval"
            }
            return title
        }
    }

    /// Words rather than code: a capital to start, a space, none of a
    /// shell's punctuation. "Install the PDF library"; not "npm i pdf-lib".
    static func isProse(_ line: String) -> Bool {
        let text = line.trimmingCharacters(in: .whitespaces)
        guard let first = text.unicodeScalars.first, CharacterSet.uppercaseLetters.contains(first), text.contains(" ") else { return false }
        return !["|", "&&", ";", "$(", "`", " --", " -", "./", "~/", "=", ">", "<", "\\"].contains(where: text.contains)
    }
}

/// Where the keyboard is in a card: on the card, choosing; or on a row you
/// type on.
enum AskFocus: Hashable {
    case card
    case typing(Int)
}

/// A row of the card: an option to pick, one of several to tick, or a line
/// to type on (for an option that takes a note, or an answer of your own).
/// A line whose words may be left out sends its option alone when empty.
enum AskRow {
    case choice(QuestionOption)
    case tick(QuestionOption)
    case typing(QuestionOption?, placeholder: String, needsWords: Bool)

    /// Agents put the note on different options: Claude, Codex and Cursor on
    /// the one that asks for it ("No, and tell Claude what to do
    /// differently"), which is a line to type on in its place; Antigravity
    /// on its "Yes" and Kiro on its "No", which stay one click, with a line
    /// for the note after the choices.
    static func make(_ question: Question) -> [AskRow] {
        if question.multiple == true {
            return question.options.map { .tick($0) }
        }
        var rows: [AskRow] = []
        var notes: [AskRow] = []
        for option in question.options {
            if option.withText != true {
                rows.append(.choice(option))
            } else if asksForNote(option.label) {
                rows.append(.typing(option, placeholder: typingPrompt(option.label), needsWords: false))
            } else {
                rows.append(.choice(option))
                notes.append(.typing(option, placeholder: notePrompt(option.label), needsWords: true))
            }
        }
        rows += notes
        if question.takesTypedAnswer {
            rows.append(.typing(nil, placeholder: question.options.isEmpty ? "Type your answer…" : "Something else…", needsWords: true))
        }
        return rows
    }

    /// The option's words are about the note: "tell … what to do", "propose
    /// changes", "… instead".
    static func asksForNote(_ label: String) -> Bool {
        let words = label.lowercased()
        return ["tell", "propose", "instead", "differently", "reason", "explain", "why"].contains(where: words.contains)
    }

    /// The line for a note on a plain choice: "Yes, and say what to do next…".
    static func notePrompt(_ label: String) -> String {
        let words = clean(label)
        let lower = words.lowercased()
        if lower.hasPrefix("yes") || lower.hasPrefix("allow") || lower.hasPrefix("approve") {
            return "\(words), with instructions…"
        }
        if lower.hasPrefix("no") || lower.hasPrefix("deny") || lower.hasPrefix("reject") {
            return "\(words), with a reason…"
        }
        return "\(words), with a note…"
    }

    /// The row to light first: the answer already given, back on a form's
    /// question; Agentman's pick; the agent's own; a yes; else the first.
    static func likely(_ question: Question, in rows: [AskRow], suggested: String?) -> Int {
        func index(_ test: (QuestionOption) -> Bool) -> Int? {
            rows.firstIndex {
                switch $0 {
                case .choice(let option), .tick(let option): test(option)
                case .typing: false
                }
            }
        }
        return index { $0.checked == true }
            ?? suggested.flatMap { key in index { $0.key == key } }
            ?? index { recommends($0.label) }
            ?? index {
                let label = $0.label.lowercased()
                return label.hasPrefix("yes") || label.hasPrefix("allow") || label.hasPrefix("approve")
                    || label.hasPrefix("continue") || label.hasPrefix("proceed")
            }
            ?? 0
    }

    /// The agent marks its own pick in the label: "PNG (Recommended)".
    static func recommends(_ label: String) -> Bool {
        label.range(of: "(recommended)", options: .caseInsensitive) != nil
    }

    /// An option's words without the marks meant for a terminal: its pick
    /// and the key that chooses it there.
    static func clean(_ label: String) -> String {
        var text = label
        for mark in ["(Recommended)", "(recommended)", "(esc)", "(Esc)"] {
            text = text.replacingOccurrences(of: mark, with: "")
        }
        return text.trimmingCharacters(in: .whitespaces)
    }

    /// "No, and tell Claude what to do differently…": the option's words,
    /// as the line to write them on.
    static func typingPrompt(_ label: String) -> String {
        let words = clean(label).trimmingCharacters(in: CharacterSet(charactersIn: ".…:"))
        return words + "…"
    }
}

/// The card's quiet colours: in New, warm, as the site's paper; in Classic,
/// the app's greys.
enum AskInk {
    static var well: Color { Look.site ? Color(light: 0xF6F4F1, dark: 0x1A1613) : Palette.fill.opacity(0.7) }
    static var wellEdge: Color { Look.site ? Color(light: 0xECE7E1, dark: 0x2C251F) : Palette.line }
    static var hairline: Color { Look.site ? Color(light: 0xF0ECE7, dark: 0x27211C) : Palette.line }
    static var chip: Color { Look.site ? Color(light: 0xF2F0ED, dark: 0x221D19) : Palette.fill }

    /// Inline markdown with its `code` set a size smaller, on the well's
    /// colour: "don't ask again for `npm install`".
    static func chipped(_ text: String) -> AttributedString {
        var styled = inlineMarkdown(text)
        for run in styled.runs where run.inlinePresentationIntent?.contains(.code) == true {
            styled[run.range].font = Fonts.mono(13)
            styled[run.range].backgroundColor = well
        }
        return styled
    }
}

extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}

/// What a permission is for, as it was written: a command with `$` and the
/// folder it runs in, or a path, a link, a change. Kept whole, scrolling
/// past `tall` points: what is being agreed to is never cut short.
private struct DetailBox: View {
    let text: String
    let command: Bool
    let folder: String
    let tall: CGFloat

    private var oneLine: Bool { !text.contains("\n") }

    var body: some View {
        Group {
            if oneLine {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    if command {
                        Text("$")
                            .font(Fonts.mono(13))
                            .foregroundStyle(Palette.faint)
                    }
                    Text(text)
                        .font(Fonts.mono(13))
                        .foregroundStyle(Palette.text)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if command, !folder.isEmpty {
                        Text("in \(folder)")
                            .font(Fonts.sans(12))
                            .foregroundStyle(Palette.faint)
                            .lineLimit(1)
                            .fixedSize()
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
            } else {
                ClampedScrollLayout(maxHeight: tall) {
                    lines
                        .hidden()
                        .accessibilityHidden(true)
                    ScrollView(.vertical) { lines }
                        .scrollBounceBehavior(.basedOnSize)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AskInk.well, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(AskInk.wellEdge))
        .padding(.trailing, 6)
    }

    private var lines: some View {
        Text(text)
            .font(Fonts.mono(12.5))
            .foregroundStyle(Palette.text)
            .lineSpacing(2)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
    }
}

/// Sizes a scrollable detail block to its content's exact wrapped height up to
/// `maxHeight`, scrolling only when content exceeds `maxHeight`. Unlike
/// `ViewThatFits` with a fixed-height `ScrollView` fallback, `sizeThatFits` is
/// strictly monotonic (`0 <= min <= ideal <= max <= maxHeight`), so enclosing
/// VStacks never miscalculate heights or overlap rows below.
private struct ClampedScrollLayout: Layout {
    let maxHeight: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard subviews.count == 2 else { return .zero }
        let width = proposal.width
        let natural = subviews[0].sizeThatFits(ProposedViewSize(width: width, height: nil))
        let height = min(natural.height, maxHeight)
        return CGSize(width: width ?? natural.width, height: max(0, height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 2 else { return }
        subviews[0].place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: 0))
        subviews[1].place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: bounds.height))
    }
}

/// A row's number, in its little square: orange when the row is lit.
private struct RowNumber: View {
    let number: Int
    let lit: Bool

    var body: some View {
        Text("\(number)")
            .font(Fonts.sans(11.5, lit ? .semibold : .medium))
            .monospacedDigit()
            .foregroundStyle(lit ? Color.white : Palette.muted)
            .frame(width: 20, height: 20)
            .background(lit ? Palette.needsYou : AskInk.chip, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }
}

/// A row's room: in from the card's edges, the card's width.
private struct RowLayout: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(.leading, 18)
            .padding(.trailing, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
    }
}

/// A row's look: lit, the orange edge down its side on a wash of it;
/// under the pointer, a faint fill. Edge to edge: it goes around a row's
/// button, not inside it, where the system rounds a button's fill.
private struct RowFill: ViewModifier {
    let lit: Bool
    let hovered: Bool

    func body(content: Content) -> some View {
        content
            // A rectangle, said so: a colour alone takes the card's rounded
            // shape here.
            .background { Rectangle().fill(lit ? Palette.needsYouWash : hovered ? AskInk.chip.opacity(0.6) : Color.clear) }
            .overlay(alignment: .leading) {
                if lit { Rectangle().fill(Palette.needsYou).frame(width: 3) }
            }
    }
}

/// One option: its number, its words, who suggests it, and ⏎ while lit.
private struct ChoiceRow: View {
    let number: Int
    let option: QuestionOption
    let lit: Bool
    let hovered: Bool
    let suggestedBy: String?
    /// The answer given before, back on a question of a form.
    let chosen: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                RowNumber(number: number, lit: lit)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Text(AskInk.chipped(AskRow.clean(option.label)))
                            .font(Fonts.sans(14.5, lit || hasDescription ? .medium : .regular))
                            .foregroundStyle(Palette.text)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                        if let suggestedBy {
                            Text("\(suggestedBy) suggests")
                                .font(Fonts.sans(11, .medium))
                                .foregroundStyle(Palette.needsYouText)
                                .padding(.horizontal, 7)
                                .frame(height: 19)
                                .background(Palette.needsYou.opacity(0.14), in: Capsule())
                                .fixedSize()
                        }
                    }
                    if let description = option.description, !description.isEmpty {
                        Text(inlineMarkdown(description))
                            .font(Fonts.sans(13))
                            .foregroundStyle(Palette.muted)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 8)
                if chosen {
                    Image(systemName: "checkmark")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(Palette.ok)
                        .help("Your answer")
                }
                if lit {
                    ReturnKey()
                }
            }
            .padding(.vertical, hasDescription ? 10 : 11)
            .frame(minHeight: 44)
            .modifier(RowLayout())
        }
        .buttonStyle(.plain)
        .modifier(RowFill(lit: lit, hovered: hovered))
        .help(AskRow.clean(option.label))
        .accessibilityLabel(AskRow.clean(option.label))
    }

    private var hasDescription: Bool { !(option.description ?? "").isEmpty }
}

/// ⏎, in a small key, on the lit row.
private struct ReturnKey: View {
    var body: some View {
        Image(systemName: "return")
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(Palette.needsYouText)
            .padding(.horizontal, 6)
            .frame(height: 20)
            .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Palette.needsYou.opacity(0.4)))
            .accessibilityHidden(true)
    }
}

/// One of several that may be ticked: a box where a choice has its number.
private struct TickRow: View {
    let option: QuestionOption
    let ticked: Bool
    let lit: Bool
    let hovered: Bool
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(ticked ? Palette.needsYou : Palette.surface)
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .strokeBorder(ticked ? Palette.needsYou : Look.site ? Palette.edge.opacity(0.5) : Palette.faint, lineWidth: 1.5)
                    if ticked {
                        Image(systemName: "checkmark")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.white)
                    }
                }
                .frame(width: 18, height: 18)
                .frame(width: 20)
                VStack(alignment: .leading, spacing: 2) {
                    Text(AskInk.chipped(AskRow.clean(option.label)))
                        .font(Fonts.sans(14.5, lit ? .medium : .regular))
                        .foregroundStyle(Palette.text)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    if let description = option.description, !description.isEmpty {
                        Text(inlineMarkdown(description))
                            .font(Fonts.sans(13))
                            .foregroundStyle(Palette.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 8)
            }
            .padding(.vertical, 11)
            .frame(minHeight: 44)
            .modifier(RowLayout())
        }
        .buttonStyle(.plain)
        .modifier(RowFill(lit: lit, hovered: hovered))
        .accessibilityAddTraits(ticked ? .isSelected : [])
        .help(ticked ? "Deselect \(AskRow.clean(option.label))" : "Select \(AskRow.clean(option.label))")
    }
}

/// A line to type on, in its place among the choices: an answer of your
/// own, or the note an option goes with. Return sends it; ↑ on its first
/// line and ↓ on its last go back to the choices.
private struct TypingRow: View {
    let number: Int
    let placeholder: String
    @Binding var text: String
    let lit: Bool
    let busy: Bool
    var focus: FocusState<AskFocus?>.Binding
    let index: Int
    /// An option's note may be left empty: the option goes on its own.
    let sendsEmpty: Bool
    let move: (Int) -> Void
    let send: () -> Void

    private var empty: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        HStack(spacing: 12) {
            RowNumber(number: number, lit: lit)
            TextField("", text: $text, prompt: Text(placeholder).foregroundStyle(Palette.faint), axis: .vertical)
                .textFieldStyle(.plain)
                .font(Fonts.sans(14.5))
                .foregroundStyle(Palette.text)
                .lineLimit(1...6)
                .focused(focus, equals: .typing(index))
                .onSubmit { if !empty || sendsEmpty { send() } }
                .onKeyPress(.upArrow) {
                    guard empty else { return .ignored }
                    move(-1)
                    return .handled
                }
                .onKeyPress(.downArrow) {
                    guard empty else { return .ignored }
                    move(1)
                    return .handled
                }
                .accessibilityLabel(placeholder)
            Button(action: send) {
                Image(systemName: "arrow.up")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(empty ? Palette.faint : Palette.onInverse)
                    .frame(width: 28, height: 28)
                    .background(empty ? Palette.fill : Palette.inverse, in: Circle())
            }
            .buttonStyle(.plain)
            .disabled((empty && !sendsEmpty) || busy)
            .help(sendsEmpty && empty ? "Select without a note" : "Send")
        }
        .padding(.vertical, 8)
        .frame(minHeight: 46)
        .modifier(RowLayout())
        .modifier(RowFill(lit: lit, hovered: false))
        .onTapGesture { focus.wrappedValue = .typing(index) }
    }
}
