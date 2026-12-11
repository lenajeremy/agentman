import { useRouter } from "expo-router";
import { useState } from "react";
import { ActivityIndicator, ScrollView, StyleSheet, Text, TextInput, View } from "react-native";
import { useSafeAreaInsets } from "react-native-safe-area-context";

import { MotionPressable } from "../components/MotionPressable";
import { makePairStyles, NameField, PairProblem } from "../components/PairParts";
import { GlassButton } from "../components/home/Glass";
import { useStyles, useTheme } from "../lib/appearance";
import { pair } from "../lib/client";
import { CODE_SCREEN_RELAY } from "../lib/pairing";
import { PAIRING_CODE_LENGTH } from "../lib/protocol";
import { useStore } from "../lib/store";
import { usePairing } from "../lib/use-pairing";

/**
 * The code typed rather than scanned, as the board draws it: ten digits in
 * their boxes, the current one lit, and a name for this phone. Pair waits
 * for all ten.
 */
export default function PairCode() {
  const store = useStore();
  const router = useRouter();
  const insets = useSafeAreaInsets();
  const styles = useStyles(makePairStyles);
  const { color } = useTheme();
  const { busy, error, setError, pairWith } = usePairing();
  const [code, setCode] = useState("");
  const [name, setName] = useState("");
  const [focused, setFocused] = useState(true);
  const whole = code.length === PAIRING_CODE_LENGTH;
  const ready = whole && store.ready && !busy;

  const submit = () => {
    if (!ready) return;
    void pairWith(() => pair(CODE_SCREEN_RELAY, code), name);
  };

  // Five, a breath, five: as the Mac shows it.
  const half = Math.ceil(PAIRING_CODE_LENGTH / 2);
  const boxes = Array.from({ length: PAIRING_CODE_LENGTH }, (_, index) => index);

  return (
    <View style={[styles.page, { paddingTop: insets.top }]}>
      <View style={styles.bar}>
        <GlassButton icon="chevron-left" iconSize={22} label="Back" onPress={() => router.back()} />
      </View>
      <ScrollView contentContainerStyle={styles.scroll} keyboardShouldPersistTaps="handled" automaticallyAdjustKeyboardInsets>
        <View style={[styles.head, styles.headTight]}>
          <Text style={styles.title} accessibilityRole="header">Enter the code</Text>
          <Text style={styles.subtitle}>On your Mac: Settings › Your phone › Show a code. A code lasts 60 seconds.</Text>
        </View>
        <View style={styles.form}>
          <View>
            <Text style={styles.label}>Pairing code</Text>
            <View>
              <View style={styles.digits} importantForAccessibility="no-hide-descendants">
                {boxes.map((index) => {
                  const on = focused && index === Math.min(code.length, PAIRING_CODE_LENGTH - 1) && !(whole && index === PAIRING_CODE_LENGTH - 1 && code[index]);
                  return [
                    index === half ? <View key="break" style={styles.digitGap} /> : null,
                    <View key={index} style={[styles.digit, on && styles.digitOn]}>
                      {code[index] ? <Text style={styles.digitText}>{code[index]}</Text> : on ? <View style={styles.caret} /> : null}
                    </View>,
                  ];
                })}
              </View>
              {/* One field over the boxes: typing, the code iOS suggests and
                  pasting all work as in any field. */}
              <TextInput
                value={code}
                onChangeText={(text) => {
                  setError(null);
                  setCode(text.replace(/\D/g, "").slice(0, PAIRING_CODE_LENGTH));
                }}
                onFocus={() => setFocused(true)}
                onBlur={() => setFocused(false)}
                keyboardType="number-pad"
                textContentType="oneTimeCode"
                autoComplete="one-time-code"
                maxLength={PAIRING_CODE_LENGTH}
                autoFocus
                caretHidden
                selectionColor="transparent"
                onSubmitEditing={submit}
                accessibilityLabel="Pairing code"
                accessibilityValue={{ text: code ? code.split("").join(" ") : "empty" }}
                style={own.field}
              />
            </View>
            {/* A typed code carries no relay: it works on Agentman's. */}
            <Text style={styles.note}>Works with Agentman's relay. If your Mac uses a custom relay, scan its QR code instead.</Text>
          </View>
          <NameField value={name} onChange={setName} />
        </View>
      </ScrollView>

      <View style={[styles.foot, { paddingBottom: Math.max(insets.bottom, 16) + 8 }]}>
        {error ? <PairProblem message={error} /> : null}
        <MotionPressable
          onPress={submit}
          disabled={!ready}
          pressedScale={0.97}
          style={[styles.primary, !ready && styles.dimmed]}
          accessibilityRole="button"
          accessibilityState={{ disabled: !ready, busy }}
        >
          {busy ? <ActivityIndicator color={color.onPrimary} /> : <Text style={styles.primaryText}>Pair</Text>}
        </MotionPressable>
        <Text style={styles.caption}>
          {whole ? "Codes are single-use and expire after 60 seconds." : `Type all ${PAIRING_CODE_LENGTH} digits to pair.`}
        </Text>
      </View>
    </View>
  );
}

const own = StyleSheet.create({
  // Over the boxes, all but invisible: it still takes touches and pastes.
  field: { position: "absolute", top: 0, left: 0, right: 0, bottom: 0, opacity: 0.02, color: "transparent", fontSize: 1 },
});
