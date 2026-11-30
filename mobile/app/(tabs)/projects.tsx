import Feather from "@expo/vector-icons/Feather";
import { useRouter } from "expo-router";
import { useMemo, useState } from "react";
import { RefreshControl, ScrollView, StyleSheet, Text, View } from "react-native";
import { useSafeAreaInsets } from "react-native-safe-area-context";

import { AgentLine } from "../../components/home/AgentLine";
import { AgentTile } from "../../components/home/AgentTile";
import { ProjectMark } from "../../components/home/ProjectTile";
import { CardList, Row, ScreenHeader, SectionHeading, useFleetRows, useOpenAgent } from "../../components/home/Rows";
import { useTabBarSpace } from "../../components/home/tabSpace";
import { useStyles, useTheme } from "../../lib/appearance";
import { useFleet } from "../../lib/fleet";
import { useSeen } from "../../lib/seen";
import { font, type Palette, scaled } from "../../lib/theme";
import { projectGroups } from "../../lib/today";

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
  const bottom = useTabBarSpace();
  const open = useOpenAgent();
  const { rows, multiDevice } = useFleetRows();
  const { isNews } = useSeen();
  const [refreshing, setRefreshing] = useState(false);

  // Ended agents belong to a project's Earlier, not here.
  const groups = useMemo(
    () => projectGroups(rows.filter((row) => row.session.state !== "ended"), (row) => row.host.id),
    [rows],
  );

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
          title="Projects"
          actions={[{ icon: "search", label: "Search", onPress: () => router.push("/search") }]}
        />
        <View style={styles.feed}>
          {groups.map((group, index) => {
            const host = group.rows[0].host;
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
                    />
                  }
                  onPress={() =>
                    router.push({
                      pathname: "/project",
                      params: { device: host.id, folder: group.folder, colour: String(group.colour) },
                    })
                  }
                />
                {device ? <Text style={styles.device}>{device}</Text> : null}
                <CardList>
                  {group.rows.map((row) => (
                    <Row
                      key={row.key}
                      tile={<AgentTile session={row.session} />}
                      title={row.session.name}
                      detail={<AgentLine session={row.session} news={isNews(row.host.id, row.session)} />}
                      trailing={<Feather name="chevron-right" size={18} color={color.quiet} />}
                      onPress={() => open(row)}
                      label={row.session.name}
                    />
                  ))}
                </CardList>
              </View>
            );
          })}
          {groups.length === 0 ? (
            <View style={styles.empty}>
              <Text style={styles.emptyTitle}>No projects yet</Text>
              <Text style={styles.emptyDetail}>
                A project shows here once an agent works in it. Tap + to start one.
              </Text>
            </View>
          ) : null}
        </View>
      </ScrollView>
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
