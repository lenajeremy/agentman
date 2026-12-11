import Feather from "@expo/vector-icons/Feather";
import { useEffect, useState } from "react";
import {
  ActivityIndicator,
  KeyboardAvoidingView,
  Modal,
  Platform,
  Pressable,
  StyleSheet,
  Text,
  TextInput,
  View,
} from "react-native";
import { useSafeAreaInsets } from "react-native-safe-area-context";

import { useStyles, useTheme } from "../../lib/appearance";
import type { ReviewBreakdown } from "../../lib/review-guide";
import { font, type Palette, scaled } from "../../lib/theme";
import { MotionPressable } from "../MotionPressable";

/** Mobile 9 · Commit Sheet (optional message, branch pill, category breakdown). */
export function CommitSheet({
  visible,
  branch,
  breakdown,
  testsPassed,
  initialMessage,
  busy,
  problem,
  onCommit,
  onClose,
}: {
  visible: boolean;
  branch?: string;
  breakdown: ReviewBreakdown;
  testsPassed?: boolean;
  initialMessage?: string;
  busy?: boolean;
  problem?: string;
  onCommit(message: string): void;
  onClose(): void;
}) {
  const styles = useStyles(makeStyles);
  const { color } = useTheme();
  const insets = useSafeAreaInsets();
  const [message, setMessage] = useState(initialMessage ?? "");

  useEffect(() => {
    if (visible) setMessage(initialMessage ?? "");
  }, [visible, initialMessage]);

  const parts: string[] = [];
  if (breakdown.code.files > 0) parts.push(`${breakdown.code.files} code`);
  if (breakdown.tests.files > 0) parts.push(`${breakdown.tests.files} tests`);
  if (breakdown.generated.files > 0) parts.push(`${breakdown.generated.files} generated`);

  return (
    <Modal visible={visible} transparent animationType="slide" onRequestClose={onClose}>
      <KeyboardAvoidingView
        style={styles.backdrop}
        behavior={Platform.OS === "ios" ? "padding" : undefined}
      >
        <Pressable style={StyleSheet.absoluteFill} onPress={busy ? undefined : onClose} />
        <View style={[styles.sheet, { paddingBottom: Math.max(insets.bottom, 16) + 8 }]}>
          <View style={styles.handle} />
          <View style={styles.head}>
            <View style={styles.headLeft}>
              <Text style={styles.title}>Commit changes</Text>
              {branch ? (
                <View style={styles.branchPill}>
                  <Feather name="git-branch" size={12} color={color.muted} />
                  <Text style={styles.branchText} numberOfLines={1}>{branch}</Text>
                </View>
              ) : null}
            </View>
            <MotionPressable
              onPress={onClose}
              disabled={busy}
              style={styles.closeBtn}
              hitSlop={8}
              pressedScale={0.92}
              accessibilityRole="button"
              accessibilityLabel="Close"
            >
              <Feather name="x" size={16} color={color.muted} />
            </MotionPressable>
          </View>

          <View style={styles.summaryCard}>
            <View style={styles.summaryTop}>
              <Text style={styles.summaryTitle}>
                {breakdown.total.files === 1 ? "1 file changed" : `${breakdown.total.files} files changed`}
              </Text>
              <Text style={styles.counts}>
                {breakdown.total.added > 0 ? <Text style={{ color: color.added }}>+{breakdown.total.added}</Text> : null}
                {breakdown.total.added > 0 && breakdown.total.removed > 0 ? "  " : ""}
                {breakdown.total.removed > 0 ? <Text style={{ color: color.removed }}>−{breakdown.total.removed}</Text> : null}
              </Text>
            </View>
            <View style={styles.summaryBottom}>
              <Text style={styles.summaryMeta} numberOfLines={1}>
                {parts.join(" · ")}
                {testsPassed ? "  ·  " : ""}
                {testsPassed ? <Text style={{ color: color.ok }}>✓ Tests pass</Text> : null}
              </Text>
            </View>
          </View>

          <View style={styles.fieldGroup}>
            <View style={styles.fieldHead}>
              <Text style={styles.fieldLabel}>Commit message</Text>
              <Text style={styles.fieldHint}>Optional</Text>
            </View>
            <TextInput
              value={message}
              onChangeText={setMessage}
              placeholder="Leave empty and Agentman writes the commit message from your changes."
              placeholderTextColor={color.faint}
              selectionColor={color.needsYou}
              multiline
              editable={!busy}
              style={styles.input}
              accessibilityLabel="Commit message"
            />
          </View>

          {problem ? <Text style={styles.problem}>{problem}</Text> : null}

          <View style={styles.actions}>
            <MotionPressable
              onPress={onClose}
              disabled={busy}
              style={[styles.btn, styles.btnOutline]}
              pressedScale={0.97}
              accessibilityRole="button"
            >
              <Text style={styles.btnOutlineText}>Cancel</Text>
            </MotionPressable>
            <MotionPressable
              onPress={() => onCommit(message.trim())}
              disabled={busy}
              style={[styles.btn, styles.btnPrimary, busy && styles.dim]}
              pressedScale={0.97}
              accessibilityRole="button"
            >
              {busy ? <ActivityIndicator size="small" color={color.onPrimary} /> : null}
              <Text style={styles.btnPrimaryText}>{busy ? "Committing…" : "Commit"}</Text>
            </MotionPressable>
          </View>
          <Text style={styles.footNote}>Nothing is pushed until you push the branch</Text>
        </View>
      </KeyboardAvoidingView>
    </Modal>
  );
}

const makeStyles = (c: Palette) =>
  StyleSheet.create({
    backdrop: {
      flex: 1,
      justifyContent: "flex-end",
      backgroundColor: "rgba(0, 0, 0, 0.52)",
    },
    sheet: {
      backgroundColor: c.surface,
      borderTopLeftRadius: 28,
      borderTopRightRadius: 28,
      borderTopWidth: 1,
      borderColor: c.cardEdge,
      paddingHorizontal: 20,
      paddingTop: 10,
      gap: 14,
    },
    handle: {
      width: 38,
      height: 4,
      borderRadius: 2,
      backgroundColor: c.fillStrong,
      alignSelf: "center",
      marginBottom: 4,
    },
    head: {
      flexDirection: "row",
      alignItems: "flex-start",
      justifyContent: "space-between",
      gap: 12,
    },
    headLeft: { flex: 1, gap: 8, alignItems: "flex-start" },
    title: { ...font.sansBold, fontSize: scaled(20), letterSpacing: -0.3, color: c.text },
    branchPill: {
      flexDirection: "row",
      alignItems: "center",
      gap: 6,
      paddingHorizontal: 10,
      paddingVertical: 5,
      borderRadius: 9,
      borderWidth: 1,
      borderColor: c.cardEdge,
      backgroundColor: c.card,
      maxWidth: "100%",
    },
    branchText: { ...font.mono, fontSize: scaled(12), color: c.textSecondary },
    closeBtn: {
      width: 30,
      height: 30,
      borderRadius: 15,
      backgroundColor: c.fill,
      alignItems: "center",
      justifyContent: "center",
    },
    summaryCard: {
      backgroundColor: c.card,
      borderRadius: 16,
      borderWidth: 1,
      borderColor: c.cardEdge,
      paddingHorizontal: 14,
      paddingVertical: 13,
      gap: 6,
    },
    summaryTop: { flexDirection: "row", alignItems: "center", justifyContent: "space-between" },
    summaryTitle: { ...font.sansMedium, fontSize: scaled(15), color: c.text },
    counts: { ...font.mono, fontSize: scaled(13) },
    summaryBottom: { flexDirection: "row", alignItems: "center" },
    summaryMeta: { ...font.sans, fontSize: scaled(12.5), color: c.muted },
    fieldGroup: { gap: 8 },
    fieldHead: { flexDirection: "row", alignItems: "center", justifyContent: "space-between" },
    fieldLabel: { ...font.sansMedium, fontSize: scaled(13.5), color: c.textSecondary },
    fieldHint: { ...font.sans, fontSize: scaled(12.5), color: c.faint },
    input: {
      minHeight: 88,
      maxHeight: 140,
      borderRadius: 16,
      borderWidth: 1,
      borderColor: c.cardEdge,
      backgroundColor: c.card,
      paddingHorizontal: 14,
      paddingVertical: 12,
      textAlignVertical: "top",
      ...font.sans,
      fontSize: scaled(14.5),
      lineHeight: scaled(20),
      color: c.text,
      outlineWidth: 0,
    },
    problem: { ...font.sans, fontSize: scaled(13), color: c.errorText },
    actions: { flexDirection: "row", gap: 10 },
    btn: {
      flex: 1,
      height: 50,
      borderRadius: 25,
      flexDirection: "row",
      alignItems: "center",
      justifyContent: "center",
      gap: 8,
    },
    btnOutline: {
      borderWidth: 1,
      borderColor: c.cardEdge,
      backgroundColor: c.card,
    },
    btnOutlineText: { ...font.sansBold, fontSize: scaled(15), color: c.text },
    btnPrimary: { backgroundColor: c.primary },
    btnPrimaryText: { ...font.sansBold, fontSize: scaled(15), color: c.onPrimary },
    dim: { opacity: 0.6 },
    footNote: { ...font.sans, fontSize: scaled(12), color: c.faint, textAlign: "center" },
  });
