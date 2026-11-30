import SwiftUI

/// What is left of each agent's plan, as T3 Code's Limits tab shows it: for
/// each agent, a card per window with the share left, a bar of it in the
/// agent's colour, a mark where spending evenly would have it, and when it
/// resets. The numbers are each agent's own: Claude Code's /usage, Codex's
/// /status, Antigravity's /usage (a session and a week for each group of its
/// models).
struct LimitsPage: View {
    let limits: Limits
    /// Now, for how far through each window the plan is; fixed in pictures.
    var now: Date?

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            let now = now ?? context.date
            VStack(alignment: .leading, spacing: 30) {
                Text("What's left of each plan before it pauses. The dark line on each bar is where you'd be if you spread your use evenly, so a bar shorter than its line is running out early.")
                    .font(Fonts.sans(12.5))
                    .foregroundStyle(Palette.muted)
                    .fixedSize(horizontal: false, vertical: true)
                ForEach(limits.agents, id: \.kind) { agent in
                    LimitsSection(agent: agent, now: now)
                }
                Text(LimitsFormat.footnote)
                    .font(TextStyle.caption)
                    .foregroundStyle(Palette.faint)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// Nothing to show: no agent here has plan limits to read.
struct NoLimits: View {
    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: "gauge.with.dots.needle.33percent")
                .font(.system(size: 26))
                .foregroundStyle(Palette.faint)
            Text("No plan limits to show")
                .font(TextStyle.title)
                .foregroundStyle(Palette.text)
            Text(LimitsFormat.footnote)
                .font(TextStyle.caption)
                .foregroundStyle(Palette.muted)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// One agent: its name and plan, when the numbers were read, and a card for
/// each window, the five hours first.
private struct LimitsSection: View {
    let agent: Limits.Agent
    let now: Date

    private var windows: [Limits.Window] { LimitsFormat.ordered(agent.windows ?? []) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                AgentMark(kind: agent.kind, size: 16)
                Text(AgentName.of(agent.kind))
                    .font(Fonts.heading(14))
                    .foregroundStyle(Palette.text)
                if let plan = agent.plan, !plan.isEmpty {
                    Text(plan)
                        .font(Fonts.sans(11, .medium))
                        .foregroundStyle(Palette.textSecondary)
                        .padding(.horizontal, 7)
                        .frame(height: 18)
                        .background(Look.site ? Palette.cream : Palette.fill, in: Capsule())
                        .overlay(Capsule().strokeBorder(Look.site ? Palette.edge : .clear, lineWidth: 1))
                }
                Spacer(minLength: 12)
                Text(LimitsFormat.checked(agent, now: now))
                    .font(TextStyle.caption)
                    .foregroundStyle(Palette.muted)
                    .help(agent.lastTurn == true ? LimitsFormat.lastTurnHelp : "")
            }
            if let problem = agent.problem, !problem.isEmpty {
                Text(problem)
                    .font(TextStyle.caption)
                    .foregroundStyle(Palette.muted)
            }
            // One card for the agent, a row a window.
            VStack(spacing: 0) {
                ForEach(Array(windows.enumerated()), id: \.element.id) { index, window in
                    if index > 0 { Rectangle().fill(AskInk.hairline).frame(height: 1) }
                    LimitCard(window: window, color: Palette.agent(agent.kind), now: now)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .edged(10, fill: .clear, depth: 3)
        }
    }
}

/// One window: what is left, big, beside a bar of it.
private struct LimitCard: View {
    let window: Limits.Window
    let color: Color
    let now: Date

    var body: some View {
        let left = LimitsFormat.left(window)
        let pace = LimitsFormat.pace(window, now: now)
        HStack(alignment: .center, spacing: 28) {
            VStack(alignment: .leading, spacing: 2) {
                // Antigravity's labels name a group of models too: "Weekly ·
                // Gemini 4 Argon" is set a little smaller rather than cut short.
                Text(window.label)
                    .font(Fonts.sans(13, .medium))
                    .foregroundStyle(Palette.textSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .help(window.label)
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("\(left)%")
                        .font(Fonts.display(28))
                        .monospacedDigit()
                        .foregroundStyle(left == 0 ? Palette.errorText : pace == .ahead ? Palette.needsYouText : Palette.text)
                    Text("left")
                        .font(Fonts.sans(12.5))
                        .foregroundStyle(Palette.muted)
                }
            }
            .frame(width: 150, alignment: .leading)
            VStack(alignment: .leading, spacing: 8) {
                LimitBar(left: left, even: LimitsFormat.evenLeft(window, now: now), color: color)
                    .frame(height: 22)
                HStack(spacing: 6) {
                    if let resets = LimitsFormat.resets(window, now: now) {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 10, weight: .medium))
                        Text(resets)
                    } else {
                        // Extra usage says no reset; an unused window starts
                        // its clock at the next use.
                        Text(left == 100 ? "Not used yet" : " ")
                    }
                    Spacer(minLength: 10)
                    if let pace {
                        Text(pace.title)
                            .foregroundStyle(pace == .ahead ? Palette.needsYouText : Palette.muted)
                            .help(pace.help)
                    }
                }
                .font(Fonts.sans(12))
                .monospacedDigit()
                .foregroundStyle(Palette.muted)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 15)
        // Running out early: a warm wash on its row.
        .background(pace == .ahead ? Palette.needsYouWash : Palette.surface)
        .accessibilityElement(children: .combine)
    }
}

/// The share left as a bar in the agent's colour, over a track, with a mark
/// where spending evenly through the window would have it.
private struct LimitBar: View {
    let left: Int
    let even: Int?
    let color: Color

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Palette.fill)
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(color.opacity(0.42))
                    .frame(width: width * CGFloat(left) / 100)
                if let even {
                    Capsule()
                        .fill(Palette.text)
                        .frame(width: 2, height: geometry.size.height - 4)
                        .offset(x: min(max(width * CGFloat(even) / 100 - 1, 1), width - 3))
                        .help("Where spending evenly through the window would leave it: \(even)% left")
                }
            }
        }
    }
}

/// How the Limits tab reads a window: what is left, whether the plan is being
/// spent faster than the window passes, and when it resets.
enum LimitsFormat {
    static let footnote = "Read from Claude Code, Codex and Antigravity on this Mac, as their own /usage and /status show. Other agents don't report plan limits."
    static let lastTurnHelp = "Codex's shared daemon isn't running, so these are the numbers Codex wrote down with its last reply."

    enum Pace: Equatable {
        case ahead, on, under

        var title: String {
            switch self {
            case .ahead: "Ahead of pace"
            case .on: "On pace"
            case .under: "Under pace"
            }
        }

        var help: String {
            switch self {
            case .ahead: "Spending faster than the window passes"
            case .on: "Spending about as fast as the window passes"
            case .under: "Headroom left for the rest of the window"
            }
        }
    }

    /// The five hours, then the weeks, then the months, as the daemon sent
    /// them within each.
    static func ordered(_ windows: [Limits.Window]) -> [Limits.Window] {
        let rank = ["session": 0, "weekly": 1, "monthly": 2]
        return windows.enumerated().sorted {
            (rank[$0.element.kind] ?? 3, $0.offset) < (rank[$1.element.kind] ?? 3, $1.offset)
        }.map(\.element)
    }

    /// The share left, a whole percent.
    static func left(_ window: Limits.Window) -> Int {
        Int((100 - min(max(window.used, 0), 100)).rounded())
    }

    /// How far through its window the plan is, 0 to 1, when the window says
    /// how long it is and when it resets.
    static func elapsed(_ window: Limits.Window, now: Date) -> Double? {
        guard let resets = window.resets, let minutes = window.minutes, minutes > 0 else { return nil }
        let length = Double(minutes) * 60
        return min(max((length - resets.timeIntervalSince(now)) / length, 0), 1)
    }

    /// What would be left by now, spending evenly through the window.
    static func evenLeft(_ window: Limits.Window, now: Date) -> Int? {
        elapsed(window, now: now).map { Int(((1 - $0) * 100).rounded()) }
    }

    /// Ahead when more than five points more is used than the window has
    /// passed, under when five fewer: T3's rule.
    static func pace(_ window: Limits.Window, now: Date) -> Pace? {
        guard let elapsed = elapsed(window, now: now) else { return nil }
        let over = window.used - elapsed * 100
        return over > 5 ? .ahead : over < -5 ? .under : .on
    }

    /// "Resets in 3h 12m", "Resets in 4d 2h", and when it is past or all
    /// but, "Resets now".
    static func resets(_ window: Limits.Window, now: Date) -> String? {
        guard let resets = window.resets else { return nil }
        let seconds = resets.timeIntervalSince(now)
        if seconds < 60 { return "Resets now" }
        return "Resets in " + span(seconds)
    }

    /// 4d 2h, 3h 12m, 12m.
    static func span(_ seconds: TimeInterval) -> String {
        let minutes = Int(seconds / 60)
        let days = minutes / 1440, hours = minutes % 1440 / 60, rest = minutes % 60
        if days > 0 { return "\(days)d \(hours)h" }
        if hours > 0 { return "\(hours)h \(rest)m" }
        return "\(rest)m"
    }

    /// When the numbers were read: "Checked just now", "Checked 3m ago", or
    /// for Codex's records, "As of its last reply, 25m ago".
    static func checked(_ agent: Limits.Agent, now: Date) -> String {
        let ago = now.timeIntervalSince(agent.checked)
        let when = ago < 60 ? "just now" : span(ago) + " ago"
        return agent.lastTurn == true ? "As of its last reply, " + when : "Checked " + when
    }
}

extension LimitsFormat {
    /// The plan running out soonest ahead of its pace, said in a line: "Claude
    /// Code's weekly limit has 14% left and resets in 2d 4h. You're using it
    /// faster than the week passes."; nil while none is.
    static func warning(_ limits: Limits, now: Date) -> String? {
        var worst: (agent: Limits.Agent, window: Limits.Window, left: Int)?
        for agent in limits.agents {
            for window in agent.windows ?? [] where pace(window, now: now) == .ahead {
                let remaining = left(window)
                if worst == nil || remaining < worst!.left { worst = (agent, window, remaining) }
            }
        }
        guard let worst else { return nil }
        let name = worst.window.label.lowercased()
        let period = name.hasPrefix("weekly") ? "the week passes" : name.hasPrefix("session") ? "the session passes" : "its window passes"
        let resets = Self.resets(worst.window, now: now).map { " and " + $0.prefix(1).lowercased() + $0.dropFirst() } ?? ""
        return "\(AgentName.of(worst.agent.kind))'s \(name) limit has \(worst.left)% left\(resets). You're using it faster than \(period)."
    }
}

/// Over the spending: a plan running out early, and the way to its limits.
struct LimitWarning: View {
    let text: String
    let open: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: "exclamationmark.triangle").font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.needsYouText)
            Text(text).font(Fonts.sans(13)).foregroundStyle(Palette.text).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 10)
            Button("See limits →", action: open)
                .buttonStyle(.plain)
                .font(Fonts.sans(13, .medium))
                .foregroundStyle(Palette.needsYouText)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(Palette.needsYouWash, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Palette.needsYouEdge))
    }
}
