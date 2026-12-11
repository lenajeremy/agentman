import Feather from "@expo/vector-icons/Feather";
import { Modal, Pressable, StyleSheet, Text, View } from "react-native";
import { useSafeAreaInsets } from "react-native-safe-area-context";

import { useStyles, useTheme } from "../../lib/appearance";
import { splitChangePath } from "../../lib/review-guide";
import { font, type Palette, scaled } from "../../lib/theme";
import { MotionPressable } from "../MotionPressable";

/** Mobile 8 · File Actions Sheet (··· on a file diff). */
export function FileActionsSheet({
  visible,
  path,
  added,
  removed,
  allExpanded,
  undoable,
  onAskWholeFile,
  onQuoteInChat,
  onToggleExpandAll,
  onCopyPath,
  onUndoFile,
  onClose,
}: {
  visible: boolean;
  path: string;
  added: number;
  removed: number;
  allExpanded: boolean;
  undoable: boolean;
  onAskWholeFile(): void;
  onQuoteInChat(): void;
  onToggleExpandAll(): void;
  onCopyPath(): void;
  onUndoFile(): void;
  onClose(): void;
}) {
  const styles = useStyles(makeStyles);
  const { color } = useTheme();
  const insets = useSafeAreaInsets();
  const { name, dir } = splitChangePath(path);

  const run = (fn: () => void) => {
    onClose();
    setTimeout(fn, 120);
  };

  return (
    <Modal visible={visible} transparent animationType="slide" onRequestClose={onClose}>
      <View style={styles.backdrop}>
        <Pressable style={StyleSheet.absoluteFill} onPress={onClose} />
        <View style={[styles.sheet, { paddingBottom: Math.max(insets.bottom, 16) + 8 }]}>
          <View style={styles.handle} />
          <View style={styles.head}>
            <View style={styles.headText}>
              <Text style={styles.title} numberOfLines={1}>{name || path}</Text>
              <Text style={styles.subtitle} numberOfLines={1}>
                {dir ? `${dir} · ` : ""}
                {added > 0 ? <Text style={{ color: color.added }}>+{added}</Text> : null}
                {added > 0 && removed > 0 ? "  " : ""}
                {removed > 0 ? <Text style={{ color: color.removed }}>−{removed}</Text> : null}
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
            <MotionPressable onPress={() => run(onAskWholeFile)} style={styles.row} pressedScale={0.99}>
              <View style={[styles.iconTile, styles.iconTileAccent]}>
                <Feather name="message-square" size={16} color={color.needsYou} />
              </View>
              <View style={styles.rowBody}>
                <Text style={styles.rowTitle}>Ask about whole file</Text>
                <Text style={styles.rowMeta} numberOfLines={1}>Open prompt attached to {name}</Text>
              </View>
            </MotionPressable>

            <MotionPressable onPress={() => run(onQuoteInChat)} style={[styles.row, styles.rowDivided]} pressedScale={0.99}>
              <View style={styles.iconTile}>
                <Feather name="corner-up-left" size={16} color={color.textSecondary} />
              </View>
              <View style={styles.rowBody}>
                <Text style={styles.rowTitle}>Quote in chat</Text>
                <Text style={styles.rowMeta}>Drop file chip into the chat composer</Text>
              </View>
            </MotionPressable>

            <MotionPressable onPress={() => run(onToggleExpandAll)} style={[styles.row, styles.rowDivided]} pressedScale={0.99}>
              <View style={styles.iconTile}>
                <Feather name={allExpanded ? "minimize-2" : "code"} size={16} color={color.textSecondary} />
              </View>
              <View style={styles.rowBody}>
                <Text style={styles.rowTitle}>
                  {allExpanded ? "Fold unchanged lines" : "Expand unchanged lines"}
                </Text>
                <Text style={styles.rowMeta}>
                  {allExpanded ? "Collapse unchanged context blocks" : "Show all unchanged lines in file"}
                </Text>
              </View>
            </MotionPressable>

            <MotionPressable onPress={() => run(onCopyPath)} style={[styles.row, styles.rowDivided]} pressedScale={0.99}>
              <View style={styles.iconTile}>
                <Feather name="copy" size={16} color={color.textSecondary} />
              </View>
              <View style={styles.rowBody}>
                <Text style={styles.rowTitle}>Copy path</Text>
                <Text style={styles.rowMetaMono} numberOfLines={1}>{path}</Text>
              </View>
            </MotionPressable>
          </View>

          {undoable ? (
            <MotionPressable
              onPress={() => run(onUndoFile)}
              style={styles.dangerCard}
              pressedScale={0.99}
              accessibilityRole="button"
            >
              <View style={[styles.iconTile, styles.iconTileDanger]}>
                <Feather name="rotate-ccw" size={16} color={color.errorText} />
              </View>
              <Text style={styles.dangerText}>Undo all changes in file…</Text>
            </MotionPressable>
          ) : null}
        </View>
      </View>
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
      gap: 12,
    },
    headText: { flex: 1, minWidth: 0, gap: 3 },
    title: { ...font.monoMedium, fontSize: scaled(17), color: c.text },
    subtitle: { ...font.mono, fontSize: scaled(12.5), color: c.muted },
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
      paddingVertical: 13,
    },
    rowDivided: {
      borderTopWidth: StyleSheet.hairlineWidth,
      borderTopColor: c.divider,
    },
    iconTile: {
      width: 34,
      height: 34,
      borderRadius: 10,
      backgroundColor: c.fill,
      alignItems: "center",
      justifyContent: "center",
    },
    iconTileAccent: {
      backgroundColor: c.needsYouWash,
    },
    iconTileDanger: {
      backgroundColor: c.errorWash,
    },
    rowBody: { flex: 1, minWidth: 0, gap: 2 },
    rowTitle: { ...font.sansMedium, fontSize: scaled(15), color: c.text },
    rowMeta: { ...font.sans, fontSize: scaled(12.5), color: c.muted },
    rowMetaMono: { ...font.mono, fontSize: scaled(12), color: c.muted },
    dangerCard: {
      flexDirection: "row",
      alignItems: "center",
      gap: 12,
      paddingHorizontal: 14,
      paddingVertical: 13,
      borderRadius: 18,
      backgroundColor: c.card,
      borderWidth: 1,
      borderColor: c.errorEdge,
    },
    dangerText: { ...font.sansMedium, fontSize: scaled(15), color: c.errorText },
  });
