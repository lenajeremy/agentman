import Feather from "@expo/vector-icons/Feather";
import { useState } from "react";
import { Linking, StyleSheet, Text, TextInput, View } from "react-native";

import { MotionPressable } from "./MotionPressable";
import { useStyles, useTheme } from "../lib/appearance";
import { phoneName } from "../lib/device";
import { PRIVACY_POLICY_URL } from "../lib/privacy";
import { font, type Palette, scaled } from "../lib/theme";

/** "Name this phone": how the Mac lists it, for telling phones apart, as
 *  iOS tells every app it is just "iPhone". */
export function NameField({ value, onChange }: { value: string; onChange(value: string): void }) {
  const styles = useStyles(makePairStyles);
  const { color } = useTheme();
  const [focused, setFocused] = useState(false);
  return (
    <View>
      <Text style={styles.label}>
        Name this phone <Text style={styles.optional}>· optional</Text>
      </Text>
      <TextInput
        selectionColor={color.needsYou}
        value={value}
        onChangeText={onChange}
        onFocus={() => setFocused(true)}
        onBlur={() => setFocused(false)}
        placeholder={phoneName()}
        placeholderTextColor={color.hint}
        maxLength={64}
        returnKeyType="done"
        autoCorrect={false}
        accessibilityLabel="Name this phone"
        accessibilityHint="How your Mac lists this phone"
        style={[styles.input, focused && styles.inputFocused]}
      />
    </View>
  );
}

/** Why a pairing didn't work. */
export function PairProblem({ message }: { message: string }) {
  const styles = useStyles(makePairStyles);
  const { color } = useTheme();
  return (
    <View style={styles.error} accessibilityRole="alert">
      <Feather name="alert-circle" size={15} color={color.errorText} />
      <Text style={styles.errorText}>{message}</Text>
    </View>
  );
}

/** The line under pairing: what is sealed, and the policy behind it. */
export function Sealed() {
  const styles = useStyles(makePairStyles);
  const { color } = useTheme();
  return (
    <MotionPressable
      onPress={() => void Linking.openURL(PRIVACY_POLICY_URL)}
      style={styles.privacy}
      hitSlop={8}
      accessibilityRole="link"
      accessibilityHint="Opens Agentman's privacy policy"
    >
      <Feather name="lock" size={11} color={color.hint} />
      <Text style={styles.privacyText}>End-to-end encrypted. Only your phone and Mac can read it.</Text>
    </MotionPressable>
  );
}

export const makePairStyles = (c: Palette) =>
  StyleSheet.create({
    page: { flex: 1, backgroundColor: c.page },
    bar: { minHeight: 54, paddingHorizontal: 16, paddingTop: 6, paddingBottom: 4, flexDirection: "row" },
    scroll: { flexGrow: 1, paddingBottom: 220 },
    head: { paddingHorizontal: 28, paddingTop: 2 },
    headTight: { paddingHorizontal: 20 },
    mark: { width: 56, height: 56, borderRadius: 16, backgroundColor: c.primary, alignItems: "center", justifyContent: "center" },
    title: { ...font.display, fontSize: scaled(30), lineHeight: scaled(36), letterSpacing: -0.6, color: c.text },
    titleAfterMark: { marginTop: 28 },
    lede: { ...font.sans, fontSize: scaled(15), lineHeight: scaled(22), color: c.subtle, marginTop: 10 },
    subtitle: { ...font.sans, fontSize: scaled(14), lineHeight: scaled(20), color: c.subtle, marginTop: 8 },
    steps: { paddingHorizontal: 20, paddingTop: 24 },
    step: { flexDirection: "row", gap: 14, paddingVertical: 12 },
    stepNumber: { width: 26, height: 26, borderRadius: 13, backgroundColor: c.tile, alignItems: "center", justifyContent: "center" },
    stepNumberText: { ...font.sansBold, fontSize: scaled(13), color: c.subtle },
    stepBody: { flex: 1, gap: 3 },
    stepTitle: { ...font.sansBold, fontSize: scaled(15), color: c.text },
    stepDetail: { ...font.sans, fontSize: scaled(13), lineHeight: scaled(18), color: c.quiet },
    code: { ...font.mono, color: c.subtle },
    guide: { flexDirection: "row", alignItems: "center", gap: 4, marginLeft: 40, marginTop: 8 },
    guideText: { ...font.sansMedium, fontSize: scaled(13), color: c.quiet },
    form: { paddingHorizontal: 20, paddingTop: 24, gap: 24 },
    label: { ...font.sansMedium, fontSize: scaled(13), color: c.quiet, paddingBottom: 8 },
    optional: { ...font.sans, color: c.hint },
    input: {
      ...font.sans,
      height: 48,
      borderRadius: 14,
      borderWidth: 1,
      borderColor: c.cardEdge,
      backgroundColor: c.card,
      paddingHorizontal: 14,
      fontSize: scaled(15),
      color: c.text,
    },
    inputFocused: { borderColor: c.quiet },
    note: { ...font.sans, fontSize: scaled(12.5), lineHeight: scaled(18), color: c.hint, marginTop: 8 },
    foot: { position: "absolute", left: 20, right: 20, bottom: 0, alignItems: "center", gap: 14 },
    primary: {
      alignSelf: "stretch",
      height: 52,
      borderRadius: 26,
      backgroundColor: c.primary,
      flexDirection: "row",
      alignItems: "center",
      justifyContent: "center",
      gap: 9,
    },
    dimmed: { opacity: 0.45 },
    primaryText: { ...font.sansBold, fontSize: scaled(15), color: c.onPrimary },
    secondaryText: { ...font.sansMedium, fontSize: scaled(14), color: c.subtle },
    caption: { ...font.sans, fontSize: scaled(12.5), color: c.hint },
    privacy: { flexDirection: "row", alignItems: "center", gap: 6, marginTop: 4 },
    privacyText: { ...font.sans, fontSize: scaled(12), color: c.hint },
    error: { alignSelf: "stretch", flexDirection: "row", gap: 8, alignItems: "flex-start", paddingHorizontal: 4 },
    errorText: { ...font.sans, fontSize: scaled(13.5), lineHeight: scaled(19), color: c.errorText, flex: 1 },
    digits: { flexDirection: "row", alignItems: "center", gap: 6 },
    digit: {
      flex: 1,
      maxWidth: 34,
      height: 44,
      borderRadius: 10,
      borderWidth: 1,
      borderColor: c.cardEdge,
      backgroundColor: c.card,
      alignItems: "center",
      justifyContent: "center",
    },
    digitOn: { borderWidth: 1.5, borderColor: c.text },
    digitText: { ...font.sansBold, fontSize: scaled(19), color: c.text },
    caret: { width: 2, height: 20, borderRadius: 1, backgroundColor: c.needsYou },
    digitGap: { width: 8 },
  });
