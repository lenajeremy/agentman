import Feather from "@expo/vector-icons/Feather";
import { useLocalSearchParams, useRouter } from "expo-router";
import { useEffect, useState } from "react";
import { ScrollView, StyleSheet, Text, View } from "react-native";
import { useSafeAreaInsets } from "react-native-safe-area-context";

import { Loader } from "../components/Loader";
import { MotionPressable } from "../components/MotionPressable";
import { GlassButton } from "../components/home/Glass";
import { CardList, Row, SectionHeading } from "../components/home/Rows";
import { TopFade } from "../components/home/TopFade";
import { useStyles, useTheme } from "../lib/appearance";
import { agentCount, folderLabel } from "../lib/folders";
import { hostName, useFleet } from "../lib/fleet";
import type { Folder } from "../lib/protocol";
import { useStore } from "../lib/store";
import { pickFolder } from "../lib/picked-folder";
import { useDirectoryBrowser } from "../lib/use-directory-browser";
import { font, type Palette, scaled } from "../lib/theme";

/**
 * Choosing a folder to see, from Projects' filter: what agents did in it,
 * even when none is there now. It opens as a project does.
 *
 * Two ways in, and both are needed. Recent lists the folders agents ran in,
 * the only way to one the walk can't reach (it skips dot-folders and stops
 * at the Mac user's home). Browse walks the Mac, so a folder can be opened
 * before anything ran in it.
 *
 * Tapping a folder in Browse goes into it; the button at the foot opens the
 * one you are in. A row doing both would mean guessing which was meant.
 */
export default function Folders() {
  const activeStore = useStore();
  const fleet = useFleet();
  const router = useRouter();
  const insets = useSafeAreaInsets();
  const styles = useStyles(makeStyles);
  const { color } = useTheme();
  const [hostId, setHostId] = useState(
    () =>
      fleet.filter ??
      fleet.hosts.find((host) => host.id === fleet.active && host.store.daemonOnline)?.id ??
      fleet.hosts.find((host) => host.store.daemonOnline)?.id ??
      fleet.active,
  );
  const targetIndex = Math.max(0, fleet.hosts.findIndex((host) => host.id === hostId));
  const targetHost = fleet.hosts[targetIndex] ?? fleet.hosts[0];
  const store = targetHost?.store ?? activeStore;
  const targetId = targetHost?.id ?? fleet.active;
  const browser = useDirectoryBrowser(store);
  const [recent, setRecent] = useState<Folder[] | null>(null);

  const { daemonOnline, listFolders } = store;
  useEffect(() => {
    setRecent(null);
    if (!daemonOnline) return;
    let live = true;
    void listFolders()
      .then((folders) => {
        if (live) setRecent(folders);
      })
      .catch(() => {
        // Recent is a shortcut; the walk below still works without it.
        if (live) setRecent([]);
      });
    return () => {
      live = false;
    };
    // Store methods change identity as sessions update; only switching Mac
    // or reconnecting should read again.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [daemonOnline, targetId]);

  // Chosen for New task: handed back to it. From Projects: the folder
  // opens in this screen's place, so back from it comes to Projects.
  const { for: purpose } = useLocalSearchParams<{ for?: string }>();
  const forTask = purpose === "task";
  const open = (path: string) => {
    if (forTask) {
      pickFolder(targetId, path);
      router.back();
      return;
    }
    router.replace({ pathname: "/project", params: { device: targetId, folder: path } });
  };

  const atHome = browser.path === "";
  const parts = browser.path.split("/").filter(Boolean);
  const here = parts[parts.length - 1] ?? "";
  const up = parts.length > 1 ? parts[parts.length - 2] : "Home";

  return (
    <View style={[styles.page, { paddingTop: insets.top }]}>
      <View style={styles.bar}>
        <GlassButton icon="chevron-left" iconSize={22} label="Back" onPress={() => router.back()} />
      </View>
      <ScrollView contentContainerStyle={{ paddingBottom: insets.bottom + (atHome ? 32 : 112) }}>
        <View style={styles.head}>
          <Text style={styles.title} accessibilityRole="header">Choose a folder</Text>
          <Text style={styles.subtitle}>
            {forTask ? "Choose a project folder for the agent." : "View past agent sessions in this folder, even if none are active."}
          </Text>
        </View>

        {fleet.hosts.length > 1 ? (
          <ScrollView horizontal showsHorizontalScrollIndicator={false} contentContainerStyle={styles.macs}>
            {fleet.hosts.map((host, index) => {
              const on = host.id === targetId;
              return (
                <MotionPressable
                  key={host.id}
                  onPress={() => setHostId(host.id)}
                  pressedScale={0.96}
                  style={[styles.mac, on && styles.macOn]}
                  accessibilityRole="button"
                  accessibilityState={{ selected: on }}
                >
                  <Feather name="monitor" size={13} color={on ? color.onPrimary : color.quiet} />
                  <Text style={[styles.macText, on && styles.macTextOn]} numberOfLines={1}>
                    {hostName(host, index)}
                  </Text>
                </MotionPressable>
              );
            })}
          </ScrollView>
        ) : null}

        <View style={styles.feed}>
          {!daemonOnline ? (
            <Text style={styles.note}>
              {fleet.hosts.length > 1 ? `${hostName(targetHost, targetIndex)} is offline.` : "Your Mac is offline."} Folders
              will appear once it reconnects.
            </Text>
          ) : (
            <>
              {atHome && recent && recent.length > 0 ? (
                <>
                  <SectionHeading title="Recent" count={recent.length} first />
                  <CardList>
                    {recent.map((folder) => {
                      const label = folderLabel(folder.path);
                      const slash = label.lastIndexOf("/");
                      return (
                        <Row
                          key={folder.path}
                          tile={<FolderTile running={Boolean(folder.running)} />}
                          title={slash >= 0 ? label.slice(slash + 1) || label : label}
                          detail={[slash > 0 ? label.slice(0, slash) : "", counts(folder.agents, folder.running)]
                            .filter(Boolean)
                            .join(" · ")}
                          trailing={<Feather name="chevron-right" size={18} color={color.quiet} />}
                          onPress={() => open(folder.path)}
                          label={`${label}, ${counts(folder.agents, folder.running)}. Open`}
                        />
                      );
                    })}
                  </CardList>
                </>
              ) : null}

              <SectionHeading
                title="Browse"
                first={!(atHome && recent && recent.length > 0)}
                trailing={
                  <Text style={styles.where} numberOfLines={1} ellipsizeMode="head">
                    {atHome ? "~" : `~/${browser.path}`}
                  </Text>
                }
              />
              {browser.error ? <Text style={styles.error}>{browser.error}</Text> : null}
              <CardList>
                {!atHome ? (
                  <Row
                    tile={
                      <View style={styles.tile}>
                        <Feather name="corner-left-up" size={16} color={color.quiet} />
                      </View>
                    }
                    title={`Up to ${up}`}
                    onPress={browser.up}
                    label={`Up to ${up}`}
                    dimmed
                  />
                ) : null}
                {browser.folders.map((folder) => (
                  <Row
                    key={folder.name}
                    tile={<FolderTile running={Boolean(folder.running)} />}
                    title={folder.name}
                    detail={counts(folder.agents, folder.running) || undefined}
                    trailing={<Feather name="chevron-right" size={18} color={color.quiet} />}
                    onPress={() => browser.down(folder.name)}
                    label={`${folder.name}${folder.agents ? `, ${counts(folder.agents, folder.running)}` : ""}. Go in`}
                  />
                ))}
                {browser.loading && browser.folders.length === 0 ? (
                  <View style={styles.loading}>
                    <Loader size={11} />
                    <Text style={styles.loadingText}>Loading folders…</Text>
                  </View>
                ) : null}
                {!browser.loading && browser.folders.length === 0 && !browser.error ? (
                  <Text style={styles.empty}>No subfolders.</Text>
                ) : null}
              </CardList>
              {atHome ? <Text style={styles.hint}>{forTask ? "Select a folder to start in." : "Select a folder to open."}</Text> : null}
            </>
          )}
        </View>
      </ScrollView>
      <TopFade top={insets.top + BAR} />

      {!atHome && daemonOnline ? (
        <View style={[styles.foot, { paddingBottom: Math.max(insets.bottom, 16) }]}>
          <MotionPressable
            onPress={() => open(browser.path)}
            pressedScale={0.97}
            style={styles.openButton}
            accessibilityRole="button"
            accessibilityLabel={`Open ~/${browser.path}`}
          >
            <Text style={styles.openText} numberOfLines={1}>{forTask ? "Work in" : "Open"} {here}</Text>
          </MotionPressable>
        </View>
      ) : null}
    </View>
  );
}

/** A folder's mark on its tile, and a dot while an agent runs in it. */
function FolderTile({ running }: { running: boolean }) {
  const styles = useStyles(makeStyles);
  const { color } = useTheme();
  return (
    <View style={styles.tile}>
      <Feather name="folder" size={16} color={color.subtle} />
      {running ? <View style={styles.running} /> : null}
    </View>
  );
}

/** "3 agents · 2 running", the count alone when nothing runs, "" for none. */
function counts(agents?: number, running?: number): string {
  if (!agents) return "";
  return running ? `${agentCount(agents)} · ${running} running` : agentCount(agents);
}

/** The back button's bar: its padding and the button. */
const BAR = 6 + 44 + 4;

const makeStyles = (c: Palette) =>
  StyleSheet.create({
    page: { flex: 1, backgroundColor: c.page },
    bar: { paddingHorizontal: 16, paddingTop: 6, paddingBottom: 4, flexDirection: "row" },
    head: { paddingHorizontal: 20, paddingTop: 10, gap: 4 },
    title: { ...font.sansBold, fontSize: scaled(28), letterSpacing: -0.6, color: c.text },
    subtitle: { ...font.sans, fontSize: scaled(14), lineHeight: scaled(20), color: c.quiet },
    macs: { flexDirection: "row", gap: 8, paddingHorizontal: 16, paddingTop: 16 },
    mac: {
      flexDirection: "row",
      alignItems: "center",
      gap: 6,
      height: 34,
      maxWidth: 200,
      paddingHorizontal: 14,
      borderRadius: 17,
      borderWidth: 1,
      borderColor: c.outline,
    },
    macOn: { backgroundColor: c.primary, borderColor: c.primary },
    macText: { ...font.sansMedium, fontSize: scaled(13.5), color: c.text, flexShrink: 1 },
    macTextOn: { color: c.onPrimary },
    feed: { paddingHorizontal: 16 },
    tile: { width: 36, height: 36, borderRadius: 11, backgroundColor: c.tile, alignItems: "center", justifyContent: "center" },
    running: {
      position: "absolute",
      top: -2,
      right: -2,
      width: 9,
      height: 9,
      borderRadius: 5,
      borderWidth: 2,
      borderColor: c.card,
      backgroundColor: c.working,
    },
    where: { ...font.mono, fontSize: scaled(12.5), color: c.quiet, flexShrink: 1, maxWidth: "55%" },
    loading: { flexDirection: "row", alignItems: "center", gap: 9, padding: 16 },
    loadingText: { ...font.sans, fontSize: scaled(14), color: c.quiet },
    empty: { ...font.sans, fontSize: scaled(14), color: c.quiet, padding: 16 },
    error: { ...font.sans, fontSize: scaled(13.5), color: c.errorText, paddingHorizontal: 4, paddingBottom: 8 },
    hint: { ...font.sans, fontSize: scaled(12.5), color: c.quiet, paddingHorizontal: 4, paddingTop: 10 },
    note: { ...font.sans, fontSize: scaled(14), lineHeight: scaled(20), color: c.quiet, paddingHorizontal: 4, paddingTop: 24 },
    foot: {
      position: "absolute",
      left: 0,
      right: 0,
      bottom: 0,
      paddingHorizontal: 16,
      paddingTop: 12,
      backgroundColor: c.page,
      borderTopWidth: StyleSheet.hairlineWidth,
      borderTopColor: c.divider,
    },
    openButton: { height: 52, borderRadius: 26, backgroundColor: c.primary, alignItems: "center", justifyContent: "center", paddingHorizontal: 20 },
    openText: { ...font.sansBold, fontSize: scaled(15.5), color: c.onPrimary },
  });
