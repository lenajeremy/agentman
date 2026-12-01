import Feather from "@expo/vector-icons/Feather";
import { useLocalSearchParams, useRouter } from "expo-router";
import { ScrollView, StyleSheet, Text, View } from "react-native";
import { useSafeAreaInsets } from "react-native-safe-area-context";

import { Loader } from "../components/Loader";
import { MotionPressable } from "../components/MotionPressable";
import { useStyles, useTheme } from "../lib/appearance";
import type { Message } from "../lib/protocol";
import { numberedLines, ranSaysMore, searchFinds, stepDetail, stepTitle } from "../lib/steps";
import { useStore } from "../lib/store";
import { font, scaled, type Palette } from "../lib/theme";
import { SheetButton, stepsOf } from "./steps";

/** Output past this many lines is cut, and the cut said: a log of
 *  thousands of lines would stall the sheet. */
const MAX_LINES = 400;

/** Code's tabs as four spaces: a tab in a line of text is barely a space. */
const untab = (text: string) => text.replace(/\t/g, "    ");

/**
 * One step of an agent's, full height, over its run's sheet: what it ran,
 * what came back (a search's finds by file), and the steps either side.
 * Back goes to the run; × closes both.
 */
export default function Step() {
  const styles = useStyles(makeStyles);
  const insets = useSafeAreaInsets();
  const router = useRouter();
  const store = useStore();
  const { session, ids, index } = useLocalSearchParams<{ session?: string; ids?: string; index?: string }>();
  const calls = stepsOf(store.messages[session ?? ""], ids);
  const cwd = store.findSession(session ?? "")?.cwd ?? "";
  const at = Math.min(Math.max(0, Number(index) || 0), Math.max(0, calls.length - 1));
  const call = calls[at];
  // Opened on its own (a single step from the conversation) there is no run
  // to go back to: × alone.
  const alone = calls.length <= 1;
  const close = () => {
    if (!alone && router.canDismiss()) router.dismiss(2);
    else router.back();
  };

  if (!call) {
    return (
      <View style={[styles.page, { paddingBottom: insets.bottom }]}>
        <View style={styles.header}>
          <View style={styles.headerText}>
            <Text style={styles.title}>Step</Text>
          </View>
          <SheetButton icon="x" label="Close" onPress={() => router.back()} />
        </View>
        <Text style={styles.empty}>This step isn't loaded any more. Close this and open it again.</Text>
      </View>
    );
  }

  const { verb, target } = stepTitle(call, cwd);
  const detail = stepDetail(call);
  const failed = call.tool?.status === "error";
  const running = call.tool?.status === "running";
  const output = (call.text ?? "").replace(/\s+$/, "");
  const lines = output ? output.split("\n") : [];
  const cut = lines.length > MAX_LINES;
  const shown = cut ? lines.slice(0, MAX_LINES).join("\n") : output;
  const ran = (call.tool?.summary ?? "").trim();
  const finds = /(grep|search|glob|find)/i.test(call.tool?.name ?? "") ? searchFinds(output) : [];
  const numbered = finds.length === 0 && !failed ? numberedLines(shown) : null;
  const width = numbered ? String(numbered[numbered.length - 1].n).length : 0;
  const before = calls[at - 1];
  const after = calls[at + 1];
  const short = (step: Message) => {
    const words = stepTitle(step, cwd);
    const name = words.target.split("/").pop() ?? "";
    return name ? `${words.verb} ${name}` : words.verb;
  };
  const go = (next: number) => router.setParams({ index: String(next) });

  // One scroll view holding everything, the header first: a sheet draws a
  // scroll view beside other views over them. The gap before the buttons
  // keeps them at the foot when there's little to show.
  return (
    <ScrollView style={styles.page} contentContainerStyle={styles.scroll}>
      <View style={styles.header}>
        {alone ? null : <SheetButton icon="chevron-left" label="All the steps" onPress={() => router.back()} />}
        <View style={styles.headerText}>
          <Text style={styles.title} numberOfLines={3} accessibilityRole="header">
            {verb}
            {target ? <Text style={styles.code}>{` ${target}`}</Text> : null}
          </Text>
          <Text style={[styles.subtitle, failed && styles.failed]}>
            {alone ? "" : `Step ${at + 1} of ${calls.length}`}
            {!alone && detail ? " · " : ""}
            {detail ? (alone ? detail : detail.charAt(0).toLowerCase() + detail.slice(1)) : ""}
          </Text>
        </View>
        <SheetButton icon="x" label="Close" onPress={close} />
      </View>
      {ranSaysMore(call, cwd) ? (
        <View style={styles.well}>
          <Text style={styles.wellText} selectable>{untab(ran)}</Text>
        </View>
      ) : null}
      {finds.length > 0 ? (
        <View style={styles.card}>
          {finds.map((find, i) => (
            <View key={find.file} style={[styles.find, i > 0 && styles.divided]}>
              <Text style={styles.findFile}>{find.file}</Text>
              {find.lines.map((line) => (
                <Text key={`${find.file}:${line.n}`} style={styles.codeLine} selectable>
                  <Text style={styles.lineNo}>{`${line.n}  `}</Text>
                  {line.text.trim()}
                </Text>
              ))}
            </View>
          ))}
        </View>
      ) : numbered ? (
        // A file as it was read: its lines, numbered in a quieter grey.
        <View style={[styles.card, styles.output]}>
          {numbered.map((line) => (
            <Text key={line.n} style={styles.codeLine} selectable>
              <Text style={styles.lineNo}>{`${String(line.n).padStart(width, " ")}  `}</Text>
              {untab(line.text)}
            </Text>
          ))}
        </View>
      ) : output ? (
        <View style={[styles.card, styles.output, failed && styles.outputFailed]}>
          <Text style={[styles.codeLine, failed && styles.failed]} selectable>{untab(shown)}</Text>
        </View>
      ) : running ? (
        <View style={styles.running}>
          <Loader size={11} />
          <Text style={styles.runningText}>Still running</Text>
        </View>
      ) : (
        <Text style={styles.empty}>Nothing came back.</Text>
      )}
      {cut ? <Text style={styles.note}>The first {MAX_LINES} of {lines.length} lines.</Text> : null}
      <View style={styles.gap} />
      {before || after ? (
        <View style={[styles.nav, { paddingBottom: Math.max(insets.bottom, 16) }]}>
          {before ? <StepNav label={short(before)} back onPress={() => go(at - 1)} /> : <View style={styles.navSpace} />}
          {after ? <StepNav label={short(after)} onPress={() => go(at + 1)} /> : <View style={styles.navSpace} />}
        </View>
      ) : (
        <View style={{ height: Math.max(insets.bottom, 16) }} />
      )}
    </ScrollView>
  );
}

function StepNav({ label, back = false, onPress }: { label: string; back?: boolean; onPress(): void }) {
  const styles = useStyles(makeStyles);
  const { color } = useTheme();
  return (
    <MotionPressable onPress={onPress} pressedScale={0.96} style={styles.navButton} accessibilityRole="button"
      accessibilityLabel={`${back ? "Step before" : "Step after"}: ${label}`}>
      {back ? <Feather name="chevron-left" size={15} color={color.text} /> : null}
      <Text style={styles.navText} numberOfLines={1}>{label}</Text>
      {back ? null : <Feather name="chevron-right" size={15} color={color.text} />}
    </MotionPressable>
  );
}

const makeStyles = (c: Palette) =>
  StyleSheet.create({
    page: { flex: 1, backgroundColor: c.sheet },
    header: { flexDirection: "row", alignItems: "center", gap: 10, paddingLeft: 12, paddingRight: 16, paddingTop: 22, paddingBottom: 12 },
    headerText: { flex: 1, gap: 2, paddingLeft: 4 },
    title: { ...font.sansBold, fontSize: scaled(17), letterSpacing: -0.2, color: c.text },
    code: { ...font.mono, fontSize: scaled(15.5) },
    subtitle: { ...font.sans, fontSize: scaled(13), color: c.quiet },
    scroll: { flexGrow: 1 },
    gap: { flexGrow: 1, minHeight: 16 },
    well: { marginHorizontal: 16, marginBottom: 12, backgroundColor: c.well, borderWidth: 1, borderColor: c.wellEdge, borderRadius: 12, paddingHorizontal: 12, paddingVertical: 10 },
    wellText: { ...font.mono, fontSize: scaled(12.5), lineHeight: scaled(18), color: c.wellText },
    card: { marginHorizontal: 16, backgroundColor: c.card, borderWidth: 1, borderColor: c.cardEdge, borderRadius: 20, overflow: "hidden" },
    divided: { borderTopWidth: 1, borderTopColor: c.divider },
    find: { paddingHorizontal: 14, paddingVertical: 12, gap: 6 },
    findFile: { ...font.monoMedium, fontSize: scaled(13), color: c.text },
    codeLine: { ...font.mono, fontSize: scaled(12), lineHeight: scaled(18), color: c.subtle },
    lineNo: { color: c.hint },
    output: { paddingHorizontal: 14, paddingVertical: 12 },
    outputFailed: { borderColor: c.errorEdge },
    failed: { color: c.errorText },
    note: { ...font.sans, fontSize: scaled(12.5), color: c.quiet, paddingHorizontal: 20, paddingTop: 10 },
    nav: { flexDirection: "row", gap: 10, paddingHorizontal: 16, paddingTop: 12 },
    navButton: { flex: 1, height: 44, borderRadius: 22, borderWidth: 1, borderColor: c.outline, flexDirection: "row", alignItems: "center", justifyContent: "center", gap: 6, paddingHorizontal: 12 },
    navSpace: { flex: 1 },
    navText: { ...font.sansMedium, fontSize: scaled(14.5), color: c.text, flexShrink: 1 },
    running: { flexDirection: "row", alignItems: "center", gap: 9, paddingHorizontal: 20, paddingTop: 4 },
    runningText: { ...font.sans, fontSize: scaled(14), color: c.quiet },
    empty: { ...font.sans, fontSize: scaled(14), lineHeight: scaled(20), color: c.quiet, paddingHorizontal: 20, paddingTop: 4 },
  });
