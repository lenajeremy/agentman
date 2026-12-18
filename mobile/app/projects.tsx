import Feather from "@expo/vector-icons/Feather";
import { useRouter } from "expo-router";
import { useMemo, useState } from "react";
import { RefreshControl, ScrollView, StyleSheet, Text, View } from "react-native";
import { useSafeAreaInsets } from "react-native-safe-area-context";

import { AgentLine } from "../components/home/AgentLine";
import { AgentTile } from "../components/home/AgentTile";
import { useChangeTotals } from "../components/home/changeTotals";
import { GlassMenu, type MenuChoice } from "../components/home/Glass";
import { ProjectMark } from "../components/home/ProjectTile";
import { CardList, Row, ScreenHeader, SectionHeading, useFleetRows, useOpenAgent } from "../components/home/Rows";
import { useBottomSpace } from "../components/home/tabSpace";
import { TopFade } from "../components/home/TopFade";
import { useStyles, useTheme } from "../lib/appearance";
import { hostName, useFleet } from "../lib/fleet";
import { useSeen } from "../lib/seen";
import { font, type Palette, scaled } from "../lib/theme";
import { isArchived, pinnedFirst, projectFolder, projectGroups, projectTitle } from "../lib/today";
import { currentSpace, inSpace } from "../lib/spaces";

/**
 * Projects: every project with agents in it, and its agents under it. A
 * task opens its conversation; a project's name opens the project, with
 * what ran there before.
 */
export default function Projects() {
  const styles = useStyles(makeStyles);
  const { color } = useTheme();
  const insets = useSafeAreaInsets();
  const router = useRouter();
  const fleet = useFleet();
  const bottom = useBottomSpace();
  const open = useOpenAgent();
  const { rows: every, multiDevice, anyOnline } = useFleetRows();
  // In a space, its projects only, as on the home screen.
  const space = currentSpace(fleet.hosts.map((host) => ({ id: host.id, prefs: host.store.prefs })), fleet.active);
  // One Mac's projects, when the filter picks one.
  const rows = useMemo(
    () => (fleet.filter ? every.filter((row) => row.host.id === fleet.filter) : every)
      .filter((row) => inSpace(row.host.store.prefs, projectFolder(row.session), space)),
    [every, fleet.filter, space],
  );
  const { isNews } = useSeen();
  const [refreshing, setRefreshing] = useState(false);

  // Pins and archives made on another app change Projects without changing
  // its agents.
  const choicesKey = fleet.hosts
    .map((host) => `${(host.store.prefs?.pinned ?? []).join(",")}|${rows.filter((row) => row.host.id === host.id && isArchived(row.session, host.store.prefs)).map((row) => row.key).join(",")}`)
    .join("\0");
  // Ended and archived agents belong to a project's Earlier, not here, as
  // on the Mac; pinned ones come first in their project.
  const groups = useMemo(
    () =>
      projectGroups(
        rows.filter((row) => row.session.state !== "ended" && !isArchived(row.session, row.host.store.prefs)),
        (row) => row.host.id,
        (row, folder) => projectTitle(row.host.store.prefs, folder),
      ).map((group) => ({ ...group, rows: pinnedFirst(group.rows, (row) => row.host.store.prefs) })),
    // eslint-disable-next-line react-hooks/exhaustive-deps
    [rows, choicesKey],
  );
  // Projects hidden on any of the user's apps stay out of the list, as on
  // the Mac; the filter still has them, to open or show again.
  const isHidden = (group: (typeof groups)[number]) =>
    Boolean(group.rows[0].host.store.prefs?.projects?.[group.folder]?.hidden);
  const shown = groups.filter((group) => !isHidden(group));
  const hidden = groups.filter(isHidden);
  // Projects whose agents are all archived or ended: not listed, but in
  // the filter, to open (their agents are in its Earlier), as on the Mac.
  const shelved = useMemo(() => {
    const listed = new Set(groups.map((group) => group.key));
    return projectGroups(
      rows.filter((row) => row.session.state === "ended" || isArchived(row.session, row.host.store.prefs)),
      (row) => row.host.id,
      (row, folder) => projectTitle(row.host.store.prefs, folder),
    ).filter((group) => !listed.has(group.key));
  }, [rows, groups]);
  const filterIndex = fleet.hosts.findIndex((host) => host.id === fleet.filter);
  const filtered = filterIndex >= 0 ? hostName(fleet.hosts[filterIndex], filterIndex) : "";
  const totals = useChangeTotals(rows.filter((row) => isNews(row.host.id, row.session)));
  const openProject = (group: (typeof groups)[number]) =>
    router.push({
      pathname: "/project",
      params: { device: group.rows[0].host.id, folder: group.folder, colour: String(group.colour) },
    });

  // The Mac's filter, as the phone has it: every project (this page), one
  // of them (its page), a folder no agent is in now; and, with several
  // Macs, one Mac's.
  const menu: MenuChoice[][] = [
    [
      { key: "all", label: "All projects", checked: true, onPress: () => {} },
      ...shown.map((group) => ({
        key: group.key,
        label: group.name,
        detail: multiDevice
          ? `${group.rows.length} active · ${group.rows[0].deviceName}`
          : `${group.rows.length} active`,
        symbol: "folder",
        icon: "folder" as const,
        onPress: () => openProject(group),
      })),
      ...shelved.filter((group) => !isHidden(group)).map((group) => ({
        key: group.key,
        label: group.name,
        detail: multiDevice ? `Archived · ${group.rows[0].deviceName}` : "Archived",
        symbol: "folder",
        icon: "folder" as const,
        onPress: () => openProject(group),
      })),
    ],
    hidden.map((group) => ({
      key: group.key,
      label: group.name,
      detail: `Hidden · ${group.rows.length} active`,
      symbol: "eye.slash",
      icon: "eye-off" as const,
      onPress: () => openProject(group),
    })).concat(shelved.filter(isHidden).map((group) => ({
      key: group.key,
      label: group.name,
      detail: "Hidden",
      symbol: "eye.slash",
      icon: "eye-off" as const,
      onPress: () => openProject(group),
    }))),
    multiDevice
      ? [
          { key: "every-mac", label: "Every Mac", checked: !fleet.filter, onPress: () => fleet.setFilter(null) },
          ...fleet.hosts.map((host, index) => ({
            key: `mac:${host.id}`,
            label: hostName(host, index),
            detail: host.store.daemonOnline ? undefined : "Offline",
            checked: fleet.filter === host.id,
            symbol: "laptopcomputer",
            icon: "monitor" as const,
            onPress: () => fleet.setFilter(host.id),
          })),
        ]
      : [],
    [{ key: "folder", label: "Choose a folder…", symbol: "folder.badge.plus", icon: "folder-plus", onPress: () => router.push("/folders") }],
  ];

  return (
    <View style={[styles.page, { paddingTop: insets.top }]}>
      <ScrollView
        contentContainerStyle={{ paddingBottom: bottom }}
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
          onBack={() => (router.canGoBack() ? router.back() : router.replace("/"))}
          title="Projects"
          subtitle={space ? `In ${space}` : undefined}
          menu={<GlassMenu icon="filter" label="Filter projects" title="Filter projects" groups={menu} top={64} />}
          actions={[{ icon: "search", label: "Search", onPress: () => router.push("/search") }]}
        />
        <View style={styles.feed}>
          {shown.map((group, index) => {
            const device = multiDevice ? group.rows[0].deviceName : undefined;
            return (
              <View key={group.key}>
                <SectionHeading
                  first={index === 0}
                  title={group.name}
                  count={group.rows.length}
                  leading={
                    <ProjectMark
                      name={group.name}
                      colour={group.colour}
                      session={group.rows.find((row) => row.session.folderIcon)?.session}
                      store={group.rows[0].host.store}
                      project={group.folder}
                    />
                  }
                  onPress={() => openProject(group)}
                />
                {device ? <Text style={styles.device}>{device}</Text> : null}
                <CardList>
                  {group.rows.map((row) => (
                    <Row
                      key={row.key}
                      tile={<AgentTile session={row.session} />}
                      title={row.session.name}
                      detail={
                        <AgentLine
                          session={row.session}
                          news={isNews(row.host.id, row.session)}
                          doing={row.host.manager.briefs[row.session.id]?.now}
                          totals={totals(row)}
                        />
                      }
                      trailing={<Feather name="chevron-right" size={18} color={color.quiet} />}
                      onPress={() => open(row)}
                      label={row.session.name}
                    />
                  ))}
                </CardList>
              </View>
            );
          })}
          {shown.length === 0 && hidden.length > 0 ? (
            <View style={styles.empty}>
              <Text style={styles.emptyTitle}>{hidden.length === 1 ? "Your project is hidden" : "Your projects are hidden"}</Text>
              <Text style={styles.emptyDetail}>Use the filter above to open or unhide hidden projects.</Text>
            </View>
          ) : null}
          {groups.length === 0 ? (
            <View style={styles.empty}>
              {/* Nothing heard from the Mac isn't "no projects". */}
              {(filtered ? !fleet.hosts[filterIndex].store.daemonOnline : !anyOnline) ? (
                <>
                  <Text style={styles.emptyTitle}>
                    {filtered ? `${filtered} is offline` : multiDevice ? "Your Macs are offline" : "Your Mac is offline"}
                  </Text>
                  <Text style={styles.emptyDetail}>Your projects will appear here once it reconnects.</Text>
                </>
              ) : shelved.length > 0 ? (
                <>
                  <Text style={styles.emptyTitle}>No active agents</Text>
                  <Text style={styles.emptyDetail}>Show archived projects from the filter above.</Text>
                </>
              ) : (
                <>
                  <Text style={styles.emptyTitle}>{filtered ? `Nothing on ${filtered}` : space ? `Nothing in ${space} yet` : "No projects yet"}</Text>
                  <Text style={styles.emptyDetail}>
                    {filtered
                      ? "No active agents on this Mac. Use the filter above to see other Macs."
                      : space
                        ? `A task you start while you're in it goes into it. To add a project, open it from All spaces and choose ${space} in its menu.`
                        : "Projects appear here once an agent runs in them. Tap + to start one."}
                  </Text>
                </>
              )}
            </View>
          ) : null}
        </View>
      </ScrollView>
      <TopFade top={insets.top} />
    </View>
  );
}

const makeStyles = (c: Palette) =>
  StyleSheet.create({
    page: { flex: 1, backgroundColor: c.page },
    feed: { paddingHorizontal: 16 },
    device: { ...font.sans, fontSize: scaled(12.5), color: c.quiet, marginTop: -6, marginBottom: 8, paddingHorizontal: 4 },
    empty: { paddingTop: 48, paddingHorizontal: 8, gap: 6 },
    emptyTitle: { ...font.sansBold, fontSize: scaled(17), color: c.text },
    emptyDetail: { ...font.sans, fontSize: scaled(14), lineHeight: scaled(20), color: c.quiet },
  });
