import Feather from "@expo/vector-icons/Feather";
import { useRouter } from "expo-router";
import { ComponentProps, useCallback, useEffect, useState } from "react";
import { Alert, AppState, Linking, Platform, ScrollView, StyleSheet, Switch, Text, View } from "react-native";
import { useSafeAreaInsets } from "react-native-safe-area-context";

import { Appear } from "../components/Appear";
import { ContentColumn } from "../components/ContentColumn";
import { ALL_DEVICES, DevicePicker } from "../components/DevicePicker";
import { MotionPressable } from "../components/MotionPressable";
import { useStyles, useTheme } from "../lib/appearance";
import { hostName, useFleet } from "../lib/fleet";
import { NotifyChoice, type NotifyPrefs } from "../lib/notification-prefs";
import { askForNotifications, notifyPermission, type NotifyPermission } from "../lib/notify-permission";
import { pushFailureReason } from "../lib/push";
import { useStore } from "../lib/store";
import { font, Palette, radius, size, space, scaled } from "../lib/theme";
import { edged, eyebrow, screenTitle } from "../components/Brand";

type FeatherName = ComponentProps<typeof Feather>["name"];

/**
 * Which alerts reach this phone.
 *
 * Agentman's own, and the agents'. Two kinds from the agents, because they
 * ask different things of you: "needs you" is an agent stopped until you
 * answer, "finished" one done and waiting to be looked at. While Agentman is
 * on it speaks for the agents, so they alert only when you ask: for every
 * agent here, or one at a time from an agent's menu. None is ever shown
 * while the app is open — that rule is not a setting, because there is no
 * reason to want a banner over the screen you are already reading.
 */
export default function NotificationSettings() {
  const fleet = useFleet();
  const activeStore = useStore();
  const router = useRouter();
  const insets = useSafeAreaInsets();
  const styles = useStyles(makeStyles);
  const { color } = useTheme();
  const multiDevice = fleet.hosts.length > 1;
  const [device, setDevice] = useState<string>(() => (multiDevice ? ALL_DEVICES : (fleet.hosts[0]?.id ?? fleet.active)));
  const effectiveDevice = multiDevice && (device === ALL_DEVICES || fleet.hosts.some((host) => host.id === device))
    ? device
    : multiDevice
      ? ALL_DEVICES
      : (fleet.hosts[0]?.id ?? fleet.active);
  const showingAll = multiDevice && effectiveDevice === ALL_DEVICES;
  const targetHosts = showingAll
    ? fleet.hosts
    : fleet.hosts.filter((host) => host.id === effectiveDevice);
  const targetIndex = !showingAll ? Math.max(0, fleet.hosts.findIndex((host) => host.id === effectiveDevice)) : 0;
  const singleHost = !showingAll ? fleet.hosts[targetIndex] : undefined;
  const singleName = singleHost && multiDevice ? hostName(singleHost, targetIndex) : "Your Mac";

  const prefs: NotifyPrefs = showingAll
    ? {
        agentman: targetHosts.every((host) => host.store.notifyPrefs.agentman),
        needsYou: targetHosts.every((host) => host.store.notifyPrefs.needsYou),
        finished: targetHosts.every((host) => host.store.notifyPrefs.finished),
        agents: targetHosts.every((host) => host.store.notifyPrefs.agents),
      }
    : (singleHost?.store.notifyPrefs ?? activeStore.notifyPrefs);

  const hasMixedPrefs = showingAll && (["agentman", "needsYou", "finished", "agents"] as NotifyChoice[]).some((key) => {
    const first = targetHosts[0]?.store.notifyPrefs[key];
    return targetHosts.some((host) => host.store.notifyPrefs[key] !== first);
  });

  // iOS can switch every alert off for the app, which no choice here can
  // override. Read again whenever the app comes back, since that is where
  // someone who just changed it in Settings returns to.
  // Until iOS has asked, Settings has no switch for them: they're turned on
  // here instead.
  const [permission, setPermission] = useState<NotifyPermission | null>(null);
  const readPermission = useCallback(() => {
    if (Platform.OS === "web") return;
    void notifyPermission()
      .then(setPermission)
      .catch(() => setPermission(null));
  }, []);
  const [asking, setAsking] = useState(false);
  const allow = async () => {
    if (asking) return;
    setAsking(true);
    const granted = await askForNotifications().catch(() => false);
    // Every Mac this phone is paired with can reach it now.
    if (granted) for (const host of fleet.hosts) host.store.refreshPush();
    setAsking(false);
    readPermission();
  };
  const off = permission === "denied" || permission === "undetermined";
  useEffect(() => {
    readPermission();
    const subscription = AppState.addEventListener("change", (state) => {
      if (state === "active") readPermission();
    });
    return () => subscription.remove();
  }, [readPermission]);

  const set = (choice: NotifyChoice, value: boolean) => {
    if (showingAll) {
      for (const host of targetHosts) {
        host.store.setNotifyPrefs({ ...host.store.notifyPrefs, [choice]: value });
      }
      return;
    }
    const store = singleHost?.store ?? activeStore;
    store.setNotifyPrefs({ ...store.notifyPrefs, [choice]: value });
  };

  // Spaces' notifications are the Mac's to decide, for this phone and the
  // Mac alike: changed here, they change there. Shown switched at once.
  const spaceHosts = targetHosts.filter((host) => (host.store.prefs?.spaces?.length ?? 0) > 0);
  const everySpace = spaceHosts.length > 0 && spaceHosts.every((host) => host.store.prefs?.notifyAllSpaces === true);
  const [everySpacePicked, setEverySpacePicked] = useState<boolean | null>(null);
  useEffect(() => {
    if (everySpacePicked === everySpace) setEverySpacePicked(null);
  }, [everySpace, everySpacePicked]);
  const setEverySpace = (value: boolean) => {
    const reachable = spaceHosts.filter((host) => host.store.daemonOnline && !host.store.prefsOutdated);
    if (reachable.length === 0) {
      Alert.alert("Your Mac is offline", "Change this when it's back.");
      return;
    }
    setEverySpacePicked(value);
    for (const host of reachable) {
      host.store.changePrefs({ notifyAllSpaces: value }).catch((error: unknown) => {
        setEverySpacePicked(null);
        Alert.alert("Couldn't change it", error instanceof Error ? error.message : "Try again in a moment.");
      });
    }
  };

  const agentmanOnCount = targetHosts.filter((host) => host.store.daemonInfo?.agentman === true).length;
  const pushActiveCount = targetHosts.filter((host) => host.store.pushActive).length;
  const agentmanOn = showingAll ? agentmanOnCount > 0 : (singleHost?.store ?? activeStore).daemonInfo?.agentman === true;
  const pushActive = showingAll ? pushActiveCount > 0 : (singleHost?.store ?? activeStore).pushActive;

  return (
    <View style={[styles.page, { paddingTop: insets.top }]}>
      <ScrollView contentContainerStyle={{ paddingBottom: insets.bottom + space.xl }}>
        <ContentColumn style={styles.content}>
          <View style={styles.topBar}>
            <MotionPressable
              onPress={() => router.back()}
              hitSlop={12}
              pressedScale={0.92}
              style={styles.iconButton}
              accessibilityRole="button"
              accessibilityLabel="Back"
            >
              <Feather name="chevron-left" size={20} color={color.text} />
            </MotionPressable>
          </View>
          <Text style={styles.title} accessibilityRole="header">
            Notifications
          </Text>
          <Text style={styles.intro}>
            Agentman only notifies you when the app is closed. While it’s open, you’re already
            looking.
          </Text>
          <DevicePicker
            hosts={fleet.hosts}
            value={effectiveDevice}
            onChange={setDevice}
            includeAll
          />
          {hasMixedPrefs ? (
            <Text style={styles.footnote}>
              Paired computers currently have different alert settings. Changing a toggle below updates all of them.
            </Text>
          ) : null}

          {permission === "undetermined" ? (
            <Appear>
              <View style={[styles.card, styles.offer]}>
                <Feather name="bell" size={16} color={color.text} />
                <View style={styles.blockedCopy}>
                  <Text style={styles.blockedTitle}>Notifications aren't on yet</Text>
                  <Text style={styles.body}>
                    Turn them on to hear when an agent asks you something or finishes, even with the app closed.
                  </Text>
                  <MotionPressable
                    onPress={() => void allow()}
                    disabled={asking}
                    hitSlop={10}
                    style={styles.link}
                    accessibilityRole="button"
                    accessibilityHint="iOS asks you to confirm next"
                  >
                    <Text style={styles.linkText}>Allow notifications</Text>
                  </MotionPressable>
                </View>
              </View>
            </Appear>
          ) : null}

          {permission === "denied" ? (
            <Appear>
              <View style={[styles.card, styles.blocked]}>
                <Feather name="bell-off" size={16} color={color.needsYouText} />
                <View style={styles.blockedCopy}>
                  <Text style={styles.blockedTitle}>Notifications are off in iOS Settings</Text>
                  <Text style={styles.body}>Nothing below can reach you until they are on.</Text>
                  <MotionPressable
                    onPress={() => void Linking.openSettings()}
                    hitSlop={10}
                    style={styles.link}
                    accessibilityRole="link"
                  >
                    <Text style={styles.linkText}>Open Settings</Text>
                  </MotionPressable>
                </View>
              </View>
            </Appear>
          ) : null}

          <Appear delay={off ? 30 : 0}>
            <Text style={styles.sectionLabel}>Agentman</Text>
            <View style={styles.card}>
              <ToggleRow
                icon="message-circle"
                tint={color.working}
                label="Agentman updates"
                detail="Replies you missed, agent summaries, and notes from agents."
                value={prefs.agentman}
                onChange={(value) => set("agentman", value)}
              />
            </View>

            <Text style={styles.sectionLabel}>Your agents</Text>
            <View style={styles.card}>
              <ToggleRow
                icon="alert-circle"
                tint={color.needsYou}
                label="An agent needs you"
                detail="An agent is waiting for approval or an answer. When Agentman is enabled, its card sends the alert."
                value={prefs.needsYou}
                onChange={(value) => set("needsYou", value)}
              />
              <View style={styles.divider} />
              <ToggleRow
                icon="check-circle"
                tint={color.working}
                label="An agent finishes"
                detail="An agent finished a turn while you weren't watching. Quick turns and active threads stay quiet."
                value={prefs.finished}
                onChange={(value) => set("finished", value)}
              />
              <View style={styles.divider} />
              <ToggleRow
                icon="users"
                tint={color.muted}
                label="Hear from every agent"
                detail="By default, Agentman summarizes agent alerts. Turn this on to get notifications directly from every agent, or enable them per agent."
                value={prefs.agents}
                onChange={(value) => set("agents", value)}
              />
            </View>
            <Text style={styles.footnote}>
              {showingAll
                ? agentmanOnCount === targetHosts.length
                  ? "Agentman is enabled on all devices, so individual agents only notify you if you turn them on."
                  : agentmanOnCount > 0
                    ? `Agentman is enabled on ${agentmanOnCount} of ${targetHosts.length} devices.`
                    : "Agentman is off, so agents notify you directly."
                : agentmanOn
                  ? "Agentman is enabled, so individual agents only notify you if you turn them on."
                  : "Agentman is off, so agents notify you directly."}
            </Text>
            <Text style={styles.footnote}>
              {showingAll
                ? pushActiveCount === targetHosts.length
                  ? "Your paired computers send these, so they reach you even when the app has been closed for a while."
                  : pushActiveCount > 0
                    ? `Push is active on ${pushActiveCount} of ${targetHosts.length} devices.`
                    : pushFailureReason() ||
                      "Without push, these only arrive while the app is still running in the background."
                : pushActive
                  ? `${singleName} sends these, so they reach you even when the app has been closed for a while.`
                  : pushFailureReason() ||
                    "Without push, these only arrive while the app is still running in the background."}
            </Text>

            {spaceHosts.length > 0 ? (
              <>
                <Text style={styles.sectionLabel}>Spaces</Text>
                <View style={styles.card}>
                  <ToggleRow
                    icon="layers"
                    tint={color.muted}
                    label="Hear from every space"
                    detail="When this is off, only agents in the space you're in notify you, here and on your Mac."
                    value={everySpacePicked ?? everySpace}
                    onChange={setEverySpace}
                  />
                </View>
              </>
            ) : null}
          </Appear>
        </ContentColumn>
      </ScrollView>
    </View>
  );
}

function ToggleRow({
  icon,
  tint,
  label,
  detail,
  value,
  onChange,
}: {
  icon: FeatherName;
  tint: string;
  label: string;
  detail: string;
  value: boolean;
  onChange(value: boolean): void;
}) {
  const styles = useStyles(makeStyles);
  const { color } = useTheme();
  return (
    <View style={styles.toggleRow}>
      <View style={styles.toggleIcon}>
        <Feather name={icon} size={16} color={tint} />
      </View>
      <View style={styles.toggleCopy}>
        <Text style={styles.toggleLabel}>{label}</Text>
        <Text style={styles.body}>{detail}</Text>
      </View>
      <Switch
        value={value}
        onValueChange={onChange}
        trackColor={{ true: color.working, false: color.fillStrong }}
        thumbColor={color.onAccent}
        ios_backgroundColor={color.fillStrong}
        accessibilityLabel={label}
      />
    </View>
  );
}

const makeSiteStyles = (c: Palette) =>
  StyleSheet.create({
    page: { flex: 1, backgroundColor: c.paper },
    content: { paddingHorizontal: space.lg },
    topBar: { flexDirection: "row", paddingTop: space.sm },
    iconButton: {
      width: 40,
      height: 40,
      borderRadius: radius.pill,
      alignItems: "center",
      justifyContent: "center",
      backgroundColor: c.surface,
      ...edged(c, 2),
    },
    title: {
      ...screenTitle(c),
      marginTop: space.lg,
      marginBottom: space.xs,
    },
    intro: { ...font.sans, fontSize: size.body, lineHeight: scaled(22), color: c.muted },
    sectionLabel: {
      ...eyebrow(c),
      marginLeft: space.xxs,
      marginTop: space.xl,
      marginBottom: space.sm,
    },
    card: {
      backgroundColor: c.surface,
      borderRadius: radius.xl,
      paddingHorizontal: space.lg,
      ...edged(c, 3),
    },
    divider: { height: StyleSheet.hairlineWidth, backgroundColor: c.line },
    body: { ...font.sans, fontSize: size.caption, color: c.muted, lineHeight: scaled(19) },
    toggleRow: {
      flexDirection: "row",
      alignItems: "center",
      gap: space.md,
      paddingVertical: space.md,
    },
    toggleIcon: {
      width: 36,
      height: 36,
      borderRadius: radius.md,
      alignItems: "center",
      justifyContent: "center",
      backgroundColor: c.fill,
    },
    toggleCopy: { flex: 1, gap: 2 },
    toggleLabel: { ...font.sansMedium, fontSize: size.body, color: c.text },
    footnote: {
      ...font.sans,
      fontSize: size.label,
      lineHeight: scaled(16),
      color: c.faint,
      marginTop: space.sm,
      marginHorizontal: space.xxs,
    },
    blocked: {
      flexDirection: "row",
      alignItems: "flex-start",
      gap: space.md,
      paddingVertical: space.md,
      marginTop: space.lg,
      backgroundColor: c.needsYouWash,
      borderColor: c.needsYouEdge,
    },
    // Not yet turned on is a choice, not a fault: a plain card.
    offer: {
      flexDirection: "row",
      alignItems: "flex-start",
      gap: space.md,
      paddingVertical: space.md,
      marginTop: space.lg,
    },
    blockedCopy: { flex: 1, gap: space.xs },
    blockedTitle: { ...font.sansBold, fontSize: size.body, color: c.text },
    link: { alignSelf: "flex-start", minHeight: 24, justifyContent: "center", marginTop: space.xs },
    linkText: { ...font.sansMedium, fontSize: size.label, color: c.workingText },
  });

const makeClassicStyles = (c: Palette) =>
  StyleSheet.create({
    page: { flex: 1, backgroundColor: c.paper },
    content: { paddingHorizontal: space.lg },
    topBar: { flexDirection: "row", paddingTop: space.sm },
    iconButton: {
      width: 40,
      height: 40,
      borderRadius: radius.pill,
      alignItems: "center",
      justifyContent: "center",
      backgroundColor: c.surface,
      borderWidth: 1,
      borderColor: c.line,
    },
    title: {
      ...font.sansBold,
      fontSize: size.display,
      letterSpacing: -1.2,
      color: c.text,
      marginTop: space.lg,
      marginBottom: space.xs,
    },
    intro: { ...font.sans, fontSize: size.body, lineHeight: scaled(22), color: c.muted },
    sectionLabel: {
      ...font.sansBold,
      fontSize: size.caption,
      color: c.muted,
      marginLeft: space.xxs,
      marginTop: space.xl,
      marginBottom: space.sm,
    },
    card: {
      backgroundColor: c.surface,
      borderRadius: radius.xl,
      paddingHorizontal: space.lg,
      borderWidth: 1,
      borderColor: c.line,
    },
    divider: { height: StyleSheet.hairlineWidth, backgroundColor: c.line },
    body: { ...font.sans, fontSize: size.caption, color: c.muted, lineHeight: scaled(19) },
    toggleRow: {
      flexDirection: "row",
      alignItems: "center",
      gap: space.md,
      paddingVertical: space.md,
    },
    toggleIcon: {
      width: 36,
      height: 36,
      borderRadius: radius.md,
      alignItems: "center",
      justifyContent: "center",
      backgroundColor: c.fill,
    },
    toggleCopy: { flex: 1, gap: 2 },
    toggleLabel: { ...font.sansMedium, fontSize: size.body, color: c.text },
    footnote: {
      ...font.sans,
      fontSize: size.label,
      lineHeight: scaled(16),
      color: c.faint,
      marginTop: space.sm,
      marginHorizontal: space.xxs,
    },
    blocked: {
      flexDirection: "row",
      alignItems: "flex-start",
      gap: space.md,
      paddingVertical: space.md,
      marginTop: space.lg,
      backgroundColor: c.needsYouWash,
      borderColor: c.needsYouEdge,
    },
    // Not yet turned on is a choice, not a fault: a plain card.
    offer: {
      flexDirection: "row",
      alignItems: "flex-start",
      gap: space.md,
      paddingVertical: space.md,
      marginTop: space.lg,
    },
    blockedCopy: { flex: 1, gap: space.xs },
    blockedTitle: { ...font.sansBold, fontSize: size.body, color: c.text },
    link: { alignSelf: "flex-start", minHeight: 24, justifyContent: "center", marginTop: space.xs },
    linkText: { ...font.sansMedium, fontSize: size.label, color: c.workingText },
  });

// Today's styles for the Classic theme, the website's look's above them
// (see lib/theme: a palette's look). Keys only the new look has keep its
// values, for what only the new look shows.
type Styles = ReturnType<typeof makeSiteStyles> & ReturnType<typeof makeClassicStyles>;
const makeStyles = (c: Palette): Styles =>
  (c.look === "site" ? makeSiteStyles(c) : { ...makeSiteStyles(c), ...makeClassicStyles(c) }) as Styles;

