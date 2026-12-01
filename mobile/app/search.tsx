import Feather from "@expo/vector-icons/Feather";
import { useRouter } from "expo-router";
import { useEffect, useMemo, useState } from "react";
import { ActivityIndicator, ScrollView, StyleSheet, Text, TextInput, View } from "react-native";
import { useSafeAreaInsets } from "react-native-safe-area-context";

import { AgentIcon } from "../components/AgentIcon";
import { MotionPressable } from "../components/MotionPressable";
import { AgentLine } from "../components/home/AgentLine";
import { AgentTile } from "../components/home/AgentTile";
import { Glass } from "../components/home/Glass";
import { CardList, Row, SectionHeading, useFleetRows, type FleetRow } from "../components/home/Rows";
import { TopFade } from "../components/home/TopFade";
import { useStyles, useTheme } from "../lib/appearance";
import { draftNamespace } from "../lib/draft-policy";
import { useFleet } from "../lib/fleet";
import type { SearchHit } from "../lib/protocol";
import { markedSegments, markWords, searchable } from "../lib/search";
import { useSeen } from "../lib/seen";
import { font, scaled, type Palette } from "../lib/theme";
import { projectFolder, projectTitle, when } from "../lib/today";

type Found = { row: FleetRow; hit: SearchHit };

/**
 * Search: tasks by name or project, then what was said in conversations,
 * running or long over, as every paired Mac finds it. A conversation found
 * opens at the message, its words marked.
 */
export default function Search() {
  const styles = useStyles(makeStyles);
  const { color } = useTheme();
  const insets = useSafeAreaInsets();
  const router = useRouter();
  const fleet = useFleet();
  const { rows, multiDevice } = useFleetRows();
  const { isNews } = useSeen();
  const [query, setQuery] = useState("");
  const [found, setFound] = useState<{ query: string; hits: Found[]; indexing: boolean; offline: boolean } | null>(null);
  const [problem, setProblem] = useState<string | null>(null);
  const trimmed = query.trim();

  // What was said, a moment after typing stops: over the relay a search per
  // key would queue up behind itself.
  // Which Macs there are and which are connected: one that comes back is
  // searched again.
  const hostsKey = fleet.hosts.map((host) => `${host.id}${host.store.daemonOnline ? "+" : "-"}`).join("\0");
  useEffect(() => {
    setProblem(null);
    if (!searchable(trimmed)) {
      setFound(null);
      return;
    }
    let current = true;
    const timer = setTimeout(() => {
      const targets = fleet.hosts.filter((host) => host.store.daemonOnline);
      if (targets.length === 0) {
        setFound({ query: trimmed, hits: [], indexing: false, offline: true });
        return;
      }
      void Promise.allSettled(
        targets.map(async (host) => ({ host, results: await host.store.search(trimmed) })),
      ).then((settled) => {
        if (!current) return;
        const hits: Found[] = [];
        let indexing = false;
        let failure: string | null = null;
        for (const outcome of settled) {
          if (outcome.status === "rejected") {
            failure ??= outcome.reason instanceof Error ? outcome.reason.message : "Search failed.";
            continue;
          }
          const { host, results } = outcome.value;
          if (results.indexing) indexing = true;
          const index = fleet.hosts.indexOf(host);
          for (const hit of results.hits) {
            if (!hit.session) continue;
            hits.push({
              row: { key: `${host.id}:${hit.session.id}`, host, deviceName: host.name || `Computer ${index + 1}`, session: hit.session },
              hit,
            });
          }
        }
        if (hits.length === 0 && failure && settled.every((outcome) => outcome.status === "rejected")) {
          setProblem(failure);
          return;
        }
        setFound({ query: trimmed, hits, indexing, offline: false });
      });
    }, 300);
    return () => {
      current = false;
      clearTimeout(timer);
    };
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [trimmed, hostsKey]);

  const needle = trimmed.toLowerCase();
  const tasks = useMemo(
    () =>
      needle
        ? rows
            .filter(({ session, host }) =>
              session.name.toLowerCase().includes(needle) || projectTitle(host.store.prefs, projectFolder(session)).toLowerCase().includes(needle))
            .sort((a, b) => b.session.lastActivityAt - a.session.lastActivityAt)
        : [],
    [rows, needle],
  );
  // One line per conversation: the first thing found in it.
  const said = useMemo(() => {
    const seen = new Set<string>();
    return (found?.query === trimmed ? found.hits : []).filter(({ row }) => {
      if (seen.has(row.key)) return false;
      seen.add(row.key);
      return true;
    });
  }, [found, trimmed]);

  const open = (row: FleetRow, hit?: SearchHit) => {
    fleet.select(row.host.id);
    const store = row.host.store;
    if (!store.credentials) return;
    if (!store.sessions.some((session) => session.id === row.session.id)) store.rememberSession(row.session);
    router.push({
      pathname: "/session/[id]",
      params: {
        id: row.session.id,
        device: draftNamespace(store.credentials),
        ...(hit ? { message: hit.messageId, find: trimmed } : {}),
      },
    });
  };

  const pending = searchable(trimmed) && found?.query !== trimmed && !problem;
  const words = markWords(trimmed);
  const statusLine = problem ??
    (pending
      ? "Searching conversations…"
      : found?.offline
        ? fleet.hosts.length > 1
          ? "Your Macs aren't connected, so conversations weren't searched."
          : "Your Mac isn't connected, so conversations weren't searched."
      : found?.indexing
        ? "Your Mac is still reading older conversations, so more may turn up."
        : tasks.length + said.length === 0 && searchable(trimmed)
          ? "Nothing matches."
          : !searchable(trimmed)
            ? "Type a little more to search conversations."
            : "");

  return (
    <View style={[styles.page, { paddingTop: insets.top }]}>
      <View style={styles.bar}>
        <Glass style={styles.field}>
          <Feather name="search" size={15} color={color.quiet} />
          <TextInput
            value={query}
            onChangeText={setQuery}
            autoFocus
            placeholder="Search tasks and conversations"
            placeholderTextColor={color.hint}
            selectionColor={color.needsYou}
            style={styles.input}
            returnKeyType="search"
            autoCorrect={false}
            autoCapitalize="none"
            accessibilityLabel="Search tasks and conversations"
          />
          {query ? (
            <MotionPressable hitSlop={10} onPress={() => setQuery("")} pressedScale={0.9} accessibilityRole="button" accessibilityLabel="Clear">
              <View style={styles.clear}>
                <Feather name="x" size={11} color={color.page} />
              </View>
            </MotionPressable>
          ) : null}
        </Glass>
        <MotionPressable onPress={() => router.back()} hitSlop={10} pressedScale={0.94} accessibilityRole="button">
          <Text style={styles.cancel}>Cancel</Text>
        </MotionPressable>
      </View>

      <ScrollView
        contentContainerStyle={[styles.feed, { paddingBottom: insets.bottom + 24 }]}
        keyboardShouldPersistTaps="handled"
        keyboardDismissMode="on-drag"
        automaticallyAdjustKeyboardInsets
      >
        {!trimmed ? (
          <Text style={styles.hint}>Find a task by its name or project, or anything said in a conversation.</Text>
        ) : null}

        {tasks.length > 0 ? (
          <>
            <SectionHeading title="Tasks" count={tasks.length} first />
            <CardList>
              {tasks.map((row) => (
                <Row
                  key={row.key}
                  tile={<AgentTile session={row.session} />}
                  title={row.session.name}
                  marks={words}
                  detail={
                    <>
                      {multiDevice ? `${row.deviceName} · ` : ""}
                      {projectTitle(row.host.store.prefs, projectFolder(row.session))} · <AgentLine session={row.session} news={isNews(row.host.id, row.session)} />
                    </>
                  }
                  trailing={<Feather name="chevron-right" size={18} color={color.quiet} />}
                  onPress={() => open(row)}
                  label={row.session.name}
                />
              ))}
            </CardList>
          </>
        ) : null}

        {said.length > 0 ? (
          <>
            <SectionHeading title="In conversations" count={said.length} first={tasks.length === 0} />
            <CardList>
              {said.map(({ row, hit }) => (
                <MotionPressable
                  key={row.key}
                  onPress={() => open(row, hit)}
                  pressedScale={0.985}
                  style={styles.hit}
                  accessibilityRole="button"
                  accessibilityLabel={`${row.session.name}: ${hit.snippet}`}
                >
                  <View style={styles.hitTop}>
                    <AgentIcon kind={row.session.kind} size={14} />
                    <Text style={styles.hitName} numberOfLines={1}>{row.session.name}</Text>
                    <Text style={styles.hitWhen}>{when(hit.ts ?? row.session.lastActivityAt)}</Text>
                  </View>
                  <Text style={styles.snippet} numberOfLines={2}>
                    <Text style={styles.who}>{hit.role === "user" ? "You: " : "Agent: "}</Text>
                    {markedSegments(hit.snippet, words).map((segment, index) =>
                      segment.match ? <Text key={index} style={styles.match}>{segment.text}</Text> : segment.text,
                    )}
                  </Text>
                </MotionPressable>
              ))}
            </CardList>
          </>
        ) : null}

        {trimmed && statusLine ? (
          <View style={styles.status}>
            {pending ? <ActivityIndicator size="small" color={color.quiet} /> : null}
            <Text style={[styles.statusText, problem ? { color: color.errorText } : null]}>{statusLine}</Text>
          </View>
        ) : null}
      </ScrollView>
      <TopFade top={insets.top + BAR} />
    </View>
  );
}

/** The search bar's height below the clock: its gap, then the field. */
const BAR = 6 + 42;

const makeStyles = (c: Palette) =>
  StyleSheet.create({
    page: { flex: 1, backgroundColor: c.page },
    bar: { flexDirection: "row", alignItems: "center", gap: 10, paddingHorizontal: 14, paddingTop: 6 },
    field: {
      flex: 1,
      height: 42,
      borderRadius: 21,
      flexDirection: "row",
      alignItems: "center",
      gap: 9,
      paddingHorizontal: 14,
    },
    input: { ...font.sans, flex: 1, fontSize: scaled(15), color: c.text, paddingVertical: 0 },
    clear: { width: 18, height: 18, borderRadius: 9, backgroundColor: c.hint, alignItems: "center", justifyContent: "center" },
    cancel: { ...font.sansMedium, fontSize: scaled(14), color: c.text },
    feed: { paddingHorizontal: 16 },
    hint: { ...font.sans, fontSize: scaled(14), lineHeight: scaled(20), color: c.quiet, paddingHorizontal: 4, paddingTop: 20 },
    hit: { paddingHorizontal: 16, paddingVertical: 12, gap: 5 },
    hitTop: { flexDirection: "row", alignItems: "center", gap: 8 },
    hitName: { ...font.sansMedium, fontSize: scaled(13), color: c.subtle, flex: 1 },
    hitWhen: { ...font.sans, fontSize: scaled(12.5), color: c.quiet },
    snippet: { ...font.sans, fontSize: scaled(14), lineHeight: scaled(20), color: c.subtle },
    who: { color: c.quiet },
    match: { ...font.sansBold, color: c.text },
    status: { flexDirection: "row", alignItems: "center", gap: 8, paddingHorizontal: 4, paddingTop: 16 },
    statusText: { ...font.sans, fontSize: scaled(13), color: c.quiet, flexShrink: 1 },
  });
