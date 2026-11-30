import * as Clipboard from "expo-clipboard";
import * as Haptics from "expo-haptics";
import Feather from "@expo/vector-icons/Feather";
import { useLocalSearchParams, useRouter } from "expo-router";
import { useEffect, useRef, useState } from "react";
import {
  ActivityIndicator,
  KeyboardAvoidingView,
  Linking,
  Platform,
  ScrollView,
  StyleSheet,
  Text,
  TextInput,
  View,
} from "react-native";
import { useSafeAreaInsets } from "react-native-safe-area-context";
import { StatusBar } from "expo-status-bar";

import { Appear } from "../components/Appear";
import { Wordmark } from "../components/BrandMark";
import { DotFill, FloodBand, OutlinedText, Sticker, hardShadow } from "../components/Brand";
import { ContentColumn } from "../components/ContentColumn";
import { PairIllustration } from "../components/Illustrations";
import { SettingsPage } from "../components/SettingsKit";
import { MotionPressable } from "../components/MotionPressable";
import { useStyles, useTheme } from "../lib/appearance";
import { pair, pairWithToken } from "../lib/client";
import { CODE_SCREEN_RELAY, DEFAULT_RELAY, linkSealing } from "../lib/pairing";
import { simulatorPairs } from "../lib/simulator";
import { PRIVACY_POLICY_URL } from "../lib/privacy";
import { SETUP_GUIDE_URL, SETUP_STEPS } from "../lib/setup-guide";
import { useStore } from "../lib/store";
import { PAIRING_CODE_LENGTH } from "../lib/protocol";
import { font, Palette, radius, size, space, scaled } from "../lib/theme";

export default function Pair() {
  const store = useStore();
  const router = useRouter();
  const insets = useSafeAreaInsets();
  const styles = useStyles(makeStyles);
  const { color, look } = useTheme();
  const site = look === "site";
  const params = useLocalSearchParams<{
    relay?: string | string[];
    token?: string | string[];
    /** The Mac's key and secret, in a link from a Mac that seals. */
    k?: string | string[];
    s?: string | string[];
  }>();
  const [relayUrl, setRelayUrl] = useState(CODE_SCREEN_RELAY);
  const [code, setCode] = useState("");
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [relayFocused, setRelayFocused] = useState(false);
  const [codeFocused, setCodeFocused] = useState(false);
  const [nameFocused, setNameFocused] = useState(false);
  /** Typing is the fallback, so it stays folded away until asked for. */
  const [manual, setManual] = useState(false);
  const [name, setName] = useState("");
  const token = firstParam(params.token);
  const canSubmit =
    store.ready &&
    relayUrl.trim().length > 0 &&
    code.replace(/\D/g, "").length === PAIRING_CODE_LENGTH;

  async function submit() {
    setBusy(true);
    setError(null);
    try {
      const creds = token
        ? await pairWithToken(firstParam(params.relay) || DEFAULT_RELAY, token, linkSealing(firstParam(params.k), firstParam(params.s)))
        : await pair(relayUrl, code);
      await store.signIn(creds, name);
      if (Platform.OS !== "web") {
        void Haptics.notificationAsync(Haptics.NotificationFeedbackType.Success).catch(
          () => {},
        );
      }
      if (router.canDismiss()) router.dismissAll();
      router.replace("/");
    } catch (err) {
      setError(err instanceof Error ? err.message : "Pairing failed.");
    } finally {
      setBusy(false);
    }
  }

  const nameField = (
    <View style={[styles.field, (Boolean(token) || Boolean(store.credentials)) && styles.nameFieldSpaced]}>
      <Text style={styles.fieldLabel}>Device name (optional)</Text>
      <TextInput
        value={name}
        onChangeText={setName}
        onFocus={() => setNameFocused(true)}
        onBlur={() => setNameFocused(false)}
        placeholder="e.g. Work laptop"
        placeholderTextColor={color.faint}
        maxLength={64}
        returnKeyType="done"
        accessibilityLabel="Device name"
        style={[styles.input, styles.nameInput, nameFocused && styles.inputFocused]}
      />
    </View>
  );
  if (token) return <SettingsPage title="Pair device" intro="Choose a name to recognize this computer on your phone.">
    <SimulatorPairs ready={store.ready} submit={submit} />
    {nameField}
    <MotionPressable style={styles.primaryButton} disabled={busy} onPress={submit} accessibilityRole="button">
      <Text style={styles.primaryButtonText}>{busy ? "Pairing…" : "Pair device"}</Text>
    </MotionPressable>
    {error && <ErrorBox message={error} />}
  </SettingsPage>;
  const pairForm = <>
    {nameField}
    {error && !manual ? <ErrorBox message={error} /> : null}

    <Appear delay={110} style={styles.actions}>
      <MotionPressable
        onPress={() => router.push({ pathname: "/scan", params: { name } })}
        style={styles.primaryButton}
        accessibilityRole="button"
        accessibilityHint="Opens the camera to read the code from your terminal"
      >
        <Feather name="maximize" size={18} color={color.onInverse} />
        <Text style={styles.primaryButtonText}>Scan QR code</Text>
      </MotionPressable>
      {!manual ? (
        <MotionPressable
          onPress={() => setManual(true)}
          style={styles.textButton}
          accessibilityRole="button"
        >
          <Text style={styles.textButtonLabel}>Enter the code instead</Text>
        </MotionPressable>
      ) : null}
    </Appear>

    {manual ? (
      <Appear style={styles.card}>
        <View style={styles.field}>
          <Text style={styles.fieldLabel}>Relay address</Text>
          <TextInput
            style={[styles.input, relayFocused && styles.inputFocused]}
            value={relayUrl}
            onChangeText={setRelayUrl}
            onFocus={() => setRelayFocused(true)}
            onBlur={() => setRelayFocused(false)}
            placeholder="relay.example.com"
            placeholderTextColor={color.faint}
            autoCapitalize="none"
            autoCorrect={false}
            keyboardType="url"
            inputMode="url"
            accessibilityLabel="Relay address"
          />
        </View>

        <View style={styles.field}>
          <Text style={styles.fieldLabel}>Pairing code</Text>
          <TextInput
            style={[
              styles.input,
              styles.codeInput,
              codeFocused && styles.inputFocused,
            ]}
            value={code}
            onChangeText={(text) =>
              setCode(text.replace(/\D/g, "").slice(0, PAIRING_CODE_LENGTH))
            }
            onFocus={() => setCodeFocused(true)}
            onBlur={() => setCodeFocused(false)}
            placeholder="0000000000"
            placeholderTextColor={color.faint}
            keyboardType="number-pad"
            maxLength={PAIRING_CODE_LENGTH}
            accessibilityLabel="Pairing code"
            autoFocus
          />
        </View>

        {error ? <ErrorBox message={error} /> : null}

        <MotionPressable
          onPress={submit}
          disabled={!canSubmit || busy}
          style={[
            styles.primaryButton,
            (!canSubmit || busy) && styles.buttonDisabled,
          ]}
          accessibilityRole="button"
          accessibilityState={{ disabled: !canSubmit || busy, busy }}
        >
          {busy ? (
            <ActivityIndicator color={color.onInverse} />
          ) : (
            <Text style={styles.primaryButtonText}>Pair with this code</Text>
          )}
        </MotionPressable>
      </Appear>
    ) : null}
  </>;

  if (store.credentials) {
    return <SettingsPage title="Add device" intro="Run am pair on the computer you want to add, then scan its QR code or enter the ten digits.">{pairForm}</SettingsPage>;
  }

  const lede = (
    <Text style={styles.lede}>
      Run <Text style={styles.ledeCode}>am pair</Text> on the computer where your agents
      work, and scan the code it shows. New to Agentman? The setup steps are below.
    </Text>
  );

  return (
    <KeyboardAvoidingView
      style={styles.page}
      behavior={Platform.OS === "ios" ? "padding" : undefined}
    >
      {/* White clock and battery over the orange band. */}
      {site ? <StatusBar style="light" /> : null}
      <ScrollView
        contentContainerStyle={[
          styles.content,
          site
            ? { paddingBottom: insets.bottom + space.xl }
            : { paddingTop: insets.top + space.md, paddingBottom: insets.bottom + space.xl },
        ]}
        keyboardShouldPersistTaps="handled"
      >
        {/* The website's first screen, as the phone's: the orange band with
            the phone sticker and an outlined title. */}
        {site ? (
        <FloodBand style={{ paddingTop: insets.top + space.md }}>
          <ContentColumn narrow style={styles.bandColumn}>
            <Appear>
              <Wordmark color={color.onFlood} />
            </Appear>
            <Appear delay={45}>
              <Sticker name="phone" size={scaled(176)} style={styles.art} />
              <Text style={styles.title} accessibilityRole="header" accessibilityLabel="Pair with your Mac">
                Pair with
              </Text>
              <OutlinedText text="your Mac" fontSize={scaled(38)} color={color.onFlood} />
            </Appear>
          </ContentColumn>
        </FloodBand>
        ) : null}

        <ContentColumn narrow style={styles.column}>
          {site ? (
            <Appear delay={60}>{lede}</Appear>
          ) : (
            <>
              <Appear>
                <Wordmark />
              </Appear>
              <Appear delay={45}>
                <PairIllustration style={styles.art} />
                <Text style={styles.title}>Pair with your Mac</Text>
                {lede}
              </Appear>
            </>
          )}

          {pairForm}

          <Appear delay={150}>
            <SetupGuide />
          </Appear>

          <View style={styles.disclosure}>
            <Text style={styles.footnote}>
              Codes expire in 60 seconds. Live traffic passes through your relay.
            </Text>
            <MotionPressable
              onPress={() => void Linking.openURL(PRIVACY_POLICY_URL)}
              style={styles.policyLink}
              hitSlop={8}
              accessibilityRole="link"
              accessibilityLabel="Read Agentman privacy policy"
            >
              <Text style={styles.policyLinkText}>Privacy policy</Text>
            </MotionPressable>
          </View>
        </ContentColumn>
      </ScrollView>
    </KeyboardAvoidingView>
  );
}

/**
 * The steps on the computer before there is a code to scan. Commands copy with
 * a tap, and with Universal Clipboard paste straight into a Mac's terminal.
 */
function SetupGuide() {
  const styles = useStyles(makeStyles);
  const { color, look } = useTheme();
  const [copied, setCopied] = useState<string | null>(null);
  const timer = useRef<ReturnType<typeof setTimeout> | null>(null);
  useEffect(() => () => { if (timer.current) clearTimeout(timer.current); }, []);

  const copy = (command: string) => {
    void Clipboard.setStringAsync(command);
    if (Platform.OS !== "web") void Haptics.selectionAsync().catch(() => {});
    setCopied(command);
    if (timer.current) clearTimeout(timer.current);
    timer.current = setTimeout(() => setCopied(null), 1600);
  };

  return (
    <View style={styles.guide}>
      {look === "site" ? <DotFill radius={radius.xl - 2} /> : null}
      <Text style={styles.guideTitle}>First time? Set up your computer</Text>
      {SETUP_STEPS.map((step, index) => (
        <View key={step.title} style={styles.step}>
          <View style={styles.stepNumber}>
            <Text style={styles.stepNumberText}>{index + 1}</Text>
          </View>
          <View style={styles.stepCopy}>
            <Text style={styles.stepTitle}>{step.title}</Text>
            <Text style={styles.stepDetail}>{step.detail}</Text>
            {step.command ? (
              <MotionPressable
                onPress={() => copy(step.command!)}
                pressedScale={0.98}
                style={styles.stepCommand}
                accessibilityRole="button"
                accessibilityLabel={`Copy ${step.command}`}
                accessibilityHint="Copies the command so you can paste it into a terminal"
              >
                <Text style={styles.commandPrompt}>$</Text>
                <Text style={styles.stepCommandText} numberOfLines={1}>
                  {step.command}
                </Text>
                <Feather
                  name={copied === step.command ? "check" : "copy"}
                  size={14}
                  color={copied === step.command ? color.working : color.faint}
                />
              </MotionPressable>
            ) : null}
          </View>
        </View>
      ))}
      <MotionPressable
        onPress={() => void Linking.openURL(SETUP_GUIDE_URL)}
        style={styles.guideLink}
        hitSlop={8}
        accessibilityRole="link"
      >
        <Text style={styles.guideLinkText}>The full setup guide</Text>
        <Feather name="arrow-up-right" size={14} color={color.textSecondary} />
      </MotionPressable>
    </View>
  );
}

function ErrorBox({ message }: { message: string }) {
  const styles = useStyles(makeStyles);
  const { color } = useTheme();
  return (
    <View style={styles.errorBox} accessibilityRole="alert">
      <Feather name="alert-circle" size={15} color={color.errorText} />
      <Text style={styles.error}>{message}</Text>
    </View>
  );
}

/** Pairs at once in a simulator started to (lib/simulator.ts). */
function SimulatorPairs({ ready, submit }: { ready: boolean; submit(): Promise<void> }) {
  const started = useRef(false);
  useEffect(() => {
    if (!ready || started.current || !simulatorPairs()) return;
    started.current = true;
    void submit();
  }, [ready, submit]);
  return null;
}

function firstParam(value: string | string[] | undefined): string {
  return Array.isArray(value) ? value[0] ?? "" : value ?? "";
}

const makeSiteStyles = (c: Palette) =>
  StyleSheet.create({
    page: { flex: 1, backgroundColor: c.paper },
    content: { flexGrow: 1 },
    bandColumn: { paddingHorizontal: space.lg, paddingBottom: space.xl + space.sm },
    column: { flex: 1, gap: space.lg, paddingHorizontal: space.lg, paddingTop: space.md },

    art: { alignSelf: "center", marginTop: space.xs, marginBottom: -space.xs },
    title: {
      ...font.display,
      fontSize: scaled(38),
      lineHeight: scaled(39),
      letterSpacing: -scaled(38) * 0.03,
      color: c.onFlood,
    },
    ledeCode: { ...font.mono, fontSize: scaled(14), color: c.text },
    lede: {
      ...font.sans,
      fontSize: size.body,
      color: c.muted,
      lineHeight: scaled(22),
    },
    commandPrompt: { ...font.monoMedium, fontSize: scaled(14), color: c.prompt },

    guideTitle: {
      ...font.monoMedium,
      fontSize: size.label,
      letterSpacing: 1.4,
      textTransform: "uppercase",
      color: c.textSecondary,
    },
    guide: {
      marginTop: space.sm,
      backgroundColor: c.cream,
      borderRadius: radius.xl,
      borderWidth: 2,
      borderColor: c.edge,
      ...hardShadow(c.edge, 5),
      padding: space.lg,
      gap: space.lg,
    },
    step: { flexDirection: "row", gap: space.md },
    stepNumber: {
      width: 26,
      height: 26,
      borderRadius: 13,
      alignItems: "center",
      justifyContent: "center",
      backgroundColor: c.edge,
      marginTop: 1,
    },
    stepNumberText: { ...font.displayBold, fontSize: scaled(13), color: c.onInverse },
    stepCopy: { flex: 1, minWidth: 0, gap: 3 },
    stepTitle: { ...font.sansBold, fontSize: size.body, color: c.text },
    stepDetail: { ...font.sans, fontSize: size.caption, lineHeight: scaled(18), color: c.muted },
    stepCommand: {
      flexDirection: "row",
      alignItems: "center",
      gap: space.sm,
      marginTop: space.sm,
      paddingHorizontal: space.md,
      paddingVertical: 10,
      borderRadius: 11,
      backgroundColor: c.surface,
      borderWidth: 1.5,
      borderColor: c.edge,
    },
    stepCommandText: { flex: 1, ...font.mono, fontSize: scaled(13), color: c.text },
    guideLink: { flexDirection: "row", alignItems: "center", gap: 6, alignSelf: "flex-start" },
    guideLinkText: { ...font.sansMedium, fontSize: size.caption, color: c.textSecondary },

    actions: { gap: space.xs, marginTop: space.sm },
    primaryButton: {
      minHeight: 56,
      flexDirection: "row",
      alignItems: "center",
      justifyContent: "center",
      gap: 10,
      borderRadius: 14,
      backgroundColor: c.inverse,
      ...hardShadow(c.inverseShadow),
      paddingHorizontal: space.xl,
    },
    primaryButtonText: { ...font.sansBold, fontSize: scaled(16), color: c.onInverse },
    buttonDisabled: { opacity: 0.35 },
    textButton: {
      minHeight: 44,
      alignItems: "center",
      justifyContent: "center",
    },
    textButtonLabel: {
      ...font.sansBold,
      fontSize: size.body,
      color: c.text,
      textDecorationLine: "underline",
      textDecorationColor: c.faint,
    },

    card: {
      backgroundColor: c.surface,
      borderRadius: radius.xl,
      borderWidth: 2,
      borderColor: c.edge,
      ...hardShadow(c.edge, 5),
      padding: space.lg,
      gap: space.lg,
    },
    field: { gap: space.sm },
    nameFieldSpaced: { marginTop: space.xs },
    fieldLabel: {
      ...font.sansBold,
      fontSize: size.caption,
      color: c.muted,
    },
    input: {
      minHeight: 52,
      backgroundColor: c.fill,
      borderRadius: radius.lg,
      paddingHorizontal: space.lg,
      paddingVertical: space.md,
      ...font.mono,
      fontSize: size.body,
      color: c.text,
      borderWidth: 1,
      borderColor: "transparent",
    },
    nameInput: {
      ...font.sans,
      backgroundColor: c.surface,
      borderWidth: 1.5,
      borderColor: c.edge,
    },
    inputFocused: { borderColor: c.working, backgroundColor: c.surface },
    codeInput: { fontSize: scaled(24), letterSpacing: 6, textAlign: "center" },

    errorBox: {
      flexDirection: "row",
      alignItems: "flex-start",
      gap: space.sm,
      borderRadius: radius.lg,
      padding: space.md,
      backgroundColor: c.errorWash,
    },
    error: { flex: 1, ...font.sans, fontSize: size.caption, lineHeight: scaled(18), color: c.errorText },

    disclosure: { marginTop: "auto", alignItems: "center", paddingTop: space.sm },
    footnote: {
      ...font.sans,
      fontSize: size.label,
      color: c.faint,
      lineHeight: scaled(17),
      textAlign: "center",
    },
    policyLink: {
      minHeight: 32,
      alignItems: "center",
      justifyContent: "center",
      marginTop: space.xs,
      paddingHorizontal: space.md,
    },
    // Cobalt, like every other tappable thing. Green reads as a status, and
    // a policy link is not one.
    policyLinkText: { ...font.sansMedium, fontSize: size.label, color: c.workingText },
  });

const makeClassicStyles = (c: Palette) =>
  StyleSheet.create({
    page: { flex: 1, backgroundColor: c.paper },
    content: { flexGrow: 1, paddingHorizontal: space.lg },
    column: { flex: 1, gap: space.lg },

    art: {
      width: "100%",
      aspectRatio: 340 / 214,
      marginTop: space.md,
      borderRadius: radius.sheet,
      overflow: "hidden",
      backgroundColor: c.surface,
      borderWidth: 1,
      borderColor: c.line,
    },
    title: {
      ...font.sansBold,
      fontSize: scaled(30),
      lineHeight: scaled(34),
      letterSpacing: -1,
      color: c.text,
      marginTop: space.xl,
    },
    ledeCode: { ...font.mono, fontSize: scaled(14), color: c.text },
    lede: {
      ...font.sans,
      fontSize: size.body,
      color: c.muted,
      lineHeight: scaled(22),
      marginTop: space.sm,
    },
    commandPrompt: { ...font.mono, fontSize: scaled(14), color: c.faint },

    guideTitle: { ...font.sansBold, fontSize: size.caption, color: c.muted },
    guide: {
      marginTop: space.sm,
      backgroundColor: c.surface,
      borderRadius: radius.xxl,
      borderWidth: 1,
      borderColor: c.line,
      padding: space.lg,
      gap: space.lg,
    },
    step: { flexDirection: "row", gap: space.md },
    stepNumber: {
      width: 26,
      height: 26,
      borderRadius: 8,
      alignItems: "center",
      justifyContent: "center",
      backgroundColor: c.fill,
      marginTop: 1,
    },
    stepNumberText: { ...font.mono, fontSize: scaled(13), color: c.textSecondary },
    stepCopy: { flex: 1, minWidth: 0, gap: 3 },
    stepTitle: { ...font.sansBold, fontSize: size.body, color: c.text },
    stepDetail: { ...font.sans, fontSize: size.caption, lineHeight: scaled(18), color: c.muted },
    stepCommand: {
      flexDirection: "row",
      alignItems: "center",
      gap: space.sm,
      marginTop: space.sm,
      paddingHorizontal: space.md,
      paddingVertical: 11,
      borderRadius: radius.lg,
      backgroundColor: c.fill,
    },
    stepCommandText: { flex: 1, ...font.mono, fontSize: scaled(13), color: c.text },
    guideLink: { flexDirection: "row", alignItems: "center", gap: 6, alignSelf: "flex-start" },
    guideLinkText: { ...font.sansMedium, fontSize: size.caption, color: c.textSecondary },

    actions: { gap: space.xs, marginTop: space.sm },
    primaryButton: {
      minHeight: 56,
      flexDirection: "row",
      alignItems: "center",
      justifyContent: "center",
      gap: 10,
      borderRadius: radius.pill,
      backgroundColor: c.inverse,
      paddingHorizontal: space.xl,
    },
    primaryButtonText: { ...font.sansBold, fontSize: scaled(16), color: c.onInverse },
    buttonDisabled: { opacity: 0.35 },
    textButton: {
      minHeight: 44,
      alignItems: "center",
      justifyContent: "center",
    },
    textButtonLabel: { ...font.sansMedium, fontSize: size.body, color: c.textSecondary },

    card: {
      backgroundColor: c.surface,
      borderRadius: radius.xxl,
      borderWidth: 1,
      borderColor: c.line,
      padding: space.lg,
      gap: space.lg,
    },
    field: { gap: space.sm },
    nameFieldSpaced: { marginTop: space.xs },
    fieldLabel: {
      ...font.sansBold,
      fontSize: size.caption,
      color: c.muted,
    },
    input: {
      minHeight: 52,
      backgroundColor: c.fill,
      borderRadius: radius.lg,
      paddingHorizontal: space.lg,
      paddingVertical: space.md,
      ...font.mono,
      fontSize: size.body,
      color: c.text,
      borderWidth: 1,
      borderColor: "transparent",
    },
    nameInput: {
      ...font.sans,
      backgroundColor: c.surface,
      borderWidth: 1,
      borderColor: c.line,
    },
    inputFocused: { borderColor: c.working, backgroundColor: c.surface },
    codeInput: { fontSize: scaled(24), letterSpacing: 6, textAlign: "center" },

    errorBox: {
      flexDirection: "row",
      alignItems: "flex-start",
      gap: space.sm,
      borderRadius: radius.lg,
      padding: space.md,
      backgroundColor: c.errorWash,
    },
    error: { flex: 1, ...font.sans, fontSize: size.caption, lineHeight: scaled(18), color: c.errorText },

    disclosure: { marginTop: "auto", alignItems: "center", paddingTop: space.sm },
    footnote: {
      ...font.sans,
      fontSize: size.label,
      color: c.faint,
      lineHeight: scaled(17),
      textAlign: "center",
    },
    policyLink: {
      minHeight: 32,
      alignItems: "center",
      justifyContent: "center",
      marginTop: space.xs,
      paddingHorizontal: space.md,
    },
    // Cobalt, like every other tappable thing. Green reads as a status, and
    // a policy link is not one.
    policyLinkText: { ...font.sansMedium, fontSize: size.label, color: c.workingText },
  });

// Today's styles for the Classic theme, the website's look's above them
// (see lib/theme: a palette's look). Keys only the new look has keep its
// values, for what only the new look shows.
type Styles = ReturnType<typeof makeSiteStyles> & ReturnType<typeof makeClassicStyles>;
const makeStyles = (c: Palette): Styles =>
  (c.look === "site" ? makeSiteStyles(c) : { ...makeSiteStyles(c), ...makeClassicStyles(c) }) as Styles;

