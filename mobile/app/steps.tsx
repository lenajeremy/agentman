import { useLocalSearchParams, useRouter } from "expo-router";
import { ScrollView, StyleSheet, Text, View } from "react-native";
import { useSafeAreaInsets } from "react-native-safe-area-context";

import { ToolRow } from "../components/ToolRow";
import { GlassButton } from "../components/home/Glass";
import { useStyles } from "../lib/appearance";
import { useStore } from "../lib/store";
import { font, scaled, type Palette } from "../lib/theme";

/**
 * A run of an agent's steps, in a sheet over its conversation: tapping the
 * line that sums them up opens this rather than unfolding the steps in
 * place, so the conversation stays where it was. It opens at half height
 * and pulls up to all of it; a step opens inside it, and long output
 * scrolls here, not in the conversation.
 */
export default function Steps() {
  const styles = useStyles(makeStyles);
  const insets = useSafeAreaInsets();
  const router = useRouter();
  const store = useStore();
  const { session, ids, title } = useLocalSearchParams<{ session?: string; ids?: string; title?: string }>();
  const wanted = new Set((ids ?? "").split(",").filter(Boolean));
  const calls = (store.messages[session ?? ""] ?? []).filter((message) => wanted.has(message.id));
  const cwd = store.findSession(session ?? "")?.cwd ?? "";
  const failed = calls.filter((call) => call.tool?.status === "error").length;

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
            {failed > 0 ? ` · ${failed} failed` : ""}
          </Text>
        </View>
        <GlassButton icon="x" label="Close" size={36} iconSize={14} onPress={() => router.back()} />
      </View>
      {calls.length > 0 ? (
        <View style={styles.card}>
          {calls.map((call, index) => (
            <View key={call.id} style={[styles.step, index > 0 && styles.divided]}>
              <ToolRow message={call} cwd={cwd} />
            </View>
          ))}
        </View>
      ) : (
        <Text style={styles.empty}>These steps aren't loaded any more.</Text>
      )}
    </ScrollView>
  );
}

const makeStyles = (c: Palette) =>
  StyleSheet.create({
    page: { flex: 1, backgroundColor: c.card },
    header: { flexDirection: "row", alignItems: "center", gap: 12, paddingHorizontal: 20, paddingTop: 22, paddingBottom: 12 },
    headerText: { flex: 1, gap: 2 },
    title: { ...font.sansBold, fontSize: scaled(17), letterSpacing: -0.2, color: c.text },
    subtitle: { ...font.sans, fontSize: scaled(13), color: c.quiet },
    card: { marginHorizontal: 16, backgroundColor: c.page, borderWidth: 1, borderColor: c.cardEdge, borderRadius: 20, overflow: "hidden" },
    step: { paddingHorizontal: 8, paddingVertical: 6 },
    divided: { borderTopWidth: 1, borderTopColor: c.divider },
    empty: { ...font.sans, fontSize: scaled(14), color: c.quiet, paddingHorizontal: 4, paddingTop: 12 },
  });
