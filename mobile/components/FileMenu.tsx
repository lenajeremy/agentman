import Feather from "@expo/vector-icons/Feather";
import { ActivityIndicator, ScrollView, StyleSheet, Text, View } from "react-native";

import { useStyles, useTheme } from "../lib/appearance";
import { splitPath } from "../lib/mentions";
import { prStateLabel } from "../lib/pr-mentions";
import type { PullRequest } from "../lib/protocol";
import { font, Palette, radius, size, space, scaled } from "../lib/theme";
import { MotionPressable } from "./MotionPressable";
import { edged } from "./Brand";

/**
 * The session's files for an `@` being typed, over the message box: the name
 * of each, and the folder it is in. Picking one names it in the message.
 */
export function FileMenu({
  files,
  loading,
  typed,
  onPick,
}: {
  files: readonly string[];
  loading: boolean;
  /** Whether anything follows the `@` yet: with nothing, these are the
   *  files changed since the last commit. */
  typed: boolean;
  onPick: (path: string) => void;
}) {
  const styles = useStyles(makeStyles);
  const { color } = useTheme();
  if (files.length === 0) {
    if (!loading && !typed) return null;
    return (
      <View style={styles.card}>
        {loading ? (
          <View style={styles.loading}>
            <ActivityIndicator size="small" color={color.faint} />
            <Text style={styles.note}>Looking for files…</Text>
          </View>
        ) : (
          <Text style={styles.note}>No file matches</Text>
        )}
      </View>
    );
  }
  return (
    <View style={styles.card}>
      <Text style={styles.label}>{typed ? "Files" : "Changed"}</Text>
      <ScrollView keyboardShouldPersistTaps="always" nestedScrollEnabled>
        {files.map((path) => {
          const { name, folder } = splitPath(path);
          return (
            <MotionPressable
              key={path}
              onPress={() => onPick(path)}
              style={styles.row}
              pressedScale={0.99}
              accessibilityRole="button"
              accessibilityLabel={`Mention ${path}`}
            >
              <Feather name="file-text" size={14} color={color.muted} />
              <Text style={styles.name} numberOfLines={1}>
                {name}
              </Text>
              {folder ? (
                <Text style={styles.folder} numberOfLines={1} ellipsizeMode="head">
                  {folder}
                </Text>
              ) : null}
            </MotionPressable>
          );
        })}
      </ScrollView>
    </View>
  );
}

/**
 * The repository's pull requests for a `#` being typed, over the message
 * box, as the file menu shows files: the number, the title and where it
 * stands. Shown only once there are some, so a `#` in ordinary writing
 * opens nothing on a Mac that can't list them.
 */
export function PRMenu({
  prs,
  typed,
  onPick,
}: {
  prs: readonly PullRequest[];
  /** Whether anything follows the `#` yet: with nothing, the latest. */
  typed: boolean;
  onPick: (pr: PullRequest) => void;
}) {
  const styles = useStyles(makeStyles);
  const { color } = useTheme();
  if (prs.length === 0) return null;
  return (
    <View style={styles.card}>
      <Text style={styles.label}>{typed ? "Pull requests" : "Recent pull requests"}</Text>
      <ScrollView keyboardShouldPersistTaps="always" nestedScrollEnabled>
        {prs.map((pr) => {
          const state = prStateLabel(pr);
          return (
            <MotionPressable
              key={pr.number}
              onPress={() => onPick(pr)}
              style={styles.row}
              pressedScale={0.99}
              accessibilityRole="button"
              accessibilityLabel={`Mention pull request ${pr.number}, ${pr.title}, ${state}`}
            >
              <Feather name={state === "Merged" ? "git-merge" : "git-pull-request"} size={14} color={color.muted} />
              <Text style={styles.number}>#{pr.number}</Text>
              <Text style={styles.title} numberOfLines={1}>
                {pr.title || "Untitled"}
              </Text>
              <Text style={styles.state}>{state}</Text>
            </MotionPressable>
          );
        })}
      </ScrollView>
    </View>
  );
}

const makeSiteStyles = (c: Palette) =>
  StyleSheet.create({
    card: {
      maxHeight: 300,
      marginBottom: space.sm,
      paddingVertical: space.xs,
      borderRadius: radius.lg,
      backgroundColor: c.surface,
      ...edged(c, 3),
      shadowColor: "#000000",
      shadowOpacity: 0.08,
      shadowRadius: 16,
      shadowOffset: { width: 0, height: 4 },
      elevation: 3,
    },
    label: {
      ...font.sansMedium,
      fontSize: size.label,
      color: c.faint,
      paddingHorizontal: space.md,
      paddingTop: space.xs,
      paddingBottom: 2,
    },
    row: { flexDirection: "row", alignItems: "center", gap: space.sm, paddingHorizontal: space.md, paddingVertical: 9 },
    name: { ...font.sansMedium, fontSize: size.caption, color: c.text, flexShrink: 0, maxWidth: "60%" },
    folder: { flex: 1, ...font.sans, fontSize: scaled(12), color: c.faint },
    loading: { flexDirection: "row", alignItems: "center", gap: space.sm, padding: space.md },
    note: { ...font.sans, fontSize: size.caption, color: c.muted, padding: space.md },
    number: { ...font.sansMedium, fontSize: size.caption, color: c.muted, fontVariant: ["tabular-nums"] },
    title: { flex: 1, ...font.sansMedium, fontSize: size.caption, color: c.text },
    state: { ...font.sans, fontSize: scaled(12), color: c.faint },
  });

const makeClassicStyles = (c: Palette) =>
  StyleSheet.create({
    card: {
      maxHeight: 300,
      marginBottom: space.sm,
      paddingVertical: space.xs,
      borderRadius: radius.lg,
      backgroundColor: c.surface,
      borderWidth: StyleSheet.hairlineWidth,
      borderColor: c.line,
      shadowColor: "#000000",
      shadowOpacity: 0.08,
      shadowRadius: 16,
      shadowOffset: { width: 0, height: 4 },
      elevation: 3,
    },
    label: {
      ...font.sansMedium,
      fontSize: size.label,
      color: c.faint,
      paddingHorizontal: space.md,
      paddingTop: space.xs,
      paddingBottom: 2,
    },
    row: { flexDirection: "row", alignItems: "center", gap: space.sm, paddingHorizontal: space.md, paddingVertical: 9 },
    name: { ...font.sansMedium, fontSize: size.caption, color: c.text, flexShrink: 0, maxWidth: "60%" },
    folder: { flex: 1, ...font.sans, fontSize: scaled(12), color: c.faint },
    loading: { flexDirection: "row", alignItems: "center", gap: space.sm, padding: space.md },
    note: { ...font.sans, fontSize: size.caption, color: c.muted, padding: space.md },
    number: { ...font.sansMedium, fontSize: size.caption, color: c.muted, fontVariant: ["tabular-nums"] },
    title: { flex: 1, ...font.sansMedium, fontSize: size.caption, color: c.text },
    state: { ...font.sans, fontSize: scaled(12), color: c.faint },
  });

// Today's styles for the Classic theme, the website's look's above them
// (see lib/theme: a palette's look). Keys only the new look has keep its
// values, for what only the new look shows.
type Styles = ReturnType<typeof makeSiteStyles> & ReturnType<typeof makeClassicStyles>;
const makeStyles = (c: Palette): Styles =>
  (c.look === "site" ? makeSiteStyles(c) : { ...makeSiteStyles(c), ...makeClassicStyles(c) }) as Styles;

