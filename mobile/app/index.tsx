import { Redirect, useFocusEffect, useRouter } from "expo-router";
import { useCallback, useEffect, useState } from "react";
import { AccessibilityInfo, Platform, RefreshControl, ScrollView, StyleSheet, Text, View } from "react-native";
import { SafeAreaView, useSafeAreaInsets } from "react-native-safe-area-context";

import { Appear } from "../components/Appear";
import { MotionPressable } from "../components/MotionPressable";
import { SwipeToDismiss } from "../components/SwipeToDismiss";
import { AskBody } from "../components/home/AskBody";
import Feather from "@expo/vector-icons/Feather";

import { AgentTile } from "../components/home/AgentTile";
import { AgentmanRow } from "../components/home/AgentmanRow";
import { pickOne, GlassMenuPill, type MenuChoice } from "../components/home/Glass";
import {
  CardList, Notice, Row, RowButton, ScreenHeader, SectionHeading,
  useFleetRows, useOpenAgent, type FleetRow,
} from "../components/home/Rows";
import { forgetChangeTotals, useChangeTotals, type ChangeTotals } from "../components/home/changeTotals";
import { useLastSaid } from "../components/home/lastSaid";
import { useBottomSpace } from "../components/home/tabSpace";
import { TopFade } from "../components/home/TopFade";
import { useStyles, useTheme } from "../lib/appearance";
import { hostName, useFleet } from "../lib/fleet";
import { markSeen, useSeen } from "../lib/seen";
import { useStore } from "../lib/store";
import { ago, font, type Palette, scaled } from "../lib/theme";
import { isArchived, pinnedFirst, projectFolder, projectGroups, projectTitle, todayParts, when } from "../lib/today";
import { currentSpace, entering, inSpace, sameSpace, spaceChoices, spaceLabel } from "../lib/spaces";
import { useUpdates } from "../lib/updates-context";
import { notifyPermission, wasOffered } from "../lib/notify-permission";
import { simulatorRoute } from "../lib/simulator";
import { folderName } from "../lib/session-view";

let promptedThisLaunch = false;

/**
 * The home screen, everything on it as the phone had it before tabs:
 * Agentman, search, the projects and a new task at the top; then what needs
 * you, answered right here; what finished with changes to look over; what
 * is working; then the rest, idle, until they are archived, those that
 * finished something unseen marked. Ended and archived agents are in their
 * projects.
 */
export default function Home() {
  const styles = useStyles(makeStyles);
  const { color } = useTheme();
  const insets = useSafeAreaInsets();
  const router = useRouter();
  const fleet = useFleet();
  const activeStore = useStore();
  const bottom = useBottomSpace();
  const open = useOpenAgent();
  // Its Review: what it changed, to look over and commit.
  const review = (row: FleetRow) => {
    fleet.select(row.host.id);
    router.push(`/workspace/${encodeURIComponent(row.session.id)}?tab=review`);
  };
  const { rows: fleetRows, multiDevice, anyOnline, incompatible, removed, allUnconfirmed, lastSeenAt } = useFleetRows();
  // Spaces, as the Macs keep them: in one, only its projects' agents show.
  // One picked here shows at once, before its Mac says so.
  const macs = fleet.hosts.map((host) => ({ id: host.id, prefs: host.store.prefs }));
  const spaces = spaceChoices(macs);
  const told = currentSpace(macs, fleet.active);
  const [picked, setPicked] = useState<string | null>(null);
  useEffect(() => {
    if (picked !== null && sameSpace(told, picked)) setPicked(null);
  }, [told, picked]);
  const space = spaces.length > 0 ? (picked ?? told) : "";
  const rows = fleetRows.filter((row) => inSpace(row.host.store.prefs, projectFolder(row.session), space));
  const { isNews } = useSeen();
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
    // Back from a review or the Mac: what is left to review is counted again.
    forgetChangeTotals();
    tick((n) => n + 1);
    // "now" turns into "1m" about when it should while the tab is open.
    const timer = setInterval(() => tick((n) => n + 1), 30_000);
    return () => clearInterval(timer);
  }, []));

  // Finished something not looked at, here or on any app.
  const news = (row: FleetRow) => isNews(row.host.id, row.session);
  const totals = useChangeTotals(rows.filter(news));
  // What each one finished said, so it can be read without opening it.
  const said = useLastSaid(rows.filter(news));
  // Only changes to files are to review: an agent that only answered is
  // news in the list, not a task to clear.
  const parts = todayParts(
    rows,
    (row) => news(row) && (totals(row)?.files ?? 0) > 0,
    Date.now(),
    // Archived on the phone or the Mac: done with, until it works or asks.
    (row) => isArchived(row.session, row.host.store.prefs),
  );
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
  // Notifications are offered here, once, after pairing: on a screen that
  // says what they're for before iOS asks. Not in a launch that offered an
  // update, so one sheet at a time.
  useFocusEffect(
    useCallback(() => {
      if (pending || !paired || promptedThisLaunch || Platform.OS === "web" || simulatorRoute()) return;
      let current = true;
      const timer = setTimeout(() => {
        void Promise.all([notifyPermission(), wasOffered()]).then(([permission, offered]) => {
          if (!current || promptedThisLaunch || permission !== "undetermined" || offered) return;
          promptedThisLaunch = true;
          router.push("/allow-notifications");
        }).catch(() => {});
      }, 900);
      return () => {
        current = false;
        clearTimeout(timer);
      };
    }, [pending, paired, router]),
  );

  if (!activeStore.ready) return <View style={styles.page} />;
  if (fleet.hosts.length === 0 && !activeStore.credentials) return <Redirect href="/pair" />;

  const where = (row: FleetRow) => {
    const project = projectTitle(row.host.store.prefs, projectFolder(row.session));
    return multiDevice ? `${project} · ${row.deviceName}` : project;
  };
  const nothing = parts.needsYou.length + parts.ready.length + parts.working.length === 0;
  const newTask = () => {
    const target = fleet.hosts.find((host) => host.id === fleet.active && host.store.daemonOnline) ??
      fleet.hosts.find((host) => host.store.daemonOnline);
    if (target) fleet.select(target.id);
    router.push("/new-session");
  };
  // Agentman on each Mac that has it.
  const agentmen = fleet.hosts
    .map((host, index) => ({ host, name: hostName(host, index) }))
    .filter(({ host }) => host.manager.supported);
  // The projects agents are in, each opening its own page (its agents now
  // and before, and a new task in it), and every project on Projects.
  const groups = projectGroups(
    rows.filter((row) => row.session.state !== "ended" && !isArchived(row.session, row.host.store.prefs)
      && !row.host.store.prefs?.projects?.[projectFolder(row.session)]?.hidden),
    (row) => row.host.id,
    (row, folder) => projectTitle(row.host.store.prefs, folder),
  );
  const projectMenu: MenuChoice[][] = [
    [
      { key: "all", label: "All projects", checked: true, onPress: () => {} },
      ...groups.map((group) => ({
        key: group.key,
        label: group.name,
        detail: multiDevice ? `${group.rows.length} active · ${group.rows[0].deviceName}` : `${group.rows.length} active`,
        symbol: "folder",
        icon: "folder" as const,
        onPress: () => router.push({
          pathname: "/project",
          params: { device: group.rows[0].host.id, folder: group.folder, colour: String(group.colour) },
        }),
      })),
    ],
    [{ key: "every", label: "Every project…", symbol: "square.grid.2x2", icon: "grid", onPress: () => router.push("/projects") }],
  ];
  // Into a space, or every space, on every Mac that has spaces: the one
  // the user is in is the same on all their apps.
  const enter = (name: string) => {
    const macsWithSpaces = fleet.hosts.filter((host) => (host.store.prefs?.spaces?.length ?? 0) > 0);
    const reachable = macsWithSpaces.filter((host) => host.store.daemonOnline && !host.store.prefsOutdated);
    if (reachable.length === 0) {
      setNote({ text: `${multiDevice ? "Your Macs are" : "Your Mac is"} offline. Switch spaces when it's back.` });
      return;
    }
    setPicked(name);
    const ids = entering(spaces, reachable.map((host) => host.id), name);
    for (const host of reachable) {
      if ((host.store.prefs?.space ?? "") === ids[host.id]) continue;
      host.store.changePrefs({ enterSpace: ids[host.id] }).catch((error: unknown) => {
        setPicked(null);
        setNote({ text: `Couldn't switch to ${name || "All spaces"}. ${reason(error)}` });
      });
    }
    AccessibilityInfo.announceForAccessibility(name ? `Showing ${name}` : "Showing every space");
  };
  const inThis = spaces.find((choice) => sameSpace(choice.name, space));
  const spaceMenu: MenuChoice[][] = [pickOne([
    { key: "all", label: "All spaces", checked: !inThis, onPress: () => enter("") },
    // Names alone, so they start in line: iOS draws no emoji in a menu's
    // icon column. The button above says the emoji.
    ...spaces.map((choice) => ({
      key: `space:${choice.name}`,
      label: choice.name,
      checked: choice === inThis,
      onPress: () => enter(choice.name),
    })),
  ])];
  // Looked over, or not worth it: seen, on every app, without opening each.
  const reviewed = (list: FleetRow[]) => {
    for (const host of new Set(list.map((row) => row.host))) {
      markSeen(host.id, list.filter((row) => row.host === host).map((row) => row.session), host.store);
    }
    AccessibilityInfo.announceForAccessibility(list.length === 1 ? `${list[0].session.name} reviewed` : `${list.length} marked reviewed`);
  };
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
              forgetChangeTotals();
              for (const host of fleet.hosts) host.store.refresh();
              setTimeout(() => setRefreshing(false), 600);
            }}
          />
        }
      >
        <ScreenHeader
          title="Agents"
          actions={[
            ...(anyOnline ? [{ icon: "plus" as const, label: "New task", onPress: newTask }] : []),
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
          <MotionPressable onPress={() => router.push("/search")} pressedScale={0.985} style={styles.search}
            accessibilityRole="search" accessibilityLabel="Search agents and messages">
            <Feather name="search" size={16} color={color.quiet} />
            <Text style={styles.searchText} numberOfLines={1}>Search agents and messages</Text>
          </MotionPressable>
          {agentmen.length > 0 ? (
            <CardList style={styles.agentman}>
              {agentmen.map(({ host, name }) => (
                <AgentmanRow key={host.id} host={host} deviceName={multiDevice ? name : undefined} />
              ))}
            </CardList>
          ) : null}
          {spaces.length > 0 || projectMenu[0].length > 1 ? (
            <View style={styles.pills}>
              {spaces.length > 0 ? (
                <GlassMenuPill
                  text={inThis ? spaceLabel(inThis) : "All spaces"}
                  label="Space"
                  title="Show a space"
                  groups={spaceMenu}
                  top={insets.top + 190}
                />
              ) : null}
              {projectMenu[0].length > 1 ? (
                <GlassMenuPill text="Projects" label="Projects" title="Open a project" groups={projectMenu} top={insets.top + 190} />
              ) : null}
            </View>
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
              <SectionHeading
                title="Ready to review"
                count={parts.ready.length}
                first={parts.needsYou.length === 0}
                trailing={parts.ready.length > 1 ? <HeadingButton title="Clear all" onPress={() => reviewed(parts.ready)} /> : undefined}
              />
              <CardList>
                {parts.ready.map((row) => (
                  <SwipeToDismiss key={row.key} inCard action="Reviewed" icon="check" onDismiss={() => reviewed([row])}>
                    <Row
                      tile={<AgentTile session={row.session} />}
                      title={row.session.name}
                      summary={said(row)}
                      detail={<Changed where={where(row)} totals={totals(row)} at={row.session.lastActivityAt} />}
                      trailing={<RowButton title="Review" onPress={() => review(row)} />}
                      onPress={() => open(row)}
                      label={`${row.session.name}, ready to review`}
                      actions={[{ name: "reviewed", label: "Mark reviewed", run: () => reviewed([row]) }]}
                    />
                  </SwipeToDismiss>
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
              space={inThis?.name}
              agents={rows.length}
              onProjects={() => router.navigate("/projects")}
              onStart={newTask}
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
                      unread={news(row)}
                      summary={news(row) ? said(row) : undefined}
                      detail={`${where(row)} · ${when(row.session.lastActivityAt)}`}
                      onPress={() => open(row)}
                      label={news(row) ? `${row.session.name}, finished, not opened yet` : `${row.session.name}, idle`}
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

/** A quiet word at a section heading's end: Clear all. */
function HeadingButton({ title, onPress }: { title: string; onPress(): void }) {
  const styles = useStyles(makeStyles);
  return (
    <MotionPressable onPress={onPress} pressedScale={0.94} hitSlop={10} accessibilityRole="button">
      <Text style={styles.headingButton}>{title}</Text>
    </MotionPressable>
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
function Calm({ space, agents, onProjects, onStart }: { space?: string; agents: number; onProjects(): void; onStart(): void }) {
  const styles = useStyles(makeStyles);
  return (
    <View style={styles.calm}>
      <Text style={styles.calmTitle}>Nothing needs you</Text>
      <Text style={styles.calmDetail}>
        {space && agents === 0
          ? `No agents in ${space} yet. A task you start while you're in it goes into it.`
          : agents === 0
            ? "No agents are running. Start a task to track its progress here."
            : "No agents are running or waiting for input."}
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
    search: {
      flexDirection: "row",
      alignItems: "center",
      gap: 10,
      height: 44,
      marginTop: 16,
      paddingHorizontal: 16,
      borderRadius: 22,
      backgroundColor: c.card,
      borderWidth: 1,
      borderColor: c.cardEdge,
    },
    searchText: { flex: 1, ...font.sans, fontSize: scaled(15), color: c.quiet },
    agentman: { marginTop: 12 },
    pills: { flexDirection: "row", gap: 8, marginTop: 12, marginBottom: -4 },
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
    headingButton: { ...font.sansMedium, fontSize: scaled(14), color: c.subtle },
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
