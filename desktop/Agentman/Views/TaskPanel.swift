import AppKit
import SwiftUI

/// A task's panel, at the window's edge under the task bar: Review (what it
/// did, the checks, the files it changed and its documents, then committing
/// or asking for changes), Files, and History. A file opens its changes in
/// the panel, wider, with a way back. One panel in place of the workspace
/// card and the diff panel beside it.
struct TaskPanel: View {
    @Environment(AgentsStore.self) private var store
    @Environment(\.openWindow) private var openWindow
    let session: Session
    let work: TaskWork
    /// The tab, as kept: the diff's is Review's.
    @Binding var tab: RightPanelTab
    @Binding var maximised: Bool
    /// A file's changes or a document, open over the tab.
    @Binding var route: WorkspaceRoute?
    let commit: (CommitSheet.Then) -> Void
    let askForChanges: () -> Void
    var attachToComposer: (Attachment?, ReplyQuote?) -> Void = { _, _ in }
    var initialAsk: (path: String, start: Int, end: Int, draft: String)? = nil
    let close: () -> Void
    @State private var pushing = false
    @State private var scope: DiffScope = .uncommitted
    @State private var reviewMode: ReviewTabMode = .guide
    @State private var rawSplit = false
    @State private var diffCache = GuidedDiffCache()
    @State private var expandedScrollPath: String?
    @State private var panelWidth: CGFloat = 0

    /// Panel width at or above which Review automatically uses the full two-column
    /// expanded layout without needing the maximize toggle.
    static let wideReviewThreshold: CGFloat = 820

    init(
        session: Session,
        work: TaskWork,
        tab: Binding<RightPanelTab>,
        maximised: Binding<Bool>,
        route: Binding<WorkspaceRoute?>,
        commit: @escaping (CommitSheet.Then) -> Void,
        askForChanges: @escaping () -> Void,
        attachToComposer: @escaping (Attachment?, ReplyQuote?) -> Void = { _, _ in },
        initialReviewMode: ReviewTabMode = .guide,
        seededCache: GuidedDiffCache? = nil,
        initialAsk: (path: String, start: Int, end: Int, draft: String)? = nil,
        close: @escaping () -> Void
    ) {
        self.session = session
        self.work = work
        self._tab = tab
        self._maximised = maximised
        self._route = route
        self.commit = commit
        self.askForChanges = askForChanges
        self.attachToComposer = attachToComposer
        self.initialAsk = initialAsk
        self.close = close
        self._reviewMode = State(initialValue: initialReviewMode)
        self._diffCache = State(initialValue: seededCache ?? GuidedDiffCache())
    }

    enum Shown: Hashable { case review, files, history, preview, terminal, sideChat }

    private var shown: Shown {
        switch tab {
        case .files: .files
        case .history: .history
        case .preview: .preview
        case .terminal: .terminal
        case .sideChat: .sideChat
        case .diff: .review
        }
    }

    private var shownChanges: [WorkspaceChange] { work.changes(for: scope) }
    private var shownHidden: Int { work.hiddenCount(for: scope) }

    private var branchScopeLabel: String {
        if let base = work.branchBase ?? work.git?.defaultBranch, !base.isEmpty {
            return "Branch vs \(base)"
        }
        return "Branch"
    }

    private var isWideReview: Bool {
        maximised || panelWidth >= Self.wideReviewThreshold
    }

    /// Wide enough (or maximized) in Review renders the Paired Chapters Guided Review
    /// (or grouped Raw Diff tab) across the panel — only once the agent is done.
    private var expandedGuidedReview: Bool {
        guard isWideReview, shown == .review, session.state != .busy, !shownChanges.isEmpty else { return false }
        switch route {
        case nil, .diff?: return true
        default: return false
        }
    }

    /// Docked drill-in into a file diff from Guided Review (only once the agent is done).
    private var dockedDiffPath: String? {
        guard !isWideReview, session.state != .busy, case .diff(let path)? = route else { return nil }
        return path
    }

    private var activeRouteDiffPath: String? {
        if case .diff(let path)? = route { return path }
        return nil
    }

    var body: some View {
        VStack(spacing: 0) {
            if expandedGuidedReview {
                tabs
                Rectangle().fill(GuideInk.hairline).frame(height: 1)
                GuidedReviewExpandedView(
                    session: session,
                    work: work,
                    scope: scope,
                    changes: shownChanges,
                    hiddenSecrets: shownHidden,
                    mode: $reviewMode,
                    rawSplit: $rawSplit,
                    cache: diffCache,
                    askForChanges: askForChanges,
                    sendNotes: sendReviewNotes,
                    askNow: sendInlineAsk,
                    onScopeChange: { next in
                        guard scope != next else { return }
                        scope = next
                        if case .diff = route { route = nil }
                    },
                    panelWidth: panelWidth,
                    initialAsk: initialAsk,
                    initialScrollPath: expandedScrollPath ?? activeRouteDiffPath
                )
            } else if let path = dockedDiffPath {
                GuidedDockedDrillInView(
                    session: session,
                    path: path,
                    scope: scope,
                    changes: shownChanges,
                    work: work,
                    cache: diffCache,
                    onBack: { route = nil },
                    onSelectFile: { route = .diff($0) },
                    onQuote: { quote in attachToComposer(nil, quote) },
                    onAskNow: sendInlineAsk,
                    onExpand: {
                        expandedScrollPath = path
                        maximised = true
                    }
                )
            } else if let route {
                routeHeader(route)
                Rectangle().fill(AskInk.hairline).frame(height: 1)
                routeView(route)
            } else {
                tabs
                Rectangle().fill(GuideInk.hairline).frame(height: 1)
                switch shown {
                case .review: review
                case .files:
                    FilesPanel(folder: session.cwd).equatable().id(session.cwd)
                case .history: history
                case .preview:
                    PreviewBrowserView(session: session, attachToComposer: attachToComposer)
                        .id(session.id)
                case .terminal:
                    FolderTerminal(folder: session.cwd, move: .toBottom, topLine: false) {
                        tab = .diff
                        close()
                    }
                    .equatable()
                    .id(session.cwd)
                case .sideChat:
                    SideChatPanel(parent: session) { quote in
                        attachToComposer(nil, quote)
                    }
                    .id(session.id)
                }
            }
        }
        .background(expandedGuidedReview ? GuideInk.canvas : GuideInk.strip)
        .overlay(alignment: .leading) { Rectangle().fill(GuideInk.hairline).frame(width: 1) }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
            if abs(width - panelWidth) > 1 {
                panelWidth = width
            }
        }
        .alert("Push \(work.state?.branch ?? "the branch")?", isPresented: $pushing) {
            Button("Push") { work.run([.push], store: store, session: session.id) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(pushMessage)
        }
        .background(
            BranchScopeWatcher(sessionID: session.id, cwd: session.cwd, state: session.state, active: scope == .branch, work: work)
        )
        .task(id: GuideTaskKey(
            sessionID: session.id,
            scope: scope,
            busy: session.state == .busy,
            onReview: shown == .review,
            signature: work.changeSignature(for: scope),
            reread: work.reread
        )) {
            diffCache.resetIfNeeded(tag: "\(session.id)\0\(scope.rawValue)\0\(work.reread)")
            guard shown == .review, !shownChanges.isEmpty, session.state != .busy else {
                work.cancelGuideLoading()
                return
            }
            // Brief settle delay after a turn completes so momentary state flickers
            // between tool calls never trigger a guide write while working.
            if work.guide == nil || work.guideScope != scope || work.guideSignature != work.changeSignature(for: scope) {
                try? await Task.sleep(for: .milliseconds(450))
                guard !Task.isCancelled, session.state != .busy else {
                    work.cancelGuideLoading()
                    return
                }
            }
            await work.readGuide(store, session: session.id, scope: scope)
        }
        .onChange(of: tab) { _, now in
            if now != .diff { route = nil }
        }
    }

    private func sendReviewNotes(_ notes: [QueuedReviewNote]) {
        let prompt = QueuedReviewNote.composePrompt(notes)
        guard !prompt.isEmpty else { return }
        if maximised { maximised = false }
        Task { _ = await store.send(prompt, to: session.id) }
    }

    private func sendInlineAsk(_ prompt: String) {
        guard !prompt.isEmpty else { return }
        if maximised { maximised = false }
        Task { _ = await store.send(prompt, to: session.id) }
    }

    private var pushMessage: String {
        guard let state = work.state, let branch = state.branch else { return "" }
        let commits = "\(state.ahead) commit\(state.ahead == 1 ? "" : "s")"
        return "Push \(commits) to \(state.upstream ?? "\(state.remote ?? "origin")/\(branch)")."
    }

    // MARK: - Tabs

    private var tabs: some View {
        let hasServers = !(session.servers ?? []).isEmpty
        return HStack(alignment: .bottom, spacing: 8) {
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .bottom, spacing: expandedGuidedReview ? 22 : 18) {
                        tabButton("Review", .diff, mark: !work.changes.isEmpty && session.state != .busy, badgeCount: work.reviewNotes.count)
                        tabButton("Files", .files)
                        tabButton("History", .history)
                        tabButton("Preview", .preview, mark: hasServers)
                        tabButton("Terminal", .terminal)
                        SideTabButton(sessionID: session.id, selected: tab == .sideChat) {
                            tab = .sideChat
                        }
                        .id(RightPanelTab.sideChat)
                    }
                    .padding(.leading, expandedGuidedReview ? 32 : 24)
                    .padding(.trailing, 4)
                }
                .onChange(of: tab, initial: true) { _, active in
                    proxy.scrollTo(active)
                }
            }
            if expandedGuidedReview {
                let formattingHiddenTotal = max(work.guide?.formattingHidden ?? 0, diffCache.totalFormattingHidden)
                let watchOutCount = work.guide?.watchOuts.count ?? 0
                let commentFilterCount = work.reviewNotes.count + watchOutCount
                HStack(spacing: 8) {
                    if reviewMode == .guide {
                        FormattingHiddenToggle(
                            work: work,
                            formattingCount: formattingHiddenTotal,
                            showCount: false
                        ) {
                            diffCache.clearRawOverrides()
                        }
                        LineCountBreakdownMenu(changes: shownChanges, work: work)
                    } else {
                        DiffCommentFilterToggle(
                            commentsOnly: Bindable(work).diffCommentsOnly,
                            commentCount: commentFilterCount
                        )
                        FormattingHiddenToggle(
                            work: work,
                            formattingCount: formattingHiddenTotal,
                            showCount: true
                        ) {
                            diffCache.clearRawOverrides()
                        }
                        HStack(spacing: 0) {
                            inlineSplitPill("Inline", split: false)
                            inlineSplitPill("Split", split: true)
                        }
                        .padding(2)
                        .background(GuideInk.segmentTrack, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    }
                    ReviewModeToggle(mode: $reviewMode)
                }
                .padding(.bottom, 8)
            }
            ChromeButton(symbol: maximised ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                         help: maximised ? "Restore panel" : "Maximize panel", active: maximised) {
                maximised.toggle()
            }
            .padding(.bottom, 8)
            .padding(.trailing, 16)
        }
        .frame(height: 44, alignment: .bottom)
        .background(GuideInk.strip)
    }

    private func inlineSplitPill(_ title: String, split: Bool) -> some View {
        let active = rawSplit == split
        return Button { rawSplit = split } label: {
            Text(title)
                .font(Fonts.sans(11.5, active ? .semibold : .regular))
                .foregroundStyle(active ? GuideInk.ink : GuideInk.muted)
                .padding(.horizontal, 8)
                .frame(height: 22)
                .background(active ? GuideInk.canvas : .clear, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func tabButton(_ title: String, _ tab: RightPanelTab, mark: Bool = false, badgeCount: Int = 0) -> some View {
        let selected = self.tab == tab
        return Button {
            if tab == .terminal {
                RightPanel.startTerminal(in: session.cwd)
                RightPanel.dockTerminal(.side)
            } else {
                self.tab = tab
            }
        } label: {
            HStack(spacing: 6) {
                Text(title)
                    .font(Fonts.sans(13.5, selected ? .semibold : .regular))
                    .foregroundStyle(selected ? GuideInk.ink : GuideInk.muted)
                if badgeCount > 0 {
                    Text("\(badgeCount)")
                        .font(Fonts.sans(10.5, .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 5)
                        .frame(minWidth: 17, minHeight: 17)
                        .background(GuideInk.orange, in: Capsule())
                } else if mark {
                    Circle().fill(tab == .diff ? GuideInk.green : GuideInk.muted).frame(width: 6, height: 6)
                }
            }
            .padding(.bottom, 10)
            .overlay(alignment: .bottom) {
                if selected { Rectangle().fill(GuideInk.ink).frame(height: 2) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .id(tab)
    }

    // MARK: - Review

    @ViewBuilder private var review: some View {
        let changes = shownChanges
        if session.state != .busy, !changes.isEmpty {
            GuidedReviewDockedView(
                session: session,
                work: work,
                scope: scope,
                changes: changes,
                hiddenSecrets: shownHidden,
                mode: $reviewMode,
                onOpenFile: { path, link in
                    if let link { work.activeLink = link }
                    route = .diff(path)
                },
                onOpenArtifact: { route = $0 },
                onExpand: { maximised = true },
                onScopeChange: { next in
                    guard scope != next else { return }
                    scope = next
                    if case .diff = route { route = nil }
                },
                askForChanges: askForChanges,
                sendNotes: sendReviewNotes
            )
        } else {
            VStack(spacing: 0) {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        if session.state != .busy, work.canShowBranch || scope == .branch {
                            scopePicker
                        }
                        reviewTop(changes)
                        if session.state == .busy, !changes.isEmpty {
                            ChangedFiles(changes: changes, hidden: shownHidden) { path in
                                route = .diff(path)
                            }
                        }
                        if session.state != .busy, scope == .uncommitted {
                            VerificationSlot(sessionID: session.id)
                        }
                        if (session.artifacts ?? 0) > 0 {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("Documents").font(Fonts.sans(13, .semibold)).foregroundStyle(Palette.text)
                                ArtifactList(session: session) { route = $0 }
                                    .frame(maxHeight: 240)
                            }
                            .padding(.top, 4)
                        }
                        if let outcome = work.outcome {
                            OutcomeLine(outcome: outcome) { work.outcome = nil }
                        }
                    }
                    .padding(20)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                if session.state != .busy, let state = work.state, GitAction.canPush(state) || GitAction.canCreatePR(state) {
                    ship(state)
                }
            }
        }
    }

    private var scopePicker: some View {
        HStack(spacing: 4) {
            scopeButton("Uncommitted", target: .uncommitted, count: work.changes.count)
            scopeButton(branchScopeLabel, target: .branch, count: work.branchLoaded ? work.branchChanges.count : nil)
        }
        .padding(3)
        .background(AskInk.chip, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func scopeButton(_ title: String, target: DiffScope, count: Int?) -> some View {
        let active = scope == target
        return Button {
            guard scope != target else { return }
            scope = target
            if case .diff = route { route = nil }
        } label: {
            HStack(spacing: 5) {
                Text(title).lineLimit(1)
                if let count, count > 0 {
                    Text("\(count)")
                        .font(Fonts.mono(11))
                        .foregroundStyle(active ? Palette.textSecondary : Palette.faint)
                }
            }
            .font(Fonts.sans(12, active ? .semibold : .regular))
            .foregroundStyle(active ? Palette.text : Palette.muted)
            .padding(.horizontal, 9)
            .frame(height: 24)
            .background(active ? Palette.surface : .clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder private func reviewTop(_ changes: [WorkspaceChange]) -> some View {
        if session.state == .busy {
            HStack(spacing: 9) {
                Loader(size: 11)
                Text("Working").font(Fonts.sans(14.5, .semibold)).foregroundStyle(Palette.text)
                Spacer()
            }
            Text("Review will appear once the agent finishes.")
                .font(Fonts.sans(13))
                .foregroundStyle(Palette.muted)
                .fixedSize(horizontal: false, vertical: true)
        } else if scope == .branch {
            if !work.branchLoaded {
                Loader(size: 11)
            } else if !changes.isEmpty {
                Text(branchScopeLabel).eyebrow(Palette.muted, classic: Fonts.sans(13, .medium))
            } else {
                Text("No branch changes")
                    .font(Fonts.sans(14.5, .semibold))
                    .foregroundStyle(Palette.text)
                Text("This branch has no differences from \(work.branchBase ?? work.git?.defaultBranch ?? "its base branch").")
                    .font(Fonts.sans(13.5))
                    .foregroundStyle(Palette.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } else if !changes.isEmpty {
            Text("Ready to review").eyebrow(Palette.muted, classic: Fonts.sans(13, .medium))
            ReviewBriefBlock(sessionID: session.id)
        } else if work.loaded {
            Text(work.git == nil ? "Not in a git repository" : "Nothing changed")
                .font(Fonts.sans(14.5, .semibold))
                .foregroundStyle(Palette.text)
            Text(work.git == nil ? "Git changes will appear here for Git repositories."
                 : "No uncommitted changes in \(ProjectGroups.project(of: session.cwd).name).")
                .font(Fonts.sans(13.5))
                .foregroundStyle(Palette.muted)
                .fixedSize(horizontal: false, vertical: true)
            if work.canShowBranch, (work.git?.aheadOfDefault ?? 0) > 0 {
                Button("View \(branchScopeLabel.lowercased())") { scope = .branch }
                    .buttonStyle(.brandSecondary)
                    .controlSize(.small)
            }
        } else {
            Loader(size: 11)
        }
    }

    /// Agentman's first sentence about it; without one, the files say how
    /// much changed.
    nonisolated static func headline(brief: Brief?) -> String? {
        guard let summary = brief?.summary.trimmingCharacters(in: .whitespacesAndNewlines), !summary.isEmpty else { return nil }
        if let end = summary.range(of: ". ") { return String(summary[..<end.lowerBound]) + "." }
        return summary
    }

    /// Committed, not shipped: push, or open a pull request.
    private func ship(_ state: GitState) -> some View {
        HStack(spacing: 10) {
            Text(state.ahead == 1 ? "1 commit not pushed" : state.ahead > 0 ? "\(state.ahead) commits not pushed" : "Ready for a pull request")
                .font(Fonts.sans(13))
                .foregroundStyle(Palette.muted)
            Spacer()
            if GitAction.canPush(state) {
                Button("Push") { pushing = true }.buttonStyle(.brand)
            } else if GitAction.canCreatePR(state) {
                Button("Create a pull request") { work.run([.createPR], store: store, session: session.id) }.buttonStyle(.brand)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
        .background(Palette.surface)
        .overlay(alignment: .top) { Rectangle().fill(AskInk.hairline).frame(height: 1) }
    }

    // MARK: - History

    private var history: some View {
        TaskHistory(session: session, work: work) { pushing = true }
            .id("\(session.id)\0\(session.cwd)")
    }

    // MARK: - A file, a document

    private func routeHeader(_ route: WorkspaceRoute, back: Bool = true) -> some View {
        let paths = shownChanges.map(\.path)
        return HStack(spacing: 10) {
            if back {
            Button { self.route = nil } label: {
                HStack(spacing: 4) {
                    Image(systemName: "chevron.left").font(.system(size: 11, weight: .semibold))
                    Text("Review").font(Fonts.sans(13))
                }
                .foregroundStyle(Palette.muted)
                .padding(.horizontal, 6)
                .frame(height: 26)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .keyboardShortcut("[", modifiers: .command)
            .help("Back to Review (⌘[)")
            }
            switch route {
            case .diff(let path):
                let change = shownChanges.first { $0.path == path }
                Text((path as NSString).lastPathComponent)
                    .font(Fonts.mono(13, .medium))
                    .foregroundStyle(Palette.text)
                    .lineLimit(1)
                    .help(path)
                if let change {
                    Text("+\(change.added ?? 0)").font(Fonts.mono(12)).foregroundStyle(Palette.ok)
                    Text("−\(change.removed ?? 0)").font(Fonts.mono(12)).foregroundStyle(Palette.errorText)
                }
                Spacer(minLength: 8)
                if let index = paths.firstIndex(of: path) {
                    Text("\(index + 1) of \(paths.count)").font(Fonts.sans(12.5)).foregroundStyle(Palette.muted)
                        .background {
                            // ⌥↑ and ⌥↓: the file before and after.
                            Group {
                                Button("") { if index > 0 { self.route = .diff(paths[index - 1]) } }
                                    .keyboardShortcut(.upArrow, modifiers: .option)
                                Button("") { if index + 1 < paths.count { self.route = .diff(paths[index + 1]) } }
                                    .keyboardShortcut(.downArrow, modifiers: .option)
                            }
                            .opacity(0)
                            .accessibilityHidden(true)
                        }
                }
                Button("Open in editor") { EditorOpener.open(folder: session.cwd, file: path, with: openWindow) }
                    .buttonStyle(.brandSecondary)
                    .controlSize(.small)
            default:
                Text(route.title).font(Fonts.sans(13, .medium)).foregroundStyle(Palette.text).lineLimit(1)
                Spacer()
            }
        }
        .padding(.leading, back ? 12 : 18)
        .padding(.trailing, 12)
        .frame(height: 44)
    }

    /// A file's changes, and the next file under them. Beside the review,
    /// the last file has nowhere further to go.
    private func diffBody(_ path: String, beside: Bool = false) -> some View {
        let paths = shownChanges.map(\.path)
        let next = paths.firstIndex(of: path).flatMap { $0 + 1 < paths.count ? paths[$0 + 1] : nil }
        return VStack(spacing: 0) {
            FoldedDiff(session: session, path: path, scope: scope)
                .equatable()
                .id("\(session.cwd)\0\(scope.rawValue)\0\(path)")
            Rectangle().fill(AskInk.hairline).frame(height: 1)
            NextFileBar(next: next, count: paths.count, beside: beside) { self.route = next.map { .diff($0) } }
        }
    }

    @ViewBuilder private func routeView(_ route: WorkspaceRoute) -> some View {
        switch route {
        case .diff(let path):
            diffBody(path)
        case .file(let path):
            FileLoader(session: session, path: path)
        case .folder:
            FilesPanel(folder: session.cwd).equatable().id(session.cwd)
        case .artifact(let artifact):
            ArtifactView(session: session, artifact: artifact)
        }
    }
}

private struct GuideTaskKey: Equatable {
    let sessionID: String
    let scope: DiffScope
    let busy: Bool
    let onReview: Bool
    let signature: String
    let reread: Int
}

/// Keeps `store.sessions` / `store.pastSessions` observation out of TaskPanel's
/// body so background agent ticks never redraw Guided Review or diff views.
private struct SideTabButton: View {
    @Environment(AgentsStore.self) private var store
    let sessionID: String
    let selected: Bool
    let select: () -> Void

    var body: some View {
        let sides = store.sideChats(for: sessionID)
        let mark = sides.contains { $0.state == .busy } || store.startingSideChat[sessionID] != nil
        Button(action: select) {
            HStack(spacing: 6) {
                Text("Side")
                    .font(Fonts.sans(13.5, selected ? .semibold : .regular))
                    .foregroundStyle(selected ? GuideInk.ink : GuideInk.muted)
                if mark {
                    Circle().fill(GuideInk.muted).frame(width: 6, height: 6)
                }
            }
            .padding(.bottom, 10)
            .overlay(alignment: .bottom) {
                if selected { Rectangle().fill(GuideInk.ink).frame(height: 2) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// Refreshes the branch-scoped diff list only while Branch mode is active,
/// debounced while already loaded so busy ticks never redraw TaskPanel.
private struct BranchScopeWatcher: View {
    @Environment(AgentsStore.self) private var store
    let sessionID: String
    let cwd: String
    let state: SessionState
    let active: Bool
    let work: TaskWork

    private struct Key: Equatable {
        let sessionID: String
        let cwd: String
        let state: SessionState
        let activity: Int64?
        let reread: Int
    }

    var body: some View {
        if active {
            Color.clear
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)
                .task(id: Key(sessionID: sessionID, cwd: cwd, state: state, activity: store.activity(sessionID).at, reread: work.reread)) {
                    if work.branchLoaded, work.cwd == cwd {
                        try? await Task.sleep(for: .seconds(1))
                    }
                    guard !Task.isCancelled else { return }
                    await work.readBranch(store, session: sessionID)
                }
        }
    }
}

/// Keeps `store.manager.briefs` observation out of TaskPanel's body so brief
/// updates for other agents never redraw ChangedFiles or FoldedDiff.
private struct ReviewBriefBlock: View {
    @Environment(AgentsStore.self) private var store
    let sessionID: String

    var body: some View {
        let brief = store.manager.briefs[sessionID]
        if let headline = TaskPanel.headline(brief: brief) {
            Text(headline)
                .font(Fonts.heading(18, classic: Fonts.sans(18, .semibold)))
                .foregroundStyle(Palette.text)
                .fixedSize(horizontal: false, vertical: true)
        }
        if let done = brief?.done, !done.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(done.prefix(4).enumerated()), id: \.offset) { _, line in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Circle().fill(Palette.faint).frame(width: 5, height: 5).alignmentGuide(.firstTextBaseline) { $0[.bottom] + 4 }
                        Text(inlineMarkdown(line))
                            .font(Fonts.sans(14))
                            .foregroundStyle(Palette.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }
}

/// Keeps `store.manager.verifications` observation isolated from TaskPanel.
private struct VerificationSlot: View {
    @Environment(AgentsStore.self) private var store
    let sessionID: String

    var body: some View {
        if let check = store.manager.verifications[sessionID] {
            CheckLine(check: check)
        }
    }
}

/// The decision at the foot: holds `@State message` locally so typing never
/// invalidates ChangedFiles or side-by-side FoldedDiff.
private struct CommitDecisionCard: View {
    @Environment(AgentsStore.self) private var store
    let sessionID: String
    let work: TaskWork
    let askForChanges: () -> Void
    @State private var message = ""

    var body: some View {
        let branch = work.state?.branch
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Commit message").font(Fonts.sans(11.5)).foregroundStyle(Palette.faint)
                TextField("", text: $message, prompt: Text("Leave blank to auto-generate").foregroundStyle(Palette.faint), axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(Fonts.sans(13.5))
                    .lineLimit(1...4)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background { RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(AskInk.wellEdge) }
            HStack(spacing: 8) {
                Button {
                    work.run([.commit(paths: work.changes.map(\.path), message: message.trimmingCharacters(in: .whitespacesAndNewlines))],
                             store: store, session: sessionID)
                    message = ""
                } label: {
                    HStack(spacing: 7) {
                        if let running = work.running {
                            ProgressView().controlSize(.small)
                            Text(running)
                        } else {
                            Text(branch.map { "Commit to \($0)" } ?? "Commit")
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.brand)
                .controlSize(.large)
                .disabled(work.running != nil || branch == nil)
                Button("Ask for changes", action: askForChanges)
                    .buttonStyle(.brandSecondary)
                    .controlSize(.large)
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 14)
        .padding(.bottom, 18)
        .background(Palette.surface)
        .overlay(alignment: .top) { Rectangle().fill(AskInk.hairline).frame(height: 1) }
    }
}

/// A file's changes as the panel shows them: the lines changed with a few
/// around them, and between those, how many lines stayed as they were.
/// Parsed and folded once off the main thread per `(session.id, cwd, path, scope)`.
struct FoldedDiff: View, Equatable {
    @Environment(AgentsStore.self) private var store
    let session: Session
    let path: String
    var scope: DiffScope = .uncommitted
    @State private var rows: [DiffRow]?
    @State private var truncated = false
    @State private var error: String?
    @State private var attempt = 0

    nonisolated static func == (lhs: FoldedDiff, rhs: FoldedDiff) -> Bool {
        lhs.session.id == rhs.session.id && lhs.session.cwd == rhs.session.cwd &&
            lhs.path == rhs.path && lhs.scope == rhs.scope
    }

    var body: some View {
        Group {
            if let rows {
                if rows.isEmpty {
                    Text(truncated ? "This diff is too large to show." : "No diff available (binary file or permissions change only).")
                        .font(Fonts.sans(13))
                        .foregroundStyle(Palette.muted)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    DiffView(rows: rows, path: path, truncated: truncated, folds: true).equatable()
                }
            } else if let error {
                VStack(spacing: 8) {
                    Text(error).font(Fonts.sans(12.5)).foregroundStyle(Palette.errorText).multilineTextAlignment(.center)
                    Button("Try again") { attempt += 1 }.buttonStyle(.brandSecondary).controlSize(.small)
                }
                .padding(20)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Loader(size: 11).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: "\(session.id)\0\(session.cwd)\0\(scope.rawValue)\0\(path)\0\(attempt)") {
            rows = nil
            error = nil
            truncated = false
            do {
                let result = try await store.workspace(.fileDiff, session: session.id, path: path, scope: scope)
                guard !Task.isCancelled else { return }
                let raw = result.diff ?? ""
                let parsed = await Task.detached(priority: .userInitiated) {
                    DiffRow.folded(DiffRow.parse(raw))
                }.value
                guard !Task.isCancelled else { return }
                truncated = result.truncated == true
                rows = parsed
            } catch {
                guard !Task.isCancelled else { return }
                self.error = error.localizedDescription
            }
        }
    }
}

/// Under a file's changes: the next file, or the way back.
private struct NextFileBar: View {
    let next: String?
    let count: Int
    /// Beside the review, which stays in view.
    var beside = false
    let go: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: go) {
            HStack(spacing: 10) {
                if let next {
                    Text("Next").font(Fonts.sans(12.5)).foregroundStyle(Palette.muted)
                    Text(next).font(Fonts.mono(12.5, .medium)).foregroundStyle(Palette.text).lineLimit(1).truncationMode(.head)
                } else {
                    Text(count == 1 ? "Only changed file" : "Last of \(count) files").font(Fonts.sans(12.5)).foregroundStyle(Palette.muted)
                    if !beside {
                        Text("Back to Review").font(Fonts.sans(12.5, .medium)).foregroundStyle(Palette.text)
                    }
                }
                Spacer(minLength: 8)
                if count > 1 {
                    Text("⌥↑↓ between files").font(Fonts.sans(11.5)).foregroundStyle(Palette.faint)
                }
            }
            .padding(.horizontal, 16)
            .frame(height: 40)
            .background { Rectangle().fill(hovering ? AskInk.chip.opacity(0.6) : .clear) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .disabled(beside && next == nil)
    }
}

/// History as the board draws it: what isn't pushed yet, with the push,
/// then what's on the remote; a commit opens its changes.
private struct TaskHistory: View {
    @Environment(AgentsStore.self) private var store
    let session: Session
    let work: TaskWork
    let push: () -> Void
    @State private var model = HistoryPanelModel()
    @State private var selected: WorkspaceCommit?

    var body: some View {
        Group {
            if let selected {
                DiffPanel(sessionID: session.id, cwd: session.cwd, state: .idle, activity: nil, commit: selected,
                          back: { self.selected = nil })
                    .equatable()
                    .id("\(session.cwd)\0\(selected.hash)")
            } else {
                list
            }
        }
        .task(id: "\(session.id)\0\(session.cwd)") {
            selected = nil
            await model.reload(store: store, session: session.id, ref: nil)
        }
        .background(TaskHistoryWatcher(sessionID: session.id, cwd: session.cwd, state: session.state, work: work, model: model))
    }

    private var list: some View {
        let ahead = min(work.state?.ahead ?? 0, model.commits.count)
        let unpushed = Array(model.commits.prefix(ahead))
        let rest = Array(model.commits.dropFirst(ahead))
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 10) {
                if model.commits.isEmpty, model.loading {
                    Loader(size: 11).frame(maxWidth: .infinity).padding(.top, 30)
                } else if model.commits.isEmpty, model.problem == nil {
                    Text("No commits here yet.").font(Fonts.sans(13)).foregroundStyle(Palette.muted)
                        .frame(maxWidth: .infinity).padding(.top, 30)
                }
                if !unpushed.isEmpty, let state = work.state {
                    HStack(spacing: 8) {
                        Text("Not pushed yet").font(Fonts.sans(12.5, .semibold)).foregroundStyle(Palette.text)
                        Text(String(state.ahead)).font(Fonts.sans(12.5)).foregroundStyle(Palette.faint)
                        Spacer()
                        if GitAction.canPush(state) {
                            Button(work.running ?? "Push to \(state.remote ?? "origin")", action: push)
                                .buttonStyle(.brand)
                                .controlSize(.small)
                                .disabled(work.running != nil)
                        }
                    }
                    CommitCards(commits: unpushed) { selected = $0 }
                }
                if !rest.isEmpty {
                    Text(Self.heading(work.state))
                        .font(Fonts.sans(12.5, .semibold))
                        .foregroundStyle(Palette.text)
                        .padding(.top, unpushed.isEmpty ? 0 : 8)
                    CommitCards(commits: rest) { selected = $0 }
                }
                if let problem = model.problem {
                    Text(problem).font(Fonts.sans(12.5)).foregroundStyle(Palette.errorText)
                }
                if model.more || model.problem != nil {
                    Button(model.loading ? "Loading…" : model.problem == nil ? "Show earlier" : "Try again") {
                        Task { await model.page(store: store, session: session.id) }
                    }
                    .buttonStyle(.plain)
                    .font(Fonts.sans(12.5))
                    .foregroundStyle(Palette.muted)
                    .disabled(model.loading)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollIndicators(.never)
    }

    /// "On origin/main", or the branch when it isn't on a remote.
    nonisolated static func heading(_ state: GitState?) -> String {
        if let upstream = state?.upstream { return "On \(upstream)" }
        if let branch = state?.branch { return "On \(branch)" }
        return "Commits"
    }
}

private struct TaskHistoryWatcher: View {
    @Environment(AgentsStore.self) private var store
    let sessionID: String
    let cwd: String
    let state: SessionState
    let work: TaskWork
    let model: HistoryPanelModel
    @State private var watching = false

    private struct Watch: Equatable {
        let cwd: String
        let state: SessionState
        let activity: Int64?
        let ahead: Int
    }

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
            .task(id: Watch(cwd: cwd, state: state, activity: store.activity(sessionID).at, ahead: work.state?.ahead ?? 0)) {
                guard watching else { watching = true; return }
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled else { return }
                await model.update(store: store, session: sessionID)
            }
    }
}

/// Commits in a box, a row each: what it says, then its hash, who, when
/// and how many files.
private struct CommitCards: View {
    let commits: [WorkspaceCommit]
    let open: (WorkspaceCommit) -> Void

    var body: some View {
        let now = Date()
        let firstID = commits.first?.id
        let lastID = commits.last?.id
        LazyVStack(spacing: 0) {
            ForEach(commits) { commit in
                let isFirst = commit.id == firstID
                let isLast = commit.id == lastID
                if !isFirst { Rectangle().fill(AskInk.hairline).frame(height: 1) }
                CommitCardRow(
                    commit: commit,
                    subtitle: CommitCardRow.line(commit, now: now),
                    isFirst: isFirst,
                    isLast: isLast
                ) { open(commit) }
                .equatable()
            }
        }
        .background { RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Palette.surface) }
        .overlay { RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(AskInk.wellEdge) }
    }
}

private struct CommitCardRow: View, Equatable {
    let commit: WorkspaceCommit
    let subtitle: String
    let isFirst: Bool
    let isLast: Bool
    let open: () -> Void
    @State private var hovering = false

    nonisolated static func == (lhs: CommitCardRow, rhs: CommitCardRow) -> Bool {
        lhs.commit == rhs.commit && lhs.subtitle == rhs.subtitle && lhs.isFirst == rhs.isFirst && lhs.isLast == rhs.isLast
    }

    var body: some View {
        let top: CGFloat = isFirst ? 10 : 0
        let bottom: CGFloat = isLast ? 10 : 0
        Button(action: open) {
            VStack(alignment: .leading, spacing: 4) {
                Text(commit.subject)
                    .font(Fonts.sans(13.5))
                    .foregroundStyle(Palette.text)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Text(subtitle)
                    .font(Fonts.sans(12))
                    .foregroundStyle(Palette.faint)
                    .lineLimit(1)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                if hovering {
                    UnevenRoundedRectangle(topLeadingRadius: top, bottomLeadingRadius: bottom,
                                           bottomTrailingRadius: bottom, topTrailingRadius: top, style: .continuous)
                        .fill(AskInk.chip.opacity(0.6))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(commit.subject)
    }

    /// "a41f2c9 · Jeremiah · just now · 2 files".
    nonisolated static func line(_ commit: WorkspaceCommit, now: Date) -> String {
        let when = Date(timeIntervalSince1970: Double(commit.authoredAt) / 1000)
        let ago = now.timeIntervalSince(when) < 60 ? "just now" : when.formatted(.relative(presentation: .named, unitsStyle: .wide))
        var parts = [String(commit.hash.prefix(7)), commit.author, ago]
        if let files = commit.files { parts.append(files == 1 ? "1 file" : "\(files) files") }
        return parts.joined(separator: " · ")
    }
}

/// The files changed, in a box: each with its folder quiet, its lines added
/// and taken out, and a click to see its changes.
private struct ChangedFiles: View {
    let changes: [WorkspaceChange]
    let hidden: Int
    /// The file whose changes show beside the list.
    var selected: String?
    let open: (String) -> Void

    var body: some View {
        let added = changes.reduce(0) { $0 + ($1.added ?? 0) }
        let removed = changes.reduce(0) { $0 + ($1.removed ?? 0) }
        let firstID = changes.first?.id
        let lastID = changes.last?.id
        LazyVStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(changes.count == 1 ? "1 file changed" : "\(changes.count) files changed")
                    .font(Fonts.sans(13, .semibold))
                    .foregroundStyle(Palette.text)
                Text("+\(added)").font(Fonts.mono(12)).foregroundStyle(Palette.ok)
                Text("−\(removed)").font(Fonts.mono(12)).foregroundStyle(Palette.errorText)
                if hidden > 0 {
                    Text("· \(hidden) secret file\(hidden == 1 ? "" : "s") hidden").font(Fonts.sans(12)).foregroundStyle(Palette.faint)
                }
            }
            LazyVStack(spacing: 0) {
                ForEach(changes) { change in
                    let isFirst = change.id == firstID
                    let isLast = change.id == lastID
                    if !isFirst { Rectangle().fill(AskInk.hairline).frame(height: 1) }
                    FileChangeRow(change: change, selected: change.path == selected, isFirst: isFirst, isLast: isLast) {
                        open(change.path)
                    }
                    .equatable()
                }
            }
            .background { RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Palette.surface) }
            .overlay { RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(AskInk.wellEdge) }
        }
    }
}

private struct FileChangeRow: View, Equatable {
    let change: WorkspaceChange
    var selected = false
    var isFirst = false
    var isLast = false
    let open: () -> Void
    @State private var hovering = false

    nonisolated static func == (lhs: FileChangeRow, rhs: FileChangeRow) -> Bool {
        lhs.change == rhs.change && lhs.selected == rhs.selected && lhs.isFirst == rhs.isFirst && lhs.isLast == rhs.isLast
    }

    var body: some View {
        let folder = (change.path as NSString).deletingLastPathComponent
        let name = (change.path as NSString).lastPathComponent
        let top: CGFloat = isFirst ? 10 : 0
        let bottom: CGFloat = isLast ? 10 : 0
        let rowShape = UnevenRoundedRectangle(topLeadingRadius: top, bottomLeadingRadius: bottom,
                                              bottomTrailingRadius: bottom, topTrailingRadius: top, style: .continuous)
        Button(action: open) {
            HStack(spacing: 8) {
                (Text(folder.isEmpty ? "" : folder + "/").foregroundStyle(Palette.faint) + Text(name).foregroundStyle(Palette.text))
                    .font(Fonts.mono(12.5))
                    .lineLimit(1)
                    .truncationMode(.head)
                Spacer(minLength: 8)
                let letter = ChangeStatus.letter(change.status)
                if letter == "A" || letter == "U" {
                    Text("new").font(Fonts.sans(11, .medium)).foregroundStyle(Palette.ok)
                } else if letter == "D" {
                    Text("deleted").font(Fonts.sans(11, .medium)).foregroundStyle(Palette.errorText)
                }
                Text("+\(change.added ?? 0)").font(Fonts.mono(12)).foregroundStyle(Palette.ok)
                Text("−\(change.removed ?? 0)").font(Fonts.mono(12)).foregroundStyle(Palette.errorText)
                Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(Palette.faint)
            }
            .padding(.horizontal, 12)
            .frame(height: 40)
            .background {
                if selected || hovering {
                    rowShape.fill(selected ? AskInk.chip : AskInk.chip.opacity(0.6))
                }
            }
            .overlay(alignment: .leading) {
                if selected { Rectangle().fill(Palette.text).frame(width: 3) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(change.path)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Agentman's check of the work, in a line.
private struct CheckLine: View {
    let check: Verification

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            switch check.state {
            case "checking":
                Loader(size: 10)
                Text("Checking…").foregroundStyle(Palette.muted)
            case "failed", "concerns":
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Palette.needsYou)
                Text(check.summary ?? (check.state == "failed" ? "Checks failing" : "Agentman has concerns")).foregroundStyle(Palette.needsYouText)
            case "none":
                EmptyView()
            default:
                Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(Palette.muted)
                Text(check.summary ?? "Checks pass").foregroundStyle(Palette.textSecondary)
                Text("checked by Agentman").font(Fonts.sans(12)).foregroundStyle(Palette.faint)
            }
        }
        .font(Fonts.sans(13.5))
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// What git did, or why it didn't.
private struct OutcomeLine: View {
    let outcome: GitOutcome
    let dismiss: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: outcome.failed ? "exclamationmark.triangle.fill" : "checkmark")
                .foregroundStyle(outcome.failed ? Palette.errorText : Palette.ok)
            Text(outcome.text)
                .foregroundStyle(outcome.failed ? Palette.errorText : Palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            Spacer(minLength: 4)
            if let url = outcome.url, let link = URL(string: url) {
                Button("View PR") { NSWorkspace.shared.open(link) }.buttonStyle(.link)
            }
            Button(action: dismiss) { Image(systemName: "xmark").font(.system(size: 8, weight: .bold)) }
                .buttonStyle(.plain)
                .foregroundStyle(Palette.faint)
                .help("Dismiss")
        }
        .font(Fonts.sans(13))
    }
}

// MARK: - The task bar's buttons

/// The task's branch in the task bar, with what's changed or waiting to be
/// pushed; its menu has every git action, the copies, and History.
struct BranchButton: View {
    @Environment(AgentsStore.self) private var store
    let session: Session
    let work: TaskWork
    let commit: (CommitSheet.Then) -> Void
    let showHistory: () -> Void
    let removeCopy: () -> Void
    @State private var confirming: GitAction?
    @State private var open = false

    var body: some View {
        let state = work.state
        if let state, let branch = state.branch {
            DropMenu(open: $open, width: 304) {
                HStack(spacing: 6) {
                    VectorIcon(glyph: .gitBranch, size: 12.5).foregroundStyle(open ? (Look.site ? Palette.prompt : Palette.text) : Palette.muted)
                    Text(branch).foregroundStyle(open ? Palette.text : Palette.textSecondary).lineLimit(1)
                    if let running = work.running {
                        ProgressView().controlSize(.mini)
                        Text(running).foregroundStyle(Palette.muted)
                    } else if !work.changes.isEmpty {
                        let counts = work.headerDisplayCounts()
                        if counts.approximate {
                            Text("≈").foregroundStyle(Palette.muted)
                        }
                        Text("+\(counts.added)").foregroundStyle(Palette.ok)
                        Text("−\(counts.removed)").foregroundStyle(Palette.errorText)
                    } else if state.ahead > 0 {
                        Text("↑\(state.ahead)").foregroundStyle(Palette.workingText)
                    }
                    VectorIcon(glyph: .chevronDown, size: 9.5, lineWidth: 1.5)
                        .foregroundStyle(open ? (Look.site ? Palette.prompt : Palette.text) : Palette.faint)
                        .rotationEffect(.degrees(open ? 180 : 0))
                        .animation(.spring(response: 0.2, dampingFraction: 0.85), value: open)
                }
                .font(Fonts.mono(12))
                .padding(.horizontal, 8)
                .frame(height: 24)
                .background {
                    if Look.site && open {
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(Palette.cream)
                            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Palette.edge, lineWidth: 1.2))
                    } else {
                        RoundedRectangle(cornerRadius: 7, style: .continuous).fill(open ? AskInk.chip.opacity(1.6) : AskInk.chip)
                    }
                }
                .contentShape(Rectangle())
            } header: {
                DropMenuHeader(
                    eyebrow: "Git Branch",
                    title: branch,
                    subtitle: Self.summary(state),
                    mono: true
                ) {
                    VectorIcon(glyph: .gitBranch, size: 15, weight: .bold)
                        .foregroundStyle(Look.site ? Palette.prompt : Palette.textSecondary)
                } trailing: {
                    if !work.changes.isEmpty {
                        let counts = work.headerDisplayCounts()
                        HStack(spacing: 4) {
                            if counts.approximate {
                                Text("≈").foregroundStyle(Palette.muted)
                            }
                            Text("+\(counts.added)").foregroundStyle(Palette.ok)
                            Text("−\(counts.removed)").foregroundStyle(Palette.errorText)
                        }
                        .font(Fonts.mono(10, .medium))
                        .padding(.horizontal, 7)
                        .frame(height: 19)
                        .background(Palette.surface, in: Capsule())
                        .overlay {
                            Capsule().strokeBorder(Look.site ? Palette.edge.opacity(0.28) : Palette.line, lineWidth: 1)
                        }
                        .fixedSize()
                    } else if state.ahead > 0 {
                        MenuHeaderPill(text: "↑\(state.ahead)", tint: Palette.workingText, fill: Palette.workingWash)
                    }
                }
            } content: {
                let idle = work.running == nil
                DropMenuSection("Changes")
                DropMenuRow("Commit to \(branch)…", glyph: .checkCircle, enabled: state.changes > 0 && idle) { commit(.commit) }
                DropMenuRow("Commit and push…", glyph: .upload, enabled: state.changes > 0 && (state.upstream != nil || state.remote != nil) && idle) {
                    commit(.commitAndPush)
                }
                DropMenuRow("Create a pull request…", glyph: .gitPullRequest, enabled: GitAction.canCreatePR(state) && idle) { confirming = .createPR }
                DropMenuRow("Push", glyph: .arrowUp, note: GitAction.canPush(state) ? nil : "nothing to push", enabled: GitAction.canPush(state) && idle) {
                    confirming = .push
                }
                DropMenuSection("Workspace")
                if Worktrees.inRepository(session.cwd) {
                    DropMenuRow("New worktree…", glyph: .layers, subtitle: "Separate branch and folder") {
                        store.newAgentPreset = NewAgentPreset(folder: session.cwd, newWorktree: true)
                        store.selection = .newAgent
                    }
                    if Worktrees.parts(of: session.cwd) != nil {
                        DropMenuRow("Remove worktree…", glyph: .trash, role: .destructive, action: removeCopy)
                    }
                }
                DropMenuRow("History", glyph: .history, trailing: "Opens panel", action: showHistory)
            }
            .fixedSize()
            .help("Commit, push, or open a pull request")
            .onAppear {
                #if DEBUG
                if AgentThreadView.pictureMenu == "branch" { open = true }
                #endif
            }
            .alert(confirmTitle(state), isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } })) {
                Button(confirming == .createPR ? "Create PR" : "Push") {
                    let action = confirming
                    confirming = nil
                    work.run(action == .createPR ? [.createPR] : [.push], store: store, session: session.id)
                }
                Button("Cancel", role: .cancel) { confirming = nil }
            }
        }
    }

    private func confirmTitle(_ state: GitState) -> String {
        guard let branch = state.branch else { return "" }
        if confirming == .createPR { return "Open a pull request from \(branch)?" }
        return state.onDefaultBranch ? "Push to \(branch), the default branch?" : "Push \(branch)?"
    }

    /// "On main · 2 files changed · 1 to push".
    nonisolated static func summary(_ state: GitState) -> String {
        var parts = ["On \(state.branch ?? "a detached HEAD")"]
        if state.changes > 0 { parts.append(state.changes == 1 ? "1 file changed" : "\(state.changes) files changed") }
        if state.ahead > 0 { parts.append("\(state.ahead) to push") }
        if state.behind > 0 { parts.append("\(state.behind) behind") }
        if state.ahead == 0, state.behind == 0 {
            parts.append(state.upstream.map { "up to date with \($0.split(separator: "/").first.map(String.init) ?? $0)" } ?? "not published")
        }
        return parts.joined(separator: " · ")
    }
}

/// Above the box while the panel is closed: a finished task's changes, with
/// the way to review them and to commit.
struct ReadyToReviewBar: View {
    @Environment(AgentsStore.self) private var store
    let session: Session
    let work: TaskWork
    let review: () -> Void
    let commit: () -> Void

    var body: some View {
        let changes = work.changes.count
        HStack(spacing: 10) {
            Image(systemName: "checkmark")
                .font(.system(size: 9.5, weight: .heavy))
                .foregroundStyle(Palette.muted)
                .frame(width: 18, height: 18)
                .background(AskInk.chip, in: Circle())
            Text("Ready to review").font(Fonts.sans(13.5, .semibold)).foregroundStyle(Palette.text)
            let counts = work.headerDisplayCounts()
            Text(changes == 1 ? "1 file" : "\(changes) files").font(Fonts.sans(13)).foregroundStyle(Palette.muted)
            if counts.approximate {
                Text("≈").font(Fonts.mono(12)).foregroundStyle(Palette.muted)
            }
            Text("+\(counts.added)").font(Fonts.mono(12)).foregroundStyle(Palette.ok)
            Text("−\(counts.removed)").font(Fonts.mono(12)).foregroundStyle(Palette.errorText)
            if let check = store.manager.verifications[session.id], ["passed", "verified"].contains(check.state) {
                Text("· checks pass").font(Fonts.sans(13)).foregroundStyle(Palette.muted)
            }
            Spacer(minLength: 8)
            Button("Review", action: review).buttonStyle(.brandSecondary)
            Button("Commit", action: commit).buttonStyle(.brand)
        }
        .lineLimit(1)
        .padding(.leading, 14)
        .padding(.trailing, 9)
        .padding(.vertical, 8)
        .background {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Look.site ? Color(light: 0xFCFBF9, dark: 0x141210) : Palette.surface)
                .overlay { RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(AskInk.wellEdge) }
        }
    }
}

/// In the editor's agent column, over the box: the task's changes ready to
/// look at, and Review.
struct PanelReadyCard: View {
    let work: TaskWork
    let review: () -> Void

    var body: some View {
        let count = work.changes.count
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Ready to review").font(Fonts.sans(13, .semibold)).foregroundStyle(Palette.text)
                let counts = work.headerDisplayCounts()
                HStack(spacing: 4) {
                    Text(count == 1 ? "1 file ·" : "\(count) files ·").foregroundStyle(Palette.muted)
                    if counts.approximate {
                        Text("≈").foregroundStyle(Palette.muted)
                    }
                    Text("+\(counts.added)").foregroundStyle(Palette.ok)
                    Text("−\(counts.removed)").foregroundStyle(Palette.errorText)
                }
                .font(Fonts.sans(12))
            }
            Spacer(minLength: 8)
            Button("Review", action: review).buttonStyle(.brand)
        }
        .padding(.leading, 12)
        .padding(.trailing, 8)
        .padding(.vertical, 9)
        .background {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(EditorInk.code)
                .overlay { RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(EditorInk.line) }
        }
    }
}
