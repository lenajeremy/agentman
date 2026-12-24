import Feather from "@expo/vector-icons/Feather";
import { StyleSheet, Text, View } from "react-native";

import { useStyles, useTheme } from "../lib/appearance";
import type { HandoffNotice } from "../lib/protocol";
import { font, Palette, size, scaled } from "../lib/theme";
import { AgentIcon } from "./AgentIcon";

/**
 * Where a thread moved to another agent, as the Mac draws it: a line across
 * the conversation with the two agents' marks and the Mac's own words for it
 * ("Switched from Claude Code to Codex") in the middle. What comes after is
 * the new agent's.
 */
export function HandoffRow({ text, handoff }: { text: string; handoff?: HandoffNotice }) {
  const styles = useStyles(makeStyles);
  const { color } = useTheme();
  return (
    <View style={styles.row} accessible accessibilityRole="text" accessibilityLabel={text}>
      <View style={styles.hairline} />
      <View style={styles.pill}>
        {handoff ? (
          <>
            <AgentIcon kind={handoff.fromKind} size={13} />
            <Feather name="arrow-right" size={11} color={color.faint} />
            <AgentIcon kind={handoff.toKind} size={13} />
          </>
        ) : (
          <Feather name="repeat" size={12} color={color.muted} />
        )}
        <Text style={styles.text} numberOfLines={1}>
          {text}
        </Text>
      </View>
      <View style={styles.hairline} />
    </View>
  );
}

const makeStyles = (c: Palette) =>
  StyleSheet.create({
    row: { flexDirection: "row", alignItems: "center", gap: 10, marginVertical: 6 },
    hairline: { flex: 1, height: StyleSheet.hairlineWidth, backgroundColor: c.line },
    pill: {
      flexShrink: 1,
      flexDirection: "row",
      alignItems: "center",
      gap: 6,
      paddingHorizontal: 11,
      paddingVertical: 5,
      borderRadius: 10,
      backgroundColor: c.toolCard,
      borderWidth: StyleSheet.hairlineWidth,
      borderColor: c.toolCardEdge,
    },
    text: { flexShrink: 1, ...font.sansMedium, fontSize: size.caption, lineHeight: scaled(18), color: c.textSecondary },
  });
