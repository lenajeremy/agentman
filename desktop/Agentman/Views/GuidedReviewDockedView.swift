import AppKit
import SwiftUI

// MARK: - 1-to-1 Docked Guided Review Overview (jikq8j5fmz)

struct GuidedReviewDockedView: View {
    @Environment(AgentsStore.self) private var store
    let session: Session
    @Bindable var work: TaskWork
    let scope: DiffScope
    let changes: [WorkspaceChange]
    let hiddenSecrets: Int
    @Binding var mode: ReviewTabMode
    let onOpenFile: (String, ActiveReviewLink?) -> Void
    let onOpenArtifact: (WorkspaceRoute) -> Void
    let onExpand: () -> Void
    let onScopeChange: (DiffScope) -> Void
    let askForChanges: () -> Void
    let sendNotes: ([QueuedReviewNote]) -> Void

    @State private var hiddenExpanded = false

    private var agentLabel: String {
        switch session.kind {
        case "claude": "Claude"
        case "codex": "Codex"
        case "antigravity": "Antigravity"
        case "kiro": "Kiro"
        case "opencode": "OpenCode"
        case "cursor", "cursor-cli": "Cursor"
        default: session.name
        }
    }

    var body: some View {
        let guide = work.guide ?? TaskWork.localFallbackGuide(changes: changes, scope: scope, baseBranch: work.branchBase)
        let changeByPath = Dictionary(changes.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })

        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    // Header block: READY TO REVIEW (green mono) + Guide | Diff toggle, Headline, Verification.
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            Text(scope == .branch ? "BRANCH REVIEW" : "READY TO REVIEW")
                                .font(Fonts.mono(11, .medium))
                                .tracking(1.1)
                                .foregroundStyle(GuideInk.greenText)
                            Spacer(minLength: 8)
                            ReviewModeToggle(mode: $mode, compact: true)
                        }

                        Text(guide.headline)
                            .font(Fonts.heading(18, classic: Fonts.sans(18, .semibold)))
                            .tracking(-0.25)
                            .foregroundStyle(GuideInk.ink)
                            .fixedSize(horizontal: false, vertical: true)

                        if let intent = guide.intent?.trimmingCharacters(in: .whitespacesAndNewlines), !intent.isEmpty {
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                Text("Goal")
                                    .font(Fonts.mono(10.5, .medium))
                                    .foregroundStyle(GuideInk.faint)
                                Text(intent)
                                    .font(Fonts.sans(12.5))
                                    .foregroundStyle(GuideInk.secondary)
                                    .lineLimit(2)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .padding(.top, 1)
                        }

                        GuidedVerificationBadge(
                            sessionID: session.id,
                            compact: true,
                            showGuideLoading: work.guideLoading
                        )
                    }

                    if mode == .guide {
                        dockedGuideBody(guide: guide, changeByPath: changeByPath)
                    } else {
                        dockedGroupedDiffBody
                    }

                    if (session.artifacts ?? 0) > 0 {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Documents")
                                .font(Fonts.sans(13, .semibold))
                                .foregroundStyle(GuideInk.ink)
                            ArtifactList(session: session, open: onOpenArtifact)
                                .frame(maxHeight: 220)
                        }
                    }

                    if let outcome = work.outcome {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Image(systemName: outcome.failed ? "exclamationmark.triangle.fill" : "checkmark")
                                .foregroundStyle(outcome.failed ? GuideInk.red : GuideInk.green)
                            Text(outcome.text)
                                .foregroundStyle(outcome.failed ? GuideInk.red : GuideInk.body)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 4)
                            if let url = outcome.url, let link = URL(string: url) {
                                Button("View PR") { NSWorkspace.shared.open(link) }.buttonStyle(.link)
                            }
                            Button { work.outcome = nil } label: {
                                Image(systemName: "xmark").font(.system(size: 8, weight: .bold))
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(GuideInk.faint)
                        }
                        .font(Fonts.sans(12.5))
                    }
                }
                .padding(.top, 24)
                .padding(.horizontal, 24)
                .padding(.bottom, 18)
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            if session.state != .busy, !work.changes.isEmpty {
                GuidedReviewFooter(
                    sessionID: session.id,
                    agentName: agentLabel,
                    work: work,
                    compact: true,
                    askForChanges: askForChanges,
                    sendNotes: sendNotes
                )
            }
        }
        .background(GuideInk.strip)
    }

    @ViewBuilder
    private func dockedGuideBody(guide: ReviewGuide, changeByPath: [String: WorkspaceChange]) -> some View {
        // Borderless editorial chapters matching jikq8j5fmz.
        VStack(alignment: .leading, spacing: 20) {
            ForEach(guide.chapters) { chapter in
                dockedChapterBlock(chapter: chapter, totalChapters: guide.chapters.count, changeByPath: changeByPath)
            }
        }

        // Quiet borderless hidden-files toggle row matching jikq8j5fmz.
        let nonCode = changes.filter { $0.resolvedCategory != .code }
        if !nonCode.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Button {
                    withAnimation(.easeOut(duration: 0.16)) { hiddenExpanded.toggle() }
                } label: {
                    HStack(spacing: 7) {
                        Text(hiddenExpanded ? "▾" : "▸")
                            .font(Fonts.sans(12))
                        Text(nonCodeSummary(nonCode))
                            .font(Fonts.sans(12.5))
                        Spacer()
                        let added = nonCode.reduce(0) { $0 + ($1.added ?? 0) }
                        let removed = nonCode.reduce(0) { $0 + ($1.removed ?? 0) }
                        Text("+\(added) −\(removed)")
                            .font(Fonts.mono(11.5))
                    }
                    .foregroundStyle(Color(light: 0x8F877F, dark: 0x7D7770))
                    .padding(.top, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if hiddenExpanded {
                    VStack(spacing: 2) {
                        ForEach(nonCode) { ch in
                            dockedCompactFileRow(ch, showCategory: true) {
                                onOpenFile(ch.path, nil)
                            }
                        }
                    }
                    .padding(.leading, 12)
                }
            }
        }

        if hiddenSecrets > 0 {
            Text("\(hiddenSecrets) \(hiddenSecrets == 1 ? "file" : "files") holding secrets omitted.")
                .font(Fonts.sans(11.5))
                .foregroundStyle(GuideInk.faint)
        }
    }

    private func nonCodeSummary(_ nonCode: [WorkspaceChange]) -> String {
        let tests = nonCode.filter { $0.resolvedCategory == .tests }.count
        let gen = nonCode.filter { $0.resolvedCategory == .generated }.count
        switch (tests, gen) {
        case (let t, 0): return "\(t) test \(t == 1 ? "file" : "files") hidden"
        case (0, let g): return "\(g) generated \(g == 1 ? "file" : "files") hidden"
        default: return "\(nonCode.count) test & generated files hidden"
        }
    }

    private func dockedChapterBlock(chapter: ReviewChapter, totalChapters: Int, changeByPath: [String: WorkspaceChange]) -> some View {
        let chapterDone = work.isChapterReviewed(chapter)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(String(format: "%02d / %02d", chapter.index, max(totalChapters, chapter.index)))
                    .font(Fonts.mono(10.5))
                    .foregroundStyle(GuideInk.faint)
                Spacer(minLength: 6)
                if !chapter.files.isEmpty {
                    Button { work.toggleChapterReviewed(chapter) } label: {
                        HStack(spacing: 4) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 3, style: .continuous)
                                    .fill(chapterDone ? GuideInk.green : GuideInk.canvas)
                                if !chapterDone {
                                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                                        .strokeBorder(GuideInk.checkboxEdge, lineWidth: 1.2)
                                } else {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 7.5, weight: .heavy))
                                        .foregroundStyle(.white)
                                }
                            }
                            .frame(width: 12, height: 12)
                            Text("Reviewed")
                                .font(Fonts.sans(11))
                                .foregroundStyle(chapterDone ? GuideInk.greenText : GuideInk.muted)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }

            Text(chapter.title)
                .font(Fonts.heading(14, classic: Fonts.sans(14, .semibold)))
                .foregroundStyle(chapterDone ? GuideInk.muted : GuideInk.ink)
                .fixedSize(horizontal: false, vertical: true)

            if !chapterDone {
                LinkedNarrativeText(
                    chapter: chapter,
                    text: chapter.summary,
                    activeLink: work.activeLink,
                    fontSize: 13.5,
                    lineSpacing: 4.5,
                    textColor: GuideInk.secondary
                ) { link in
                    let active = ActiveReviewLink(chapterID: chapter.id, link: link)
                    work.activeLink = active
                    onOpenFile(link.path, active)
                }

                if let mechanism = chapter.mechanism?.trimmingCharacters(in: .whitespacesAndNewlines), !mechanism.isEmpty {
                    LinkedNarrativeText(
                        chapter: chapter,
                        text: mechanism,
                        activeLink: work.activeLink,
                        fontSize: 12.5,
                        lineSpacing: 4,
                        textColor: GuideInk.muted
                    ) { link in
                        let active = ActiveReviewLink(chapterID: chapter.id, link: link)
                        work.activeLink = active
                        onOpenFile(link.path, active)
                    }
                    .padding(.top, 4)
                }

                if let watchOut = chapter.watchOut {
                    ChapterWatchOutCard(watchOut: watchOut, compact: true) {
                        let jumpLink = ReviewLink(
                            text: watchOut.code ?? "Worth checking",
                            path: watchOut.path,
                            startLine: watchOut.startLine,
                            endLine: watchOut.endLine
                        )
                        let active = ActiveReviewLink(chapterID: chapter.id, link: jumpLink)
                        work.activeLink = active
                        onOpenFile(watchOut.path, active)
                    }
                    .padding(.top, 4)
                }
            }

            // Inline file chips row matching jikq8j5fmz: unreviewed files in #F2EFEA pills,
            // reviewed files as quiet inline `session.go ✓` text.
            DockedChipFlow(spacing: 8, runSpacing: 6) {
                ForEach(chapter.files, id: \.self) { path in
                    let change = changeByPath[path]
                    let reviewed = work.reviewedFiles.contains(path)
                    let name = (path as NSString).lastPathComponent
                    Button {
                        onOpenFile(path, nil)
                    } label: {
                        if reviewed {
                            Text("\(name) ✓")
                                .font(Fonts.mono(11.5))
                                .foregroundStyle(GuideInk.muted)
                                .padding(.vertical, 3)
                                .contentShape(Rectangle())
                        } else {
                            HStack(spacing: 6) {
                                ReviewFileDot.dot(path, size: 6)
                                Text(name)
                                    .foregroundStyle(GuideInk.ink)
                                    .lineLimit(1)
                                if let change {
                                    Text("+\(change.added ?? 0)").foregroundStyle(GuideInk.green)
                                    Text("−\(change.removed ?? 0)").foregroundStyle(GuideInk.red)
                                }
                            }
                            .font(Fonts.mono(11.5))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(GuideInk.chipBg, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .contentShape(Rectangle())
                        }
                    }
                    .buttonStyle(.plain)
                    .help(path)
                }
            }
            .padding(.top, 4)
        }
    }

    private var dockedGroupedDiffBody: some View {
        let grouped: [(category: ChangeCategory, files: [WorkspaceChange])] = ChangeCategory.allCases.compactMap { cat in
            let list = changes.filter { $0.resolvedCategory == cat }.sorted { ChangeStatus.treeOrder($0.path, $1.path) }
            return list.isEmpty ? nil : (cat, list)
        }
        return VStack(alignment: .leading, spacing: 14) {
            ForEach(grouped, id: \.category) { section in
                let catAdded = section.files.reduce(0) { $0 + ($1.added ?? 0) }
                let catRemoved = section.files.reduce(0) { $0 + ($1.removed ?? 0) }
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("\(section.category.title.uppercased()) · \(section.files.count)")
                            .font(Fonts.mono(10.5, .medium))
                            .tracking(0.8)
                            .foregroundStyle(GuideInk.faint)
                        Spacer()
                        Text("+\(catAdded) −\(catRemoved)")
                            .font(Fonts.mono(10.5))
                            .foregroundStyle(GuideInk.faint)
                    }
                    LazyVStack(spacing: 2) {
                        ForEach(section.files) { ch in
                            dockedCompactFileRow(ch, showCategory: false) {
                                onOpenFile(ch.path, nil)
                            }
                        }
                    }
                }
            }
        }
    }

    private func dockedCompactFileRow(_ change: WorkspaceChange, showCategory: Bool, action: @escaping () -> Void) -> some View {
        let name = (change.path as NSString).lastPathComponent
        let reviewed = work.reviewedFiles.contains(change.path)
        return Button(action: action) {
            HStack(spacing: 7) {
                ReviewFileDot.dot(change.path, size: 6, dimmed: reviewed)
                Text(name)
                    .font(Fonts.mono(11.5))
                    .foregroundStyle(reviewed ? GuideInk.muted : GuideInk.ink)
                    .lineLimit(1)
                Spacer(minLength: 6)
                if showCategory {
                    Text(change.resolvedCategory.title.lowercased())
                        .font(Fonts.sans(10.5))
                        .foregroundStyle(GuideInk.faint)
                }
                Text("+\(change.added ?? 0)").font(Fonts.mono(11)).foregroundStyle(GuideInk.green)
                Text("−\(change.removed ?? 0)").font(Fonts.mono(11)).foregroundStyle(GuideInk.red)
                if reviewed {
                    Image(systemName: "checkmark")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(GuideInk.green)
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 28)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(change.path)
    }
}

// MARK: - 1-to-1 Docked Drill-In File Diff (07va1yq3on — State 3)

struct GuidedDockedDrillInView: View {
    @Environment(AgentsStore.self) private var store
    @Environment(\.openWindow) private var openWindow
    let session: Session
    let path: String
    let scope: DiffScope
    let changes: [WorkspaceChange]
    @Bindable var work: TaskWork
    let cache: GuidedDiffCache
    let onBack: () -> Void
    let onSelectFile: (String) -> Void
    let onQuote: (ReplyQuote) -> Void
    let onAskNow: (String) -> Void
    var onExpand: (() -> Void)? = nil

    @State private var quotedRecently = false
    @State private var askRange: (start: Int, end: Int)?
    @State private var askText = ""
    @State private var undoError: String?

    private var change: WorkspaceChange {
        changes.first(where: { $0.path == path }) ?? WorkspaceChange(path: path, status: "M")
    }

    private var currentChapter: ReviewChapter? {
        work.guide?.chapters.first(where: { $0.files.contains(path) })
    }

    private var orderedPaths: [String] {
        if let chapters = work.guide?.chapters, !chapters.isEmpty {
            var list: [String] = []
            var seen: Set<String> = []
            for p in chapters.flatMap(\.files) where seen.insert(p).inserted {
                list.append(p)
            }
            for ch in changes where seen.insert(ch.path).inserted {
                list.append(ch.path)
            }
            return list
        }
        return changes.map(\.path)
    }

    private var agentLabel: String {
        switch session.kind {
        case "claude": "Claude Code"
        case "codex": "Codex"
        case "antigravity": "Antigravity"
        case "kiro": "Kiro"
        case "opencode": "OpenCode"
        case "cursor", "cursor-cli": "Cursor"
        default: session.name
        }
    }

    var body: some View {
        let paths = orderedPaths
        let currentIndex = paths.firstIndex(of: path)
        let prevPath = currentIndex.flatMap { $0 > 0 ? paths[$0 - 1] : nil }
        let nextPath = currentIndex.flatMap { $0 + 1 < paths.count ? paths[$0 + 1] : nil }
        let spotlight: ReviewLink? = work.activeLink?.link.path == path ? work.activeLink?.link : nil

        VStack(spacing: 0) {
            drillInHeader(prevPath: prevPath, nextPath: nextPath, spotlight: spotlight)
            Rectangle().fill(GuideInk.hairline).frame(height: 1)

            if let chapter = currentChapter {
                chapterContextStrip(chapter: chapter, totalChapters: work.guide?.chapters.count ?? 1)
                Rectangle().fill(GuideInk.hairline).frame(height: 1)
            }

            // Edge-to-edge diff directly in ONE flat virtualized LazyVStack (120fps,
            // zero nested LazyVStack, zero clipShape, zero per-row hover tracking).
            let slot = cache.slot(for: path)
            let fileNotes = work.notes(for: path)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if let undoError {
                        HStack(spacing: 6) {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(GuideInk.red)
                            Text(undoError).font(Fonts.sans(12)).foregroundStyle(GuideInk.red)
                            Spacer()
                            Button("Dismiss") { self.undoError = nil }
                                .buttonStyle(.plain)
                                .font(Fonts.sans(11.5))
                                .foregroundStyle(GuideInk.muted)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .background(Palette.errorWash)
                    }

                    if let diff = slot.diff {
                        if work.hideFormatting && !cache.isRawOverride(path) && diff.formattingHidden > 0 {
                            FormattingHiddenRibbon(hiddenCount: diff.formattingHidden, framed: false) {
                                cache.setRawOverride(true, for: path)
                                Task { _ = await cache.load(path: path, store: store, session: session.id, scope: scope, ignoreWhitespace: false) }
                            }
                        }

                        if diff.items.isEmpty {
                            if diff.formattingHidden > 0 && work.hideFormatting && !cache.isRawOverride(path) {
                                HStack(spacing: 10) {
                                    Text("All \(diff.formattingHidden) changed lines in this file are formatting-only.")
                                        .font(Fonts.sans(12.5))
                                        .foregroundStyle(GuideInk.muted)
                                    Spacer()
                                    Button("Show raw diff") {
                                        cache.setRawOverride(true, for: path)
                                        Task { _ = await cache.load(path: path, store: store, session: session.id, scope: scope, ignoreWhitespace: false) }
                                    }
                                    .buttonStyle(.plain)
                                    .font(Fonts.sans(12, .medium))
                                    .foregroundStyle(GuideInk.orangeText)
                                }
                                .padding(14)
                            } else {
                                Text(diff.truncated ? "This diff is too large to show." : "No line changes: a binary file, or only its mode changed.")
                                    .font(Fonts.sans(12.5))
                                    .foregroundStyle(GuideInk.muted)
                                    .padding(14)
                            }
                        } else {
                            let watchOutLines: Set<Int> = {
                                var lines: Set<Int> = []
                                for (_, wo) in work.guide?.watchOuts ?? [] where wo.path == path {
                                    if let s = wo.startLine, s > 0 {
                                        let e = max(s, wo.endLine ?? s)
                                        for l in s...e { lines.insert(l) }
                                    }
                                }
                                return lines
                            }()
                            let spotlightHunk = spotlight.flatMap { lnk in
                                DiffHunk.matching(startLine: lnk.startLine, endLine: lnk.endLine, in: diff.hunks)
                            }
                            let numWidth: CGFloat = CGFloat(max(3, diff.digits)) * 8 + 8
                            let bounds = GuidedDiffHelpers.spotlightBounds(items: diff.items, spotlight: spotlight, spotlightHunk: spotlightHunk)
                            let firstSpotlightIndex = bounds.first
                            let lastSpotlightIndex = bounds.last
                            let askInsertAfterIndex = GuidedDiffHelpers.askInsertAfterIndex(items: diff.items, askRange: askRange)
                            let fullRange = 0..<diff.items.count
                            let noteLayout = GuidedDiffHelpers.noteInsertGroups(items: diff.items, notes: fileNotes, visibleRange: fullRange)
                            let commentedRanges = GuidedDiffHelpers.commentedRanges(for: fileNotes)
                            let segments = GuidedDiffSegment.build(
                                range: fullRange,
                                firstSpotlightIndex: firstSpotlightIndex,
                                askInsertAfterIndex: askInsertAfterIndex,
                                noteInsertGroups: noteLayout.inline
                            )

                            ForEach(segments) { seg in
                                switch seg.kind {
                                case .spotlightHeader:
                                    if let spotlight {
                                        GuidedSpotlightHeaderBar(
                                            spotlight: spotlight,
                                            hunk: spotlightHunk,
                                            scope: scope,
                                            embedded: true,
                                            framed: false,
                                            onUndoHunk: revertHunk
                                        )
                                    }
                                case .chunk(let chunkRange):
                                    GuidedDiffChunkView(
                                        diff: diff,
                                        revision: slot.revision,
                                        range: chunkRange,
                                        fullVisibleRange: fullRange,
                                        spotlight: spotlight,
                                        spotlightHunk: spotlightHunk,
                                        firstSpotlightIndex: firstSpotlightIndex,
                                        lastSpotlightIndex: lastSpotlightIndex,
                                        askRange: askRange,
                                        askInsertAfterIndex: askInsertAfterIndex,
                                        commentedRanges: commentedRanges,
                                        watchOutLines: watchOutLines,
                                        numWidth: numWidth,
                                        signWidth: 15,
                                        hPad: 22,
                                        codeFontSize: 11.5,
                                        framed: false,
                                        onSelectLines: { startLine, endLine in
                                            askRange = (startLine, endLine)
                                        },
                                        onExpandFold: { fold, direction in
                                            Task { _ = await cache.expandFold(fold, direction: direction, in: path, store: store, session: session.id) }
                                        }
                                    )
                                case .inlineNotes(_, let lineNotes):
                                    GuidedInlineNotesCard(
                                        notes: lineNotes,
                                        framed: false,
                                        onReply: { note in
                                            askRange = (note.startLine, note.endLine)
                                        },
                                        onRemove: { id in
                                            work.reviewNotes.removeAll { $0.id == id }
                                        }
                                    )
                                case .inlineAsk:
                                    if let range = askRange {
                                        GuidedInlineAskBox(
                                            path: path,
                                            startLine: range.start,
                                            endLine: range.end,
                                            agentName: agentLabel,
                                            text: $askText,
                                            framed: false,
                                            onCancel: {
                                                askRange = nil
                                                askText = ""
                                            },
                                            onAddToReview: { trimmed in
                                                work.addNote(path: path, startLine: range.start, endLine: range.end, text: trimmed)
                                                askText = ""
                                                askRange = nil
                                            },
                                            onAskNow: { prompt in
                                                askText = ""
                                                askRange = nil
                                                onAskNow(prompt)
                                            }
                                        )
                                    }
                                }
                            }

                            if diff.truncated, !diff.items.isEmpty {
                                Text("The rest of this diff is too large to show.")
                                    .font(Fonts.sans(12))
                                    .foregroundStyle(GuideInk.muted)
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 8)
                            }
                            if !noteLayout.overflow.isEmpty {
                                GuidedQueuedNotesStrips(notes: noteLayout.overflow) { id in
                                    work.reviewNotes.removeAll { $0.id == id }
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 10)
                            }
                        }
                    } else if let err = slot.error {
                        Text(err)
                            .font(Fonts.sans(12.5))
                            .foregroundStyle(GuideInk.red)
                            .padding(14)
                    } else {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("Loading diff…").font(Fonts.sans(12)).foregroundStyle(GuideInk.muted)
                        }
                        .padding(14)
                    }
                }
            }
            .id(path)
            .background(GuideInk.canvas)
            .task(id: "\(session.id)\0\(scope.rawValue)\0\(path)\0\(work.reread)\0\(work.hideFormatting)") {
                askRange = nil
                askText = ""
                undoError = nil
                _ = await cache.load(path: path, store: store, session: session.id, scope: scope, ignoreWhitespace: work.hideFormatting)
            }

            Rectangle().fill(GuideInk.hairline).frame(height: 1)
            nextBar(nextPath: nextPath, totalCount: paths.count)
        }
        .background(GuideInk.canvas)
    }

    private func drillInHeader(prevPath: String?, nextPath: String?, spotlight: ReviewLink?) -> some View {
        let name = (path as NSString).lastPathComponent
        return HStack(spacing: 8) {
            Button(action: onBack) {
                HStack(spacing: 4) {
                    Image(systemName: "chevron.left").font(.system(size: 10.5, weight: .semibold))
                    Text("Guide").font(Fonts.sans(13))
                }
                .foregroundStyle(GuideInk.muted)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .keyboardShortcut("[", modifiers: .command)
            .help("Back to Guide (⌘[)")

            Text("/")
                .font(Fonts.sans(12))
                .foregroundStyle(Color(light: 0xDDD7D0, dark: 0x3A3632))

            ReviewFileDot.dot(path, size: 6)

            Text(name)
                .font(Fonts.mono(12, .medium))
                .foregroundStyle(GuideInk.ink)
                .lineLimit(1)
                .help(path)

            Text("+\(change.added ?? 0)").font(Fonts.mono(11.5)).foregroundStyle(GuideInk.green)
            Text("−\(change.removed ?? 0)").font(Fonts.mono(11.5)).foregroundStyle(GuideInk.red)

            Spacer(minLength: 6)

            Group {
                Button("") { if let prevPath { onSelectFile(prevPath) } }
                    .keyboardShortcut(.upArrow, modifiers: .option)
                Button("") { if let nextPath { onSelectFile(nextPath) } }
                    .keyboardShortcut(.downArrow, modifiers: .option)
            }
            .frame(width: 0, height: 0)
            .opacity(0)
            .accessibilityHidden(true)

            // ← Quote / ← Quoted pill matching State 3
            Button {
                let quote = buildQuote(spotlight: spotlight)
                onQuote(quote)
                quotedRecently = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
                    quotedRecently = false
                }
            } label: {
                Text(quotedRecently ? "← Quoted" : "← Quote")
                    .font(Fonts.sans(11.5, .semibold))
                    .foregroundStyle(GuideInk.orangeText)
                    .padding(.horizontal, 9)
                    .frame(height: 24)
                    .background(GuideInk.orangePillBg, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(GuideInk.orangePillEdge, lineWidth: 1)
                    }
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Quote these lines into the chat composer on the left")

            if let onExpand {
                Button(action: onExpand) {
                    VectorIcon(glyph: .maximize, size: 13, weight: .bold)
                        .foregroundStyle(GuideInk.muted)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Fill the window")
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 44)
        .background(GuideInk.strip)
    }

    private func chapterContextStrip(chapter: ReviewChapter, totalChapters: Int) -> some View {
        let reviewed = work.reviewedFiles.contains(path)
        return HStack(spacing: 8) {
            Text(String(format: "%02d / %02d", chapter.index, max(totalChapters, chapter.index)))
                .font(Fonts.mono(11))
                .foregroundStyle(GuideInk.faint)
            Text(chapter.title)
                .font(Fonts.sans(12.5, .medium))
                .foregroundStyle(GuideInk.ink)
                .lineLimit(1)
            Spacer(minLength: 8)
            Button { work.toggleReviewed(path) } label: {
                HStack(spacing: 5) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                            .fill(reviewed ? GuideInk.green : GuideInk.canvas)
                        if !reviewed {
                            RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                                .strokeBorder(GuideInk.checkboxEdge, lineWidth: 1.3)
                        } else {
                            Image(systemName: "checkmark")
                                .font(.system(size: 8, weight: .heavy))
                                .foregroundStyle(.white)
                        }
                    }
                    .frame(width: 13, height: 13)
                    Text("Reviewed")
                        .font(Fonts.sans(12))
                        .foregroundStyle(GuideInk.muted)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(GuideInk.strip)
    }

    private func nextBar(nextPath: String?, totalCount: Int) -> some View {
        let chapterIndex = currentChapter.map { String(format: "%02d", $0.index) }
        let sameChapterNext = nextPath.flatMap { np in currentChapter?.files.contains(np) == true ? np : nil }
        return Button {
            if let nextPath {
                onSelectFile(nextPath)
            } else {
                onBack()
            }
        } label: {
            HStack(spacing: 8) {
                if let nextPath {
                    let prefix = sameChapterNext != nil && chapterIndex != nil ? "Next in \(chapterIndex!):" : "Next:"
                    Text(prefix)
                        .font(Fonts.sans(12))
                        .foregroundStyle(GuideInk.muted)
                    Text((nextPath as NSString).lastPathComponent)
                        .font(Fonts.mono(12, .medium))
                        .foregroundStyle(GuideInk.ink)
                        .lineLimit(1)
                } else {
                    Text("Back to Guide")
                        .font(Fonts.sans(12, .medium))
                        .foregroundStyle(GuideInk.ink)
                }
                Spacer(minLength: 8)
                if totalCount > 1 {
                    Text("⌥↑↓ between files")
                        .font(Fonts.sans(11.5))
                        .foregroundStyle(GuideInk.faint)
                }
            }
            .padding(.horizontal, 16)
            .frame(height: 44)
            .background(GuideInk.strip)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func revertHunk(_ hunk: DiffHunk) {
        undoError = nil
        Task {
            do {
                try await store.undoChange(session: session.id, path: path, undo: hunk.undoChange)
                cache.invalidate(path)
                work.bumpReread()
                _ = await cache.load(path: path, store: store, session: session.id, scope: scope, ignoreWhitespace: work.hideFormatting)
            } catch {
                undoError = error.localizedDescription
            }
        }
    }

    private func buildQuote(spotlight: ReviewLink?) -> ReplyQuote {
        let diff = cache.diffs[path]
        let hunk = DiffHunk.matching(startLine: spotlight?.startLine, endLine: spotlight?.endLine, in: diff?.hunks ?? [])
        let start = spotlight?.startLine ?? hunk?.newStart ?? 1
        let end = spotlight?.endLine ?? hunk?.newEnd ?? start
        let short = (path as NSString).lastPathComponent
        let label = end > start ? "\(short) :\(start)–\(end)" : "\(short) :\(start)"
        let snippetLines: [String] = {
            if let hunk {
                return hunk.rows.prefix(12).map { row in
                    switch row.kind {
                    case .add: "+\(row.text)"
                    case .remove: "-\(row.text)"
                    default: " \(row.text)"
                    }
                }
            }
            return []
        }()
        let loc = end > start ? "\(path):\(start)-\(end)" : "\(path):\(start)"
        let body = snippetLines.isEmpty
            ? "From `\(loc)`"
            : "From `\(loc)`:\n```diff\n\(snippetLines.joined(separator: "\n"))\n```"
        return ReplyQuote(text: body, label: label, raw: true)
    }
}

// MARK: - Lightweight Wrapping Flow Layout for Docked File Chips

private struct DockedChipFlow: Layout {
    var spacing: CGFloat = 8
    var runSpacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var maxX: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > maxWidth {
                x = 0
                y += rowHeight + runSpacing
                rowHeight = 0
            }
            x += size.width + spacing
            maxX = max(maxX, x - spacing)
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: min(maxX, maxWidth), height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX && x + size.width > bounds.maxX {
                x = bounds.minX
                y += rowHeight + runSpacing
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}
