import Feather from "@expo/vector-icons/Feather";
import { useLocalSearchParams, useRouter } from "expo-router";
import { useEffect, useRef, useState, type ReactNode } from "react";
import { ActivityIndicator, Linking, ScrollView, Text, View } from "react-native";
import { useSafeAreaInsets } from "react-native-safe-area-context";
import Svg, { Circle, Path } from "react-native-svg";

import { MotionPressable } from "../components/MotionPressable";
import { makePairStyles, NameField, PairProblem, Sealed } from "../components/PairParts";
import { GlassButton } from "../components/home/Glass";
import { useStyles, useTheme } from "../lib/appearance";
import { pairWithToken } from "../lib/client";
import { DEFAULT_RELAY, linkSealing } from "../lib/pairing";
import { SETUP_GUIDE_URL } from "../lib/setup-guide";
import { simulatorPairs } from "../lib/simulator";
import { useStore } from "../lib/store";
import { usePairing } from "../lib/use-pairing";

/**
 * Pairing with a Mac, as the board draws it: what to do on the Mac, then
 * scan its code, or type it (pair-code). Paired already, the same adds
 * another Mac. A link from the Mac's code, opened with the camera, comes
 * here to be confirmed.
 */
export default function Pair() {
  const store = useStore();
  const router = useRouter();
  const insets = useSafeAreaInsets();
  const styles = useStyles(makePairStyles);
  const { color } = useTheme();
  const params = useLocalSearchParams<{
    relay?: string | string[];
    token?: string | string[];
    /** The Mac's key and secret, in a link from a Mac that seals. */
    k?: string | string[];
    s?: string | string[];
  }>();
  const token = firstParam(params.token);
  const adding = Boolean(store.credentials);
  const { busy, error, pairWith } = usePairing();
  const [name, setName] = useState("");

  const fromLink = () =>
    pairWith(
      () => pairWithToken(firstParam(params.relay) || DEFAULT_RELAY, token, linkSealing(firstParam(params.k), firstParam(params.s))),
      name,
    );

  return (
    <View style={[styles.page, { paddingTop: insets.top }]}>
      <View style={styles.bar}>
        {adding || router.canGoBack() ? (
          <GlassButton icon="chevron-left" iconSize={22} label="Back" onPress={() => router.back()} />
        ) : null}
      </View>
      <ScrollView contentContainerStyle={styles.scroll} keyboardShouldPersistTaps="handled" automaticallyAdjustKeyboardInsets>
        <View style={[styles.head, adding ? styles.headTight : null]}>
          {adding ? null : <Mark />}
          <Text style={[styles.title, adding ? null : styles.titleAfterMark]} accessibilityRole="header">
            {adding ? "Add a Mac" : "Pair with your Mac"}
          </Text>
          <Text style={styles.lede}>
            {token
              ? "Pair this phone with the Mac that showed the code."
              : adding
                ? "Pair another Mac to see its agents here too."
                : "See your agents, answer them and review their work from here, wherever you are."}
          </Text>
        </View>

        {token ? (
          <View style={styles.form}>
            <SimulatorPairs ready={store.ready} submit={fromLink} />
            <NameField value={name} onChange={setName} />
          </View>
        ) : (
          <View style={styles.steps}>
            <Step number={1} title="On your Mac, open Agentman">
              <Text style={styles.stepDetail}>Settings › Your phone › Show a code</Text>
            </Step>
            <Step number={2} title="Scan it with this phone">
              <Text style={styles.stepDetail}>
                No Mac app? Run <Text style={styles.code}>am pair</Text> in a terminal.
              </Text>
            </Step>
            {adding ? null : (
              <MotionPressable
                onPress={() => void Linking.openURL(SETUP_GUIDE_URL)}
                style={styles.guide}
                hitSlop={8}
                accessibilityRole="link"
              >
                <Text style={styles.guideText}>New to Agentman? Set up your Mac</Text>
                <Feather name="arrow-up-right" size={13} color={color.quiet} />
              </MotionPressable>
            )}
          </View>
        )}
      </ScrollView>

      <View style={[styles.foot, { paddingBottom: Math.max(insets.bottom, 16) + 8 }]}>
        {error ? <PairProblem message={error} /> : null}
        {token ? (
          <MotionPressable
            onPress={() => void fromLink()}
            disabled={busy || !store.ready}
            pressedScale={0.97}
            style={[styles.primary, (busy || !store.ready) && styles.dimmed]}
            accessibilityRole="button"
            accessibilityState={{ busy }}
          >
            {busy ? <ActivityIndicator color={color.onPrimary} /> : <Text style={styles.primaryText}>Pair</Text>}
          </MotionPressable>
        ) : (
          <>
            <MotionPressable
              onPress={() => router.push("/scan")}
              pressedScale={0.97}
              style={styles.primary}
              accessibilityRole="button"
              accessibilityHint="Opens the camera to read the code your Mac shows"
            >
              <ScanMark color={color.onPrimary} />
              <Text style={styles.primaryText}>Scan the code</Text>
            </MotionPressable>
            <MotionPressable onPress={() => router.push("/pair-code")} hitSlop={10} accessibilityRole="button">
              <Text style={styles.secondaryText}>Enter the code instead</Text>
            </MotionPressable>
          </>
        )}
        <Sealed />
      </View>
    </View>
  );
}

function Step({ number, title, children }: { number: number; title: string; children: ReactNode }) {
  const styles = useStyles(makePairStyles);
  return (
    <View style={styles.step}>
      <View style={styles.stepNumber}>
        <Text style={styles.stepNumberText}>{number}</Text>
      </View>
      <View style={styles.stepBody}>
        <Text style={styles.stepTitle}>{title}</Text>
        {children}
      </View>
    </View>
  );
}

/** The app's mark on its tile: the prompt and its dot. */
function Mark() {
  const styles = useStyles(makePairStyles);
  const { color } = useTheme();
  return (
    <View style={styles.mark} accessible={false}>
      <Svg width={32} height={32} viewBox="0 0 64 64">
        <Path d="M20 20 L36 32 L20 44" fill="none" stroke={color.onPrimary} strokeWidth={8} strokeLinecap="round" strokeLinejoin="round" />
        <Circle cx={48} cy={18} r={8} fill="#FF5F1F" />
      </Svg>
    </View>
  );
}

/** A frame with a line through it: scanning a code. */
function ScanMark({ color }: { color: string }) {
  return (
    <Svg width={18} height={18} viewBox="0 0 24 24" fill="none" stroke={color} strokeWidth={2.2} strokeLinecap="round" strokeLinejoin="round">
      <Path d="M3 7V5a2 2 0 0 1 2-2h2M17 3h2a2 2 0 0 1 2 2v2M21 17v2a2 2 0 0 1-2 2h-2M7 21H5a2 2 0 0 1-2-2v-2" />
      <Path d="M7 12h10" />
    </Svg>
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
