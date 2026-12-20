import Feather from "@expo/vector-icons/Feather";
import { StyleSheet, Text, View } from "react-native";

import { useStyles, useTheme } from "../lib/appearance";
import { handedLabel, type HandedContext, type SentReference } from "../lib/sent-context";
import { font, Palette, radius, scaled, space } from "../lib/theme";
import { AgentIcon } from "./AgentIcon";

/**
 * What the Mac sent along with a message, by name, over its bubble: the
 * conversation a switch, side chat or fork carried over, and what an @ or #
 * mention referred to. The agent was given all of it; here it would be pages
 * of text nobody typed.
 */
export function SentContextChips({
  handoff,
  references,
}: {
  handoff: HandedContext | null;
  references: SentReference[];
}) {
  const styles = useStyles(makeStyles);
  const { color } = useTheme();
  return (
    <View style={styles.row}>
      {handoff ? (
        <View style={styles.chip} accessibilityLabel={handedLabel(handoff)}>
          {handoff.from ? (
            <AgentIcon kind={handoff.from} size={13} />
          ) : (
            <Feather name="corner-down-right" size={13} color={color.muted} />
          )}
          <Text style={styles.name} numberOfLines={1}>
            {handedLabel(handoff)}
          </Text>
        </View>
      ) : null}
      {references.map((reference, index) => (
        <View key={`${reference.kind}-${index}`} style={styles.chip} accessibilityLabel={reference.title}>
          <Feather
            name={reference.kind === "pr" ? "git-pull-request" : reference.kind === "project" ? "folder" : "message-square"}
            size={13}
            color={color.muted}
          />
          <Text style={styles.name} numberOfLines={1}>
            {reference.title}
          </Text>
        </View>
      ))}
    </View>
  );
}

const makeStyles = (c: Palette) =>
  StyleSheet.create({
    row: { flexDirection: "row", flexWrap: "wrap", justifyContent: "flex-end", gap: space.sm, marginBottom: space.xs },
    chip: {
      flexDirection: "row",
      alignItems: "center",
      gap: 6,
      maxWidth: 260,
      paddingHorizontal: space.md,
      paddingVertical: 7,
      borderRadius: radius.lg,
      backgroundColor: c.toolCard,
    },
    name: { flexShrink: 1, ...font.sansMedium, fontSize: scaled(12.5), color: c.muted },
  });
