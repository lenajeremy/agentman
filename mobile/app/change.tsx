import * as Clipboard from "expo-clipboard";
import Feather from "@expo/vector-icons/Feather";
import { useLocalSearchParams, useRouter } from "expo-router";
import { type ComponentRef, useEffect, useMemo, useRef, useState } from "react";
import {
  ActivityIndicator,
  Alert,
  ScrollView,
  StyleSheet,
  Text,
  View,
} from "react-native";
import { useSafeAreaInsets } from "react-native-safe-area-context";

import { Loader } from "../components/Loader";
import { MotionPressable } from "../components/MotionPressable";
import { GlassButton } from "../components/home/Glass";
import { TopFade } from "../components/home/TopFade";
import { FileActionsSheet } from "../components/review/FileActionsSheet";
import { InlineAskSheet } from "../components/review/InlineAskSheet";
import { useStyles, useTheme } from "../lib/appearance";
import {
  changeGaps,
  changeSpan,
  type FileChange,
  fileChanges,
  lineNumber,
  undoOf,
} from "../lib/changes";
import {
  highlightCodeLine,
  pairHunkChangedWords,
  tokenColor,
} from "../lib/code-highlight";
import { askToCompose } from "../lib/compose";
import type { DiffRow } from "../lib/diff";
import { setLooked, useLooked } from "../lib/looked";
import type { WorkspaceChange } from "../lib/protocol";
import {
  composeQuotedMessage,
  findHunkIndexForLine,
  type QueuedReviewNote,
  splitChangePath,
} from "../lib/review-guide";
import { addReviewNote, removeReviewNote, useSessionReview } from "../lib/review-store";
import { useStore } from "../lib/store";
import { agentLabel, font, type Palette, scaled } from "../lib/theme";

/** Agentman's sentences over a diff's changes, kept by diff while the app runs. */
const titled = new Map<string, string[]>();

/** Code's tabs as four spaces: a tab in a line of text is barely a space. */
const untab = (text: string) => text.replace(/\t/g, "    ");

/**
 * Mobile 2 · Link Jump & File Diff, Mobile 3 · Inline Ask Sheet, and
 * Mobile 8 · File Actions Sheet (···).
 */
export default function ChangeScreen() {
  const styles = useStyles(makeStyles);
  const { color } = useTheme();
  const insets = useSafeAreaInsets();
  const router = useRouter();
  const store = useStore();
  const {
    session: sessionParam,
    path: pathParam,
    scope: scopeParam,
    chapterIndex: chapterIndexParam,
    chapterTotal: chapterTotalParam,
    chapterTitle: chapterTitleParam,
    linkText: linkTextParam,
    startLine: startLineParam,
    endLine: endLineParam,
    highlight: highlightParam,
  } = useLocalSearchParams<{
    session?: string;
    path?: string;
    scope?: string;
    chapterIndex?: string;
    chapterTotal?: string;
    chapterTitle?: string;
    linkText?: string;
    startLine?: string;
    endLine?: string;
    highlight?: string;
  }>();

  const sessionId = sessionParam ?? "";
  const path = pathParam ?? "";
  const scope: "uncommitted" | "branch" = scopeParam === "branch" ? "branch" : "uncommitted";
  const session = store.findSession(sessionId);
  const sessionCwd = session?.cwd;
  const agentName = session ? agentLabel(session.kind).name : "Agent";
  const isLooked = useLooked(sessionId);
  const sessionReview = useSessionReview(sessionId);

  const chapterIndex = chapterIndexParam ? Number(chapterIndexParam) : 0;
  const chapterTotal = chapterTotalParam ? Number(chapterTotalParam) : 0;
  const chapterTitle = chapterTitleParam ?? "";
  const linkText = linkTextParam ?? "";
  const linkStart = startLineParam ? Number(startLineParam) : 0;
  const linkEnd = endLineParam ? Number(endLineParam) : 0;
  const highlightToken = highlightParam ?? "";

  const [diff, setDiff] = useState<string | null>(null);
  const [formattingHidden, setFormattingHidden] = useState(0);
  const [showRawDiff, setShowRawDiff] = useState(false);
  const [showWholeFile, setShowWholeFile] = useState(false);
  const [error, setError] = useState("");
  const [list, setList] = useState<WorkspaceChange[]>([]);
  const [titles, setTitles] = useState<string[]>([]);
  const [fileLines, setFileLines] = useState<string[] | null>(null);
  const [opened, setOpened] = useState<Set<number>>(new Set());
  const [reread, setReread] = useState(0);
  const [headerHeight, setHeaderHeight] = useState(0);
  const [footHeight, setFootHeight] = useState(0);
  const [actionsOpen, setActionsOpen] = useState(false);
  const [askTarget, setAskTarget] = useState<{ startLine: number; endLine: number } | null>(null);
  const [selectedLines, setSelectedLines] = useState<{ start: number; end: number } | null>(null);
  const [toast, setToast] = useState("");
  const scrollRef = useRef<ComponentRef<typeof ScrollView>>(null);
  const hunkOffsets = useRef<Record<number, number>>({});
  const scrolledToSpotlight = useRef(false);

  const effectiveIgnoreWhitespace = sessionReview.hideFormatting && !showRawDiff;

  useEffect(() => {
    setShowRawDiff(false);
    setShowWholeFile(false);
  }, [path, sessionId, scope]);

  useEffect(() => {
    if (!sessionId || !path) return;
    let current = true;
    setError("");
    setSelectedLines(null);
    scrolledToSpotlight.current = false;
    hunkOffsets.current = {};
    const diffOpt = {
      ...(scope === "branch" ? { scope: "branch" as const } : {}),
      ...(effectiveIgnoreWhitespace ? { ignoreWhitespace: true } : {}),
    };
    const scopeOpt = scope === "branch" ? { scope: "branch" as const } : undefined;
    store
      .workspace(sessionId, "file_diff", path, undefined, diffOpt)
      .then((result) => {
        if (!current) return;
        setDiff(result.diff ?? "");
        setFormattingHidden(result.formattingHidden ?? 0);
      })
      .catch((reason: Error) => {
        if (current) setError(reason.message.charAt(0).toUpperCase() + reason.message.slice(1));
      });
    store
      .workspace(sessionId, "list_changes", "", undefined, scopeOpt)
      .then((result) => {
        if (current) setList(result.changes ?? []);
      })
      .catch(() => {});
    setFileLines(null);
    setOpened(new Set());
    return () => {
      current = false;
    };
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [sessionId, sessionCwd, path, scope, reread, effectiveIgnoreWhitespace, store.daemonOnline]);

  const changes = useMemo(() => (diff ? fileChanges(diff) : []), [diff]);
  const binary = Boolean(diff && /^Binary files .* differ$/m.test(diff));
  const spotlightIndex = useMemo(
    () => (linkStart > 0 ? findHunkIndexForLine(changes, linkStart, linkEnd || linkStart) : -1),
    [changes, linkStart, linkEnd],
  );
  const fileNotes = useMemo(
    () => sessionReview.notes.filter((note) => note.path === path),
    [sessionReview.notes, path],
  );
  const watchOutLines = useMemo(() => {
    const lines = new Set<number>();
    const guide = sessionReview.guide?.guide;
    for (const ch of guide?.chapters ?? []) {
      const wo = ch.watchOut;
      if (wo && wo.path === path && wo.startLine && wo.startLine > 0) {
        const end = Math.max(wo.startLine, wo.endLine ?? wo.startLine);
        for (let l = wo.startLine; l <= end; l += 1) lines.add(l);
      }
    }
    return lines;
  }, [sessionReview.guide?.guide, path]);
  const narrowToComments =
    sessionReview.diffCommentsOnly &&
    !showWholeFile &&
    (fileNotes.length > 0 || watchOutLines.size > 0);
  const visibleHunkIndices = useMemo(() => {
    if (!narrowToComments) return changes.map((_, idx) => idx);
    const matched: number[] = [];
    for (let i = 0; i < changes.length; i += 1) {
      const hits = changes[i].rows.some((row) => {
        const num = lineNumber(row);
        if (!num) return false;
        if (watchOutLines.has(num)) return true;
        return fileNotes.some(
          (n) => n.startLine > 0 && num >= n.startLine && num <= Math.max(n.startLine, n.endLine),
        );
      });
      if (hits) matched.push(i);
    }
    return matched.length > 0 ? matched : changes.map((_, idx) => idx);
  }, [narrowToComments, changes, watchOutLines, fileNotes]);
  const hunkWordDiffs = useMemo(
    () => changes.map((change) => pairHunkChangedWords(change.rows, untab)),
    [changes],
  );
  const notePlacement = useMemo(() => {
    const byKey = new Map<string, QueuedReviewNote[]>();
    const overflow: QueuedReviewNote[] = [];
    for (const note of fileNotes) {
      if (note.startLine <= 0) {
        overflow.push(note);
        continue;
      }
      const start = note.startLine;
      const end = Math.max(start, note.endLine);
      let matchedKey: string | null = null;
      for (let hIdx = 0; hIdx < changes.length; hIdx++) {
        const rows = changes[hIdx].rows;
        for (let rIdx = 0; rIdx < rows.length; rIdx++) {
          const num = lineNumber(rows[rIdx]);
          if (num && num >= start && num <= end) {
            matchedKey = `${hIdx}:${rIdx}`;
          }
        }
      }
      if (matchedKey) {
        const listForLine = byKey.get(matchedKey) ?? [];
        listForLine.push(note);
        byKey.set(matchedKey, listForLine);
      } else {
        overflow.push(note);
      }
    }
    return { byKey, overflow };
  }, [changes, fileNotes]);
  const isLineCommented = (num: number | undefined): boolean => {
    if (!num || fileNotes.length === 0) return false;
    return fileNotes.some(
      (note) => note.startLine > 0 && num >= note.startLine && num <= Math.max(note.startLine, note.endLine),
    );
  };

  useEffect(() => {
    if (!diff || changes.length === 0) {
      setTitles([]);
      return;
    }
    const known = titled.get(diff);
    if (known) {
      setTitles(known);
      return;
    }
    setTitles([]);
    let current = true;
    store
      .ask({ type: "change_titles", path, text: diff }, 60_000)
      .then((reply) => {
        const got = reply.titles ?? [];
        titled.set(diff, got);
        if (current) setTitles(got);
      })
      .catch(() => {});
    return () => {
      current = false;
    };
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [diff]);

  const index = list.findIndex((change) => change.path === path);
  const entry = index >= 0 ? list[index] : undefined;
  const next = index >= 0 ? list[index + 1] : undefined;
  const looked = entry ? isLooked(entry) : false;
  const status = entry?.status ?? "";
  const undoableHunk = scope === "uncommitted" && !/^[AD?]/.test(status.trim());
  const undoableFile = scope === "uncommitted";
  const added = changes.reduce((sum, change) => sum + change.added, 0);
  const removed = changes.reduce((sum, change) => sum + change.removed, 0);
  const { before } = changeGaps(changes, null);
  const { name, dir } = splitChangePath(path);

  const showToast = (msg: string) => {
    setToast(msg);
    setTimeout(() => setToast((cur) => (cur === msg ? "" : cur)), 2000);
  };

  const ensureFileLines = () => {
    if (fileLines !== null) return;
    void store
      .workspace(sessionId, "read_file", path)
      .then((result) => setFileLines((result.text ?? "").replace(/\n$/, "").split("\n")))
      .catch(() => setFileLines([]));
  };

  const openFold = (at: number) => {
    setOpened((shown) => new Set(shown).add(at));
    ensureFileLines();
  };

  const foldableIndices = before
    .map((gap, i) => (i > 0 && gap > 0 ? i : -1))
    .filter((i) => i >= 0);
  const allExpanded =
    foldableIndices.length > 0 && foldableIndices.every((i) => opened.has(i));

  const toggleExpandAll = () => {
    if (allExpanded) {
      setOpened(new Set());
      return;
    }
    setOpened(new Set(foldableIndices));
    ensureFileLines();
  };

  const handleTapLine = (num: number | undefined) => {
    if (!num || num <= 0) return;
    setSelectedLines((prev) => {
      if (!prev) return { start: num, end: num };
      if (prev.start === num && prev.end === num) return null;
      const low = Math.min(prev.start, num);
      const high = Math.max(prev.end, num);
      if (high - low > 60) return { start: num, end: num };
      return { start: low, end: high };
    });
  };

  const handleQuoteInChat = (range?: { startLine?: number; endLine?: number }) => {
    askToCompose(sessionId, {
      quote: {
        path,
        startLine: range?.startLine,
        endLine: range?.endLine,
      },
    });
    router.dismissTo({ pathname: "/session/[id]", params: { id: sessionId } });
  };

  const handleUndoFile = () => {
    Alert.alert(
      `Undo all changes in ${name}?`,
      "This restores the file to HEAD (or deletes it if untracked) on your Mac.",
      [
        { text: "Cancel", style: "cancel" },
        {
          text: "Undo file",
          style: "destructive",
          onPress: () => {
            store
              .ask({ type: "undo_file", sessionId, path }, 20_000)
              .then(() => {
                router.back();
              })
              .catch((reason: Error) => {
                Alert.alert("Could not undo file", reason.message);
              });
          },
        },
      ],
    );
  };

  const sendAskNow = (text: string) => {
    if (!askTarget) return;
    const prompt = composeQuotedMessage(
      { path, startLine: askTarget.startLine, endLine: askTarget.endLine },
      text,
    );
    store.sendMessage(sessionId, prompt, []);
    setSelectedLines(null);
    router.dismissTo({ pathname: "/session/[id]", params: { id: sessionId } });
  };

  const queueNote = (text: string) => {
    if (!askTarget) return;
    addReviewNote(sessionId, {
      path,
      startLine: askTarget.startLine,
      endLine: askTarget.endLine,
      text,
    });
    setSelectedLines(null);
    showToast("Added to review notes");
  };

  const selectedCount = selectedLines ? selectedLines.end - selectedLines.start + 1 : 0;

  return (
    <View style={[styles.page, { paddingTop: insets.top }]}>
      <View
        style={[styles.header, { zIndex: 2 }]}
        onLayout={(event) => setHeaderHeight(event.nativeEvent.layout.height)}
      >
        <GlassButton icon="chevron-left" iconSize={22} label="Back to Guide" onPress={() => router.back()} />
        <View style={styles.headerText}>
          <Text style={styles.title} numberOfLines={1} accessibilityRole="header">
            {name || "File"}
          </Text>
          <Text style={styles.subtitle} numberOfLines={1}>
            {dir ? `${dir} · ` : ""}
            {added > 0 ? <Text style={{ color: color.added }}>{`+${added}`}</Text> : null}
            {added > 0 && removed > 0 ? "  " : ""}
            {removed > 0 ? <Text style={{ color: color.removed }}>{`−${removed}`}</Text> : null}
          </Text>
        </View>
        <GlassButton
          icon="more-horizontal"
          iconSize={18}
          label="File actions"
          onPress={() => setActionsOpen(true)}
        />
      </View>

      {chapterTitle ? (
        <View style={styles.chapterStrip}>
          {chapterIndex > 0 && chapterTotal > 0 ? (
            <Text style={styles.chapterStripIndex}>
              {String(chapterIndex).padStart(2, "0")} / {String(chapterTotal).padStart(2, "0")}
            </Text>
          ) : null}
          <Text style={styles.chapterStripTitle} numberOfLines={1}>
            {chapterTitle}
          </Text>
        </View>
      ) : null}

      {effectiveIgnoreWhitespace && formattingHidden > 0 ? (
        <View style={styles.formatRibbon}>
          <Text style={styles.formatRibbonText} numberOfLines={1}>
            {formattingHidden} formatting-only {formattingHidden === 1 ? "line" : "lines"} hidden
          </Text>
          <MotionPressable onPress={() => setShowRawDiff(true)} hitSlop={8}>
            <Text style={styles.formatRibbonBtn}>Show raw</Text>
          </MotionPressable>
        </View>
      ) : null}

      {narrowToComments && visibleHunkIndices.length < changes.length ? (
        <View style={styles.formatRibbon}>
          <Text style={styles.formatRibbonText} numberOfLines={1}>
            Showing {visibleHunkIndices.length} of {changes.length} hunks (commented)
          </Text>
          <MotionPressable onPress={() => setShowWholeFile(true)} hitSlop={8}>
            <Text style={styles.formatRibbonBtn}>Show whole file</Text>
          </MotionPressable>
        </View>
      ) : null}

      <ScrollView
        ref={scrollRef}
        contentContainerStyle={{ paddingBottom: footHeight + (selectedLines ? 76 : 28) }}
      >
        {error ? (
          <Text style={styles.note}>{error}</Text>
        ) : diff === null ? (
          <View style={styles.loading}>
            <Loader size={12} />
            <Text style={styles.loadingText}>Loading changes…</Text>
          </View>
        ) : binary ? (
          <Text style={styles.note}>Binary file — changes can't be shown here.</Text>
        ) : changes.length === 0 ? (
          effectiveIgnoreWhitespace && formattingHidden > 0 ? (
            <View style={styles.formattingOnlyEmpty}>
              <Text style={styles.note}>
                All {formattingHidden} changed lines in this file are formatting-only.
              </Text>
              <MotionPressable
                onPress={() => setShowRawDiff(true)}
                style={styles.showRawEmptyBtn}
                pressedScale={0.96}
              >
                <Text style={styles.showRawEmptyText}>Show raw diff</Text>
              </MotionPressable>
            </View>
          ) : (
            <Text style={styles.note}>Nothing in this file has changed since its last commit.</Text>
          )
        ) : (
          visibleHunkIndices.map((at) => {
            const change = changes[at];
            const isSpotlight = at === spotlightIndex && Boolean(linkText);
            return (
              <View
                key={`${change.newStart}:${at}`}
                onLayout={(event) => {
                  const y = event.nativeEvent.layout.y;
                  hunkOffsets.current[at] = y;
                  if (isSpotlight && !scrolledToSpotlight.current) {
                    scrolledToSpotlight.current = true;
                    setTimeout(() => {
                      scrollRef.current?.scrollTo({ y: Math.max(0, y - 10), animated: true });
                    }, 100);
                  }
                }}
              >
                {!narrowToComments && at > 0 && before[at] > 0 ? (
                  opened.has(at) ? (
                    <Unchanged
                      path={path}
                      lines={fileLines}
                      from={change.newStart - before[at]}
                      count={before[at]}
                      selected={selectedLines}
                      isCommented={isLineCommented}
                      onTapLine={handleTapLine}
                    />
                  ) : (
                    <MotionPressable
                      onPress={() => openFold(at)}
                      pressedScale={0.98}
                      style={styles.fold}
                      accessibilityRole="button"
                      accessibilityLabel={`Show ${before[at]} unchanged lines`}
                    >
                      <Feather name="code" size={13} color={color.quiet} style={styles.foldMark} />
                      <Text style={styles.foldText}>
                        {before[at] === 1 ? "1 unchanged line" : `${before[at]} unchanged lines`}
                      </Text>
                    </MotionPressable>
                  )
                ) : null}
                <ChangeHead
                  sessionId={sessionId}
                  path={path}
                  change={change}
                  title={titles[at] ?? ""}
                  spotlightLabel={isSpotlight ? `Linked from "${linkText}"` : undefined}
                  undoable={undoableHunk}
                  onAsk={() => {
                    const start = change.newStart;
                    const end = change.newStart + Math.max(change.newCount - 1, 0);
                    setAskTarget({ startLine: start, endLine: end });
                  }}
                  onUndone={() => setReread((value) => value + 1)}
                />
                {change.rows.map((row, lineIdx) => {
                  const num = lineNumber(row);
                  const isSelected = Boolean(
                    selectedLines && num && num >= selectedLines.start && num <= selectedLines.end,
                  );
                  const isCommented = isLineCommented(num);
                  const isWatchOut = Boolean(num && watchOutLines.has(num));
                  const showWatchOutBadge = Boolean(
                    isWatchOut && num && !watchOutLines.has(num - 1),
                  );
                  const lineNotes = notePlacement.byKey.get(`${at}:${lineIdx}`);
                  const changedRange = hunkWordDiffs[at]?.get(lineIdx);
                  return (
                    <View key={lineIdx}>
                      <Line
                        path={path}
                        row={row}
                        selected={isSelected}
                        commented={isCommented}
                        watchOut={isWatchOut}
                        showWatchOutBadge={showWatchOutBadge}
                        changedRange={changedRange}
                        highlight={isSpotlight ? highlightToken : undefined}
                        onPress={() => handleTapLine(num)}
                      />
                      {lineNotes && lineNotes.length > 0 ? (
                        <InlineNotesCard
                          notes={lineNotes}
                          onReply={(note) =>
                            setAskTarget({ startLine: note.startLine, endLine: Math.max(note.startLine, note.endLine) })
                          }
                          onRemove={(id) => removeReviewNote(sessionId, id)}
                        />
                      ) : null}
                    </View>
                  );
                })}
              </View>
            );
          })
        )}
        {notePlacement.overflow.length > 0 ? (
          <View style={styles.overflowNotes}>
            <InlineNotesCard
              notes={notePlacement.overflow}
              onReply={(note) =>
                setAskTarget({ startLine: note.startLine, endLine: Math.max(note.startLine, note.endLine) })
              }
              onRemove={(id) => removeReviewNote(sessionId, id)}
            />
          </View>
        ) : null}
      </ScrollView>

      {headerHeight > 0 ? <TopFade top={insets.top + headerHeight} /> : null}

      {toast ? (
        <View style={[styles.toast, { bottom: footHeight + 14 }]} pointerEvents="none">
          <Text style={styles.toastText}>{toast}</Text>
        </View>
      ) : null}

      {selectedLines ? (
        <View style={[styles.selectBar, { bottom: footHeight + 10 }]}>
          <Text style={styles.selectBarText} numberOfLines={1}>
            {selectedCount === 1
              ? `Line ${selectedLines.start} selected`
              : `${selectedCount} lines selected (${selectedLines.start}–${selectedLines.end})`}
          </Text>
          <MotionPressable
            onPress={() =>
              handleQuoteInChat({ startLine: selectedLines.start, endLine: selectedLines.end })
            }
            style={styles.selectChip}
            pressedScale={0.95}
          >
            <Text style={styles.selectChipText}>Quote</Text>
          </MotionPressable>
          <MotionPressable
            onPress={() =>
              setAskTarget({ startLine: selectedLines.start, endLine: selectedLines.end })
            }
            style={[styles.selectChip, styles.selectChipPrimary]}
            pressedScale={0.95}
          >
            <Text style={styles.selectChipPrimaryText}>Ask</Text>
          </MotionPressable>
          <MotionPressable
            onPress={() => setSelectedLines(null)}
            hitSlop={8}
            accessibilityLabel="Clear selection"
          >
            <Feather name="x" size={16} color={color.muted} />
          </MotionPressable>
        </View>
      ) : null}

      {/* Equal 1/2 : 1/2 bottom bar matching Mobile 2 */}
      <View
        style={[styles.foot, { paddingBottom: Math.max(insets.bottom, 12) }]}
        onLayout={(event) => setFootHeight(event.nativeEvent.layout.height)}
      >
        <MotionPressable
          onPress={() => entry && setLooked(sessionId, entry, !looked)}
          disabled={!entry}
          pressedScale={0.97}
          style={[styles.footBtn, styles.looked, !entry && styles.dim]}
          accessibilityRole="checkbox"
          accessibilityState={{ checked: looked, disabled: !entry }}
          accessibilityLabel="Mark reviewed"
        >
          <View style={[styles.box, looked && styles.boxOn]}>
            {looked ? <Feather name="check" size={12} color="#FFFFFF" /> : null}
          </View>
          <Text style={styles.lookedText} numberOfLines={1}>
            {looked ? "Reviewed" : "Mark reviewed"}
          </Text>
        </MotionPressable>
        <MotionPressable
          onPress={() =>
            next
              ? router.replace({
                  pathname: "/change",
                  params: {
                    session: sessionId,
                    path: next.path,
                    ...(scope === "branch" ? { scope: "branch" } : {}),
                  },
                })
              : router.back()
          }
          pressedScale={0.96}
          style={[styles.footBtn, styles.next]}
          accessibilityRole="button"
          accessibilityLabel={next ? `Next file, ${next.path}` : "Back to Guide"}
        >
          <Text style={styles.nextText} numberOfLines={1}>{next ? "Next file" : "Done"}</Text>
          {next ? <Feather name="chevron-right" size={17} color={color.onPrimary} /> : null}
        </MotionPressable>
      </View>

      <InlineAskSheet
        visible={askTarget !== null}
        path={path}
        startLine={askTarget?.startLine ?? 0}
        endLine={askTarget?.endLine ?? 0}
        agentName={agentName}
        queuedNotes={sessionReview.notes}
        onAddToReview={queueNote}
        onAskNow={sendAskNow}
        onClose={() => setAskTarget(null)}
      />

      <FileActionsSheet
        visible={actionsOpen}
        path={path}
        added={added}
        removed={removed}
        allExpanded={allExpanded}
        undoable={undoableFile}
        onAskWholeFile={() => setAskTarget({ startLine: 0, endLine: 0 })}
        onQuoteInChat={() =>
          handleQuoteInChat(
            selectedLines
              ? { startLine: selectedLines.start, endLine: selectedLines.end }
              : undefined,
          )
        }
        onToggleExpandAll={toggleExpandAll}
        onCopyPath={() => {
          void Clipboard.setStringAsync(path);
          showToast("Path copied");
        }}
        onUndoFile={handleUndoFile}
        onClose={() => setActionsOpen(false)}
      />
    </View>
  );
}

/** Hunk header with optional Linked spotlight bar, Ask pill, and plain non-glass Undo pill. */
function ChangeHead({
  sessionId,
  path,
  change,
  title,
  spotlightLabel,
  undoable,
  onAsk,
  onUndone,
}: {
  sessionId: string;
  path: string;
  change: FileChange;
  title: string;
  spotlightLabel?: string;
  undoable: boolean;
  onAsk(): void;
  onUndone(): void;
}) {
  const styles = useStyles(makeStyles);
  const { color } = useTheme();
  const store = useStore();
  const span = changeSpan(change);
  const lines = span.includes("–") ? `Lines ${span}` : `Line ${span}`;
  const [state, setState] = useState<"idle" | "sure" | "undoing">("idle");
  const [problem, setProblem] = useState("");
  const timer = useRef<ReturnType<typeof setTimeout> | null>(null);

  useEffect(
    () => () => {
      if (timer.current) clearTimeout(timer.current);
    },
    [],
  );

  const undo = () => {
    if (state === "undoing") return;
    if (state === "idle") {
      setState("sure");
      setProblem("");
      timer.current = setTimeout(() => setState("idle"), 3500);
      return;
    }
    if (timer.current) clearTimeout(timer.current);
    setState("undoing");
    store
      .ask({ type: "undo_change", sessionId, path, undo: undoOf(change) }, 20_000)
      .then(() => onUndone())
      .catch((reason: Error) =>
        setProblem(
          /unsupported request/i.test(reason.message)
            ? "Update Agentman on your Mac to undo changes from here."
            : reason.message.charAt(0).toUpperCase() + reason.message.slice(1),
        ),
      )
      .finally(() => setState("idle"));
  };

  return (
    <View style={[styles.head, spotlightLabel && styles.headSpotlight]}>
      <View style={styles.headRow}>
        <View style={styles.headText}>
          {spotlightLabel ? (
            <View style={styles.spotlightRow}>
              <View style={styles.spotlightDot} />
              <Text style={styles.spotlightTitle} numberOfLines={2}>
                {spotlightLabel}
              </Text>
            </View>
          ) : (
            <Text style={styles.headTitle}>{title || lines}</Text>
          )}
          {spotlightLabel || title ? <Text style={styles.headLines}>{lines}</Text> : null}
        </View>
        <View style={styles.headButtons}>
          <MotionPressable
            onPress={onAsk}
            pressedScale={0.95}
            style={[styles.actionChip, spotlightLabel && styles.actionChipAccent]}
            accessibilityRole="button"
            accessibilityLabel={`Ask about ${lines.toLowerCase()}`}
          >
            <Text style={[styles.actionChipText, spotlightLabel && styles.actionChipTextAccent]}>
              Ask
            </Text>
          </MotionPressable>
          {undoable ? (
            <MotionPressable
              onPress={undo}
              disabled={state === "undoing"}
              pressedScale={0.95}
              style={[styles.undo, state === "sure" && styles.undoSure]}
              accessibilityRole="button"
              accessibilityLabel={
                state === "sure"
                  ? `Undo ${lines.toLowerCase()}: tap again to revert`
                  : `Undo ${lines.toLowerCase()}`
              }
            >
              {state === "undoing" ? (
                <ActivityIndicator size="small" color={color.text} />
              ) : null}
              <Text style={[styles.undoText, state === "sure" && styles.undoTextSure]}>
                {state === "sure" ? "Undo?" : "Undo"}
              </Text>
            </MotionPressable>
          ) : null}
        </View>
      </View>
      {problem ? <Text style={styles.problem}>{problem}</Text> : null}
    </View>
  );
}

/** One line of a change: tappable to select for inline Ask, syntax highlighted with optional word diff. */
function Line({
  path,
  row,
  selected,
  commented,
  watchOut,
  showWatchOutBadge,
  changedRange,
  highlight,
  onPress,
}: {
  path: string;
  row: DiffRow;
  selected?: boolean;
  commented?: boolean;
  watchOut?: boolean;
  showWatchOutBadge?: boolean;
  changedRange?: { start: number; end: number };
  highlight?: string;
  onPress?(): void;
}) {
  const styles = useStyles(makeStyles);
  const { color } = useTheme();
  const add = row.kind === "add";
  const remove = row.kind === "remove";
  const text = untab(row.text);
  const prefix = add ? "+ " : remove ? "− " : "";
  const spans = useMemo(
    () => highlightCodeLine(text, path, { changed: changedRange, spotlight: highlight }),
    [text, path, changedRange, highlight],
  );
  const wordBg = add ? color.diffAddWord : remove ? color.diffRemoveWord : undefined;

  return (
    <MotionPressable
      onPress={onPress}
      pressedScale={0.998}
      style={[
        styles.line,
        add && styles.lineAdd,
        remove && styles.lineRemove,
        watchOut && !selected && styles.lineWatchOut,
        commented && !selected && styles.lineCommented,
        selected && styles.lineSelected,
      ]}
    >
      <Text
        style={[
          styles.number,
          add && styles.numberAdd,
          remove && styles.numberRemove,
          (commented || watchOut) && !selected && styles.numberCommented,
          selected && styles.numberSelected,
        ]}
      >
        {lineNumber(row) ?? ""}
      </Text>
      <Text
        style={[styles.code, add && styles.codeAdd, remove && styles.codeRemove]}
        selectable
      >
        {prefix ? (
          <Text style={add ? styles.signAdd : styles.signRemove}>{prefix}</Text>
        ) : null}
        {spans.length === 0
          ? " "
          : spans.map((span, idx) => (
              <Text
                key={idx}
                style={[
                  span.token ? { color: tokenColor(span.token, color) } : undefined,
                  span.changed && wordBg ? { backgroundColor: wordBg } : undefined,
                  span.spotlight ? styles.highlightChip : undefined,
                ]}
              >
                {span.text}
              </Text>
            ))}
      </Text>
      {showWatchOutBadge ? (
        <View style={styles.watchOutPill}>
          <Text style={styles.watchOutPillText}>Watch-out</Text>
        </View>
      ) : null}
    </MotionPressable>
  );
}

/** GitHub-style inline review comment thread directly underneath the commented line or block. */
function InlineNotesCard({
  notes,
  onReply,
  onRemove,
}: {
  notes: QueuedReviewNote[];
  onReply(note: QueuedReviewNote): void;
  onRemove(noteId: string): void;
}) {
  const styles = useStyles(makeStyles);
  const { color } = useTheme();

  return (
    <View style={styles.inlineNotesWrap}>
      <View style={styles.inlineNotesCard}>
        {notes.map((note, idx) => {
          const rangeLabel =
            note.startLine <= 0
              ? "File"
              : note.endLine > note.startLine
                ? `L${note.startLine}–${note.endLine}`
                : `L${note.startLine}`;
          return (
            <View key={note.id} style={[styles.inlineNoteItem, idx > 0 && styles.inlineNoteDivided]}>
              <View style={styles.inlineNoteHead}>
                <View style={styles.inlineNoteDot} />
                <View style={styles.inlineNotePill}>
                  <Text style={styles.inlineNotePillText}>{rangeLabel}</Text>
                </View>
                <Text style={styles.inlineNoteTitle}>Review note</Text>
                <View style={styles.inlineNoteSpacer} />
                <Text style={styles.inlineNoteStatus}>Queued</Text>
                <MotionPressable
                  onPress={() => onReply(note)}
                  hitSlop={8}
                  pressedScale={0.9}
                  style={styles.inlineNoteIconBtn}
                  accessibilityRole="button"
                  accessibilityLabel="Add another note to these lines"
                >
                  <Feather name="plus" size={13} color={color.muted} />
                </MotionPressable>
                <MotionPressable
                  onPress={() => onRemove(note.id)}
                  hitSlop={8}
                  pressedScale={0.9}
                  style={styles.inlineNoteIconBtn}
                  accessibilityRole="button"
                  accessibilityLabel="Remove review note"
                >
                  <Feather name="x" size={14} color={color.faint} />
                </MotionPressable>
              </View>
              <Text style={styles.inlineNoteBody} selectable>
                {note.text}
              </Text>
            </View>
          );
        })}
      </View>
    </View>
  );
}

/** Lines a fold hid, shown once opened. */
function Unchanged({
  path,
  lines,
  from,
  count,
  selected,
  isCommented,
  onTapLine,
}: {
  path: string;
  lines: string[] | null;
  from: number;
  count: number;
  selected: { start: number; end: number } | null;
  isCommented(num: number | undefined): boolean;
  onTapLine(num: number | undefined): void;
}) {
  const styles = useStyles(makeStyles);
  if (lines === null) {
    return (
      <View style={styles.loading}>
        <Loader size={11} />
      </View>
    );
  }
  return (
    <View>
      {lines.slice(from - 1, from - 1 + count).map((text, at) => {
        const num = from + at;
        const isSel = Boolean(selected && num >= selected.start && num <= selected.end);
        return (
          <Line
            key={at}
            path={path}
            row={{ kind: "context", text, newNumber: num, oldNumber: num }}
            selected={isSel}
            commented={isCommented(num)}
            onPress={() => onTapLine(num)}
          />
        );
      })}
    </View>
  );
}

const makeStyles = (c: Palette) =>
  StyleSheet.create({
    page: { flex: 1, backgroundColor: c.page },
    header: {
      flexDirection: "row",
      alignItems: "center",
      gap: 10,
      paddingHorizontal: 14,
      paddingTop: 6,
      paddingBottom: 10,
    },
    headerText: { flex: 1, minWidth: 0, gap: 2 },
    title: { ...font.monoMedium, fontSize: scaled(15.5), color: c.text },
    subtitle: { ...font.mono, fontSize: scaled(12), color: c.quiet },
    chapterStrip: {
      flexDirection: "row",
      alignItems: "center",
      gap: 9,
      marginHorizontal: 16,
      marginBottom: 8,
      paddingHorizontal: 13,
      paddingVertical: 9,
      borderRadius: 12,
      borderWidth: 1,
      borderColor: c.cardEdge,
      backgroundColor: c.card,
    },
    chapterStripIndex: { ...font.mono, fontSize: scaled(11.5), color: c.faint },
    chapterStripTitle: { ...font.sansMedium, fontSize: scaled(13), color: c.text, flex: 1 },
    formatRibbon: {
      flexDirection: "row",
      alignItems: "center",
      justifyContent: "space-between",
      gap: 10,
      marginHorizontal: 16,
      marginBottom: 8,
      paddingHorizontal: 12,
      paddingVertical: 7,
      borderRadius: 10,
      borderWidth: 1,
      borderColor: c.divider,
      backgroundColor: c.surface,
    },
    formatRibbonText: { ...font.sans, fontSize: scaled(12), color: c.muted, flex: 1 },
    formatRibbonBtn: { ...font.sansMedium, fontSize: scaled(12), color: c.needsYouText },
    formattingOnlyEmpty: { paddingHorizontal: 16, paddingVertical: 20, gap: 12, alignItems: "flex-start" },
    showRawEmptyBtn: {
      paddingHorizontal: 14,
      paddingVertical: 8,
      borderRadius: 12,
      borderWidth: 1,
      borderColor: c.needsYouEdge,
      backgroundColor: c.needsYouWash,
    },
    showRawEmptyText: { ...font.sansMedium, fontSize: scaled(13), color: c.needsYouText },
    head: {
      paddingHorizontal: 16,
      paddingTop: 14,
      paddingBottom: 10,
      marginTop: 10,
      borderTopWidth: StyleSheet.hairlineWidth,
      borderBottomWidth: StyleSheet.hairlineWidth,
      borderColor: c.divider,
      gap: 6,
    },
    headSpotlight: {
      backgroundColor: c.needsYouWash,
      borderLeftWidth: 3,
      borderLeftColor: c.needsYou,
      borderTopColor: c.needsYouEdge,
      borderBottomColor: c.needsYouEdge,
    },
    headRow: { flexDirection: "row", alignItems: "center", gap: 10 },
    headText: { flex: 1, minWidth: 0, gap: 2 },
    spotlightRow: { flexDirection: "row", alignItems: "center", gap: 7 },
    spotlightDot: { width: 7, height: 7, borderRadius: 4, backgroundColor: c.needsYou },
    spotlightTitle: { ...font.sansBold, fontSize: scaled(14.5), color: c.needsYouText, flex: 1 },
    headTitle: { ...font.sansBold, fontSize: scaled(14.5), lineHeight: scaled(19), color: c.text },
    headLines: { ...font.mono, fontSize: scaled(11.5), color: c.quiet },
    headButtons: { flexDirection: "row", alignItems: "center", gap: 7 },
    actionChip: {
      height: 32,
      paddingHorizontal: 13,
      borderRadius: 16,
      borderWidth: 1,
      borderColor: c.cardEdge,
      backgroundColor: c.card,
      alignItems: "center",
      justifyContent: "center",
    },
    actionChipAccent: {
      borderColor: c.needsYouEdge,
      backgroundColor: c.needsYouWash,
    },
    actionChipText: { ...font.sansMedium, fontSize: scaled(13), color: c.text },
    actionChipTextAccent: { color: c.needsYouText },
    // Plain surface Undo button — intentionally NOT Liquid Glass.
    undo: {
      flexDirection: "row",
      alignItems: "center",
      gap: 5,
      height: 32,
      paddingHorizontal: 13,
      borderRadius: 16,
      borderWidth: 1,
      borderColor: c.cardEdge,
      backgroundColor: c.surface,
    },
    undoSure: { backgroundColor: c.primary, borderColor: c.primary },
    undoText: { ...font.sansMedium, fontSize: scaled(13), color: c.text },
    undoTextSure: { color: c.onPrimary },
    problem: { ...font.sans, fontSize: scaled(12.5), lineHeight: scaled(17), color: c.errorText },
    line: {
      flexDirection: "row",
      paddingHorizontal: 12,
      paddingVertical: 2.5,
      minHeight: scaled(24),
      alignItems: "flex-start",
      backgroundColor: c.card,
    },
    lineAdd: { backgroundColor: c.okWash },
    lineRemove: { backgroundColor: c.errorWash },
    lineWatchOut: {
      backgroundColor: c.needsYouWash,
      borderLeftWidth: 2.5,
      borderLeftColor: c.needsYou,
      paddingLeft: 9.5,
    },
    watchOutPill: {
      paddingHorizontal: 6,
      paddingVertical: 1.5,
      borderRadius: 5,
      backgroundColor: c.needsYouWash,
      borderWidth: 1,
      borderColor: c.needsYouEdge,
      marginLeft: 6,
      alignSelf: "center",
    },
    watchOutPillText: { ...font.sansMedium, fontSize: scaled(10), color: c.needsYouText },
    lineCommented: {
      borderLeftWidth: 2.5,
      borderLeftColor: c.needsYou,
      paddingLeft: 9.5,
    },
    lineSelected: {
      backgroundColor: c.needsYouWash,
      borderLeftWidth: 3,
      borderLeftColor: c.needsYou,
      paddingLeft: 9,
    },
    number: {
      ...font.mono,
      fontSize: scaled(12),
      lineHeight: scaled(20),
      color: c.hint,
      width: 34,
      textAlign: "right",
      marginRight: 10,
    },
    numberAdd: { color: c.added, opacity: 0.75 },
    numberRemove: { color: c.removed, opacity: 0.75 },
    numberCommented: { color: c.needsYouText, opacity: 1 },
    numberSelected: { color: c.needsYouText, opacity: 1 },
    code: { ...font.mono, fontSize: scaled(12.5), lineHeight: scaled(20), color: c.subtle, flex: 1 },
    codeAdd: { color: c.text },
    codeRemove: { color: c.text },
    signAdd: { color: c.added },
    signRemove: { color: c.removed },
    highlightChip: {
      backgroundColor: c.needsYouWash,
      color: c.needsYouText,
      ...font.monoMedium,
    },
    inlineNotesWrap: {
      paddingHorizontal: 14,
      paddingVertical: 8,
      backgroundColor: c.card,
      borderTopWidth: StyleSheet.hairlineWidth,
      borderBottomWidth: StyleSheet.hairlineWidth,
      borderColor: c.divider,
    },
    overflowNotes: {
      marginTop: 10,
    },
    inlineNotesCard: {
      borderRadius: 11,
      borderWidth: 1,
      borderColor: c.needsYouEdge,
      backgroundColor: c.needsYouWash,
      paddingHorizontal: 12,
      paddingVertical: 10,
      gap: 8,
    },
    inlineNoteItem: { gap: 6 },
    inlineNoteDivided: {
      paddingTop: 8,
      borderTopWidth: StyleSheet.hairlineWidth,
      borderTopColor: c.needsYouEdge,
    },
    inlineNoteHead: { flexDirection: "row", alignItems: "center", gap: 7 },
    inlineNoteDot: { width: 6.5, height: 6.5, borderRadius: 4, backgroundColor: c.needsYou },
    inlineNotePill: {
      paddingHorizontal: 6,
      paddingVertical: 2,
      borderRadius: 5,
      backgroundColor: c.card,
      borderWidth: StyleSheet.hairlineWidth,
      borderColor: c.needsYouEdge,
    },
    inlineNotePillText: { ...font.monoMedium, fontSize: scaled(11), color: c.needsYouText },
    inlineNoteTitle: { ...font.sansMedium, fontSize: scaled(11.5), color: c.muted },
    inlineNoteSpacer: { flex: 1 },
    inlineNoteStatus: { ...font.sans, fontSize: scaled(11), color: c.faint },
    inlineNoteIconBtn: {
      width: 24,
      height: 24,
      alignItems: "center",
      justifyContent: "center",
    },
    inlineNoteBody: { ...font.sans, fontSize: scaled(13), lineHeight: scaled(18.5), color: c.text },
    fold: {
      flexDirection: "row",
      alignItems: "center",
      justifyContent: "center",
      gap: 8,
      height: 36,
      marginHorizontal: 16,
      marginTop: 12,
      borderRadius: 12,
      backgroundColor: c.card,
      borderWidth: 1,
      borderColor: c.cardEdge,
    },
    foldMark: { transform: [{ rotate: "90deg" }] },
    foldText: { ...font.sans, fontSize: scaled(12.5), color: c.quiet },
    loading: { flexDirection: "row", alignItems: "center", gap: 9, padding: 20 },
    loadingText: { ...font.sans, fontSize: scaled(14), color: c.quiet },
    note: { ...font.sans, fontSize: scaled(14), lineHeight: scaled(20), color: c.quiet, padding: 20 },
    toast: {
      position: "absolute",
      alignSelf: "center",
      paddingHorizontal: 14,
      paddingVertical: 8,
      borderRadius: 18,
      backgroundColor: c.inverse,
    },
    toastText: { ...font.sansMedium, fontSize: scaled(13), color: c.onInverse },
    selectBar: {
      position: "absolute",
      left: 16,
      right: 16,
      flexDirection: "row",
      alignItems: "center",
      gap: 8,
      paddingHorizontal: 14,
      paddingVertical: 10,
      borderRadius: 18,
      backgroundColor: c.surface,
      borderWidth: 1,
      borderColor: c.needsYouEdge,
    },
    selectBarText: { flex: 1, ...font.sansMedium, fontSize: scaled(13), color: c.text },
    selectChip: {
      paddingHorizontal: 12,
      paddingVertical: 6,
      borderRadius: 14,
      borderWidth: 1,
      borderColor: c.cardEdge,
      backgroundColor: c.card,
    },
    selectChipPrimary: { backgroundColor: c.flood, borderColor: c.flood },
    selectChipText: { ...font.sansMedium, fontSize: scaled(12.5), color: c.text },
    selectChipPrimaryText: { ...font.sansBold, fontSize: scaled(12.5), color: "#FFFFFF" },
    foot: {
      position: "absolute",
      left: 0,
      right: 0,
      bottom: 0,
      flexDirection: "row",
      gap: 10,
      paddingHorizontal: 16,
      paddingTop: 12,
      backgroundColor: c.page,
    },
    footBtn: {
      flex: 1,
      height: 50,
      borderRadius: 25,
      flexDirection: "row",
      alignItems: "center",
      justifyContent: "center",
      gap: 8,
      paddingHorizontal: 14,
    },
    looked: {
      borderWidth: 1,
      borderColor: c.cardEdge,
      backgroundColor: c.card,
    },
    box: {
      width: 19,
      height: 19,
      borderRadius: 6,
      borderWidth: 1.5,
      borderColor: c.outline,
      alignItems: "center",
      justifyContent: "center",
    },
    boxOn: { backgroundColor: c.ok, borderColor: c.ok },
    lookedText: { ...font.sansMedium, fontSize: scaled(14.5), color: c.text },
    next: { backgroundColor: c.primary },
    nextText: { ...font.sansBold, fontSize: scaled(14.5), color: c.onPrimary },
    dim: { opacity: 0.5 },
  });
