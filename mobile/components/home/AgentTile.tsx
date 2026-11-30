import Feather from "@expo/vector-icons/Feather";
import { StyleSheet, View } from "react-native";

import { useTheme } from "../../lib/appearance";
import type { Session } from "../../lib/protocol";
import { needsAnswer } from "../../lib/today";
import { AgentIcon } from "../AgentIcon";
import { Loader } from "../Loader";

/**
 * An agent's mark on its tile, as the board draws it: a small orange dot
 * when it needs you (the only orange on the row; no glow), the working
 * ring on a disc cut from the corner while it works, and a slash while
 * it's out of usage. Ended agents recede.
 */
export function AgentTile({
  session,
  size = 36,
  /** What the tile sits on, so the dot's and the ring's cut-outs match. */
  on,
}: {
  session: Session;
  size?: number;
  on?: string;
}) {
  const { color } = useTheme();
  const ground = on ?? color.card;
  const asking = needsAnswer(session);
  const busy = !asking && session.state === "busy";
  const ended = session.state === "ended";
  const limited = !busy && !ended && session.limit;
  const mark = Math.round(size * 0.54);
  const dot = size >= 30 ? 10 : 9;
  return (
    <View
      style={{
        width: size,
        height: size,
        borderRadius: Math.round(size * 0.3),
        backgroundColor: color.tile,
        alignItems: "center",
        justifyContent: "center",
        opacity: ended ? 0.55 : 1,
      }}
    >
      <AgentIcon kind={session.kind} size={mark} />
      {asking ? (
        <View
          style={[
            styles.dot,
            { width: dot, height: dot, borderRadius: dot / 2, backgroundColor: color.needsYou, borderColor: ground },
          ]}
        />
      ) : busy ? (
        <View style={[styles.corner, { backgroundColor: ground }]}>
          <Loader size={12} />
        </View>
      ) : limited ? (
        <View style={[styles.corner, { backgroundColor: ground }]}>
          <Feather name="slash" size={10} color={color.error} />
        </View>
      ) : null}
    </View>
  );
}

const styles = StyleSheet.create({
  dot: { position: "absolute", top: -3, right: -3, borderWidth: 2 },
  corner: {
    position: "absolute",
    right: -5,
    bottom: -5,
    width: 19,
    height: 19,
    borderRadius: 10,
    alignItems: "center",
    justifyContent: "center",
  },
});
