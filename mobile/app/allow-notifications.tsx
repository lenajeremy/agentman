import * as Haptics from "expo-haptics";
import { useRouter } from "expo-router";
import { useEffect, useState } from "react";
import { ActivityIndicator, Image, Platform, StyleSheet, Text, View } from "react-native";
import { useSafeAreaInsets } from "react-native-safe-area-context";

import { Appear } from "../components/Appear";
import { edged, hardShadow, heading } from "../components/Brand";
import { ContentColumn } from "../components/ContentColumn";
import { MotionPressable } from "../components/MotionPressable";
import { useStyles, useTheme } from "../lib/appearance";
import { useFleet } from "../lib/fleet";
import { askForNotifications, markOffered } from "../lib/notify-permission";
import { font, Palette, radius, size, space, scaled } from "../lib/theme";

const ICON = require("../assets/images/icon.png");

/** Two of the notifications Agentman sends, as the Mac writes them: the
 *  thread's name, then what it asks or what it did. */
const SAMPLES = [
  { title: "Login page needs your answer", body: "Can I run npm install to add the auth library?" },
  { title: "Fix the pricing page", body: "Done. Plans now show yearly prices, and the tests pass." },
];

/**
 * Notifications, offered once after pairing, before iOS asks: iOS's own
 * question carries no words of ours, so this is where Agentman shows what
 * its notifications look like and says what they're for. Allow asks iOS;
 * Not now, or swiping the sheet away, leaves the offer in Settings ›
 * Notifications.
 */
export default function AllowNotifications() {
  const router = useRouter();
  const insets = useSafeAreaInsets();
  const styles = useStyles(makeStyles);
  const { color } = useTheme();
  const fleet = useFleet();
  const [asking, setAsking] = useState(false);

  // Shown is offered: it isn't put in front of anyone twice.
  useEffect(() => {
    void markOffered();
  }, []);

  const close = () => {
    if (router.canGoBack()) router.back();
    else router.replace("/");
  };

  const allow = async () => {
    if (asking) return;
    setAsking(true);
    const granted = await askForNotifications().catch(() => false);
    if (granted) {
      if (Platform.OS !== "web") {
        void Haptics.notificationAsync(Haptics.NotificationFeedbackType.Success).catch(() => {});
      }
      // Every Mac this phone is paired with can reach it now.
      for (const host of fleet.hosts) host.store.refreshPush();
    }
    close();
  };

  return (
    <View style={[styles.page, { paddingBottom: Math.max(insets.bottom, space.lg) }]}>
      <ContentColumn narrow style={styles.content}>
        <View style={styles.samples} accessible accessibilityLabel="Two example notifications from Agentman">
          {SAMPLES.map((sample, index) => (
            <Appear key={sample.title} delay={80 + index * 90} style={[styles.card, index > 0 && styles.cardBehind]}>
              <Image source={ICON} style={styles.icon} />
              <View style={styles.cardText}>
                <View style={styles.cardTop}>
                  <Text style={styles.cardTitle} numberOfLines={1}>
                    {sample.title}
                  </Text>
                  <Text style={styles.cardTime}>{index === 0 ? "now" : "2m ago"}</Text>
                </View>
                <Text style={styles.cardBody} numberOfLines={2}>
                  {sample.body}
                </Text>
              </View>
            </Appear>
          ))}
        </View>

        <Appear delay={260}>
          <Text style={styles.title}>Know when an agent needs you</Text>
          <Text style={styles.body}>
            Agentman tells you when an agent asks you something or finishes, even with the app closed. You choose
            which ones in Settings.
          </Text>
        </Appear>
      </ContentColumn>

      <ContentColumn narrow style={styles.actions}>
        <MotionPressable
          onPress={() => void allow()}
          disabled={asking}
          style={styles.button}
          accessibilityRole="button"
          accessibilityHint="iOS asks you to confirm next"
        >
          {asking ? <ActivityIndicator size="small" color={color.onInverse} /> : null}
          <Text style={styles.buttonText}>Allow notifications</Text>
        </MotionPressable>
        <MotionPressable onPress={close} style={styles.secondaryButton} accessibilityRole="button">
          <Text style={styles.link}>Not now</Text>
        </MotionPressable>
      </ContentColumn>
    </View>
  );
}

const makeSiteStyles = (c: Palette) =>
  StyleSheet.create({
    page: { flex: 1, backgroundColor: c.paper },
    content: { flex: 1, justifyContent: "center", paddingHorizontal: space.lg },
    samples: { gap: space.sm, marginBottom: space.xl + space.md },
    card: {
      flexDirection: "row",
      alignItems: "flex-start",
      gap: space.md,
      padding: space.md,
      borderRadius: 22,
      backgroundColor: c.surface,
      ...edged(c, 3),
    },
    // The older one, as iOS lists it: a little quieter.
    cardBehind: { opacity: 0.72 },
    icon: { width: 38, height: 38, borderRadius: 9 },
    cardText: { flex: 1, gap: 2 },
    cardTop: { flexDirection: "row", alignItems: "baseline", gap: space.sm },
    cardTitle: { flex: 1, ...font.sansBold, fontSize: scaled(14.5), color: c.text },
    cardTime: { ...font.sans, fontSize: scaled(12), color: c.faint },
    cardBody: { ...font.sans, fontSize: scaled(14), lineHeight: scaled(19), color: c.muted },
    title: { ...heading(c, scaled(30)), textAlign: "center" },
    body: {
      ...font.sans,
      fontSize: size.body,
      color: c.muted,
      lineHeight: scaled(22),
      textAlign: "center",
      marginTop: space.sm,
      alignSelf: "center",
      maxWidth: 340,
    },
    actions: { paddingHorizontal: space.lg, alignItems: "center" },
    button: {
      alignSelf: "stretch",
      minHeight: 56,
      flexDirection: "row",
      gap: space.sm,
      backgroundColor: c.inverse,
      borderRadius: 14,
      ...hardShadow(c.inverseShadow),
      alignItems: "center",
      justifyContent: "center",
    },
    buttonText: { ...font.sansBold, fontSize: scaled(16), color: c.onInverse },
    secondaryButton: { paddingVertical: space.md, paddingHorizontal: space.lg, marginTop: space.xs },
    link: { ...font.sansMedium, fontSize: size.body, color: c.textSecondary },
  });

const makeClassicStyles = (c: Palette) =>
  StyleSheet.create({
    card: {
      flexDirection: "row",
      alignItems: "flex-start",
      gap: space.md,
      padding: space.md,
      borderRadius: 22,
      backgroundColor: c.surface,
      borderWidth: StyleSheet.hairlineWidth,
      borderColor: c.line,
      shadowColor: "#000000",
      shadowOpacity: 0.08,
      shadowRadius: 16,
      shadowOffset: { width: 0, height: 4 },
    },
    title: {
      ...font.sansBold,
      fontSize: scaled(28),
      letterSpacing: -0.8,
      color: c.text,
      textAlign: "center",
    },
    button: {
      alignSelf: "stretch",
      minHeight: 56,
      flexDirection: "row",
      gap: space.sm,
      backgroundColor: c.inverse,
      borderRadius: radius.pill,
      alignItems: "center",
      justifyContent: "center",
    },
  });

// The Classic theme's few differences over the website's look, as the
// pairing screens have them (app/scan.tsx).
type Styles = ReturnType<typeof makeSiteStyles>;
const makeStyles = (c: Palette): Styles =>
  (c.look === "site" ? makeSiteStyles(c) : { ...makeSiteStyles(c), ...makeClassicStyles(c) }) as Styles;
