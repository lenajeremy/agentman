import Feather from "@expo/vector-icons/Feather";
import { Modal, Pressable, StyleSheet, Text, View } from "react-native";
import { useSafeAreaInsets } from "react-native-safe-area-context";

import { useStyles, useTheme } from "../../lib/appearance";
import type { ReviewBreakdown } from "../../lib/review-guide";
import { font, type Palette, scaled } from "../../lib/theme";
import { MotionPressable } from "../MotionPressable";

/** Mobile 5 · Line Count Filter Sheet ("What's in this review"). */
export function FilterSheet({
  visible,
  breakdown,
  showTests,
  showGenerated,
  hideFormatting,
  showTotalCounts,
  testsPassed,
  scopeLabel,
  onToggleTests,
  onToggleGenerated,
  onToggleFormatting,
  onToggleTotalCounts,
  onClose,
}: {
  visible: boolean;
  breakdown: ReviewBreakdown;
  showTests: boolean;
  showGenerated: boolean;
  hideFormatting: boolean;
  showTotalCounts: boolean;
  testsPassed?: boolean;
  scopeLabel?: string;
  onToggleTests(): void;
  onToggleGenerated(): void;
  onToggleFormatting(): void;
  onToggleTotalCounts(): void;
  onClose(): void;
}) {
  const styles = useStyles(makeStyles);
  const { color } = useTheme();
  const insets = useSafeAreaInsets();

  const fileWord = (n: number) => (n === 1 ? "1 file" : `${n} files`);

  return (
    <Modal visible={visible} transparent animationType="slide" onRequestClose={onClose}>
      <View style={styles.backdrop}>
        <Pressable style={StyleSheet.absoluteFill} onPress={onClose} accessibilityLabel="Dismiss filter sheet" />
        <View style={[styles.sheet, { paddingBottom: Math.max(insets.bottom, 16) + 8 }]}>
          <View style={styles.handle} />
          <View style={styles.head}>
            <View style={styles.headText}>
              <Text style={styles.title}>What's in this review</Text>
              <Text style={styles.subtitle}>
                Guide shows code changes first. Toggle other groups below.
              </Text>
            </View>
            <MotionPressable
              onPress={onClose}
              style={styles.closeBtn}
              hitSlop={8}
              pressedScale={0.92}
              accessibilityRole="button"
              accessibilityLabel="Close"
            >
              <Feather name="x" size={16} color={color.muted} />
            </MotionPressable>
          </View>

          <View style={styles.card}>
            <View style={styles.row}>
              <View style={[styles.checkbox, styles.checkboxPrimary]}>
                <Feather name="check" size={13} color={color.onPrimary} />
              </View>
              <View style={styles.rowBody}>
                <Text style={styles.rowTitle}>Code</Text>
                <Text style={styles.rowMeta}>
                  {fileWord(breakdown.code.files)} · shown in Guide
                </Text>
              </View>
              <LineCounts added={breakdown.code.added} removed={breakdown.code.removed} styles={styles} />
            </View>

            {breakdown.tests.files > 0 ? (
              <MotionPressable
                onPress={onToggleTests}
                style={[styles.row, styles.rowDivided]}
                pressedScale={0.99}
                accessibilityRole="checkbox"
                accessibilityState={{ checked: showTests }}
              >
                <View style={[styles.checkbox, showTests && styles.checkboxActive]}>
                  {showTests ? <Feather name="check" size={13} color="#FFFFFF" /> : null}
                </View>
                <View style={styles.rowBody}>
                  <Text style={styles.rowTitle}>Tests</Text>
                  <Text style={styles.rowMeta}>
                    {fileWord(breakdown.tests.files)} · {showTests ? "shown" : "hidden"}
                    {testsPassed ? " · all pass" : ""}
                  </Text>
                </View>
                <LineCounts added={breakdown.tests.added} removed={breakdown.tests.removed} styles={styles} />
              </MotionPressable>
            ) : null}

            {breakdown.generated.files > 0 ? (
              <MotionPressable
                onPress={onToggleGenerated}
                style={[styles.row, styles.rowDivided]}
                pressedScale={0.99}
                accessibilityRole="checkbox"
                accessibilityState={{ checked: showGenerated }}
              >
                <View style={[styles.checkbox, showGenerated && styles.checkboxActive]}>
                  {showGenerated ? <Feather name="check" size={13} color="#FFFFFF" /> : null}
                </View>
                <View style={styles.rowBody}>
                  <Text style={styles.rowTitle}>Generated</Text>
                  <Text style={styles.rowMeta}>
                    {fileWord(breakdown.generated.files)} · {showGenerated ? "shown" : "lockfiles & fixtures"}
                  </Text>
                </View>
                <LineCounts added={breakdown.generated.added} removed={breakdown.generated.removed} styles={styles} />
              </MotionPressable>
            ) : null}
          </View>

          <View style={styles.card}>
            <MotionPressable
              onPress={onToggleFormatting}
              style={styles.row}
              pressedScale={0.99}
              accessibilityRole="checkbox"
              accessibilityState={{ checked: hideFormatting }}
            >
              <View style={[styles.checkbox, hideFormatting && styles.checkboxActive]}>
                {hideFormatting ? <Feather name="check" size={13} color="#FFFFFF" /> : null}
              </View>
              <View style={styles.rowBody}>
                <Text style={styles.rowTitle}>Hide formatting noise</Text>
                <Text style={styles.rowMeta}>
                  Strips whitespace &amp; blank-line churn in diffs
                </Text>
              </View>
            </MotionPressable>
          </View>

          <MotionPressable
            onPress={onToggleTotalCounts}
            style={styles.totalRow}
            pressedScale={0.98}
            accessibilityRole="button"
          >
            <View style={styles.totalLeft}>
              <Text style={styles.totalLabel}>
                {scopeLabel ? `Total across ${scopeLabel}` : "Total"} · {fileWord(breakdown.total.files)}
              </Text>
              <Text style={styles.totalHint}>
                {showTotalCounts
                  ? "Header shows Total · tap for Code only"
                  : "Header shows Code (≈) · tap for Total"}
              </Text>
            </View>
            <LineCounts added={breakdown.total.added} removed={breakdown.total.removed} styles={styles} muted />
          </MotionPressable>

          <MotionPressable
            onPress={onClose}
            style={styles.doneBtn}
            pressedScale={0.97}
            accessibilityRole="button"
          >
            <Text style={styles.doneText}>Done</Text>
          </MotionPressable>
        </View>
      </View>
    </Modal>
  );
}

function LineCounts({
  added,
  removed,
  styles,
  muted,
}: {
  added: number;
  removed: number;
  styles: ReturnType<typeof makeStyles>;
  muted?: boolean;
}) {
  const { color } = useTheme();
  return (
    <Text style={styles.counts}>
      {added > 0 ? <Text style={{ color: muted ? color.textSecondary : color.added }}>+{added}</Text> : null}
      {added > 0 && removed > 0 ? "  " : ""}
      {removed > 0 ? <Text style={{ color: muted ? color.muted : color.removed }}>−{removed}</Text> : null}
      {added === 0 && removed === 0 ? <Text style={{ color: color.hint }}>0</Text> : null}
    </Text>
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
      gap: 16,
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
      gap: 12,
    },
    headText: { flex: 1, gap: 4 },
    title: {
      ...font.sansBold,
      fontSize: scaled(19),
      letterSpacing: -0.3,
      color: c.text,
    },
    subtitle: {
      ...font.sans,
      fontSize: scaled(13.5),
      lineHeight: scaled(18.5),
      color: c.muted,
    },
    closeBtn: {
      width: 30,
      height: 30,
      borderRadius: 15,
      backgroundColor: c.fill,
      alignItems: "center",
      justifyContent: "center",
    },
    card: {
      backgroundColor: c.card,
      borderRadius: 18,
      borderWidth: 1,
      borderColor: c.cardEdge,
      overflow: "hidden",
    },
    row: {
      flexDirection: "row",
      alignItems: "center",
      gap: 12,
      paddingHorizontal: 14,
      paddingVertical: 14,
    },
    rowDivided: {
      borderTopWidth: StyleSheet.hairlineWidth,
      borderTopColor: c.divider,
    },
    checkbox: {
      width: 22,
      height: 22,
      borderRadius: 7,
      borderWidth: 1.5,
      borderColor: c.outline,
      alignItems: "center",
      justifyContent: "center",
    },
    checkboxPrimary: {
      backgroundColor: c.primary,
      borderColor: c.primary,
    },
    checkboxActive: {
      backgroundColor: c.ok,
      borderColor: c.ok,
    },
    rowBody: { flex: 1, minWidth: 0, gap: 2 },
    rowTitle: { ...font.sansMedium, fontSize: scaled(15), color: c.text },
    rowMeta: { ...font.sans, fontSize: scaled(12.5), color: c.muted },
    counts: { ...font.mono, fontSize: scaled(12.5) },
    totalRow: {
      flexDirection: "row",
      alignItems: "center",
      justifyContent: "space-between",
      paddingHorizontal: 4,
      gap: 10,
    },
    totalLeft: { flex: 1, gap: 2 },
    totalLabel: { ...font.sans, fontSize: scaled(13), color: c.muted },
    totalHint: { ...font.sans, fontSize: scaled(11.5), color: c.faint },
    doneBtn: {
      height: 50,
      borderRadius: 25,
      backgroundColor: c.primary,
      alignItems: "center",
      justifyContent: "center",
    },
    doneText: { ...font.sansBold, fontSize: scaled(15), color: c.onPrimary },
  });
