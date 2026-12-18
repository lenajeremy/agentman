import Feather from "@expo/vector-icons/Feather";
import { useRouter } from "expo-router";
import { StyleSheet, Text, View } from "react-native";

import { useStyles, useTheme } from "../../lib/appearance";
import type { Host } from "../../lib/fleet";
import { oneLine } from "../../lib/said";
import { font, type Palette, scaled } from "../../lib/theme";
import { BrandMark } from "../BrandMark";
import { Row } from "./Rows";

/**
 * Agentman at the top of the home screen, as the phone had it before tabs:
 * what it last told you, or that it is thinking, and one tap to talk to it.
 * Nothing on a Mac too old to have Agentman.
 */
export function AgentmanRow({ host, deviceName }: { host: Host; deviceName?: string }) {
  const styles = useStyles(makeStyles);
  const { color } = useTheme();
  const router = useRouter();
  const manager = host.manager;
  if (!manager.supported) return null;

  const cards = manager.openCards.length;
  const last = [...manager.entries].reverse().find((entry) => entry.role === "assistant" && entry.text.trim());
  const line =
    cards > 0 ? (cards === 1 ? "1 question waiting for you" : `${cards} questions waiting for you`)
    : manager.thinking ? "Thinking…"
    : manager.needsKey ? "Add a key on your Mac to turn Agentman on"
    : last ? oneLine(last.text, 160)
    : "Ask what your agents are doing";
  const title = deviceName ? `Agentman · ${deviceName}` : "Agentman";

  return (
    <Row
      tile={<BrandMark size={36} ring={color.card} />}
      title={title}
      detail={<Text style={cards > 0 ? { color: color.needsYouText } : undefined}>{line}</Text>}
      trailing={
        <View style={styles.end}>
          {manager.unread > 0 ? (
            <View style={styles.badge}>
              <Text style={styles.badgeText}>{manager.unread > 99 ? "99+" : manager.unread}</Text>
            </View>
          ) : null}
          <Feather name="chevron-right" size={18} color={color.quiet} />
        </View>
      }
      onPress={() => router.push({ pathname: "/agentman", params: { device: host.id } })}
      label={`${title}. ${line}${manager.unread > 0 ? `. ${manager.unread} new` : ""}`}
    />
  );
}

const makeStyles = (c: Palette) =>
  StyleSheet.create({
    end: { flexDirection: "row", alignItems: "center", gap: 8 },
    badge: {
      minWidth: 22,
      height: 22,
      paddingHorizontal: 6,
      borderRadius: 11,
      alignItems: "center",
      justifyContent: "center",
      backgroundColor: c.needsYou,
    },
    badgeText: { ...font.sansBold, fontSize: scaled(12), color: c.onAccent },
  });
