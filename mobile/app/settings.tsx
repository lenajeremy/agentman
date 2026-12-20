import Feather from "@expo/vector-icons/Feather";
import { useFocusEffect, useRouter } from "expo-router";
import { ComponentRef, ReactNode, useCallback, useEffect, useRef, useState } from "react";
import { AppState, Linking, Platform, ScrollView, StyleSheet, Switch, Text, View } from "react-native";
import { useSafeAreaInsets } from "react-native-safe-area-context";
import Svg, { Path, Rect } from "react-native-svg";

import { useAppLock } from "../components/AppLock";
import { BrandMark } from "../components/BrandMark";
import { DevicePicker } from "../components/DevicePicker";
import { MotionPressable } from "../components/MotionPressable";
import { GlassButton } from "../components/home/Glass";
import { TopFade } from "../components/home/TopFade";
import { useStyles, useTheme } from "../lib/appearance";
import { AppearancePreference } from "../lib/appearance-policy";
import { hostName, useFleet } from "../lib/fleet";
import { useManager } from "../lib/manager";
import { modelName } from "../lib/manager-models";
import type { NotifyChoice } from "../lib/notification-prefs";
import { notifyPermission, type NotifyPermission } from "../lib/notify-permission";
import { PRIVACY_POLICY_URL } from "../lib/privacy";
import { pushFailureReason } from "../lib/push";
import { simulatorScroll } from "../lib/simulator";
import { useStore } from "../lib/store";
import { ago, font, type Look, type Palette, scaled } from "../lib/theme";
import { appSummary, macSummary } from "../lib/updates";
import { useUpdates } from "../lib/updates-context";

const APPEARANCES: { value: AppearancePreference; label: string }[] = [
  { value: "light", label: "Light" },
  { value: "dark", label: "Dark" },
  { value: "system", label: "System" },
];

/** Today's look, or the website's while it is being refined. */
const LOOKS: { value: Look; label: string }[] = [
  { value: "classic", label: "Classic" },
  { value: "site", label: "New" },
];

/**
 * Settings, as the board draws them: your Mac, when to be told, Agentman,
 * how it looks. Below what the board shows, the rest the app has always
 * had a place for here: privacy and Face ID, and which versions run.
 */
export default function Settings() {
  const store = useStore();
  const activeManager = useManager();
  const fleet = useFleet();
  const updates = useUpdates();
  const router = useRouter();
  const insets = useSafeAreaInsets();
  const scroller = useRef<ComponentRef<typeof ScrollView>>(null);
  const scroll = simulatorScroll();
  const styles = useStyles(makeStyles);
  const { color, preference, setPreference, look, setLook } = useTheme();

  const multiDevice = fleet.hosts.length > 1;
  const managerHosts = fleet.hosts.filter((host) => host.manager.supported);
  const managerHost = managerHosts.find((host) => host.id === fleet.active) ?? managerHosts[0];
  const manager = managerHost?.manager ?? activeManager;
  const managerHostIndex = managerHost ? fleet.hosts.findIndex((host) => host.id === managerHost.id) : -1;
  const managerDeviceName =
    multiDevice && managerHost && managerHostIndex >= 0 ? hostName(managerHost, managerHostIndex) : null;

  // The counts beside Notes and Keys for whichever Mac's Agentman is shown.
  const { loadNotes, loadKeys, supported: managerSupported } = manager;
  useEffect(() => {
    if (!managerSupported) return;
    void loadNotes();
    void loadKeys();
  }, [managerSupported, loadNotes, loadKeys, managerHost?.id]);

  const openAgentmanSetting = (path: string) => {
    if (managerHost && managerHost.id !== fleet.active) fleet.select(managerHost.id);
    router.push(path as never);
  };

  // Alerts are chosen for every Mac at once here; a Mac of its own is the
  // Alerts page's. A choice shows on only when every Mac has it on.
  const hosts = fleet.hosts.length > 0 ? fleet.hosts.map((host) => host.store) : [store];
  const alertOn = (choice: NotifyChoice) => hosts.every((each) => each.notifyPrefs[choice]);
  const setAlert = (choice: NotifyChoice, value: boolean) => {
    for (const each of hosts) each.setNotifyPrefs({ ...each.notifyPrefs, [choice]: value });
  };

  // iOS can switch every alert off for the app, which nothing here
  // overrides: said beside the alerts, read again whenever the app is back.
  // Not on yet: the person said "Not now", and turns them on in Notifications.
  const [permission, setPermission] = useState<NotifyPermission | null>(null);
  const readPermission = useCallback(() => {
    if (Platform.OS === "web") return;
    void notifyPermission()
      .then(setPermission)
      .catch(() => setPermission(null));
  }, []);
  useFocusEffect(readPermission);
  useEffect(() => {
    const subscription = AppState.addEventListener("change", (state) => {
      if (state === "active") readPermission();
    });
    return () => subscription.remove();
  }, [readPermission]);

  const pushActiveCount = fleet.hosts.filter((host) => host.store.pushActive).length;
  const pushSummary = multiDevice
    ? pushActiveCount === fleet.hosts.length
      ? "On: push notifications work when the app is closed"
      : pushActiveCount > 0
        ? `On for ${pushActiveCount} of ${fleet.hosts.length} Macs`
        : pushFailureReason() || "Unavailable in this build"
    : store.pushActive
      ? "On: push notifications work when the app is closed"
      : pushFailureReason() || "Unavailable in this build";

  const settings = manager.settings;
  const macs = fleet.hosts.length > 0
    ? fleet.hosts.map((host, index) => ({ id: host.id, name: hostName(host, index), store: host.store }))
    : [{ id: "this", name: store.daemonInfo?.deviceName || "Your Mac", store }];

  return (
    <View style={[styles.page, { paddingTop: insets.top }]}>
      <View style={styles.bar}>
        <GlassButton icon="chevron-left" iconSize={22} label="Back" onPress={() => router.back()} />
      </View>
      <ScrollView
        ref={scroller}
        // A simulator started for screenshots opens partway down.
        onContentSizeChange={scroll ? () => scroller.current?.scrollTo({ y: scroll, animated: false }) : undefined}
        contentContainerStyle={{ paddingBottom: insets.bottom + 32 }}
      >
        <Text style={styles.title} accessibilityRole="header">
          Settings
        </Text>

        <View style={styles.feed}>
          <Label first>{multiDevice ? "Your Macs" : "Your Mac"}</Label>
          <Card>
            {macs.map((mac) => {
              const agents = mac.store.liveSessions.filter((session) => session.state !== "ended").length;
              const status = mac.store.daemonOnline
                ? `Connected · ${agents === 1 ? "1 agent" : `${agents} agents`}`
                : mac.store.lastSeenAt
                  ? `Offline · last seen ${ago(mac.store.lastSeenAt)} ago`
                  : "Offline";
              return (
                <View key={mac.id} style={[styles.mac, styles.divided]} accessible accessibilityLabel={`${mac.name}: ${status}`}>
                  <View style={styles.macTile}>
                    <Laptop color={color.text} />
                  </View>
                  <View style={styles.macBody}>
                    <Text style={styles.macName} numberOfLines={1}>{mac.name}</Text>
                    <View style={styles.macStatus}>
                      <View style={[styles.dot, { backgroundColor: mac.store.daemonOnline ? color.ok : color.faint }]} />
                      <Text style={styles.detail} numberOfLines={1}>{status}</Text>
                    </View>
                  </View>
                </View>
              );
            })}
            <Line label="Devices" value={String(fleet.hosts.length)} onPress={() => router.push("/devices")} last />
          </Card>

          <Label>Tell me when</Label>
          <Card>
            <Toggle label="An agent needs me" value={alertOn("needsYou")} onChange={(value) => setAlert("needsYou", value)} />
            <Toggle label="An agent finishes" value={alertOn("finished")} onChange={(value) => setAlert("finished", value)} />
            <Toggle label="Agentman updates" value={alertOn("agentman")} onChange={(value) => setAlert("agentman", value)} />
            <Line
              label="More alerts"
              value={permission === "denied" ? "Off in iOS Settings" : permission === "undetermined" ? "Not on yet" : undefined}
              tint={permission === "denied" ? color.needsYouText : undefined}
              onPress={() => router.push("/notifications")}
              last
            />
          </Card>

          {managerSupported ? (
            <>
              <Label>{managerHosts.length === 1 && managerDeviceName ? `Agentman · ${managerDeviceName}` : "Agentman"}</Label>
              {managerHosts.length > 1 && managerHost ? (
                <View style={styles.picker}>
                  <DevicePicker hosts={managerHosts} value={managerHost.id} onChange={(id) => fleet.select(id)} compact />
                </View>
              ) : null}
              <Card>
                <Line
                  label="Model"
                  value={settings ? modelName(settings.chatModel) : undefined}
                  onPress={() => openAgentmanSetting("/agentman-settings/models")}
                />
                <Toggle
                  label="Approves low-risk requests"
                  value={settings?.autoApprove ?? false}
                  disabled={!settings}
                  onChange={(autoApprove) => {
                    if (settings) void manager.saveSettings({ ...settings, autoApprove });
                  }}
                />
                <Line label="Approval rules" onPress={() => openAgentmanSetting("/agentman-settings/permissions")} />
                <Line label="Personality" onPress={() => openAgentmanSetting("/agentman-settings/personality")} />
                <Line
                  label="Notes"
                  value={manager.notes.length ? String(manager.notes.length) : undefined}
                  onPress={() => openAgentmanSetting("/agentman-settings/notes")}
                />
                <Line
                  label="Keys"
                  value={manager.keys.length ? String(manager.keys.length) : undefined}
                  onPress={() => openAgentmanSetting("/agentman-settings/keys")}
                />
                <Line label="Usage and limits" onPress={() => router.push("/usage")} last />
              </Card>
            </>
          ) : (
            <>
              <Label>Usage</Label>
              <Card>
                <Line label="Usage and limits" onPress={() => router.push("/usage")} last />
              </Card>
            </>
          )}

          <Label>Appearance</Label>
          <Segmented options={APPEARANCES} value={preference} onChange={setPreference} />
          <Label>Theme</Label>
          <Segmented options={LOOKS} value={look} onChange={setLook} />
          <Text style={styles.note}>New uses the redesigned look.</Text>

          <Label>Privacy</Label>
          <Card>
            <LockToggle />
            <Line label="Privacy policy" onPress={() => void Linking.openURL(PRIVACY_POLICY_URL)} last />
          </Card>
          <Text style={styles.note}>
            {store.sealed
              ? "Your history stays on your Mac. Traffic through the relay is end-to-end encrypted, so the relay can't read it."
              : "Your history stays on your Mac. The relay can read live traffic, but doesn't store transcripts."}
          </Text>

          <Label>About</Label>
          <Card>
            <Version
              label="This app"
              value={appSummary(updates.appVersion, updates.appBuild, updates.app)}
              behind={Boolean(updates.app)}
              onPress={() => router.push("/update?kind=app")}
            />
            {multiDevice ? (
              fleet.hosts.map((host, index) => (
                <Version
                  key={host.id}
                  label={hostName(host, index)}
                  value={macSummary(host.store.daemonInfo)}
                  behind={Boolean(updates.macFor(host.id))}
                  onPress={() => router.push(`/update?kind=mac&device=${encodeURIComponent(host.id)}`)}
                />
              ))
            ) : (
              <Version
                label="Your Mac"
                value={macSummary(updates.daemonInfo)}
                behind={Boolean(updates.mac)}
                onPress={() => router.push("/update?kind=mac")}
              />
            )}
            {multiDevice ? null : <Line label="Relay" value={store.credentials?.relayUrl ?? "—"} mono />}
            {/* Push either works or it doesn't, and when it doesn't the app
                has the reason: said, not left to guess. */}
            <Line label="Background alerts" value={pushSummary} last />
          </Card>

          <View style={styles.signature}>
            <BrandMark size={18} />
            <Text style={styles.signatureText}>agentman</Text>
          </View>
        </View>
      </ScrollView>
      <TopFade top={insets.top + BAR} />
    </View>
  );
}

/** The board's laptop: a screen over its base. */
function Laptop({ color }: { color: string }) {
  return (
    <Svg width={17} height={17} viewBox="0 0 24 24" fill="none" stroke={color} strokeWidth={2} strokeLinecap="round" strokeLinejoin="round">
      <Rect x={3} y={4} width={18} height={12} rx={2} />
      <Path d="M2 20h20" />
    </Svg>
  );
}

/** A section's name, small and grey, over its card. */
function Label({ children, first }: { children: ReactNode; first?: boolean }) {
  const styles = useStyles(makeStyles);
  return <Text style={[styles.label, first && styles.labelFirst]} accessibilityRole="header">{children}</Text>;
}

function Card({ children }: { children: ReactNode }) {
  const styles = useStyles(makeStyles);
  return <View style={styles.card}>{children}</View>;
}

/** A row: what it is, what is chosen, and a chevron when it opens more. */
function Line({ label, value, onPress, last, mono, tint }: {
  label: string;
  value?: string;
  onPress?(): void;
  last?: boolean;
  mono?: boolean;
  tint?: string;
}) {
  const styles = useStyles(makeStyles);
  const { color } = useTheme();
  const body = (
    <>
      <Text style={styles.lineLabel}>{label}</Text>
      {value ? (
        <Text style={[styles.lineValue, mono && styles.mono, tint ? { color: tint } : null]} numberOfLines={2}>
          {value}
        </Text>
      ) : (
        <View style={styles.spacer} />
      )}
      {onPress ? <Feather name="chevron-right" size={16} color={color.quiet} /> : null}
    </>
  );
  if (!onPress) {
    return (
      <View style={[styles.line, !last && styles.divided]} accessible accessibilityLabel={value ? `${label}: ${value}` : label}>
        {body}
      </View>
    );
  }
  return (
    <MotionPressable
      onPress={onPress}
      pressedScale={0.99}
      style={[styles.line, !last && styles.divided]}
      accessibilityRole="button"
      accessibilityLabel={value ? `${label}: ${value}` : label}
    >
      {body}
    </MotionPressable>
  );
}

function Toggle({ label, value, onChange, disabled, detail }: {
  label: string;
  value: boolean;
  onChange(value: boolean): void;
  disabled?: boolean;
  detail?: string | null;
}) {
  const styles = useStyles(makeStyles);
  const { color } = useTheme();
  return (
    <View style={[styles.line, styles.divided]}>
      <View style={styles.toggleBody}>
        <Text style={styles.lineLabel}>{label}</Text>
        {detail ? <Text style={styles.detail}>{detail}</Text> : null}
      </View>
      <Switch
        value={value}
        onValueChange={onChange}
        disabled={disabled}
        trackColor={{ true: color.working, false: color.fillStrong }}
        accessibilityLabel={label}
      />
    </View>
  );
}

/** Face ID for Agentman: whoever holds this phone, unlocked, otherwise has
 *  its Macs' agents. */
function LockToggle() {
  const lock = useAppLock();
  const [problem, setProblem] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);
  if (Platform.OS === "web") return null;
  return (
    <Toggle
      label={`Require ${lock.method}`}
      detail={problem ?? "Require unlock when opening Agentman or returning after being away."}
      value={lock.enabled}
      disabled={busy}
      onChange={(next) => {
        setBusy(true);
        setProblem(null);
        void lock.setEnabled(next).then((why) => {
          setProblem(why);
          setBusy(false);
        });
      }}
    />
  );
}

/** A version, which opens what is new when there is something newer. */
function Version({ label, value, behind, onPress }: { label: string; value: string; behind: boolean; onPress(): void }) {
  const { color } = useTheme();
  return behind ? (
    <Line label={label} value={value} tint={color.workingText} onPress={onPress} />
  ) : (
    <Line label={label} value={value} />
  );
}

function Segmented<T extends string>({ options, value, onChange }: {
  options: { value: T; label: string }[];
  value: T;
  onChange(value: T): void;
}) {
  const styles = useStyles(makeStyles);
  return (
    <View style={styles.segmented} accessibilityRole="radiogroup">
      {options.map((option) => {
        const on = option.value === value;
        return (
          <MotionPressable
            key={option.value}
            onPress={() => onChange(option.value)}
            pressedScale={0.97}
            style={[styles.segment, on && styles.segmentOn]}
            accessibilityRole="radio"
            accessibilityState={{ selected: on }}
          >
            <Text style={[styles.segmentText, on && styles.segmentTextOn]}>{option.label}</Text>
          </MotionPressable>
        );
      })}
    </View>
  );
}

/** The back button's bar: its padding and the button. */
const BAR = 6 + 44 + 4;

const makeStyles = (c: Palette) =>
  StyleSheet.create({
    page: { flex: 1, backgroundColor: c.page },
    bar: { paddingHorizontal: 16, paddingTop: 6, paddingBottom: 4, flexDirection: "row" },
    title: {
      ...font.display,
      fontSize: scaled(30),
      lineHeight: scaled(36),
      letterSpacing: -0.6,
      color: c.text,
      paddingHorizontal: 20,
      paddingTop: 8,
    },
    feed: { paddingHorizontal: 16 },
    label: { ...font.sansMedium, fontSize: scaled(13), color: c.quiet, paddingHorizontal: 4, paddingTop: 24, paddingBottom: 8 },
    labelFirst: { paddingTop: 20 },
    card: { backgroundColor: c.card, borderWidth: 1, borderColor: c.cardEdge, borderRadius: 18, overflow: "hidden" },
    divided: { borderBottomWidth: StyleSheet.hairlineWidth * 2, borderBottomColor: c.divider },
    mac: { flexDirection: "row", alignItems: "center", gap: 12, paddingHorizontal: 16, paddingVertical: 12 },
    macTile: { width: 32, height: 32, borderRadius: 9, backgroundColor: c.tile, alignItems: "center", justifyContent: "center" },
    macBody: { flex: 1, minWidth: 0, gap: 2 },
    macName: { ...font.sansMedium, fontSize: scaled(15), color: c.text },
    macStatus: { flexDirection: "row", alignItems: "center", gap: 5 },
    dot: { width: 6, height: 6, borderRadius: 3 },
    detail: { ...font.sans, fontSize: scaled(12.5), lineHeight: scaled(17), color: c.quiet, flexShrink: 1 },
    line: { minHeight: 46, flexDirection: "row", alignItems: "center", gap: 10, paddingHorizontal: 16, paddingVertical: 8 },
    lineLabel: { ...font.sans, fontSize: scaled(15), color: c.text, flexShrink: 0 },
    lineValue: { ...font.sans, fontSize: scaled(14), color: c.quiet, flex: 1, textAlign: "right" },
    mono: { ...font.mono, fontSize: scaled(12.5) },
    spacer: { flex: 1 },
    toggleBody: { flex: 1, minWidth: 0, gap: 2 },
    picker: { marginBottom: 10 },
    segmented: {
      flexDirection: "row",
      height: 40,
      padding: 3,
      borderRadius: 20,
      borderWidth: 1,
      borderColor: c.cardEdge,
      backgroundColor: c.card,
    },
    segment: { flex: 1, borderRadius: 16, alignItems: "center", justifyContent: "center" },
    segmentOn: { backgroundColor: c.tile },
    segmentText: { ...font.sansMedium, fontSize: scaled(13.5), color: c.quiet },
    segmentTextOn: { ...font.sansBold, color: c.text },
    note: { ...font.sans, fontSize: scaled(12.5), lineHeight: scaled(18), color: c.quiet, paddingHorizontal: 4, paddingTop: 8 },
    signature: { flexDirection: "row", alignItems: "center", justifyContent: "center", gap: 8, marginTop: 36, opacity: 0.55 },
    signatureText: { ...font.sansBold, fontSize: scaled(13), color: c.text },
  });
