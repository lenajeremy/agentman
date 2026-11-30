import Feather from "@expo/vector-icons/Feather";
import { useLocalSearchParams, useRouter } from "expo-router";
import { ScrollView, StyleSheet, Text, View } from "react-native";
import { useSafeAreaInsets } from "react-native-safe-area-context";

import { MotionPressable } from "../components/MotionPressable";
import { useStyles, useTheme } from "../lib/appearance";
import type { Message } from "../lib/protocol";
import { runDuration, stepDetail, stepIcon, stepTitle } from "../lib/steps";
import { useStore } from "../lib/store";
import { font, scaled, type Palette } from "../lib/theme";

/**
 * A run of an agent's steps, in a sheet over its conversation, as the board
 * draws it: tapping the line that sums them up opens this rather than
 * unfolding the steps in place, so the conversation stays where it was.
 * Half height first, pulled up for all of it. A step opens in a sheet of
 * its own over this one, full height.
 */
export default function Steps() {
  const styles = useStyles(makeStyles);
  const insets = useSafeAreaInsets();
  const router = useRouter();
  const store = useStore();
  const { session, ids, title } = useLocalSearchParams<{ session?: string; ids?: string; title?: string }>();
  const calls = stepsOf(store.messages[session ?? ""], ids);
  const cwd = store.findSession(session ?? "")?.cwd ?? "";
  const failed = calls.filter((call) => call.tool?.status === "error").length;
  const took = runDuration(calls);

  // One scrolling view with the title in it: a sheet lays a view beside
  // its list out over it.
  return (
    <ScrollView style={styles.page} contentContainerStyle={{ paddingBottom: insets.bottom + 24 }}>
      <View style={styles.header}>
        <View style={styles.headerText}>
          <Text style={styles.title} numberOfLines={2} accessibilityRole="header">
            {title || "Steps"}
          </Text>
          <Text style={styles.subtitle}>
            {calls.length === 1 ? "1 step" : `${calls.length} steps`}
            {took ? ` · ${took}` : ""}
            {failed > 0 ? ` · ${failed} failed` : ""}
          </Text>
        </View>
        <SheetButton icon="x" label="Close" onPress={() => router.back()} />
      </View>
      {calls.length > 0 ? (
        <View style={styles.card}>
          {calls.map((call, index) => (
            <StepRow
              key={call.id}
              call={call}
              cwd={cwd}
              divided={index > 0}
              onPress={() => router.push({ pathname: "/step", params: { session, ids, index: String(index) } })}
            />
          ))}
        </View>
      ) : (
        <Text style={styles.empty}>These steps aren't loaded any more. Close this and open them again.</Text>
      )}
    </ScrollView>
  );
}

/** The steps named, in their order, from a session's messages. */
export function stepsOf(messages: Message[] | undefined, ids: string | undefined): Message[] {
  const wanted = (ids ?? "").split(",").filter(Boolean);
  const byId = new Map((messages ?? []).map((message) => [message.id, message]));
  return wanted.flatMap((id) => {
    const message = byId.get(id);
    return message?.tool ? [message] : [];
  });
}

/** A step: its kind's mark on a tile, what it did, what came back. */
function StepRow({ call, cwd, divided, onPress }: { call: Message; cwd: string; divided: boolean; onPress(): void }) {
  const styles = useStyles(makeStyles);
  const { color } = useTheme();
  const { verb, target } = stepTitle(call, cwd);
  const detail = stepDetail(call);
  const failed = call.tool?.status === "error";
  return (
    <MotionPressable
      onPress={onPress}
      pressedScale={0.985}
      style={[styles.row, divided && styles.divided]}
      accessibilityRole="button"
      accessibilityLabel={`${verb} ${target}${detail ? `, ${detail}` : ""}. Open`}
    >
      <View style={styles.tile}>
        <Feather name={stepIcon(call.tool?.name ?? "")} size={15} color={failed ? color.errorText : color.subtle} />
      </View>
      <View style={styles.rowText}>
        <Text style={styles.rowTitle} numberOfLines={1}>
          {verb}
          {target ? <Text style={styles.code}>{` ${target}`}</Text> : null}
        </Text>
        {detail ? <Text style={[styles.rowDetail, failed && { color: color.errorText }]}>{detail}</Text> : null}
      </View>
      <Feather name="chevron-right" size={17} color={color.hint} />
    </MotionPressable>
  );
}

/** A small round button on a sheet: close, back. */
export function SheetButton({ icon, label, onPress }: { icon: "x" | "chevron-left"; label: string; onPress(): void }) {
  const styles = useStyles(makeStyles);
  const { color } = useTheme();
  return (
    <MotionPressable onPress={onPress} hitSlop={8} pressedScale={0.9} style={styles.round} accessibilityRole="button" accessibilityLabel={label}>
      <Feather name={icon} size={icon === "x" ? 15 : 18} color={color.text} />
    </MotionPressable>
  );
}

const makeStyles = (c: Palette) =>
  StyleSheet.create({
    page: { flex: 1, backgroundColor: c.sheet },
    header: { flexDirection: "row", alignItems: "center", gap: 10, paddingLeft: 20, paddingRight: 16, paddingTop: 22, paddingBottom: 12 },
    headerText: { flex: 1, gap: 2 },
    title: { ...font.sansBold, fontSize: scaled(17), letterSpacing: -0.2, color: c.text },
    subtitle: { ...font.sans, fontSize: scaled(13), color: c.quiet },
    round: { width: 36, height: 36, borderRadius: 18, backgroundColor: c.tile, alignItems: "center", justifyContent: "center" },
    card: { marginHorizontal: 16, backgroundColor: c.card, borderWidth: 1, borderColor: c.cardEdge, borderRadius: 20, overflow: "hidden" },
    divided: { borderTopWidth: 1, borderTopColor: c.divider },
    row: { flexDirection: "row", alignItems: "center", gap: 12, paddingHorizontal: 14, paddingVertical: 12 },
    tile: { width: 30, height: 30, borderRadius: 9, backgroundColor: c.tile, alignItems: "center", justifyContent: "center" },
    rowText: { flex: 1, minWidth: 0, gap: 2 },
    rowTitle: { ...font.sansMedium, fontSize: scaled(14.5), color: c.text },
    code: { ...font.mono, fontSize: scaled(13.5) },
    rowDetail: { ...font.sans, fontSize: scaled(12.5), color: c.quiet },
    empty: { ...font.sans, fontSize: scaled(14), lineHeight: scaled(20), color: c.quiet, paddingHorizontal: 20, paddingTop: 4 },
  });
