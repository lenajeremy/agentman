import Feather from "@expo/vector-icons/Feather";
import { useEffect, useState } from "react";
import {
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
import {
  formatLocationPill,
  splitChangePath,
  type QueuedReviewNote,
} from "../../lib/review-guide";
import { font, type Palette, scaled } from "../../lib/theme";
import { MotionPressable } from "../MotionPressable";

const QUICK_PROMPTS = ["Explain this", "Simplify", "Add edge-case test"];

/** Mobile 3 · Inline Ask Sheet (attach line range or whole file, queue or send immediately). */
export function InlineAskSheet({
  visible,
  path,
  startLine,
  endLine,
  agentName,
  queuedNotes,
  onAddToReview,
  onAskNow,
  onClose,
}: {
  visible: boolean;
  path: string;
  startLine: number;
  endLine: number;
  agentName: string;
  queuedNotes: QueuedReviewNote[];
  onAddToReview(text: string): void;
  onAskNow(text: string): void;
  onClose(): void;
}) {
  const styles = useStyles(makeStyles);
  const { color } = useTheme();
  const insets = useSafeAreaInsets();
  const [draft, setDraft] = useState("");

  useEffect(() => {
    if (visible) setDraft("");
  }, [visible, path, startLine, endLine]);

  const trimmed = draft.trim();
  const wholeFile = startLine <= 0;
  const locationLabel = formatLocationPill(path, startLine, endLine);

  const uniqueFiles = [...new Set(queuedNotes.map((n) => splitChangePath(n.path).name))];
  const queuedSummary =
    queuedNotes.length === 1
      ? `1 note already queued · ${uniqueFiles[0]}`
      : `${queuedNotes.length} notes already queued · ${uniqueFiles.slice(0, 2).join(", ")}`;

  return (
    <Modal visible={visible} transparent animationType="slide" onRequestClose={onClose}>
      <KeyboardAvoidingView
        style={styles.backdrop}
        behavior={Platform.OS === "ios" ? "padding" : undefined}
      >
        <Pressable style={StyleSheet.absoluteFill} onPress={onClose} />
        <View style={[styles.sheet, { paddingBottom: Math.max(insets.bottom, 16) + 8 }]}>
          <View style={styles.handle} />

          <View style={styles.topRow}>
            <View style={styles.pillRow}>
              <View style={styles.locPill}>
                <Text style={styles.locPillText} numberOfLines={1}>{locationLabel}</Text>
              </View>
              <Text style={styles.agentText} numberOfLines={1}>{agentName}</Text>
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

          <Text style={styles.title}>
            {wholeFile ? "Ask about this file" : "Ask about these lines"}
          </Text>

          <View style={styles.chips}>
            {QUICK_PROMPTS.map((chip) => (
              <MotionPressable
                key={chip}
                onPress={() => setDraft((prev) => (prev.trim() ? `${prev.trim()} ${chip}` : chip))}
                style={styles.chip}
                pressedScale={0.96}
                accessibilityRole="button"
              >
                <Text style={styles.chipText}>{chip}</Text>
              </MotionPressable>
            ))}
          </View>

          <TextInput
            value={draft}
            onChangeText={setDraft}
            placeholder={wholeFile ? `Ask ${agentName} about ${splitChangePath(path).name}…` : "What should change here?"}
            placeholderTextColor={color.faint}
            selectionColor={color.needsYou}
            multiline
            autoFocus
            style={styles.input}
            accessibilityLabel="Review note"
          />

          {queuedNotes.length > 0 ? (
            <View style={styles.queuedBar}>
              <View style={styles.queuedDot} />
              <Text style={styles.queuedText} numberOfLines={1}>{queuedSummary}</Text>
            </View>
          ) : null}

          <View style={styles.actions}>
            <MotionPressable
              onPress={() => {
                if (!trimmed) return;
                onAddToReview(trimmed);
                onClose();
              }}
              disabled={!trimmed}
              style={[styles.btn, styles.btnOutline, !trimmed && styles.dim]}
              pressedScale={0.97}
              accessibilityRole="button"
            >
              <Text style={styles.btnOutlineText}>Add to review</Text>
            </MotionPressable>
            <MotionPressable
              onPress={() => {
                if (!trimmed) return;
                onAskNow(trimmed);
                onClose();
              }}
              disabled={!trimmed}
              style={[styles.btn, styles.btnPrimary, !trimmed && styles.dim]}
              pressedScale={0.97}
              accessibilityRole="button"
            >
              <Text style={styles.btnPrimaryText}>Ask now</Text>
              <Feather name="arrow-up" size={16} color={color.onPrimary} />
            </MotionPressable>
          </View>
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
      gap: 12,
    },
    handle: {
      width: 38,
      height: 4,
      borderRadius: 2,
      backgroundColor: c.fillStrong,
      alignSelf: "center",
      marginBottom: 4,
    },
    topRow: {
      flexDirection: "row",
      alignItems: "center",
      justifyContent: "space-between",
      gap: 10,
    },
    pillRow: { flexDirection: "row", alignItems: "center", gap: 10, flex: 1, minWidth: 0 },
    locPill: {
      paddingHorizontal: 10,
      paddingVertical: 5,
      borderRadius: 9,
      backgroundColor: c.needsYouWash,
      borderWidth: 1,
      borderColor: c.needsYouEdge,
      maxWidth: "65%",
    },
    locPillText: { ...font.monoMedium, fontSize: scaled(12.5), color: c.needsYouText },
    agentText: { ...font.sans, fontSize: scaled(13), color: c.muted, flexShrink: 1 },
    closeBtn: {
      width: 30,
      height: 30,
      borderRadius: 15,
      backgroundColor: c.fill,
      alignItems: "center",
      justifyContent: "center",
    },
    title: {
      ...font.sansBold,
      fontSize: scaled(19),
      letterSpacing: -0.3,
      color: c.text,
    },
    chips: { flexDirection: "row", flexWrap: "wrap", gap: 8 },
    chip: {
      paddingHorizontal: 12,
      paddingVertical: 7,
      borderRadius: 16,
      borderWidth: 1,
      borderColor: c.cardEdge,
      backgroundColor: c.card,
    },
    chipText: { ...font.sansMedium, fontSize: scaled(12.5), color: c.textSecondary },
    input: {
      minHeight: 92,
      maxHeight: 150,
      borderRadius: 16,
      borderWidth: 1,
      borderColor: c.cardEdge,
      backgroundColor: c.card,
      paddingHorizontal: 14,
      paddingVertical: 12,
      textAlignVertical: "top",
      ...font.sans,
      fontSize: scaled(15),
      lineHeight: scaled(21),
      color: c.text,
      outlineWidth: 0,
    },
    queuedBar: {
      flexDirection: "row",
      alignItems: "center",
      gap: 8,
      paddingHorizontal: 12,
      paddingVertical: 10,
      borderRadius: 12,
      backgroundColor: c.needsYouWash,
      borderWidth: 1,
      borderColor: c.needsYouEdge,
    },
    queuedDot: { width: 7, height: 7, borderRadius: 4, backgroundColor: c.needsYou },
    queuedText: { ...font.sans, fontSize: scaled(12.5), color: c.needsYouText, flex: 1 },
    actions: { flexDirection: "row", gap: 10, marginTop: 2 },
    btn: {
      flex: 1,
      height: 50,
      borderRadius: 25,
      flexDirection: "row",
      alignItems: "center",
      justifyContent: "center",
      gap: 7,
    },
    btnOutline: {
      borderWidth: 1,
      borderColor: c.cardEdge,
      backgroundColor: c.card,
    },
    btnOutlineText: { ...font.sansBold, fontSize: scaled(14.5), color: c.text },
    btnPrimary: { backgroundColor: c.primary },
    btnPrimaryText: { ...font.sansBold, fontSize: scaled(14.5), color: c.onPrimary },
    dim: { opacity: 0.45 },
  });
