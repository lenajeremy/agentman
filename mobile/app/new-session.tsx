import AsyncStorage from "@react-native-async-storage/async-storage";
import Feather from "@expo/vector-icons/Feather";
import { useFocusEffect, useLocalSearchParams, useRouter } from "expo-router";
import { useCallback, useEffect, useMemo, useRef, useState } from "react";
import { ActivityIndicator, ScrollView, StyleSheet, Text, TextInput, View } from "react-native";
import Animated, { useAnimatedKeyboard, useAnimatedStyle } from "react-native-reanimated";
import { useSafeAreaInsets } from "react-native-safe-area-context";

import { AgentIcon } from "../components/AgentIcon";
import { FileBadge } from "../components/FileBadge";
import { MotionPressable } from "../components/MotionPressable";
import { Popover, type PopoverItem } from "../components/Popover";
import { ProjectMark } from "../components/home/ProjectTile";
import { useStyles, useTheme } from "../lib/appearance";
import { hostName, useFleet } from "../lib/fleet";
import { findFiles, mentionAt, type MentionAt, mentionSpans, splitPath, withMention } from "../lib/mentions";
import { takePickedFolder } from "../lib/picked-folder";
import type { Worktree } from "../lib/protocol";
import { useStore } from "../lib/store";
import { font, type Palette, scaled } from "../lib/theme";
import { colourIndex, projectFolder, projectTitle } from "../lib/today";

type LaunchKind = "claude" | "codex" | "cursor-cli" | "opencode" | "kiro" | "antigravity" | "muse";
const agents: { kind: LaunchKind; label: string }[] = [
  { kind: "claude", label: "Claude Code" },
  { kind: "codex", label: "Codex" },
  { kind: "cursor-cli", label: "Cursor CLI" },
  { kind: "opencode", label: "OpenCode" },
  { kind: "kiro", label: "Kiro CLI" },
  { kind: "antigravity", label: "Antigravity" },
  { kind: "muse", label: "Muse" },
];

/** What New task remembers, as the Mac does: the agent, the folder, and
 *  whether a task works on a copy. */
const REMEMBERED = "newTask.v1";

/** A folder as a launch names it, from the Mac's home ("code/site"). */
function launchPath(folder: string): string {
  return folder.replace(/^\/Users\/[^/]+\/?/, "").replace(/^~\/?/, "").replace(/\/+$/, "");
}

/** The copy's name, the Mac's: the task's first words, or the time, kept
 *  clear of the copies already there. */
function copyName(task: string, taken: Set<string>): string {
  let base = task.toLowerCase().split(/[^\p{L}\p{N}]+/u).filter(Boolean).slice(0, 4).join("-");
  if (!base) {
    const now = new Date();
    const pad = (n: number) => String(n).padStart(2, "0");
    base = `task-${pad(now.getMonth() + 1)}${pad(now.getDate())}-${pad(now.getHours())}${pad(now.getMinutes())}`;
  }
  let name = base;
  for (let next = 2; taken.has(name); next += 1) name = `${base}-${next}`;
  return name;
}

/**
 * New task, as the board draws it: what the agent should do, in one box
 * with `@` for the project's files, and the project, the agent and whether
 * it works on a copy (a new worktree) as chips on the keyboard. Cancel and
 * Start at the top. It remembers how the last task was set up.
 */
export default function NewTask() {
  const styles = useStyles(makeStyles);
  const { color } = useTheme();
  const insets = useSafeAreaInsets();
  const router = useRouter();
  const fleet = useFleet();
  const activeStore = useStore();
  const { folder: folderParam } = useLocalSearchParams<{ folder?: string }>();

  const [hostId, setHostId] = useState(
    () =>
      fleet.hosts.find((host) => host.id === fleet.active && host.store.daemonOnline)?.id ??
      fleet.hosts.find((host) => host.store.daemonOnline)?.id ??
      fleet.active,
  );
  const hostIndex = Math.max(0, fleet.hosts.findIndex((host) => host.id === hostId));
  const host = fleet.hosts[hostIndex] ?? fleet.hosts[0];
  const store = host?.store ?? activeStore;

  const [kind, setKind] = useState<LaunchKind>("claude");
  const [path, setPath] = useState(() => (typeof folderParam === "string" ? launchPath(folderParam) : ""));
  const [onACopy, setOnACopy] = useState(false);
  const [text, setText] = useState("");
  const [caret, setCaret] = useState(0);
  const [selection, setSelection] = useState<{ start: number; end: number } | undefined>(undefined);
  const [starting, setStarting] = useState(false);
  const [problem, setProblem] = useState("");
  const [menu, setMenu] = useState<"project" | "agent" | null>(null);
  const [trees, setTrees] = useState<Worktree[]>([]);
  const [chipsHeight, setChipsHeight] = useState(0);
  const [recalled, setRecalled] = useState(false);

  // How the last task was set up, unless a project's New task named one.
  useEffect(() => {
    void AsyncStorage.getItem(REMEMBERED)
      .then((raw) => {
        if (!raw) return;
        const saved = JSON.parse(raw) as { kind?: LaunchKind; path?: string; onACopy?: boolean };
        if (saved.kind && agents.some((agent) => agent.kind === saved.kind)) setKind(saved.kind);
        if (typeof saved.onACopy === "boolean") setOnACopy(saved.onACopy);
        if (!folderParam && saved.path) setPath((current) => current || saved.path || "");
      })
      .catch(() => {})
      .finally(() => setRecalled(true));
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, []);
  const remember = (next: { kind?: LaunchKind; path?: string; onACopy?: boolean }) => {
    void AsyncStorage.setItem(REMEMBERED, JSON.stringify({ kind, path, onACopy, ...next })).catch(() => {});
  };

  // Back from the folder picker with a folder.
  useFocusEffect(
    useCallback(() => {
      const picked = takePickedFolder();
      if (!picked) return;
      if (picked.host !== hostId) setHostId(picked.host);
      const next = launchPath(picked.path);
      setPath(next);
      remember({ path: next });
      // eslint-disable-next-line react-hooks/exhaustive-deps
    }, [hostId]),
  );

  // The folder's worktrees: whether it can work on a copy, and the names
  // a new copy must keep clear of.
  useEffect(() => {
    setTrees([]);
    if (!path || !store.daemonOnline) return;
    let live = true;
    store
      .worktrees(path)
      .then((rows) => {
        if (live) setTrees(rows);
      })
      .catch(() => {});
    return () => {
      live = false;
    };
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [path, hostId, store.daemonOnline]);
  const inRepo = trees.some((tree) => tree.launchPath);

  // The projects agents work in on this Mac, the latest first, to choose
  // from.
  const projects = useMemo(() => {
    const seen = new Map<string, { folder: string; at: number }>();
    for (const session of store.sessions) {
      const folder = projectFolder(session);
      const at = Math.max(seen.get(folder)?.at ?? 0, session.lastActivityAt);
      seen.set(folder, { folder, at });
    }
    return [...seen.values()].sort((a, b) => b.at - a.at).slice(0, 8);
  }, [store.sessions]);
  // Nothing remembered or named: the project an agent last worked in, so
  // a task can start without choosing.
  useEffect(() => {
    if (!recalled || path || projects.length === 0) return;
    setPath(launchPath(projects[0].folder));
  }, [recalled, path, projects]);
  // A recent project's own name and picture, when it is one; else the
  // folder's name.
  const chosen = projects.find((project) => launchPath(project.folder) === path);
  const name = chosen ? projectTitle(store.prefs, chosen.folder) : path ? (path.split("/").pop() ?? path) : "";

  // `@` and part of a name: the folder's files that match.
  const mention: MentionAt | null = useMemo(() => mentionAt(text, caret), [text, caret]);
  const [files, setFiles] = useState<string[]>([]);
  const asked = useRef(0);
  useEffect(() => {
    if (!mention || !path || !store.daemonOnline) {
      setFiles([]);
      return;
    }
    const ask = ++asked.current;
    const timer = setTimeout(() => {
      void findFiles((request, timeout) => store.ask({ ...request, sessionId: undefined, path }, timeout), "", mention.query)
        .then((found) => {
          if (asked.current === ask) setFiles(found.slice(0, 6));
        })
        .catch(() => {
          if (asked.current === ask) setFiles([]);
        });
    }, 120);
    return () => clearTimeout(timer);
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [mention?.query, mention?.start, path, store.daemonOnline]);
  const pick = (file: string) => {
    if (!mention) return;
    const next = withMention(text, mention, file);
    setText(next.text);
    setCaret(next.caret);
    setSelection({ start: next.caret, end: next.caret });
    setFiles([]);
  };

  const canStart = Boolean(path && text.trim() && store.daemonOnline && !starting);
  const made = useRef<{ from: string; launchPath: string } | null>(null);
  const start = async () => {
    if (!canStart) return;
    setStarting(true);
    setProblem("");
    try {
      let target = path;
      // On a copy: a worktree of its own, named from the task; the one made
      // for a start that then failed is used again, not another.
      if (onACopy && inRepo) {
        if (made.current?.from === path) {
          target = made.current.launchPath;
        } else {
          const [tree] = await store.worktrees(path, copyName(text, new Set(trees.map((each) => each.name))));
          if (!tree?.launchPath) throw new Error("Update Agentman on your Mac to start in a new worktree.");
          made.current = { from: path, launchPath: tree.launchPath };
          target = tree.launchPath;
        }
      }
      if (host) fleet.select(host.id);
      const id = await store.startSession(kind, target, text.trim());
      router.replace({ pathname: "/session/[id]", params: { id, device: host?.id } });
    } catch (reason) {
      const message = reason instanceof Error ? reason.message : "Couldn't start the agent.";
      setProblem(message.charAt(0).toUpperCase() + message.slice(1));
      setStarting(false);
    }
  };

  const keyboard = useAnimatedKeyboard();
  const chipsStyle = useAnimatedStyle(() => ({
    bottom: keyboard.height.value > 0 ? keyboard.height.value : insets.bottom,
  }));

  const projectItems: PopoverItem[] = [
    ...(fleet.hosts.length > 1
      ? fleet.hosts.map((each, index) => ({
          key: `mac:${each.id}`,
          label: hostName(each, index),
          icon: "monitor" as const,
          checked: each.id === hostId,
          detail: each.store.daemonOnline ? undefined : "Offline",
          disabled: !each.store.daemonOnline,
          onPress: () => {
            if (each.id === hostId) return;
            setHostId(each.id);
            setPath("");
          },
        }))
      : []),
    ...projects.map((project) => ({
      key: project.folder,
      label: projectTitle(store.prefs, project.folder),
      checked: launchPath(project.folder) === path,
      onPress: () => {
        const next = launchPath(project.folder);
        setPath(next);
        remember({ path: next });
      },
    })),
    {
      key: "choose",
      label: "Choose a folder…",
      icon: "folder-plus" as const,
      onPress: () => router.push("/folders?for=task"),
    },
  ];
  const agentItems: PopoverItem[] = agents.map((agent) => ({
    key: agent.kind,
    label: agent.label,
    checked: agent.kind === kind,
    onPress: () => {
      setKind(agent.kind);
      remember({ kind: agent.kind });
    },
  }));
  const agentLabel = agents.find((agent) => agent.kind === kind)?.label ?? "Agent";

  return (
    <View style={styles.page}>
      <ScrollView keyboardShouldPersistTaps="handled" contentContainerStyle={{ paddingBottom: chipsHeight + 24 }}>
        <View style={styles.grabber} />
        <View style={styles.bar}>
          <MotionPressable onPress={() => router.back()} pressedScale={0.95} style={styles.cancel} accessibilityRole="button">
            <Text style={styles.cancelText}>Cancel</Text>
          </MotionPressable>
          <Text style={styles.heading} accessibilityRole="header">New task</Text>
          <MotionPressable
            onPress={() => void start()}
            disabled={!canStart}
            pressedScale={0.95}
            style={[styles.start, !canStart && styles.dim]}
            accessibilityRole="button"
            accessibilityState={{ disabled: !canStart, busy: starting }}
          >
            {starting ? <ActivityIndicator size="small" color={color.onPrimary} /> : <Text style={styles.startText}>Start</Text>}
          </MotionPressable>
        </View>
        <TextInput
          selectionColor={color.needsYou}
          onChangeText={(next) => {
            setText(next);
            setSelection(undefined);
          }}
          selection={selection}
          onSelectionChange={(event) => setCaret(event.nativeEvent.selection.end)}
          autoFocus
          multiline
          placeholder={path ? "What should it do? Type @ to mention a file." : "What should it do?"}
          placeholderTextColor={color.hint}
          style={styles.input}
          editable={!starting}
          accessibilityLabel="What the agent should do"
        >
          {/* The text as it is, each @mention on its chip, as the board
              draws it. */}
          {mentionSpans(text).map((span, index) =>
            span.mention ? <Text key={index} style={styles.mention}>{span.text}</Text> : span.text,
          )}
        </TextInput>
        {mention && files.length > 0 ? (
          <View style={styles.files}>
            <Text style={styles.filesTitle}>Files in {name}</Text>
            {files.map((file, index) => {
              const { name: fileName, folder } = splitPath(file);
              return (
                <MotionPressable
                  key={file}
                  onPress={() => pick(file)}
                  pressedScale={0.98}
                  style={[styles.file, index === 0 && styles.fileFirst]}
                  accessibilityRole="button"
                  accessibilityLabel={`Name ${file}`}
                >
                  <FileBadge name={fileName} directory={false} />
                  <Text style={styles.fileName} numberOfLines={1}>{fileName}</Text>
                  {folder ? <Text style={styles.fileDir} numberOfLines={1}>{folder}/</Text> : null}
                </MotionPressable>
              );
            })}
          </View>
        ) : null}
        {problem ? <Text style={styles.problem}>{problem}</Text> : null}
        {!store.daemonOnline ? (
          <Text style={styles.note}>
            {fleet.hosts.length > 1 ? `${hostName(host, hostIndex)} is offline.` : "Your Mac is offline."} You can
            start a task once it reconnects.
          </Text>
        ) : null}
      </ScrollView>

      <Animated.View style={[styles.chips, chipsStyle]} onLayout={(event) => setChipsHeight(event.nativeEvent.layout.height)}>
        {/* One row, as the board has it: a long name scrolls it sideways
            rather than wrapping it. */}
        <ScrollView horizontal showsHorizontalScrollIndicator={false} keyboardShouldPersistTaps="handled" contentContainerStyle={styles.chipRow}>
        <MotionPressable
          onPress={() => setMenu("project")}
          pressedScale={0.96}
          style={styles.chip}
          accessibilityRole="button"
          accessibilityLabel={name ? `Project: ${name}. Change` : "Choose a project folder"}
        >
          {name ? (
            <ProjectMark name={name} colour={colourIndex(path)} size={22} store={store} project={chosen?.folder} />
          ) : (
            <Feather name="folder" size={15} color={color.text} />
          )}
          <Text style={styles.chipText} numberOfLines={1}>{name || "Choose a folder"}</Text>
          <Feather name="chevron-down" size={14} color={color.quiet} />
        </MotionPressable>
        <MotionPressable
          onPress={() => setMenu("agent")}
          pressedScale={0.96}
          style={styles.chip}
          accessibilityRole="button"
          accessibilityLabel={`Agent: ${agentLabel}. Change`}
        >
          <AgentIcon kind={kind} size={16} />
          <Text style={styles.chipText} numberOfLines={1}>{agentLabel}</Text>
          <Feather name="chevron-down" size={14} color={color.quiet} />
        </MotionPressable>
        {inRepo ? (
          <MotionPressable
            onPress={() => {
              setOnACopy(!onACopy);
              remember({ onACopy: !onACopy });
            }}
            pressedScale={0.96}
            style={[styles.chip, onACopy && styles.chipOn]}
            accessibilityRole="switch"
            accessibilityState={{ checked: onACopy }}
            accessibilityLabel="New worktree: isolate changes on a new branch"
          >
            <Feather name="git-branch" size={14} color={onACopy ? color.onPrimary : color.text} />
            <Text style={[styles.chipText, onACopy && styles.chipTextOn]} numberOfLines={1}>New worktree</Text>
          </MotionPressable>
        ) : null}
        </ScrollView>
      </Animated.View>

      <Popover
        visible={menu !== null}
        onDismiss={() => setMenu(null)}
        bottom={chipsHeight + insets.bottom + 8}
        align="left"
        title={menu === "project" ? "Project" : "Agent"}
        items={menu === "project" ? projectItems : agentItems}
      />
    </View>
  );
}

const makeStyles = (c: Palette) =>
  StyleSheet.create({
    page: { flex: 1, backgroundColor: c.sheet },
    // Swiping the sheet down puts it away, as the grabber says.
    grabber: { alignSelf: "center", width: 36, height: 5, borderRadius: 3, backgroundColor: c.outline, marginTop: 8 },
    bar: { flexDirection: "row", alignItems: "center", justifyContent: "space-between", paddingHorizontal: 14, paddingTop: 12, paddingBottom: 10 },
    cancel: { height: 36, paddingHorizontal: 16, borderRadius: 18, borderWidth: 1, borderColor: c.cardEdge, backgroundColor: c.card, justifyContent: "center" },
    cancelText: { ...font.sansMedium, fontSize: scaled(14.5), color: c.text },
    heading: { ...font.sansBold, fontSize: scaled(16), color: c.text },
    start: { height: 36, minWidth: 66, paddingHorizontal: 18, borderRadius: 18, backgroundColor: c.primary, alignItems: "center", justifyContent: "center" },
    startText: { ...font.sansBold, fontSize: scaled(14.5), color: c.onPrimary },
    dim: { opacity: 0.45 },
    // A file named with @, on its chip.
    mention: { backgroundColor: c.fillStrong, color: c.text },
    input: {
      ...font.sans,
      fontSize: scaled(17),
      lineHeight: scaled(24),
      color: c.text,
      paddingHorizontal: 20,
      paddingTop: 12,
      minHeight: 120,
      textAlignVertical: "top",
    },
    files: {
      marginHorizontal: 16,
      marginTop: 8,
      padding: 6,
      borderRadius: 20,
      borderWidth: 1,
      borderColor: c.cardEdge,
      backgroundColor: c.card,
    },
    filesTitle: { ...font.sans, fontSize: scaled(12.5), color: c.quiet, paddingHorizontal: 10, paddingTop: 6, paddingBottom: 4 },
    file: { flexDirection: "row", alignItems: "center", gap: 10, height: 44, paddingHorizontal: 10, borderRadius: 14 },
    fileFirst: { backgroundColor: c.tile },
    fileName: { ...font.sansMedium, fontSize: scaled(14.5), color: c.text, flexShrink: 1 },
    fileDir: { ...font.mono, fontSize: scaled(12), color: c.quiet, marginLeft: "auto", flexShrink: 1 },
    problem: { ...font.sans, fontSize: scaled(13.5), lineHeight: scaled(19), color: c.errorText, paddingHorizontal: 20, paddingTop: 12 },
    note: { ...font.sans, fontSize: scaled(13.5), lineHeight: scaled(19), color: c.quiet, paddingHorizontal: 20, paddingTop: 12 },
    chips: { position: "absolute", left: 0, right: 0, paddingVertical: 10, backgroundColor: c.sheet },
    chipRow: { flexDirection: "row", gap: 6, paddingHorizontal: 12 },
    chip: {
      flexDirection: "row",
      alignItems: "center",
      gap: 5,
      height: 40,
      maxWidth: 200,
      paddingLeft: 8,
      paddingRight: 10,
      borderRadius: 20,
      borderWidth: 1,
      borderColor: c.cardEdge,
      backgroundColor: c.card,
    },
    chipOn: { backgroundColor: c.primary, borderColor: c.primary },
    chipText: { ...font.sansMedium, fontSize: scaled(13), color: c.text, flexShrink: 1 },
    chipTextOn: { color: c.onPrimary },
  });
