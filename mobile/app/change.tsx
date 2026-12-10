import Feather from "@expo/vector-icons/Feather";
import { useLocalSearchParams, useRouter } from "expo-router";
import { useEffect, useMemo, useRef, useState } from "react";
import { ActivityIndicator, ScrollView, StyleSheet, Text, View } from "react-native";
import { useSafeAreaInsets } from "react-native-safe-area-context";

import { Loader } from "../components/Loader";
import { MotionPressable } from "../components/MotionPressable";
import { GlassButton } from "../components/home/Glass";
import { TopFade } from "../components/home/TopFade";
import { useStyles, useTheme } from "../lib/appearance";
import { changeGaps, changeSpan, type FileChange, fileChanges, lineNumber, undoOf } from "../lib/changes";
import type { DiffRow } from "../lib/diff";
import { setLooked, useLooked } from "../lib/looked";
import type { WorkspaceChange } from "../lib/protocol";
import { useStore } from "../lib/store";
import { font, type Palette, scaled } from "../lib/theme";

/** Agentman's sentences over a diff's changes, kept by diff while the app
 *  runs: going to the next file and back asks once. */
const titled = new Map<string, string[]>();

/** Code's tabs as four spaces: a tab in a line of text is barely a space. */
const untab = (text: string) => text.replace(/\t/g, "    ");

/**
 * A file's changes, as the board draws them: each change under a line
 * saying what it does (Agentman's sentence, or its lines), with Undo beside
 * it; the unchanged lines between folded; whether it's been looked at, and
 * the next file. Opened from Review.
 */
export default function ChangeScreen() {
  const styles = useStyles(makeStyles);
  const { color } = useTheme();
  const insets = useSafeAreaInsets();
  const router = useRouter();
  const store = useStore();
  const { session: sessionParam, path: pathParam, scope: scopeParam } = useLocalSearchParams<{
    session?: string;
    path?: string;
    scope?: string;
  }>();
  const sessionId = sessionParam ?? "";
  const path = pathParam ?? "";
  const scope: "uncommitted" | "branch" = scopeParam === "branch" ? "branch" : "uncommitted";
  const sessionCwd = store.findSession(sessionId)?.cwd;
  const isLooked = useLooked(sessionId);

  const [diff, setDiff] = useState<string | null>(null);
  const [error, setError] = useState("");
  const [list, setList] = useState<WorkspaceChange[]>([]);
  const [titles, setTitles] = useState<string[]>([]);
  const [fileLines, setFileLines] = useState<string[] | null>(null);
  const [opened, setOpened] = useState<Set<number>>(new Set());
  const [reread, setReread] = useState(0);
  const [headerHeight, setHeaderHeight] = useState(0);
  const [footHeight, setFootHeight] = useState(0);

  // The diff, and the review's files for this one's status and the next.
  useEffect(() => {
    if (!sessionId || !path) return;
    let current = true;
    setError("");
    const scopeOpt = scope === "branch" ? { scope: "branch" as const } : undefined;
    store
      .workspace(sessionId, "file_diff", path, undefined, scopeOpt)
      .then((result) => {
        if (current) setDiff(result.diff ?? "");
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
  }, [sessionId, sessionCwd, path, scope, reread, store.daemonOnline]);

  const changes = useMemo(() => (diff ? fileChanges(diff) : []), [diff]);
  const binary = Boolean(diff && /^Binary files .* differ$/m.test(diff));

  // What each change does, in a sentence, from Agentman; without it (no
  // key, an older Mac) each says its lines.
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
  // A new file, one gone, or a branch diff (which includes committed changes)
  // cannot be hunk-undone directly against HEAD.
  const undoable = scope === "uncommitted" && !/^[AD?]/.test(status.trim());
  const added = changes.reduce((sum, change) => sum + change.added, 0);
  const removed = changes.reduce((sum, change) => sum + change.removed, 0);
  const { before } = changeGaps(changes, null);
  const slash = path.lastIndexOf("/");
  const name = slash >= 0 ? path.slice(slash + 1) : path;
  const dir = slash >= 0 ? path.slice(0, slash + 1) : "";

  // The lines a fold hides come from the file, read when one is opened.
  const openFold = (at: number) => {
    setOpened((shown) => new Set(shown).add(at));
    if (fileLines !== null) return;
    void store
      .workspace(sessionId, "read_file", path)
      .then((result) => setFileLines((result.text ?? "").replace(/\n$/, "").split("\n")))
      .catch(() => setFileLines([]));
  };

  return (
    <View style={[styles.page, { paddingTop: insets.top }]}>
      <View style={[styles.header, { zIndex: 2 }]} onLayout={(event) => setHeaderHeight(event.nativeEvent.layout.height)}>
        <GlassButton icon="chevron-left" iconSize={22} label="Back to Review" onPress={() => router.back()} />
        <View style={styles.headerText}>
          <Text style={styles.title} numberOfLines={1} accessibilityRole="header">{name || "File"}</Text>
          <Text style={styles.subtitle} numberOfLines={1}>
            {[dir, changes.length > 0 ? (changes.length === 1 ? "1 change" : `${changes.length} changes`) : ""]
              .filter(Boolean)
              .join(" · ")}
            {added > 0 || removed > 0 ? (dir || changes.length > 0 ? " ·" : "") : ""}
            {added > 0 ? <Text style={{ color: color.added }}>{` +${added}`}</Text> : null}
            {removed > 0 ? <Text style={{ color: color.removed }}>{` −${removed}`}</Text> : null}
          </Text>
        </View>
      </View>

      <ScrollView contentContainerStyle={{ paddingBottom: footHeight + 24 }}>
        {error ? (
          <Text style={styles.note}>{error}</Text>
        ) : diff === null ? (
          <View style={styles.loading}>
            <Loader size={12} />
            <Text style={styles.loadingText}>Reading the changes…</Text>
          </View>
        ) : binary ? (
          <Text style={styles.note}>This file isn't text, so its changes can't be shown here.</Text>
        ) : changes.length === 0 ? (
          <Text style={styles.note}>Nothing in this file has changed since its last commit.</Text>
        ) : (
          changes.map((change, at) => (
            <View key={`${change.newStart}:${at}`}>
              {at > 0 && before[at] > 0 ? (
                opened.has(at) ? (
                  <Unchanged lines={fileLines} from={change.newStart - before[at]} count={before[at]} />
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
                undoable={undoable}
                onUndone={() => setReread((value) => value + 1)}
              />
              {change.rows.map((row, line) => (
                <Line key={line} row={row} />
              ))}
            </View>
          ))
        )}
      </ScrollView>
      {headerHeight > 0 ? <TopFade top={insets.top + headerHeight} /> : null}

      <View
        style={[styles.foot, { paddingBottom: Math.max(insets.bottom, 12) }]}
        onLayout={(event) => setFootHeight(event.nativeEvent.layout.height)}
      >
        <MotionPressable
          onPress={() => entry && setLooked(sessionId, entry, !looked)}
          disabled={!entry}
          pressedScale={0.97}
          style={[styles.looked, !entry && styles.dim]}
          accessibilityRole="checkbox"
          accessibilityState={{ checked: looked, disabled: !entry }}
          accessibilityLabel="Looked at this file"
        >
          <View style={[styles.box, looked && styles.boxOn]}>
            {looked ? <Feather name="check" size={13} color={color.onPrimary} /> : null}
          </View>
          <Text style={styles.lookedText}>Looked at this file</Text>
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
          style={styles.next}
          accessibilityRole="button"
          accessibilityLabel={next ? `Next file, ${next.path}` : "Back to Review"}
        >
          <Text style={styles.nextText}>{next ? "Next file" : "Done"}</Text>
          {next ? <Feather name="chevron-right" size={17} color={color.onPrimary} /> : null}
        </MotionPressable>
      </View>
    </View>
  );
}

/** A change's line: what it does, its lines, and Undo, asked twice. */
function ChangeHead({
  sessionId,
  path,
  change,
  title,
  undoable,
  onUndone,
}: {
  sessionId: string;
  path: string;
  change: FileChange;
  title: string;
  undoable: boolean;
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
  useEffect(() => () => {
    if (timer.current) clearTimeout(timer.current);
  }, []);

  // Undo rewrites the file on the Mac, so a tap asks and a second one does
  // it; left alone it settles back.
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
    <View style={styles.head}>
      <View style={styles.headRow}>
        <View style={styles.headText}>
          <Text style={styles.headTitle}>{title || lines}</Text>
          {title ? <Text style={styles.headLines}>{lines}</Text> : null}
        </View>
        {undoable ? (
          <MotionPressable
            onPress={undo}
            disabled={state === "undoing"}
            pressedScale={0.95}
            style={[styles.undo, state === "sure" && styles.undoSure]}
            accessibilityRole="button"
            accessibilityLabel={state === "sure" ? `Undo ${lines.toLowerCase()}: tap again to put them back` : `Undo ${lines.toLowerCase()}`}
          >
            {state === "undoing" ? (
              <ActivityIndicator size="small" color={color.text} />
            ) : (
              <Feather name="corner-up-left" size={14} color={state === "sure" ? color.onPrimary : color.text} />
            )}
            <Text style={[styles.undoText, state === "sure" && styles.undoTextSure]}>
              {state === "sure" ? "Undo?" : "Undo"}
            </Text>
          </MotionPressable>
        ) : null}
      </View>
      {problem ? <Text style={styles.problem}>{problem}</Text> : null}
    </View>
  );
}

/** One line of a change: its number, a mark for what became of it, and
 *  the code, on a ground saying the same. */
function Line({ row }: { row: DiffRow }) {
  const styles = useStyles(makeStyles);
  const add = row.kind === "add";
  const remove = row.kind === "remove";
  return (
    <View style={[styles.line, add && styles.lineAdd, remove && styles.lineRemove]}>
      <Text style={[styles.number, add && styles.numberAdd, remove && styles.numberRemove]}>{lineNumber(row) ?? ""}</Text>
      <Text style={[styles.code, add && styles.codeAdd, remove && styles.codeRemove]} selectable>
        {add ? "+ " : remove ? "− " : ""}
        {untab(row.text)}
      </Text>
    </View>
  );
}

/** Lines a fold hid, shown once opened. */
function Unchanged({ lines, from, count }: { lines: string[] | null; from: number; count: number }) {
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
      {lines.slice(from - 1, from - 1 + count).map((text, at) => (
        <Line key={at} row={{ kind: "context", text, newNumber: from + at, oldNumber: from + at }} />
      ))}
    </View>
  );
}

const makeStyles = (c: Palette) =>
  StyleSheet.create({
    page: { flex: 1, backgroundColor: c.page },
    header: { flexDirection: "row", alignItems: "center", gap: 10, paddingHorizontal: 14, paddingTop: 6, paddingBottom: 10 },
    headerText: { flex: 1, minWidth: 0, gap: 2 },
    title: { ...font.sansBold, fontSize: scaled(15.5), letterSpacing: -0.2, color: c.text },
    subtitle: { ...font.sans, fontSize: scaled(12.5), color: c.quiet },
    head: {
      paddingHorizontal: 20,
      paddingTop: 16,
      paddingBottom: 10,
      borderBottomWidth: 1,
      borderBottomColor: c.divider,
      gap: 6,
    },
    headRow: { flexDirection: "row", alignItems: "center", gap: 12 },
    headText: { flex: 1, minWidth: 0, gap: 2 },
    headTitle: { ...font.sansBold, fontSize: scaled(15.5), lineHeight: scaled(20), color: c.text },
    headLines: { ...font.sans, fontSize: scaled(12.5), color: c.quiet },
    undo: {
      flexDirection: "row",
      alignItems: "center",
      gap: 6,
      height: 36,
      paddingHorizontal: 14,
      borderRadius: 18,
      borderWidth: 1,
      borderColor: c.cardEdge,
      backgroundColor: c.card,
    },
    undoSure: { backgroundColor: c.primary, borderColor: c.primary },
    undoText: { ...font.sansMedium, fontSize: scaled(14), color: c.text },
    undoTextSure: { color: c.onPrimary },
    problem: { ...font.sans, fontSize: scaled(12.5), lineHeight: scaled(17), color: c.errorText },
    line: { flexDirection: "row", paddingHorizontal: 12, paddingVertical: 2, minHeight: scaled(24), alignItems: "flex-start", backgroundColor: c.card },
    lineAdd: { backgroundColor: c.okWash },
    lineRemove: { backgroundColor: c.errorWash },
    number: { ...font.mono, fontSize: scaled(12.5), lineHeight: scaled(20), color: c.hint, width: 34, textAlign: "right", marginRight: 10 },
    numberAdd: { color: c.added, opacity: 0.7 },
    numberRemove: { color: c.removed, opacity: 0.7 },
    code: { ...font.mono, fontSize: scaled(12.5), lineHeight: scaled(20), color: c.subtle, flex: 1 },
    codeAdd: { color: c.text },
    codeRemove: { color: c.text },
    fold: {
      flexDirection: "row",
      alignItems: "center",
      justifyContent: "center",
      gap: 8,
      height: 38,
      marginHorizontal: 16,
      marginTop: 14,
      borderRadius: 19,
      backgroundColor: c.card,
      borderWidth: 1,
      borderColor: c.cardEdge,
    },
    // Turned on its side: lines above and below.
    foldMark: { transform: [{ rotate: "90deg" }] },
    foldText: { ...font.sans, fontSize: scaled(13), color: c.quiet },
    loading: { flexDirection: "row", alignItems: "center", gap: 9, padding: 20 },
    loadingText: { ...font.sans, fontSize: scaled(14), color: c.quiet },
    note: { ...font.sans, fontSize: scaled(14), lineHeight: scaled(20), color: c.quiet, padding: 20 },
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
    looked: {
      flex: 1,
      flexDirection: "row",
      alignItems: "center",
      gap: 12,
      height: 52,
      paddingHorizontal: 18,
      borderRadius: 26,
      borderWidth: 1,
      borderColor: c.cardEdge,
      backgroundColor: c.card,
    },
    box: { width: 20, height: 20, borderRadius: 6, borderWidth: 1.5, borderColor: c.outline, alignItems: "center", justifyContent: "center" },
    boxOn: { backgroundColor: c.primary, borderColor: c.primary },
    lookedText: { ...font.sansMedium, fontSize: scaled(14.5), color: c.text },
    next: { flexDirection: "row", alignItems: "center", gap: 4, height: 52, paddingHorizontal: 22, borderRadius: 26, backgroundColor: c.primary },
    nextText: { ...font.sansBold, fontSize: scaled(15), color: c.onPrimary },
    dim: { opacity: 0.5 },
  });
