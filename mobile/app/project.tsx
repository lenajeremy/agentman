import Feather from "@expo/vector-icons/Feather";
import { Redirect, useLocalSearchParams, useRouter } from "expo-router";
import { useEffect, useMemo, useState } from "react";
import { Alert, ScrollView, StyleSheet, Text, View } from "react-native";
import { useSafeAreaInsets } from "react-native-safe-area-context";

import { Loader } from "../components/Loader";
import { MotionPressable } from "../components/MotionPressable";
import { AgentLine } from "../components/home/AgentLine";
import { AgentTile } from "../components/home/AgentTile";
import { useChangeTotals } from "../components/home/changeTotals";
import { GlassButton, GlassMenu, pickOne, type MenuChoice } from "../components/home/Glass";
import { ProjectMark } from "../components/home/ProjectTile";
import { CardList, Row, SectionHeading, useOpenAgent, type FleetRow } from "../components/home/Rows";
import { TopFade } from "../components/home/TopFade";
import { useStyles, useTheme } from "../lib/appearance";
import { hostName, useFleet } from "../lib/fleet";
import { useSeen } from "../lib/seen";
import { font, type Palette, scaled } from "../lib/theme";
import { agentOrder, colourIndex, isArchived, pinnedFirst, projectFolder, projectName, projectTitle, when } from "../lib/today";
import { isHiddenFromLists } from "../lib/protocol";
import { spaceOf } from "../lib/spaces";

/**
 * A project: its agents at work now, and those that worked in it before,
 * which the Mac reads back from the folder; a new task starts in it.
 */
export default function Project() {
  const styles = useStyles(makeStyles);
  const { color } = useTheme();
  const insets = useSafeAreaInsets();
  const router = useRouter();
  const fleet = useFleet();
  const open = useOpenAgent();
  const { isNews } = useSeen();
  const { device, folder, colour } = useLocalSearchParams<{ device?: string; folder?: string; colour?: string }>();
  // Its Mac; a link without one means the Mac in use.
  const index = Math.max(0, fleet.hosts.findIndex((host) => host.id === (device || fleet.active)));
  const host = fleet.hosts[index];
  const store = host?.store;

  // What ran here before, read from the Mac while the project is open.
  useEffect(() => {
    if (!store || !folder) return;
    store.setFolderFilter(folder);
    return () => store.setFolderFilter(null);
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [store?.credentials, folder]);

  // Its branch, as the main checkout has it: asked of the repository through
  // an agent in it, or else by its folder. None outside a repository.
  const [branch, setBranch] = useState("");
  const through = host?.store.sessions.find((session) => folder && projectFolder(session) === folder)?.id;
  useEffect(() => {
    setBranch("");
    if (!store?.daemonOnline || !folder) return;
    let live = true;
    const launch = folder.replace(/^\/Users\/[^/]+\/?/, "").replace(/\/+$/, "");
    store
      .ask(through ? { type: "list_worktrees", sessionId: through } : { type: "list_worktrees", path: launch })
      .then((event) => {
        if (live) setBranch(event.worktrees?.[0]?.branch ?? "");
      })
      .catch(() => {});
    return () => {
      live = false;
    };
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [store?.daemonOnline, folder, through]);

  const rows = useMemo<FleetRow[]>(() => {
    if (!host || !folder) return [];
    const deviceName = hostName(host, index);
    const live = host.store.sessions.filter(
      (session) => projectFolder(session) === folder && !isHiddenFromLists(session),
    );
    const ids = new Set(live.map((session) => session.id));
    // With the folder chosen, the store's list is what ran in it too.
    const before = host.store.folderFilter === folder
      ? host.store.visibleSessions.filter((session) => !ids.has(session.id))
      : [];
    return [...live, ...before].map((session) => ({ key: `${host.id}:${session.id}`, host, deviceName, session }));
  }, [host, index, folder]);

  const totals = useChangeTotals(rows.filter((row) => isNews(row.host.id, row.session)));
  if (!host || !folder) return <Redirect href="/projects" />;

  // Archived agents are Earlier's, as on the Mac; pinned ones first.
  const now = pinnedFirst(
    rows
      .filter((row) => row.session.state !== "ended" && !isArchived(row.session, host.store.prefs) &&
        host.store.liveSessions.some((live) => live.id === row.session.id))
      .sort((a, b) => agentOrder(a.session, b.session)),
    () => host.store.prefs,
  );
  const nowIds = new Set(now.map((row) => row.session.id));
  const earlier = rows
    .filter((row) => !nowIds.has(row.session.id))
    .sort((a, b) => b.session.lastActivityAt - a.session.lastActivityAt);
  // A folder chosen while browsing comes relative to the Mac's home; the
  // Mac says where that is once it has read it.
  const root = folder.startsWith("/") ? folder : host.store.folderFilter === folder ? host.store.folderRoot : null;
  const name = projectTitle(host.store.prefs, root ?? folder);
  const home = root ? root.replace(/^\/Users\/[^/]+/, "~") : `~/${folder}`;

  // Its name and picture, kept by the Mac for every app: changed here, they
  // change there. Known by its folder, so not before the Mac has said where
  // a folder chosen while browsing is.
  const own = root ? host.store.prefs?.projects?.[root] : undefined;
  const failed = (title: string, error: unknown) =>
    Alert.alert(title, error instanceof Error ? error.message : "Try again in a moment.");
  const rename = (project: string) =>
    Alert.prompt(
      "Rename Project",
      "Shown on your Mac and phone. Leave blank to use the folder name.",
      [
        { text: "Cancel", style: "cancel" },
        {
          text: "Rename",
          isPreferred: true,
          onPress: (typed?: string) => {
            const next = (typed ?? "").trim();
            // The folder's own name is no name of the user's.
            const kept = next === projectName(project) ? "" : next;
            if (kept === (own?.name ?? "")) return;
            host.store.changePrefs({ project, name: kept }).catch((error) => failed(`Couldn't rename ${name}`, error));
          },
        },
      ],
      "plain-text",
      name,
    );
  // Which space it is in, as on the Mac: a project is in one at most.
  const spaces = host.store.prefs?.spaces ?? [];
  const moveTo = (project: string, space: string, said: string) => {
    if ((own?.space ?? "") === space) return;
    host.store
      .changePrefs({ project, space })
      .catch((error) => failed(space ? `Couldn't move ${name} to ${said}` : `Couldn't take ${name} out of ${said}`, error));
  };
  const setHidden = (project: string, hidden: boolean) => {
    host.store
      .changePrefs({ project, hidden })
      .catch((error) => failed(hidden ? `Couldn't hide ${name}` : `Couldn't show ${name}`, error));
  };
  // A Mac too old to keep names and pictures for every app has nothing to
  // offer here.
  const menu: MenuChoice[][] = root && !host.store.prefsOutdated
    ? [[
        { key: "rename", label: "Rename…", symbol: "pencil", icon: "edit-2", onPress: () => rename(root) },
        {
          key: "picture",
          label: "Choose Picture…",
          symbol: "photo",
          icon: "image",
          // From the Mac's own files, as the Mac's Choose Picture… is.
          onPress: () => router.push({ pathname: "/project-picture", params: { device: host.id, project: root, name } }),
        },
        ...(own?.picture
          ? [{
              key: "no-picture",
              label: "Remove Picture",
              symbol: "trash",
              icon: "x-circle" as const,
              onPress: () => {
                host.store.changePrefs({ project: root, clearPicture: true }).catch((error) => failed("Couldn't remove the picture", error));
              },
            }]
          : []),
      ],
      // Names alone, so they start in line: iOS draws no emoji in a
      // menu's icon column.
      spaces.length > 0
        ? pickOne([
            ...spaces.map((space) => ({
              key: `space:${space.id}`,
              label: space.name,
              checked: own?.space === space.id,
              onPress: () => moveTo(root, space.id, space.name),
            })),
            {
              key: "no-space",
              label: "No Space",
              checked: !own?.space || !spaces.some((space) => space.id === own.space),
              onPress: () => moveTo(root, "", spaceOf(host.store.prefs, root) || "its space"),
            },
          ])
        : [],
      [
        // Out of Projects, on the Mac too; its agents still reach Today.
        own?.hidden
          ? { key: "show", label: "Show Project", symbol: "eye", icon: "eye" as const, onPress: () => setHidden(root, false) }
          : { key: "hide", label: "Hide Project", symbol: "eye.slash", icon: "eye-off" as const, onPress: () => setHidden(root, true) },
      ]]
    : [];

  return (
    <View style={[styles.page, { paddingTop: insets.top }]}>
      <View style={styles.bar}>
        <GlassButton icon="chevron-left" iconSize={22} label="Back" onPress={() => router.back()} />
        {menu.length > 0 ? (
          <GlassMenu icon="more-horizontal" label={`${name} options`} groups={menu} top={insets.top + BAR} />
        ) : null}
      </View>
      <ScrollView contentContainerStyle={{ paddingBottom: insets.bottom + 96 }}>
        <View style={styles.head}>
          <View style={styles.titleRow}>
            <ProjectMark
              name={name}
              colour={colour !== undefined ? Number(colour) || 0 : colourIndex(root ?? folder)}
              size={30}
              session={rows.find((row) => row.session.folderIcon)?.session}
              store={host.store}
              project={root ?? folder}
            />
            <Text style={styles.title} numberOfLines={1} accessibilityRole="header">
              {name}
            </Text>
          </View>
          <Text style={styles.path} numberOfLines={1} ellipsizeMode="head">
            {[home, branch, fleet.hosts.length > 1 ? hostName(host, index) : "", root ? spaceOf(host.store.prefs, root) : "", own?.hidden ? "hidden" : ""].filter(Boolean).join(" · ")}
          </Text>
        </View>
        <View style={styles.feed}>
          {now.length > 0 ? (
            <>
              <SectionHeading title="Now" count={now.length} first />
              <CardList>
                {now.map((row) => (
                  <Row
                    key={row.key}
                    tile={<AgentTile session={row.session} />}
                    title={row.session.name}
                    detail={
                      <AgentLine
                        session={row.session}
                        news={isNews(host.id, row.session)}
                        doing={host.manager.briefs[row.session.id]?.now}
                        totals={totals(row)}
                      />
                    }
                    trailing={<Feather name="chevron-right" size={18} color={color.quiet} />}
                    onPress={() => open(row)}
                    label={row.session.name}
                  />
                ))}
              </CardList>
            </>
          ) : null}
          <SectionHeading title="Earlier" count={host.store.folderLoading || earlier.length === 0 ? undefined : earlier.length} first={now.length === 0} />
          {host.store.folderLoading && earlier.length === 0 ? (
            <View style={styles.loading}>
              <Loader size={11} />
              <Text style={styles.loadingText}>Loading history…</Text>
            </View>
          ) : earlier.length > 0 ? (
            <CardList>
              {earlier.map((row) => (
                <Row
                  key={row.key}
                  tile={<AgentTile session={{ ...row.session, state: "ended" }} />}
                  title={row.session.name}
                  // Everything here has ended: when is all there is to say.
                  detail={when(row.session.lastActivityAt)}
                  trailing={<Feather name="chevron-right" size={18} color={color.quiet} />}
                  onPress={() => {
                    if (!host.store.sessions.some((live) => live.id === row.session.id)) host.store.rememberSession(row.session);
                    open(row);
                  }}
                  label={row.session.name}
                  dimmed
                />
              ))}
            </CardList>
          ) : (
            <Text style={styles.none}>No other sessions in this project.</Text>
          )}
        </View>
      </ScrollView>
      <TopFade top={insets.top + BAR} />
      <View style={[styles.footer, { paddingBottom: Math.max(insets.bottom - 4, 14) }]} pointerEvents="box-none">
        <MotionPressable
          onPress={() => {
            fleet.select(host.id);
            router.push({ pathname: "/new-session", params: { folder } });
          }}
          disabled={!host.store.daemonOnline}
          pressedScale={0.97}
          style={[styles.start, !host.store.daemonOnline && { opacity: 0.5 }]}
          accessibilityRole="button"
        >
          <Feather name="plus" size={19} color={color.onPrimary} />
          <Text style={styles.startText} numberOfLines={1}>New task in {name}</Text>
        </MotionPressable>
      </View>
    </View>
  );
}

/** The back button's bar: its padding and the button. */
const BAR = 6 + 44 + 4;

const makeStyles = (c: Palette) =>
  StyleSheet.create({
    page: { flex: 1, backgroundColor: c.page },
    bar: { paddingHorizontal: 16, paddingTop: 6, paddingBottom: 4, flexDirection: "row", justifyContent: "space-between" },
    head: { paddingHorizontal: 20, paddingTop: 12, gap: 6 },
    titleRow: { flexDirection: "row", alignItems: "center", gap: 12 },
    title: { ...font.display, fontSize: scaled(30), lineHeight: scaled(36), letterSpacing: -0.6, color: c.text, flexShrink: 1 },
    path: { ...font.mono, fontSize: scaled(12.5), color: c.quiet },
    feed: { paddingHorizontal: 16 },
    loading: { flexDirection: "row", alignItems: "center", gap: 8, paddingHorizontal: 4, paddingVertical: 8 },
    loadingText: { ...font.sans, fontSize: scaled(13), color: c.quiet },
    none: { ...font.sans, fontSize: scaled(13.5), color: c.quiet, paddingHorizontal: 4 },
    footer: { position: "absolute", left: 18, right: 18, bottom: 0 },
    start: {
      height: 52,
      borderRadius: 26,
      backgroundColor: c.primary,
      flexDirection: "row",
      alignItems: "center",
      justifyContent: "center",
      gap: 8,
    },
    startText: { ...font.sansBold, fontSize: scaled(15), color: c.onPrimary },
  });
