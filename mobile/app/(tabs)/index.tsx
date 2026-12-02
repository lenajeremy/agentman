import { Redirect, useFocusEffect, useRouter } from "expo-router";
import { useCallback, useEffect, useMemo, useState } from "react";
import { AccessibilityInfo, RefreshControl, ScrollView, StyleSheet, Text, View } from "react-native";
import { SafeAreaView, useSafeAreaInsets } from "react-native-safe-area-context";

import { Appear } from "../../components/Appear";
import { MotionPressable } from "../../components/MotionPressable";
import { SwipeToDismiss } from "../../components/SwipeToDismiss";
import { AskBody } from "../../components/home/AskBody";
import { AgentTile } from "../../components/home/AgentTile";
import {
  CardList, Notice, Row, RowButton, ScreenHeader, SectionHeading,
  useFleetRows, useOpenAgent, type FleetRow,
} from "../../components/home/Rows";
import { useChangeTotals, type ChangeTotals } from "../../components/home/changeTotals";
import { useTabBarSpace } from "../../components/home/tabSpace";
import { TopFade } from "../../components/home/TopFade";
import { useStyles, useTheme } from "../../lib/appearance";
import { useFleet } from "../../lib/fleet";
import { useSeen } from "../../lib/seen";
import { useStore } from "../../lib/store";
import { ago, font, type Palette, scaled } from "../../lib/theme";
import { isArchived, pinnedFirst, projectFolder, projectTitle, todayParts, when } from "../../lib/today";
import { useUpdates } from "../../lib/updates-context";
import { folderName } from "../../lib/session-view";

let promptedThisLaunch = false;

/**
 * Today: what needs you, answered right here; what finished and is ready to
 * review; what is working; then the rest, idle, until they are archived.
 * Ended and archived agents are in their projects.
 */
export default function Today() {
  const styles = useStyles(makeStyles);
  const { color } = useTheme();
  const insets = useSafeAreaInsets();
  const router = useRouter();
  const fleet = useFleet();
  const activeStore = useStore();
  const bottom = useTabBarSpace();
  const open = useOpenAgent();
  // Its Review: what it changed, to look over and commit.
  const review = (row: FleetRow) => {
    fleet.select(row.host.id);
    router.push(`/workspace/${encodeURIComponent(row.session.id)}?tab=review`);
  };
  const { rows, multiDevice, anyOnline, incompatible, removed, allUnconfirmed, lastSeenAt } = useFleetRows();
  const { isNews, seen } = useSeen();
  const [refreshing, setRefreshing] = useState(false);
  // Swiped away and on their way to being archived: out of the list
  // already, back in it if the Mac says no.
  const [leaving, setLeaving] = useState<ReadonlySet<string>>(() => new Set());
  // What a swipe did, with Undo; or that it couldn't.
  const [note, setNote] = useState<Note | null>(null);
  useEffect(() => {
    if (!note) return;
    const timer = setTimeout(() => setNote((current) => (current === note ? null : current)), note.undo ? 5000 : 4000);
    return () => clearTimeout(timer);
  }, [note]);
  const [, tick] = useState(0);
  useFocusEffect(useCallback(() => {
    // "now" turns into "1m" about when it should while the tab is open.
    const timer = setInterval(() => tick((n) => n + 1), 30_000);
    return () => clearInterval(timer);
  }, []));

  // Archiving on another app changes Today without changing its agents.
  const archivedKey = rows.filter((row) => isArchived(row.session, row.host.store.prefs)).map((row) => row.key).join("\0");
  const parts = useMemo(
    () =>
      todayParts(
        rows,
        (row) => isNews(row.host.id, row.session),
        Date.now(),
        // Archived on the phone or the Mac: done with, until it works or asks.
        (row) => isArchived(row.session, row.host.store.prefs),
      ),
    // eslint-disable-next-line react-hooks/exhaustive-deps
    [rows, seen, archivedKey],
  );
  const totals = useChangeTotals(parts.ready);
  // Pinned on any app: first among the idle, as in the Mac's sidebar.
  const idle = pinnedFirst(parts.idle, (row) => row.host.store.prefs).filter((row) => !leaving.has(row.key));

  // A newer app or Mac is offered here once per version: not before the
  // list has drawn, and not twice in one launch.
  const { pending, outdatedDevice } = useUpdates();
  const paired = fleet.hosts.length > 0 || Boolean(activeStore.credentials);
  useFocusEffect(
    useCallback(() => {
      if (!pending || !paired || promptedThisLaunch) return;
      const timer = setTimeout(() => {
        promptedThisLaunch = true;
        const device = pending === "mac" && outdatedDevice ? `&device=${encodeURIComponent(outdatedDevice.id)}` : "";
        router.push(`/update?kind=${pending}${device}`);
      }, 1200);
      return () => clearTimeout(timer);
    }, [pending, outdatedDevice, paired, router]),
  );

  if (!activeStore.ready) return <View style={styles.page} />;
  if (fleet.hosts.length === 0 && !activeStore.credentials) return <Redirect href="/pair" />;

  const where = (row: FleetRow) => {
    const project = projectTitle(row.host.store.prefs, projectFolder(row.session));
    return multiDevice ? `${project} · ${row.deviceName}` : project;
  };
  const nothing = parts.needsYou.length + parts.ready.length + parts.working.length === 0;
  // Archived as from its menu, here and on the Mac: out of Today until it
  // works or asks again, in its project's Earlier meanwhile. Only with a
  // Mac to ask, and one new enough to keep it.
  const canArchive = (row: FleetRow) =>
    row.host.store.daemonOnline && Boolean(row.host.store.prefs) && !row.host.store.prefsOutdated;
  const archive = (row: FleetRow) => {
    const { host, session, key } = row;
    const name = session.name;
    setLeaving((current) => new Set(current).add(key));
    // Archiving unpins it, as on the Mac; pinning brings it back too, so
    // Undo pins a pinned one again.
    const pinned = host.store.prefs?.pinned?.includes(session.id) === true;
    const undo = () => {
      setNote(null);
      host.store
        .changePrefs({ sessionId: session.id, choice: pinned ? "pin" : "unarchive" })
        .catch((error: unknown) => setNote({ text: `Couldn't bring back ${name}. ${reason(error)}` }));
    };
    setNote({ text: `Archived ${name}`, undo });
    AccessibilityInfo.announceForAccessibility(`Archived ${name}`);
    host.store
      .changePrefs({ sessionId: session.id, choice: "archive" })
      .catch((error: unknown) => {
        setNote({ text: `Couldn't archive ${name}. ${reason(error)}` });
      })
      // Archived, the Mac's answer leaves it out; not, it comes back.
      .finally(() =>
        setLeaving((current) => {
          const next = new Set(current);
          next.delete(key);
          return next;
        }),
      );
  };
  // Working, what it is doing now, as its Mac's Agentman says it (the Mac's
  // line); else its project.
  const doing = (row: FleetRow) => {
    const now = row.host.manager.briefs[row.session.id]?.now?.trim();
    const at = when(row.session.lastActivityAt);
    return [now || where(row), now && multiDevice ? row.deviceName : "", at === "now" ? "" : at].filter(Boolean).join(" · ");
  };

  return (
    <View style={[styles.page, { paddingTop: insets.top }]}>
      <ScrollView
        contentContainerStyle={{ paddingBottom: bottom }}
        // An answer typed in a card stays above the keyboard, and its send
        // button takes the first tap rather than only closing the keyboard.
        automaticallyAdjustKeyboardInsets
        keyboardShouldPersistTaps="handled"
        refreshControl={
          <RefreshControl
            refreshing={refreshing}
            tintColor={color.faint}
            onRefresh={() => {
              setRefreshing(true);
              for (const host of fleet.hosts) host.store.refresh();
              setTimeout(() => setRefreshing(false), 600);
            }}
          />
        }
      >
        <ScreenHeader
          title="Today"
          actions={[
            { icon: "search", label: "Search", onPress: () => router.push("/search") },
            { icon: "settings", label: "Settings", onPress: () => router.push("/settings") },
          ]}
        />
        <View style={styles.feed}>
          {removed.length > 0 ? (
            <Notice
              icon="slash"
              title={allUnconfirmed
                ? `${removed.map(({ name }) => name).join(", ") || "Your Mac"} couldn't confirm this phone`
                : `${removed.map(({ name }) => name).join(", ") || "Your Mac"} removed this phone`}
              detail="To use it again, pair it again: on the Mac, Settings › Your phone › Show a code."
            />
          ) : null}
          {incompatible ? (
            <Notice icon="alert-triangle" title="Agentman versions do not match" detail="Update the app and Agentman on your Mac." />
          ) : !anyOnline && removed.length < fleet.hosts.length ? (
            <Notice
              icon="wifi-off"
              title={`${multiDevice ? "Your Macs are" : "Your Mac is"} offline${lastSeen(lastSeenAt)}`}
              detail="Your agents show here when it reconnects."
            />
          ) : null}

          {parts.needsYou.length > 0 ? (
            <>
              <SectionHeading title="Needs you" count={parts.needsYou.length} first />
              <View style={{ gap: 12 }}>
                {parts.needsYou.map((row) => (
                  <AskCard key={row.key} row={row} where={multiDevice ? row.deviceName : undefined} onOpen={() => open(row)} />
                ))}
              </View>
            </>
          ) : null}

          {parts.ready.length > 0 ? (
            <>
              <SectionHeading title="Ready to review" count={parts.ready.length} first={parts.needsYou.length === 0} />
              <CardList>
                {parts.ready.map((row) => (
                  <Row
                    key={row.key}
                    tile={<AgentTile session={row.session} />}
                    title={row.session.name}
                    detail={<Changed where={where(row)} totals={totals(row)} at={row.session.lastActivityAt} />}
                    trailing={<RowButton title="Review" onPress={() => review(row)} />}
                    onPress={() => open(row)}
                    label={`${row.session.name}, ready to review`}
                  />
                ))}
              </CardList>
            </>
          ) : null}

          {parts.working.length > 0 ? (
            <>
              <SectionHeading title="Working" count={parts.working.length} first={parts.needsYou.length + parts.ready.length === 0} />
              <CardList>
                {parts.working.map((row) => (
                  <Row
                    key={row.key}
                    tile={<AgentTile session={row.session} />}
                    title={row.session.name}
                    detail={doing(row)}
                    onPress={() => open(row)}
                    label={`${row.session.name}, working`}
                  />
                ))}
              </CardList>
            </>
          ) : null}

          {/* With no Mac to ask, the notice above says it all: nothing here
              could say whether anything needs you. */}
          {/* Only on an empty page: over idle agents, the list says it. */}
          {nothing && anyOnline && idle.length === 0 ? (
            <Calm
              agents={rows.length}
              onProjects={() => router.navigate("/projects")}
              onStart={() => {
                const target = fleet.hosts.find((host) => host.id === fleet.active && host.store.daemonOnline) ??
                  fleet.hosts.find((host) => host.store.daemonOnline);
                if (target) fleet.select(target.id);
                router.push("/new-session");
              }}
            />
          ) : null}

          {/* Done with for now, opened or not: still here to go back to,
              until archived, as in the Mac's sidebar. */}
          {idle.length > 0 ? (
            <>
              <SectionHeading title="Idle" count={idle.length} first={nothing} />
              <CardList>
                {idle.map((row) => (
                  <SwipeToDismiss
                    key={row.key}
                    inCard
                    action="Archive"
                    icon="archive"
                    enabled={canArchive(row)}
                    onDismiss={() => archive(row)}
                  >
                    <Row
                      tile={<AgentTile session={row.session} />}
                      title={row.session.name}
                      detail={`${where(row)} · ${when(row.session.lastActivityAt)}`}
                      onPress={() => open(row)}
                      label={`${row.session.name}, idle`}
                      actions={canArchive(row) ? [{ name: "archive", label: "Archive", run: () => archive(row) }] : undefined}
                    />
                  </SwipeToDismiss>
                ))}
              </CardList>
            </>
          ) : null}
        </View>
      </ScrollView>
      <TopFade top={insets.top} />
      {/* Just over the tab bar: the screen's own safe area ends at it. */}
      <SafeAreaView edges={["bottom"]} style={styles.noteDock} pointerEvents="box-none">
        {note ? (
          <Appear key={note.text} style={styles.note} offset={8}>
            <Text style={styles.noteText} numberOfLines={note.undo ? 1 : 2}>
              {note.text}
            </Text>
            {note.undo ? (
              <MotionPressable hitSlop={10} style={styles.noteButton} pressedScale={0.94} onPress={note.undo} accessibilityRole="button">
                <Text style={styles.noteAction}>Undo</Text>
              </MotionPressable>
            ) : null}
          </Appear>
        ) : null}
      </SafeAreaView>
    </View>
  );
}

/** What a swipe did, and the way back; or what went wrong. */
type Note = { text: string; undo?: () => void };

/** Why the Mac said no, as a sentence. */
function reason(error: unknown): string {
  const said = error instanceof Error ? error.message.trim() : "";
  if (!said) return "Try again.";
  return /[.!?]$/.test(said) ? said : `${said}.`;
}

/** An agent that needs you: which, how long it has waited, and the
 *  question itself, answered here. */
function AskCard({ row, where, onOpen }: { row: FleetRow; where?: string; onOpen(): void }) {
  const styles = useStyles(makeStyles);
  const { session, host } = row;
  const store = host.store;
  const answering = store.actions.find((action) => action.sessionId === session.id && action.kind === "answer");
  return (
    <View style={styles.ask}>
      <MotionPressable onPress={onOpen} pressedScale={0.98} hitSlop={8} style={styles.askContext}
        accessibilityRole="button" accessibilityLabel={`${session.name}, needs you. Open`}>
        <AgentTile session={session} size={24} />
        <Text style={styles.askName} numberOfLines={1}>
          {where ? `${session.name} · ${where}` : session.name}
        </Text>
        <Text style={styles.askWhen}>{when(session.lastActivityAt)}</Text>
      </MotionPressable>
      {session.question ? (
        <AskBody
          question={session.question}
          onAnswer={(answer) => store.answerQuestion(session.id, answer)}
          onOpen={onOpen}
          disabled={!store.daemonOnline}
          status={answering?.status}
          error={answering?.error}
        />
      ) : (
        <MotionPressable onPress={onOpen} pressedScale={0.98} accessibilityRole="button">
          <Text style={styles.askLine}>Waiting on your answer in {folderName(session.cwd)}</Text>
        </MotionPressable>
      )}
    </View>
  );
}

/** A finished task's line: its project and what it changed, "site · 2 files
 *  +18 −6", or when it finished while that isn't known or it changed none. */
function Changed({ where, totals, at }: { where: string; totals?: ChangeTotals; at: number }) {
  const { color } = useTheme();
  if (!totals || totals.files === 0) return <>{`${where} · ${when(at)}`}</>;
  return (
    <>
      {`${where} · ${totals.files === 1 ? "1 file" : `${totals.files} files`}`}
      {totals.added > 0 ? <Text style={{ color: color.added }}>{` +${totals.added}`}</Text> : null}
      {totals.removed > 0 ? <Text style={{ color: color.removed }}>{` −${totals.removed}`}</Text> : null}
    </>
  );
}

/** " · last seen 5m ago", " · last seen just now"; nothing when never. */
function lastSeen(at: number | null): string {
  if (!at) return "";
  const since = ago(at);
  return since === "now" ? " · last seen just now" : ` · last seen ${since} ago`;
}

/** Nothing needs you: said plainly, with the way on. */
function Calm({ agents, onProjects, onStart }: { agents: number; onProjects(): void; onStart(): void }) {
  const styles = useStyles(makeStyles);
  return (
    <View style={styles.calm}>
      <Text style={styles.calmTitle}>Nothing needs you</Text>
      <Text style={styles.calmDetail}>
        {agents === 0
          ? "No agents are running. Start a task and it shows here while it works."
          : "No agent is working or waiting on you. I'll tell you when one is."}
      </Text>
      <View style={styles.calmActions}>
        <MotionPressable onPress={onStart} pressedScale={0.95} style={styles.calmPrimary} accessibilityRole="button">
          <Text style={styles.calmPrimaryText}>New task</Text>
        </MotionPressable>
        {agents > 0 ? (
          <MotionPressable onPress={onProjects} pressedScale={0.95} style={styles.calmSecondary} accessibilityRole="button">
            <Text style={styles.calmSecondaryText}>See projects</Text>
          </MotionPressable>
        ) : null}
      </View>
    </View>
  );
}

const makeStyles = (c: Palette) =>
  StyleSheet.create({
    page: { flex: 1, backgroundColor: c.page },
    feed: { paddingHorizontal: 16 },
    ask: {
      backgroundColor: c.card,
      borderWidth: 1,
      borderColor: c.cardEdge,
      borderRadius: 20,
      paddingHorizontal: 16,
      paddingTop: 14,
      paddingBottom: 16,
      gap: 10,
    },
    askContext: { flexDirection: "row", alignItems: "center", gap: 8 },
    askName: { ...font.sansMedium, fontSize: scaled(13), color: c.subtle, flex: 1 },
    askWhen: { ...font.sans, fontSize: scaled(12.5), color: c.quiet },
    askLine: { ...font.sansBold, fontSize: scaled(15.5), color: c.text },
    calm: { paddingTop: 48, paddingHorizontal: 8, alignItems: "flex-start", gap: 6 },
    calmTitle: { ...font.sansBold, fontSize: scaled(17), color: c.text },
    calmDetail: { ...font.sans, fontSize: scaled(14), lineHeight: scaled(20), color: c.quiet },
    calmActions: { flexDirection: "row", gap: 8, marginTop: 12 },
    calmPrimary: { height: 36, paddingHorizontal: 18, borderRadius: 18, backgroundColor: c.primary, justifyContent: "center" },
    calmPrimaryText: { ...font.sansBold, fontSize: scaled(14), color: c.onPrimary },
    calmSecondary: { height: 36, paddingHorizontal: 16, borderRadius: 18, borderWidth: 1, borderColor: c.outline, justifyContent: "center" },
    calmSecondaryText: { ...font.sansMedium, fontSize: scaled(14), color: c.text },
    // As wide as the cards over it.
    noteDock: { position: "absolute", left: 0, right: 0, bottom: 0, alignItems: "center", paddingHorizontal: 16, paddingBottom: 12 },
    note: {
      width: "100%",
      maxWidth: 520,
      flexDirection: "row",
      alignItems: "center",
      gap: 12,
      paddingVertical: 12,
      paddingHorizontal: 18,
      // Not a pill: a reason can take two lines.
      borderRadius: 20,
      backgroundColor: c.inverse,
      shadowColor: c.shadow,
      shadowOpacity: 0.2,
      shadowRadius: 20,
      shadowOffset: { width: 0, height: 10 },
      elevation: 6,
    },
    noteText: { flex: 1, ...font.sans, fontSize: scaled(14), color: c.onInverse },
    noteAction: { ...font.sansBold, fontSize: scaled(14), color: c.inverseAccent },
    noteButton: { paddingVertical: 4, paddingHorizontal: 6 },
  });
