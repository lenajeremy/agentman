import Feather from "@expo/vector-icons/Feather";
import { useState } from "react";
import { ActivityIndicator, Linking, StyleSheet, Text, TextInput, View } from "react-native";

import { useStyles, useTheme } from "../../lib/appearance";
import { canCreatePR, pullRequestURL } from "../../lib/git-actions";
import { setLooked, useLooked } from "../../lib/looked";
import type {
  Brief,
  GitState,
  ReviewChapter,
  ReviewGuide,
  ReviewLink,
  ReviewWatchOut,
  Session,
  WorkspaceChange,
} from "../../lib/protocol";
import {
  computeReviewBreakdown,
  formatLocationPill,
  groupChangesByCategory,
  hiddenCategoryFileCount,
  resolveChangeCategory,
  splitChangePath,
  splitNarrativeLinks,
  visibleGuideChanges,
  type QueuedReviewNote,
} from "../../lib/review-guide";
import { agentLabel, font, type Palette, scaled } from "../../lib/theme";
import { Loader } from "../Loader";
import { MotionPressable } from "../MotionPressable";

export type ReviewMode = "guide" | "diff";

/**
 * Guided Review body matching Mobile 1 (Dark), Mobile 7 (Light),
 * Mobile 4 (Queued Notes), and Mobile 6 (Raw Diff Grouped).
 */
export function GuidedReviewBody({
  session,
  changes,
  loading,
  guide,
  guideLoading,
  brief,
  git,
  mode,
  showTests,
  showGenerated,
  hideFormatting,
  diffCommentsOnly,
  notes,
  onModeChange,
  onToggleCommentsOnly,
  onToggleFormatting,
  onOpenFilter,
  onOpenFile,
  onOpenLink,
  onOpenWatchOut,
  onRemoveNote,
  onClearNotes,
}: {
  session?: Session;
  changes: WorkspaceChange[];
  loading: boolean;
  guide: ReviewGuide | null;
  guideLoading: boolean;
  brief?: Brief;
  git?: GitState | null;
  mode: ReviewMode;
  showTests: boolean;
  showGenerated: boolean;
  hideFormatting: boolean;
  diffCommentsOnly: boolean;
  notes: QueuedReviewNote[];
  onModeChange(mode: ReviewMode): void;
  onToggleCommentsOnly(next: boolean): void;
  onToggleFormatting(): void;
  onOpenFilter(): void;
  onOpenFile(change: WorkspaceChange, chapter?: ReviewChapter): void;
  onOpenLink(chapter: ReviewChapter, link: ReviewLink): void;
  onOpenWatchOut(chapter: ReviewChapter, watchOut: ReviewWatchOut): void;
  onRemoveNote(noteId: string): void;
  onClearNotes(): void;
}) {
  const styles = useStyles(makeStyles);
  const { color } = useTheme();
  const sessionId = session?.id ?? "";
  const isLooked = useLooked(sessionId);
  const [diffQuery, setDiffQuery] = useState("");
  const [showFoldedReviewed, setShowFoldedReviewed] = useState(false);
  const [showTestsGroup, setShowTestsGroup] = useState(false);
  const [showGeneratedGroup, setShowGeneratedGroup] = useState(false);

  const busy = session?.state === "busy";
  const breakdown = computeReviewBreakdown(changes);
  const hiddenCount = hiddenCategoryFileCount(changes, showTests, showGenerated);
  const byPath = new Map(changes.map((c) => [c.path, c]));
  const notedPaths = new Set(notes.map((n) => n.path));
  const watchOutsByPath = new Map<string, { chapter: ReviewChapter; watchOut: ReviewWatchOut }>();
  for (const ch of guide?.chapters ?? []) {
    if (ch.watchOut) watchOutsByPath.set(ch.watchOut.path, { chapter: ch, watchOut: ch.watchOut });
  }
  const commentFilterCount = notes.length + watchOutsByPath.size;
  const testsPassed = Boolean(
    brief?.done?.some((line) => /\b(test|tests|pass|passed|green|check)\b/i.test(line)),
  );

  // Never generate or display "Writing guide…" while the agent is still busy.
  if (busy) {
    return (
      <View style={styles.container}>
        <View style={styles.workingRow}>
          <Loader size={12} />
          <Text style={styles.workingTitle}>Working</Text>
        </View>
        <Text style={styles.workingBody}>
          {changes.length > 0
            ? `${changes.length === 1 ? "1 file" : `${changes.length} files`} modified so far. Guided Review will appear once the agent finishes.`
            : "Guided Review will appear once the agent finishes its turn."}
        </Text>
        {changes.length > 0 ? (
          <View style={styles.card}>
            {changes.map((change, index) => {
              const { name, shortDir } = splitChangePath(change.path);
              return (
                <MotionPressable
                  key={change.path}
                  onPress={() => onOpenFile(change)}
                  style={[styles.fileRow, index > 0 && styles.divided]}
                  pressedScale={0.99}
                >
                  <View style={styles.fileMain}>
                    <Text style={styles.fileName} numberOfLines={1}>{name}</Text>
                    {shortDir ? <Text style={styles.fileShortDir} numberOfLines={1}>{shortDir}</Text> : null}
                  </View>
                  <FileDelta added={change.added} removed={change.removed} styles={styles} />
                  <Feather name="chevron-right" size={14} color={color.faint} />
                </MotionPressable>
              );
            })}
          </View>
        ) : null}
      </View>
    );
  }

  if (loading && changes.length === 0) {
    return <ActivityIndicator style={{ marginTop: 32 }} color={color.quiet} />;
  }

  if (changes.length === 0) {
    const committed =
      git?.done === "committed" || git?.done === "pushed" || (git?.ahead ?? 0) > 0;
    return (
      <View style={styles.emptyWrap}>
        <Text style={styles.headline}>{committed ? "All committed" : "Nothing changed"}</Text>
        <Text style={styles.emptyBody}>
          {committed
            ? "All caught up. New file changes will appear here."
            : "No uncommitted changes. Files modified by the agent will appear here."}
        </Text>
      </View>
    );
  }

  // Mobile 6 · Raw Diff Tab (Grouped by Code / Tests / Generated + Comments filter).
  if (mode === "diff") {
    const grouped = groupChangesByCategory(changes, diffQuery);
    const hasImpl = grouped.code.length > 0;
    const unreviewedCode = grouped.code.filter((c) => !isLooked(c));
    const reviewedCode = grouped.code.filter((c) => isLooked(c));
    const codeTotals = sumDeltas(grouped.code);
    const testTotals = sumDeltas(grouped.tests);
    const genTotals = sumDeltas(grouped.generated);
    const commentedChanges = changes.filter(
      (c) =>
        (notedPaths.has(c.path) || watchOutsByPath.has(c.path)) &&
        (!diffQuery.trim() || c.path.toLowerCase().includes(diffQuery.trim().toLowerCase())),
    );
    const formattingCount = guide?.formattingHidden ?? 0;

    return (
      <View style={styles.container}>
        <View style={styles.diffControls}>
          <View style={styles.diffSearch}>
            <Feather name="search" size={14} color={color.faint} />
            <TextInput
              value={diffQuery}
              onChangeText={setDiffQuery}
              placeholder="Filter files…"
              placeholderTextColor={color.faint}
              selectionColor={color.needsYou}
              autoCapitalize="none"
              autoCorrect={false}
              style={styles.diffSearchInput}
              accessibilityLabel="Filter files"
            />
            {diffQuery.length > 0 ? (
              <MotionPressable onPress={() => setDiffQuery("")} hitSlop={8}>
                <Feather name="x-circle" size={14} color={color.faint} />
              </MotionPressable>
            ) : null}
          </View>
          <ModePill mode={mode} onChange={onModeChange} styles={styles} />
        </View>

        <View style={styles.diffToolRow}>
          <View style={styles.modeTrack} accessibilityRole="tablist">
            <MotionPressable
              onPress={() => onToggleCommentsOnly(false)}
              style={[styles.modeBtn, !diffCommentsOnly && styles.modeBtnActive]}
              pressedScale={0.96}
              accessibilityRole="tab"
              accessibilityState={{ selected: !diffCommentsOnly }}
            >
              <Text style={[styles.modeText, !diffCommentsOnly && styles.modeTextActive]}>All</Text>
            </MotionPressable>
            <MotionPressable
              onPress={() => onToggleCommentsOnly(true)}
              style={[styles.modeBtn, styles.commentsBtn, diffCommentsOnly && styles.modeBtnActive]}
              pressedScale={0.96}
              accessibilityRole="tab"
              accessibilityState={{ selected: diffCommentsOnly }}
            >
              <Text style={[styles.modeText, diffCommentsOnly && styles.modeTextActive]}>Comments</Text>
              {commentFilterCount > 0 ? (
                <View style={[styles.commentCountPill, diffCommentsOnly && styles.commentCountPillActive]}>
                  <Text style={[styles.commentCountText, diffCommentsOnly && styles.commentCountTextActive]}>
                    {commentFilterCount}
                  </Text>
                </View>
              ) : null}
            </MotionPressable>
          </View>

          <MotionPressable
            onPress={onToggleFormatting}
            style={[styles.formatPill, hideFormatting && styles.formatPillActive]}
            pressedScale={0.96}
            accessibilityRole="switch"
            accessibilityState={{ checked: hideFormatting }}
          >
            {hideFormatting ? <Feather name="check" size={12} color={color.ok} /> : null}
            <Text style={[styles.formatPillText, hideFormatting && styles.formatPillTextActive]} numberOfLines={1}>
              {hideFormatting
                ? formattingCount > 0
                  ? `Formatting · ${formattingCount}`
                  : "Formatting hidden"
                : "Hide formatting"}
            </Text>
          </MotionPressable>
        </View>

        {diffCommentsOnly ? (
          <View style={styles.groupBlock}>
            <View style={styles.groupHead}>
              <Text style={styles.groupLabel}>
                COMMENTED · {commentedChanges.length} OF {changes.length}
              </Text>
              <MotionPressable onPress={() => onToggleCommentsOnly(false)} hitSlop={8}>
                <Text style={styles.showAllText}>Show all</Text>
              </MotionPressable>
            </View>
            {commentedChanges.length > 0 ? (
              <View style={styles.card}>
                {commentedChanges.map((change, index) => {
                  const fileNotes = notes.filter((n) => n.path === change.path);
                  const wo = watchOutsByPath.get(change.path);
                  const preview = fileNotes[0]
                    ? `${fileNotes[0].startLine > 0 ? `L${fileNotes[0].startLine} · ` : ""}${fileNotes[0].text}`
                    : wo
                      ? `Watch-out · ${wo.watchOut.text}`
                      : undefined;
                  const count = fileNotes.length + (wo ? 1 : 0);
                  const { name, shortDir } = splitChangePath(change.path);
                  return (
                    <MotionPressable
                      key={change.path}
                      onPress={() => onOpenFile(change)}
                      style={[styles.commentFileRow, index > 0 && styles.divided]}
                      pressedScale={0.99}
                    >
                      <View style={styles.commentFileTop}>
                        <View style={styles.fileMain}>
                          <Text style={styles.fileName} numberOfLines={1}>{name}</Text>
                          {shortDir ? <Text style={styles.fileShortDir} numberOfLines={1}>{shortDir}</Text> : null}
                        </View>
                        <View style={styles.commentCountPill}>
                          <Text style={styles.commentCountText}>{count}</Text>
                        </View>
                        <Feather name="chevron-right" size={14} color={color.faint} />
                      </View>
                      {preview ? (
                        <Text style={styles.commentPreview} numberOfLines={1}>{preview}</Text>
                      ) : null}
                    </MotionPressable>
                  );
                })}
              </View>
            ) : (
              <Text style={styles.emptyBody}>No review notes or watch-outs yet.</Text>
            )}
          </View>
        ) : (
          <>
            {grouped.code.length > 0 ? (
              <View style={styles.groupBlock}>
                <View style={styles.groupHead}>
                  <Text style={styles.groupLabel}>CODE · {grouped.code.length}</Text>
                  <FileDelta added={codeTotals.added} removed={codeTotals.removed} styles={styles} />
                </View>
                <View style={styles.card}>
                  {(showFoldedReviewed ? grouped.code : unreviewedCode).map((change, index) => (
                    <DiffFileRow
                      key={change.path}
                      change={change}
                      checked={isLooked(change)}
                      hasNote={notedPaths.has(change.path) || watchOutsByPath.has(change.path)}
                      divided={index > 0}
                      onToggle={() => session && setLooked(session.id, change, !isLooked(change))}
                      onPress={() => onOpenFile(change)}
                      styles={styles}
                    />
                  ))}
                  {reviewedCode.length > 0 ? (
                    <MotionPressable
                      onPress={() => setShowFoldedReviewed((prev) => !prev)}
                      style={[
                        styles.foldedRow,
                        (showFoldedReviewed || unreviewedCode.length > 0) && styles.divided,
                      ]}
                      pressedScale={0.99}
                    >
                      <View style={[styles.checkBox, styles.checkBoxDone]}>
                        <Feather name="check" size={12} color="#FFFFFF" />
                      </View>
                      <Text style={styles.foldedText}>
                        {showFoldedReviewed
                          ? `Hide ${reviewedCode.length} reviewed ${reviewedCode.length === 1 ? "file" : "files"}`
                          : `${reviewedCode.length} reviewed ${reviewedCode.length === 1 ? "file" : "files"} folded`}
                      </Text>
                      <Feather
                        name={showFoldedReviewed ? "chevron-up" : "chevron-down"}
                        size={15}
                        color={color.faint}
                      />
                    </MotionPressable>
                  ) : null}
                </View>
              </View>
            ) : null}

            {grouped.tests.length > 0 ? (
              <View style={styles.groupBlock}>
                <View style={styles.card}>
                  <MotionPressable
                    onPress={() => setShowTestsGroup((prev) => !prev)}
                    style={styles.collapsedGroupRow}
                    pressedScale={0.99}
                  >
                    <Text style={styles.groupLabel}>TESTS · {grouped.tests.length}</Text>
                    <View style={styles.collapsedRight}>
                      <FileDelta added={testTotals.added} removed={testTotals.removed} styles={styles} muted />
                      <Feather
                        name={showTestsGroup || !hasImpl ? "chevron-up" : "chevron-down"}
                        size={15}
                        color={color.faint}
                      />
                    </View>
                  </MotionPressable>
                  {showTestsGroup || !hasImpl
                    ? grouped.tests.map((change) => (
                        <DiffFileRow
                          key={change.path}
                          change={change}
                          checked={isLooked(change)}
                          hasNote={notedPaths.has(change.path) || watchOutsByPath.has(change.path)}
                          compact
                          divided
                          onToggle={() => session && setLooked(session.id, change, !isLooked(change))}
                          onPress={() => onOpenFile(change)}
                          styles={styles}
                        />
                      ))
                    : null}
                </View>
              </View>
            ) : null}

            {grouped.generated.length > 0 ? (
              <View style={styles.groupBlock}>
                <View style={styles.card}>
                  <MotionPressable
                    onPress={() => setShowGeneratedGroup((prev) => !prev)}
                    style={styles.collapsedGroupRow}
                    pressedScale={0.99}
                  >
                    <Text style={styles.groupLabel}>GENERATED · {grouped.generated.length}</Text>
                    <View style={styles.collapsedRight}>
                      <FileDelta added={genTotals.added} removed={genTotals.removed} styles={styles} muted />
                      <Feather
                        name={showGeneratedGroup || !hasImpl ? "chevron-up" : "chevron-down"}
                        size={15}
                        color={color.faint}
                      />
                    </View>
                  </MotionPressable>
                  {showGeneratedGroup || !hasImpl
                    ? grouped.generated.map((change) => (
                        <DiffFileRow
                          key={change.path}
                          change={change}
                          checked={isLooked(change)}
                          hasNote={notedPaths.has(change.path) || watchOutsByPath.has(change.path)}
                          compact
                          divided
                          onToggle={() => session && setLooked(session.id, change, !isLooked(change))}
                          onPress={() => onOpenFile(change)}
                          styles={styles}
                        />
                      ))
                    : null}
                </View>
              </View>
            ) : null}

            {grouped.code.length === 0 &&
            grouped.tests.length === 0 &&
            grouped.generated.length === 0 ? (
              <Text style={styles.emptyBody}>Nothing matches “{diffQuery.trim()}”.</Text>
            ) : null}
          </>
        )}
      </View>
    );
  }

  // Mobile 1 / Mobile 4 / Mobile 7 · Guided Review Overview.
  const visible = visibleGuideChanges(changes, showTests, showGenerated);
  const visibleSet = new Set(visible.map((c) => c.path));
  const chapters = (guide?.chapters ?? []).filter((ch) =>
    ch.files.some((path) => visibleSet.has(path) || byPath.has(path)),
  );
  const coveredPaths = new Set(chapters.flatMap((ch) => ch.files));
  const extraVisible = visible.filter((c) => !coveredPaths.has(c.path));
  const totalChapters = chapters.length + (extraVisible.length > 0 ? 1 : 0);
  const intentText = guide?.intent?.trim();

  return (
    <View style={styles.container}>
      {notes.length > 0 ? (
        <View style={styles.notesCard}>
          <View style={styles.notesHead}>
            <View style={styles.notesHeadLeft}>
              <View style={styles.notesDot} />
              <Text style={styles.notesTitle}>
                {notes.length === 1 ? "1 review note queued" : `${notes.length} review notes queued`}
              </Text>
            </View>
            <MotionPressable onPress={onClearNotes} hitSlop={8} pressedScale={0.95}>
              <Text style={styles.notesClear}>Clear</Text>
            </MotionPressable>
          </View>
          {notes.map((note) => (
            <View key={note.id} style={styles.noteRow}>
              <View style={styles.noteRowHead}>
                <Text style={styles.noteLoc} numberOfLines={1}>
                  {formatLocationPill(note.path, note.startLine, note.endLine)}
                </Text>
                <MotionPressable
                  onPress={() => onRemoveNote(note.id)}
                  hitSlop={8}
                  pressedScale={0.9}
                  accessibilityRole="button"
                  accessibilityLabel="Remove review note"
                >
                  <Feather name="x" size={14} color={color.muted} />
                </MotionPressable>
              </View>
              <Text style={styles.noteBody}>{note.text}</Text>
            </View>
          ))}
        </View>
      ) : (
        <>
          <Text style={styles.headline}>
            {guide?.headline || (guideLoading ? "Preparing review guide…" : "Changes ready to review")}
          </Text>
          {intentText ? (
            <View style={styles.intentRow}>
              <Text style={styles.intentTag}>Goal</Text>
              <Text style={styles.intentText} numberOfLines={2}>
                {intentText}
              </Text>
            </View>
          ) : null}
          <View style={styles.metaBar}>
            <View style={styles.metaLeft}>
              {testsPassed ? (
                <View style={styles.testsBadge}>
                  <Feather name="check" size={13} color={color.ok} />
                  <Text style={styles.testsText}>Tests pass</Text>
                </View>
              ) : null}
              {testsPassed && hiddenCount > 0 ? <Text style={styles.metaDot}>·</Text> : null}
              {hiddenCount > 0 ? (
                <MotionPressable onPress={onOpenFilter} style={styles.hiddenBtn} pressedScale={0.96}>
                  <Text style={styles.hiddenText}>{hiddenCount} hidden</Text>
                  <Feather name="chevron-down" size={13} color={color.muted} />
                </MotionPressable>
              ) : breakdown.tests.files > 0 || breakdown.generated.files > 0 ? (
                <MotionPressable onPress={onOpenFilter} style={styles.hiddenBtn} pressedScale={0.96}>
                  <Text style={styles.hiddenText}>All groups</Text>
                  <Feather name="chevron-down" size={13} color={color.muted} />
                </MotionPressable>
              ) : null}
            </View>
            <ModePill mode={mode} onChange={onModeChange} styles={styles} />
          </View>
        </>
      )}

      {guideLoading && !guide ? (
        <View style={styles.guideLoadingRow}>
          <Loader size={11} />
          <Text style={styles.guideLoadingText}>Organizing changes into chapters…</Text>
        </View>
      ) : null}

      {chapters.map((chapter, idx) => {
        const chapterFiles = chapter.files
          .map((p) => byPath.get(p))
          .filter((c): c is WorkspaceChange => Boolean(c));
        const reviewedCount = chapterFiles.filter(isLooked).length;
        const chapterDone = chapterFiles.length > 0 && reviewedCount === chapterFiles.length;
        const summarySegments = splitNarrativeLinks(chapter.summary, chapter.links);
        const mechanismSegments = chapter.mechanism ? splitNarrativeLinks(chapter.mechanism, chapter.links) : [];
        const indexLabel = `${String(idx + 1).padStart(2, "0")} / ${String(Math.max(totalChapters, 1)).padStart(2, "0")}`;
        const roleLabel = chapter.role === "core" ? "Main" : undefined;

        const toggleChapterReviewed = () => {
          if (!session || chapterFiles.length === 0) return;
          const nextValue = !chapterDone;
          for (const chFile of chapterFiles) {
            setLooked(session.id, chFile, nextValue);
          }
        };

        return (
          <View key={chapter.id} style={styles.card}>
            <View style={styles.chapterBody}>
              <View style={styles.chapterTop}>
                <View style={styles.chapterTopLeft}>
                  <Text style={styles.chapterIndex}>{indexLabel}</Text>
                  {roleLabel ? <Text style={styles.chapterRole}>· {roleLabel}</Text> : null}
                </View>
                {chapterFiles.length > 0 ? (
                  <MotionPressable
                    onPress={toggleChapterReviewed}
                    hitSlop={8}
                    pressedScale={0.94}
                    style={styles.chapterReviewBtn}
                    accessibilityRole="checkbox"
                    accessibilityState={{ checked: chapterDone }}
                  >
                    <View style={[styles.smallCheckBox, chapterDone && styles.checkBoxDone]}>
                      {chapterDone ? <Feather name="check" size={10} color="#FFFFFF" /> : null}
                    </View>
                    <Text style={[styles.chapterReviewed, chapterDone && styles.chapterReviewedDone]}>
                      {chapterDone ? "Reviewed" : `${reviewedCount}/${chapterFiles.length}`}
                    </Text>
                  </MotionPressable>
                ) : null}
              </View>

              <Text style={[styles.chapterTitle, chapterDone && styles.fileNameDone]}>{chapter.title}</Text>

              {!chapterDone ? (
                <>
                  {summarySegments.length > 0 ? (
                    <Text style={styles.chapterSummary}>
                      {summarySegments.map((seg, segIdx) =>
                        seg.kind === "text" ? (
                          <Text key={segIdx}>{seg.text}</Text>
                        ) : (
                          <Text
                            key={segIdx}
                            onPress={() => onOpenLink(chapter, seg.link)}
                            style={seg.primary ? styles.linkPrimary : styles.linkSecondary}
                            accessibilityRole="link"
                          >
                            {seg.text}
                          </Text>
                        ),
                      )}
                    </Text>
                  ) : null}

                  {mechanismSegments.length > 0 ? (
                    <Text style={styles.chapterMechanism}>
                      {mechanismSegments.map((seg, segIdx) =>
                        seg.kind === "text" ? (
                          <Text key={segIdx}>{seg.text}</Text>
                        ) : (
                          <Text
                            key={segIdx}
                            onPress={() => onOpenLink(chapter, seg.link)}
                            style={seg.primary ? styles.linkPrimary : styles.linkSecondary}
                            accessibilityRole="link"
                          >
                            {seg.text}
                          </Text>
                        ),
                      )}
                    </Text>
                  ) : null}

                  {chapter.watchOut ? (
                    <MotionPressable
                      onPress={() => onOpenWatchOut(chapter, chapter.watchOut!)}
                      style={styles.watchOutCard}
                      pressedScale={0.99}
                      accessibilityRole="button"
                    >
                      <View style={styles.watchOutHead}>
                        <View style={styles.watchOutHeadLeft}>
                          <View style={styles.notesDot} />
                          <Text style={styles.watchOutTitle}>Worth checking</Text>
                        </View>
                        <Text style={styles.watchOutLoc} numberOfLines={1}>
                          {(() => {
                            const file = splitChangePath(chapter.watchOut.path).name;
                            const s = chapter.watchOut.startLine;
                            const e = chapter.watchOut.endLine;
                            if (!s || s <= 0) return file;
                            return e && e > s ? `${file}:${s}–${e}` : `${file}:${s}`;
                          })()}
                        </Text>
                      </View>
                      <Text style={styles.watchOutText}>{chapter.watchOut.text}</Text>
                    </MotionPressable>
                  ) : null}
                </>
              ) : null}
            </View>

            {!chapterDone
              ? chapterFiles.map((change) => {
                const checked = isLooked(change);
                const hasNote = notedPaths.has(change.path);
                const { name, shortDir } = splitChangePath(change.path);
                const hunkCount = chapter.fileHunks?.[change.path]?.length ?? 0;
                return (
                  <View key={change.path} style={[styles.fileRow, styles.divided]}>
                    <MotionPressable
                      onPress={() => session && setLooked(session.id, change, !checked)}
                      hitSlop={10}
                      pressedScale={0.9}
                      style={[styles.checkBox, checked && styles.checkBoxDone]}
                      accessibilityRole="checkbox"
                      accessibilityState={{ checked }}
                      accessibilityLabel={`Mark ${name} as reviewed`}
                    >
                      {checked ? <Feather name="check" size={12} color="#FFFFFF" /> : null}
                    </MotionPressable>
                    <MotionPressable
                      onPress={() => onOpenFile(change, chapter)}
                      style={styles.fileOpen}
                      pressedScale={0.99}
                    >
                      <View style={styles.fileMain}>
                        <Text style={[styles.fileName, checked && styles.fileNameDone]} numberOfLines={1}>
                          {name}
                        </Text>
                        {hunkCount > 1 ? (
                          <Text style={styles.fileShortDir} numberOfLines={1}>{hunkCount} hunks</Text>
                        ) : shortDir ? (
                          <Text style={styles.fileShortDir} numberOfLines={1}>{shortDir}</Text>
                        ) : null}
                      </View>
                      {hasNote ? <View style={styles.fileNoteDot} /> : null}
                      <FileDelta added={change.added} removed={change.removed} styles={styles} />
                      <Feather name="chevron-right" size={14} color={color.faint} />
                    </MotionPressable>
                  </View>
                );
              })
              : null}
          </View>
        );
      })}

      {extraVisible.length > 0 ? (
        <View style={styles.card}>
          <View style={styles.chapterBody}>
            <View style={styles.chapterTop}>
              <Text style={styles.chapterIndex}>
                {String(chapters.length + 1).padStart(2, "0")} / {String(totalChapters).padStart(2, "0")}
              </Text>
              <Text style={styles.chapterReviewed}>
                {extraVisible.filter(isLooked).length} of {extraVisible.length} reviewed
              </Text>
            </View>
            <Text style={styles.chapterTitle}>
              {extraVisible.every((c) => resolveChangeCategory(c) === "tests")
                ? "Tests"
                : extraVisible.every((c) => resolveChangeCategory(c) === "generated")
                  ? "Generated files"
                  : "Other included files"}
            </Text>
          </View>
          {extraVisible.map((change) => {
            const checked = isLooked(change);
            const hasNote = notedPaths.has(change.path);
            const { name, shortDir } = splitChangePath(change.path);
            return (
              <View key={change.path} style={[styles.fileRow, styles.divided]}>
                <MotionPressable
                  onPress={() => session && setLooked(session.id, change, !checked)}
                  hitSlop={10}
                  pressedScale={0.9}
                  style={[styles.checkBox, checked && styles.checkBoxDone]}
                >
                  {checked ? <Feather name="check" size={12} color="#FFFFFF" /> : null}
                </MotionPressable>
                <MotionPressable
                  onPress={() => onOpenFile(change)}
                  style={styles.fileOpen}
                  pressedScale={0.99}
                >
                  <View style={styles.fileMain}>
                    <Text style={[styles.fileName, checked && styles.fileNameDone]} numberOfLines={1}>
                      {name}
                    </Text>
                    {shortDir ? <Text style={styles.fileShortDir} numberOfLines={1}>{shortDir}</Text> : null}
                  </View>
                  {hasNote ? <View style={styles.fileNoteDot} /> : null}
                  <FileDelta added={change.added} removed={change.removed} styles={styles} />
                  <Feather name="chevron-right" size={14} color={color.faint} />
                </MotionPressable>
              </View>
            );
          })}
        </View>
      ) : null}
    </View>
  );
}

/**
 * Sticky Guided Review footer with equal 1/2 : 1/2 pill buttons
 * matching Mobile 1, Mobile 4, Mobile 6, and Mobile 7.
 */
export function GuidedReviewFooter({
  session,
  git,
  changes,
  notesCount,
  busy,
  problem,
  onAsk,
  onOpenCommit,
  onSendNotes,
  onPush,
  onCreatePR,
}: {
  session?: Session;
  git: GitState | null;
  changes: WorkspaceChange[];
  notesCount: number;
  busy: string | null;
  problem: string;
  onAsk(): void;
  onOpenCommit(): void;
  onSendNotes(): void;
  onPush(): void;
  /** Opens a pull request from the branch, as the Mac's Create PR does. */
  onCreatePR(): void;
}) {
  const styles = useStyles(makeStyles);
  const { color } = useTheme();
  const breakdown = computeReviewBreakdown(changes);
  const ahead = git?.ahead ?? 0;
  // Pushed, with work the default branch lacks: the next step is a PR.
  const prReady = changes.length === 0 && canCreatePR(git);
  const prURL = pullRequestURL(git);

  if (session?.state === "busy") return null;
  if (changes.length === 0 && ahead === 0 && notesCount === 0 && !problem && !git?.done && !prReady) {
    return null;
  }
  const aheadOfDefault = git?.aheadOfDefault ?? 0;

  const agentName = session ? agentLabel(session.kind).name : "The agent";
  const hasNotes = notesCount > 0;

  const noteLine = problem
    ? problem
    : hasNotes
      ? `${agentName} gets ${notesCount === 1 ? "this note" : `all ${notesCount} notes`} with exact file & line context`
      : git?.done === "committed" && git.commit
        ? `Committed ${git.commit}${git.message ? ` · ${git.message}` : ""}`
        : prURL
          ? "Pull request open on GitHub"
          : prReady
            ? `${git?.done === "pushed" ? "Pushed · " : ""}${aheadOfDefault === 1 ? "1 commit" : `${aheadOfDefault} commits`} not on ${git?.defaultBranch || "the default branch"} yet`
            : git?.done === "pushed"
              ? "Pushed"
              : changes.length > 0
            ? `${ahead > 0 ? `${ahead} unpushed` : "Nothing is pushed"} · ${
                breakdown.code.files > 0
                  ? `${breakdown.code.files} code ${breakdown.code.files === 1 ? "file" : "files"} ready`
                  : `${changes.length} ${changes.length === 1 ? "file" : "files"} ready`
              }`
            : ahead > 0
              ? `${ahead === 1 ? "1 commit" : `${ahead} commits`} not pushed`
              : "Up to date";

  return (
    <View style={styles.footer}>
      <View style={styles.footerRow}>
        {hasNotes ? (
          <>
            <MotionPressable
              onPress={onOpenCommit}
              disabled={Boolean(busy) || changes.length === 0}
              pressedScale={0.96}
              style={[styles.footerBtn, styles.footerBtnOutline, changes.length === 0 && styles.dim]}
              accessibilityRole="button"
            >
              <Text style={styles.footerBtnOutlineText} numberOfLines={1}>Commit anyway</Text>
            </MotionPressable>
            <MotionPressable
              onPress={onSendNotes}
              disabled={Boolean(busy)}
              pressedScale={0.96}
              style={[styles.footerBtn, styles.footerBtnAccent]}
              accessibilityRole="button"
            >
              <Text style={styles.footerBtnAccentText} numberOfLines={1}>
                Send {notesCount} {notesCount === 1 ? "note" : "notes"}
              </Text>
            </MotionPressable>
          </>
        ) : (
          <>
            <MotionPressable
              onPress={onAsk}
              pressedScale={0.96}
              style={[styles.footerBtn, styles.footerBtnOutline]}
              accessibilityRole="button"
            >
              <Text style={styles.footerBtnOutlineText} numberOfLines={1}>Ask for changes</Text>
            </MotionPressable>
            {changes.length > 0 ? (
              <MotionPressable
                onPress={onOpenCommit}
                disabled={Boolean(busy)}
                pressedScale={0.96}
                style={[styles.footerBtn, styles.footerBtnPrimary, Boolean(busy) && styles.dim]}
                accessibilityRole="button"
              >
                {busy ? <ActivityIndicator size="small" color={color.onPrimary} /> : null}
                <Text style={styles.footerBtnPrimaryText} numberOfLines={1}>
                  {busy ?? "Commit changes"}
                </Text>
              </MotionPressable>
            ) : ahead > 0 ? (
              <MotionPressable
                onPress={onPush}
                disabled={Boolean(busy)}
                pressedScale={0.96}
                style={[styles.footerBtn, styles.footerBtnPrimary, Boolean(busy) && styles.dim]}
                accessibilityRole="button"
              >
                {busy ? <ActivityIndicator size="small" color={color.onPrimary} /> : null}
                <Text style={styles.footerBtnPrimaryText} numberOfLines={1}>
                  {busy ?? "Push"}
                </Text>
              </MotionPressable>
            ) : prURL ? (
              <MotionPressable
                onPress={() => void Linking.openURL(prURL)}
                pressedScale={0.96}
                style={[styles.footerBtn, styles.footerBtnPrimary]}
                accessibilityRole="link"
                accessibilityHint="Opens the pull request in your browser"
              >
                <Feather name="external-link" size={14} color={color.onPrimary} />
                <Text style={styles.footerBtnPrimaryText} numberOfLines={1}>
                  View pull request
                </Text>
              </MotionPressable>
            ) : prReady ? (
              <MotionPressable
                onPress={onCreatePR}
                disabled={Boolean(busy)}
                pressedScale={0.96}
                style={[styles.footerBtn, styles.footerBtnPrimary, Boolean(busy) && styles.dim]}
                accessibilityRole="button"
                accessibilityHint={`Opens a pull request into ${git?.defaultBranch || "the default branch"} on GitHub`}
              >
                {busy ? <ActivityIndicator size="small" color={color.onPrimary} /> : null}
                <Text style={styles.footerBtnPrimaryText} numberOfLines={1}>
                  {busy ?? "Create PR"}
                </Text>
              </MotionPressable>
            ) : null}
          </>
        )}
      </View>
      <Text style={[styles.footerCaption, problem ? { color: color.errorText } : null]} numberOfLines={2}>
        {noteLine}
      </Text>
    </View>
  );
}

function ModePill({
  mode,
  onChange,
  styles,
}: {
  mode: ReviewMode;
  onChange(mode: ReviewMode): void;
  styles: ReturnType<typeof makeStyles>;
}) {
  return (
    <View style={styles.modeTrack} accessibilityRole="tablist">
      <MotionPressable
        onPress={() => onChange("guide")}
        style={[styles.modeBtn, mode === "guide" && styles.modeBtnActive]}
        pressedScale={0.96}
        accessibilityRole="tab"
        accessibilityState={{ selected: mode === "guide" }}
      >
        <Text style={[styles.modeText, mode === "guide" && styles.modeTextActive]}>Guide</Text>
      </MotionPressable>
      <MotionPressable
        onPress={() => onChange("diff")}
        style={[styles.modeBtn, mode === "diff" && styles.modeBtnActive]}
        pressedScale={0.96}
        accessibilityRole="tab"
        accessibilityState={{ selected: mode === "diff" }}
      >
        <Text style={[styles.modeText, mode === "diff" && styles.modeTextActive]}>Diff</Text>
      </MotionPressable>
    </View>
  );
}

function DiffFileRow({
  change,
  checked,
  hasNote,
  compact,
  divided,
  onToggle,
  onPress,
  styles,
}: {
  change: WorkspaceChange;
  checked: boolean;
  hasNote: boolean;
  compact?: boolean;
  divided?: boolean;
  onToggle(): void;
  onPress(): void;
  styles: ReturnType<typeof makeStyles>;
}) {
  const { color } = useTheme();
  const { name, dir } = splitChangePath(change.path);
  return (
    <View style={[styles.fileRow, divided && styles.divided]}>
      {!compact ? (
        <MotionPressable
          onPress={onToggle}
          hitSlop={10}
          pressedScale={0.9}
          style={[styles.checkBox, checked && styles.checkBoxDone]}
          accessibilityRole="checkbox"
          accessibilityState={{ checked }}
        >
          {checked ? <Feather name="check" size={12} color="#FFFFFF" /> : null}
        </MotionPressable>
      ) : null}
      <MotionPressable
        onPress={onPress}
        style={[styles.fileOpen, compact && styles.fileOpenCompact]}
        pressedScale={0.99}
      >
        <View style={styles.diffFileText}>
          <Text style={[styles.fileName, checked && styles.fileNameDone]} numberOfLines={1}>
            {name}
          </Text>
          {!compact && dir ? (
            <Text style={styles.fileFullDir} numberOfLines={1}>{dir}</Text>
          ) : null}
        </View>
        {hasNote ? <View style={styles.fileNoteDot} /> : null}
        <FileDelta added={change.added} removed={change.removed} styles={styles} />
        <Feather name="chevron-right" size={14} color={color.faint} />
      </MotionPressable>
    </View>
  );
}

function FileDelta({
  added,
  removed,
  styles,
  muted,
}: {
  added?: number;
  removed?: number;
  styles: ReturnType<typeof makeStyles>;
  muted?: boolean;
}) {
  const { color } = useTheme();
  const a = added ?? 0;
  const r = removed ?? 0;
  if (a === 0 && r === 0) return null;
  return (
    <Text style={styles.delta}>
      {a > 0 ? <Text style={{ color: muted ? color.muted : color.added }}>+{a}</Text> : null}
      {a > 0 && r > 0 ? "  " : ""}
      {r > 0 ? <Text style={{ color: muted ? color.faint : color.removed }}>−{r}</Text> : null}
    </Text>
  );
}

function sumDeltas(list: WorkspaceChange[]): { added: number; removed: number } {
  let added = 0;
  let removed = 0;
  for (const item of list) {
    added += item.added ?? 0;
    removed += item.removed ?? 0;
  }
  return { added, removed };
}

const makeStyles = (c: Palette) =>
  StyleSheet.create({
    container: { gap: 14, paddingTop: 14 },
    workingRow: { flexDirection: "row", alignItems: "center", gap: 9, paddingHorizontal: 4, paddingTop: 10 },
    workingTitle: { ...font.sansBold, fontSize: scaled(16), color: c.text },
    workingBody: { ...font.sans, fontSize: scaled(14), lineHeight: scaled(20), color: c.muted, paddingHorizontal: 4 },
    emptyWrap: { paddingHorizontal: 4, paddingTop: 20, gap: 8 },
    emptyBody: { ...font.sans, fontSize: scaled(14), lineHeight: scaled(20), color: c.subtle },
    headline: {
      ...font.sansBold,
      fontSize: scaled(21.5),
      lineHeight: scaled(26.5),
      letterSpacing: -0.4,
      color: c.text,
      paddingHorizontal: 2,
    },
    intentRow: {
      flexDirection: "row",
      alignItems: "flex-start",
      gap: 7,
      paddingHorizontal: 2,
      marginTop: -6,
    },
    intentTag: {
      ...font.monoMedium,
      fontSize: scaled(10.5),
      color: c.faint,
      backgroundColor: c.fill,
      paddingHorizontal: 6,
      paddingVertical: 2,
      borderRadius: 5,
      overflow: "hidden",
      marginTop: 1,
    },
    intentText: {
      flex: 1,
      ...font.sans,
      fontSize: scaled(13),
      lineHeight: scaled(18),
      color: c.muted,
    },
    metaBar: {
      flexDirection: "row",
      alignItems: "center",
      justifyContent: "space-between",
      gap: 10,
      paddingHorizontal: 2,
    },
    metaLeft: { flexDirection: "row", alignItems: "center", gap: 7, flex: 1, flexWrap: "wrap" },
    testsBadge: { flexDirection: "row", alignItems: "center", gap: 4 },
    testsText: { ...font.sansMedium, fontSize: scaled(13), color: c.ok },
    metaDot: { ...font.sans, fontSize: scaled(13), color: c.faint },
    hiddenBtn: {
      flexDirection: "row",
      alignItems: "center",
      gap: 3,
      borderBottomWidth: 1,
      borderBottomColor: c.outline,
      paddingBottom: 1,
    },
    hiddenText: { ...font.sansMedium, fontSize: scaled(13), color: c.textSecondary },
    modeTrack: {
      flexDirection: "row",
      alignItems: "center",
      padding: 3,
      borderRadius: 11,
      backgroundColor: c.fill,
      borderWidth: 1,
      borderColor: c.cardEdge,
    },
    modeBtn: {
      paddingHorizontal: 11,
      paddingVertical: 5,
      borderRadius: 8,
    },
    modeBtnActive: {
      backgroundColor: c.card,
    },
    modeText: { ...font.sansMedium, fontSize: scaled(12.5), color: c.muted },
    modeTextActive: { color: c.text },
    guideLoadingRow: {
      flexDirection: "row",
      alignItems: "center",
      gap: 8,
      paddingHorizontal: 4,
    },
    guideLoadingText: { ...font.sans, fontSize: scaled(13), color: c.muted },
    notesCard: {
      borderRadius: 18,
      borderWidth: 1,
      borderColor: c.needsYouEdge,
      backgroundColor: c.needsYouWash,
      overflow: "hidden",
    },
    notesHead: {
      flexDirection: "row",
      alignItems: "center",
      justifyContent: "space-between",
      paddingHorizontal: 15,
      paddingVertical: 12,
    },
    notesHeadLeft: { flexDirection: "row", alignItems: "center", gap: 8 },
    notesDot: { width: 8, height: 8, borderRadius: 4, backgroundColor: c.needsYou },
    notesTitle: { ...font.sansBold, fontSize: scaled(14), color: c.needsYouText },
    notesClear: { ...font.sansMedium, fontSize: scaled(13), color: c.muted },
    noteRow: {
      borderTopWidth: StyleSheet.hairlineWidth,
      borderTopColor: c.needsYouEdge,
      paddingHorizontal: 15,
      paddingVertical: 11,
      gap: 5,
    },
    noteRowHead: { flexDirection: "row", alignItems: "center", justifyContent: "space-between", gap: 8 },
    noteLoc: { ...font.monoMedium, fontSize: scaled(12.5), color: c.needsYouText, flex: 1 },
    noteBody: { ...font.sans, fontSize: scaled(13.5), lineHeight: scaled(19), color: c.text },
    card: {
      backgroundColor: c.card,
      borderRadius: 18,
      borderWidth: 1,
      borderColor: c.cardEdge,
      overflow: "hidden",
    },
    chapterBody: { paddingHorizontal: 16, paddingVertical: 14, gap: 6 },
    chapterTop: { flexDirection: "row", alignItems: "center", justifyContent: "space-between", gap: 8 },
    chapterTopLeft: { flexDirection: "row", alignItems: "center", gap: 6 },
    chapterIndex: { ...font.mono, fontSize: scaled(11.5), color: c.faint, letterSpacing: 0.4 },
    chapterRole: { ...font.sansMedium, fontSize: scaled(11.5), color: c.muted },
    chapterReviewBtn: { flexDirection: "row", alignItems: "center", gap: 6 },
    smallCheckBox: {
      width: 16,
      height: 16,
      borderRadius: 5,
      borderWidth: 1.4,
      borderColor: c.outline,
      alignItems: "center",
      justifyContent: "center",
    },
    chapterReviewed: { ...font.sans, fontSize: scaled(12), color: c.muted },
    chapterReviewedDone: { color: c.ok },
    chapterTitle: { ...font.sansBold, fontSize: scaled(16), lineHeight: scaled(21), letterSpacing: -0.2, color: c.text },
    chapterSummary: { ...font.sans, fontSize: scaled(14), lineHeight: scaled(21), color: c.textSecondary, marginTop: 2 },
    chapterMechanism: { ...font.sans, fontSize: scaled(13.5), lineHeight: scaled(20), color: c.muted, marginTop: 2 },
    watchOutCard: {
      marginTop: 6,
      borderRadius: 12,
      borderWidth: 1,
      borderColor: c.needsYouEdge,
      backgroundColor: c.needsYouWash,
      paddingHorizontal: 12,
      paddingVertical: 10,
      gap: 4,
    },
    watchOutHead: { flexDirection: "row", alignItems: "center", justifyContent: "space-between", gap: 8 },
    watchOutHeadLeft: { flexDirection: "row", alignItems: "center", gap: 6 },
    watchOutTitle: { ...font.sansBold, fontSize: scaled(12.5), color: c.needsYouText },
    watchOutLoc: {
      ...font.mono,
      fontSize: scaled(11),
      color: c.needsYouText,
      textDecorationLine: "underline",
      textDecorationColor: c.needsYouEdge,
    },
    watchOutText: { ...font.sans, fontSize: scaled(13), lineHeight: scaled(18.5), color: c.text },
    linkPrimary: {
      color: c.text,
      textDecorationLine: "underline",
      textDecorationColor: c.needsYou,
    },
    linkSecondary: {
      color: c.text,
      textDecorationLine: "underline",
      textDecorationColor: c.outline,
    },
    divided: { borderTopWidth: StyleSheet.hairlineWidth, borderTopColor: c.divider },
    fileRow: { flexDirection: "row", alignItems: "center", paddingLeft: 14 },
    checkBox: {
      width: 20,
      height: 20,
      borderRadius: 6,
      borderWidth: 1.5,
      borderColor: c.outline,
      alignItems: "center",
      justifyContent: "center",
    },
    checkBoxDone: {
      backgroundColor: c.ok,
      borderColor: c.ok,
    },
    fileOpen: {
      flex: 1,
      flexDirection: "row",
      alignItems: "center",
      gap: 10,
      paddingVertical: 12,
      paddingLeft: 12,
      paddingRight: 14,
      minWidth: 0,
    },
    fileOpenCompact: { paddingLeft: 2 },
    fileMain: { flex: 1, flexDirection: "row", alignItems: "baseline", gap: 7, minWidth: 0 },
    diffFileText: { flex: 1, minWidth: 0, gap: 2 },
    fileName: { ...font.monoMedium, fontSize: scaled(13.5), color: c.text, flexShrink: 1 },
    fileNameDone: { color: c.quiet },
    fileShortDir: { ...font.sans, fontSize: scaled(12), color: c.faint, flexShrink: 2 },
    fileFullDir: { ...font.mono, fontSize: scaled(11.5), color: c.faint },
    fileNoteDot: { width: 7, height: 7, borderRadius: 4, backgroundColor: c.needsYou },
    delta: { ...font.mono, fontSize: scaled(12.5) },
    diffControls: { flexDirection: "row", alignItems: "center", gap: 10 },
    diffToolRow: { flexDirection: "row", alignItems: "center", justifyContent: "space-between", gap: 8 },
    commentsBtn: { flexDirection: "row", alignItems: "center", gap: 5 },
    commentCountPill: {
      minWidth: 18,
      height: 18,
      borderRadius: 9,
      paddingHorizontal: 5,
      backgroundColor: c.needsYouWash,
      alignItems: "center",
      justifyContent: "center",
    },
    commentCountPillActive: { backgroundColor: c.needsYou },
    commentCountText: { ...font.sansBold, fontSize: scaled(10.5), color: c.needsYouText },
    commentCountTextActive: { color: "#FFFFFF" },
    formatPill: {
      flexDirection: "row",
      alignItems: "center",
      gap: 5,
      height: 32,
      paddingHorizontal: 10,
      borderRadius: 10,
      borderWidth: 1,
      borderColor: c.cardEdge,
      backgroundColor: c.card,
      flexShrink: 1,
    },
    formatPillActive: { backgroundColor: c.fill },
    formatPillText: { ...font.sans, fontSize: scaled(12), color: c.muted },
    formatPillTextActive: { color: c.textSecondary },
    showAllText: { ...font.sansMedium, fontSize: scaled(12), color: c.needsYouText },
    commentFileRow: { paddingHorizontal: 14, paddingVertical: 12, gap: 5 },
    commentFileTop: { flexDirection: "row", alignItems: "center", gap: 8 },
    commentPreview: { ...font.sans, fontSize: scaled(12.5), color: c.muted },
    diffSearch: {
      flex: 1,
      flexDirection: "row",
      alignItems: "center",
      gap: 8,
      height: 36,
      paddingHorizontal: 12,
      borderRadius: 12,
      borderWidth: 1,
      borderColor: c.cardEdge,
      backgroundColor: c.card,
    },
    diffSearchInput: { flex: 1, ...font.sans, fontSize: scaled(13.5), color: c.text, paddingVertical: 0 },
    groupBlock: { gap: 8 },
    groupHead: { flexDirection: "row", alignItems: "center", justifyContent: "space-between", paddingHorizontal: 4 },
    groupLabel: { ...font.monoMedium, fontSize: scaled(11.5), letterSpacing: 0.6, color: c.faint },
    foldedRow: {
      flexDirection: "row",
      alignItems: "center",
      gap: 12,
      paddingHorizontal: 14,
      paddingVertical: 12,
    },
    foldedText: { flex: 1, ...font.sans, fontSize: scaled(13.5), color: c.muted },
    collapsedGroupRow: {
      flexDirection: "row",
      alignItems: "center",
      justifyContent: "space-between",
      paddingHorizontal: 14,
      paddingVertical: 14,
    },
    collapsedRight: { flexDirection: "row", alignItems: "center", gap: 8 },
    footer: { gap: 9 },
    footerRow: { flexDirection: "row", gap: 10 },
    footerBtn: {
      flex: 1,
      height: 50,
      borderRadius: 25,
      flexDirection: "row",
      alignItems: "center",
      justifyContent: "center",
      gap: 8,
      paddingHorizontal: 14,
    },
    footerBtnOutline: {
      borderWidth: 1,
      borderColor: c.cardEdge,
      backgroundColor: c.card,
    },
    footerBtnOutlineText: { ...font.sansBold, fontSize: scaled(14.5), color: c.text },
    footerBtnPrimary: { backgroundColor: c.primary },
    footerBtnPrimaryText: { ...font.sansBold, fontSize: scaled(14.5), color: c.onPrimary },
    footerBtnAccent: { backgroundColor: c.flood },
    footerBtnAccentText: { ...font.sansBold, fontSize: scaled(14.5), color: "#FFFFFF" },
    dim: { opacity: 0.5 },
    footerCaption: { ...font.sans, fontSize: scaled(12), color: c.faint, textAlign: "center" },
  });
