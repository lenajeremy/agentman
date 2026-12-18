import Feather from "@expo/vector-icons/Feather";
import { useRouter } from "expo-router";
import { useMemo, type ReactNode } from "react";
import { StyleSheet, Text, View, type StyleProp, type ViewStyle } from "react-native";

import { useStyles, useTheme } from "../../lib/appearance";
import { draftNamespace } from "../../lib/draft-policy";
import { hostName, useFleet, type Host } from "../../lib/fleet";
import type { Session } from "../../lib/protocol";
import { markedSegments } from "../../lib/search";
import { font, type Palette, scaled } from "../../lib/theme";
import { MotionPressable } from "../MotionPressable";
import { GlassButton } from "./Glass";

/** An agent, with the Mac it runs on. */
export type FleetRow = { key: string; host: Host; deviceName: string; session: Session };

/**
 * Every paired Mac's agents, hidden ones left out, and what the screens say
 * about the Macs: whether any answers, which removed this phone, the last
 * time one was seen.
 */
export function useFleetRows() {
  const fleet = useFleet();
  const rows = useMemo<FleetRow[]>(
    () =>
      fleet.hosts.flatMap((host, index) =>
        host.store.liveSessions.map((session) => ({
          key: `${host.id}:${session.id}`,
          host,
          deviceName: hostName(host, index),
          session,
        })),
      ),
    [fleet.hosts],
  );
  const named = fleet.hosts.map((host, index) => ({ host, name: hostName(host, index) }));
  const removed = named.filter(({ host }) => host.store.connection === "removed" || host.store.connection === "unconfirmed");
  return {
    rows,
    multiDevice: fleet.hosts.length > 1,
    anyOnline: fleet.hosts.some((host) => host.store.daemonOnline),
    incompatible: fleet.hosts.some((host) => host.store.connection === "incompatible"),
    removed,
    allUnconfirmed: removed.length > 0 && removed.every(({ host }) => host.store.connection === "unconfirmed"),
    lastSeenAt: fleet.hosts.reduce<number | null>((latest, host) => {
      const seen = host.store.lastSeenAt;
      return seen && (latest === null || seen > latest) ? seen : latest;
    }, null),
    hosts: named,
  };
}

/** Opens an agent's conversation, on its own Mac. */
export function useOpenAgent() {
  const router = useRouter();
  const fleet = useFleet();
  return (row: FleetRow) => {
    fleet.select(row.host.id);
    if (!row.host.store.credentials) return;
    router.push({
      pathname: "/session/[id]",
      params: { id: row.session.id, device: draftNamespace(row.host.store.credentials) },
    });
  };
}

/** A tab's title, big, with its round glass buttons beside it. */
export function ScreenHeader({
  title,
  subtitle,
  actions,
  menu,
  onBack,
}: {
  title: string;
  subtitle?: string;
  /** A screen opened from the home: the way back, before its title. */
  onBack?(): void;
  actions?: { icon: Parameters<typeof GlassButton>[0]["icon"]; label: string; onPress(): void }[];
  /** A glass button with a menu, before the others. */
  menu?: ReactNode;
}) {
  const styles = useStyles(makeStyles);
  return (
    <View style={styles.header}>
      {onBack ? <GlassButton icon="chevron-left" iconSize={22} label="Back" onPress={onBack} /> : null}
      <View style={styles.headerText}>
        <Text style={styles.title} accessibilityRole="header" numberOfLines={1}>
          {title}
        </Text>
        {subtitle ? (
          <Text style={styles.subtitle} numberOfLines={1}>
            {subtitle}
          </Text>
        ) : null}
      </View>
      <View style={styles.actions}>
        {menu}
        {actions?.map((action) => (
          <GlassButton key={action.label} icon={action.icon} label={action.label} onPress={action.onPress} />
        ))}
      </View>
    </View>
  );
}

/** A part of a screen: its name, how many, and maybe a chevron when the
 *  name opens something. */
export function SectionHeading({
  title,
  count,
  first,
  onPress,
  leading,
  trailing,
}: {
  title: string;
  count?: number;
  first?: boolean;
  onPress?(): void;
  leading?: ReactNode;
  /** At the heading's end: a total, a link. */
  trailing?: ReactNode;
}) {
  const styles = useStyles(makeStyles);
  const { color } = useTheme();
  const body = (
    <>
      {leading}
      <Text style={styles.sectionTitle} numberOfLines={1}>
        {title}
      </Text>
      {count !== undefined ? <Text style={styles.sectionCount}>{count}</Text> : null}
      {trailing ? (
        <>
          <View style={{ flex: 1 }} />
          {trailing}
        </>
      ) : null}
      {onPress ? (
        <>
          <View style={{ flex: 1 }} />
          <Feather name="chevron-right" size={18} color={color.quiet} />
        </>
      ) : null}
    </>
  );
  const style = [styles.section, first && styles.sectionFirst];
  if (!onPress) {
    return (
      <View style={style} accessibilityRole="header">
        {body}
      </View>
    );
  }
  return (
    <MotionPressable onPress={onPress} style={style} pressedScale={0.98} accessibilityRole="button"
      accessibilityLabel={`${title}${count !== undefined ? `, ${count}` : ""}. Open`}>
      {body}
    </MotionPressable>
  );
}

/** A card holding rows, divided by hairlines. */
export function CardList({ children, style }: { children: ReactNode; style?: StyleProp<ViewStyle> }) {
  const styles = useStyles(makeStyles);
  const items = (Array.isArray(children) ? children : [children]).flat().filter(Boolean);
  return (
    <View style={[styles.card, style]}>
      {items.map((child, index) => (
        <View key={index} style={index > 0 ? styles.divided : undefined}>
          {child}
        </View>
      ))}
    </View>
  );
}

/** One agent in a list: its tile, its name, a line under it, and what
 *  sits at the end (a Review button, a chevron). */
export function Row({
  tile,
  title,
  summary,
  detail,
  trailing,
  onPress,
  label,
  dimmed,
  unread,
  marks,
  actions,
}: {
  tile: ReactNode;
  title: string;
  /** Words to mark in the title: what a search found. */
  marks?: string[];
  /** What it did, in a line or two, under its name. */
  summary?: string;
  detail?: ReactNode;
  trailing?: ReactNode;
  onPress(): void;
  label: string;
  dimmed?: boolean;
  /** Finished something not looked at yet: a dot before its name. */
  unread?: boolean;
  /** What a screen reader offers besides opening it: a swipe's, which it
   *  cannot make. */
  actions?: { name: string; label: string; run(): void }[];
}) {
  const styles = useStyles(makeStyles);
  return (
    <MotionPressable onPress={onPress} pressedScale={0.985} style={styles.row} accessibilityRole="button" accessibilityLabel={label}
      accessibilityActions={actions?.map(({ name, label: said }) => ({ name, label: said }))}
      onAccessibilityAction={(event) => actions?.find(({ name }) => name === event.nativeEvent.actionName)?.run()}>
      {tile}
      <View style={styles.rowBody}>
        <View style={styles.rowTitleLine}>
          {unread ? <View style={styles.unread} /> : null}
          <Text style={[styles.rowTitle, dimmed && styles.rowTitleDimmed]} numberOfLines={1}>
            {marks?.length
              ? markedSegments(title, marks).map((segment, index) =>
                  segment.match ? <Text key={index} style={styles.mark}>{segment.text}</Text> : segment.text,
                )
              : title}
          </Text>
        </View>
        {summary ? (
          <Text style={styles.rowSummary} numberOfLines={2}>
            {summary}
          </Text>
        ) : null}
        {detail ? (
          <Text style={styles.rowDetail} numberOfLines={1}>
            {detail}
          </Text>
        ) : null}
      </View>
      {trailing}
    </MotionPressable>
  );
}

/** A small outlined button at a row's end. */
export function RowButton({ title, onPress }: { title: string; onPress(): void }) {
  const styles = useStyles(makeStyles);
  return (
    <MotionPressable onPress={onPress} pressedScale={0.94} hitSlop={8} style={styles.rowButton} accessibilityRole="button">
      <Text style={styles.rowButtonText}>{title}</Text>
    </MotionPressable>
  );
}

/** A note over the list: the Mac offline, removed, out of date. */
export function Notice({ icon, title, detail }: { icon: Parameters<typeof GlassButton>[0]["icon"]; title: string; detail: string }) {
  const styles = useStyles(makeStyles);
  const { color } = useTheme();
  return (
    <View style={styles.notice} accessibilityRole="alert">
      <Feather name={icon} size={16} color={color.errorText} style={{ marginTop: 1 }} />
      <View style={{ flex: 1, gap: 2 }}>
        <Text style={styles.noticeTitle}>{title}</Text>
        <Text style={styles.noticeDetail}>{detail}</Text>
      </View>
    </View>
  );
}

const makeStyles = (c: Palette) =>
  StyleSheet.create({
    header: {
      flexDirection: "row",
      alignItems: "center",
      paddingHorizontal: 20,
      paddingTop: 8,
      gap: 12,
    },
    headerText: { flex: 1, minWidth: 0 },
    title: { ...font.display, fontSize: scaled(30), lineHeight: scaled(36), letterSpacing: -0.6, color: c.text },
    subtitle: { ...font.sans, fontSize: scaled(13), color: c.quiet, marginTop: 1 },
    actions: { flexDirection: "row", gap: 10 },
    section: {
      flexDirection: "row",
      alignItems: "center",
      gap: 8,
      paddingHorizontal: 4,
      paddingTop: 24,
      paddingBottom: 10,
    },
    sectionFirst: { paddingTop: 20 },
    sectionTitle: { ...font.sansBold, fontSize: scaled(17), letterSpacing: -0.2, color: c.text, flexShrink: 1 },
    sectionCount: { ...font.sans, fontSize: scaled(13), color: c.quiet, marginTop: 2 },
    card: {
      backgroundColor: c.card,
      borderWidth: 1,
      borderColor: c.cardEdge,
      borderRadius: 20,
      overflow: "hidden",
    },
    divided: { borderTopWidth: 1, borderTopColor: c.divider },
    row: {
      flexDirection: "row",
      alignItems: "center",
      gap: 12,
      paddingHorizontal: 16,
      paddingVertical: 12,
    },
    rowBody: { flex: 1, minWidth: 0, gap: 3 },
    rowTitleLine: { flexDirection: "row", alignItems: "center", gap: 7 },
    rowTitle: { ...font.sansBold, fontSize: scaled(15), letterSpacing: -0.1, color: c.text, flexShrink: 1 },
    unread: { width: 7, height: 7, borderRadius: 3.5, backgroundColor: c.ok },
    rowTitleDimmed: { color: c.subtle },
    mark: { backgroundColor: c.needsYouWash, color: c.text },
    rowDetail: { ...font.sans, fontSize: scaled(12.5), color: c.quiet },
    rowSummary: { ...font.sans, fontSize: scaled(13.5), lineHeight: scaled(18.5), color: c.subtle },
    rowButton: {
      height: 30,
      paddingHorizontal: 12,
      borderRadius: 17,
      borderWidth: 1,
      borderColor: c.outline,
      justifyContent: "center",
    },
    rowButtonText: { ...font.sansBold, fontSize: scaled(13), color: c.text },
    notice: {
      flexDirection: "row",
      gap: 10,
      padding: 14,
      marginTop: 16,
      borderRadius: 16,
      backgroundColor: c.errorWash,
      borderWidth: 1,
      borderColor: c.errorEdge,
    },
    noticeTitle: { ...font.sansBold, fontSize: scaled(14), color: c.text },
    noticeDetail: { ...font.sans, fontSize: scaled(12.5), color: c.subtle },
  });
