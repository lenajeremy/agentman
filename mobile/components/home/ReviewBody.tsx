import Feather from "@expo/vector-icons/Feather";
import { ActivityIndicator, StyleSheet, Text, TextInput, View } from "react-native";

import { useStyles, useTheme } from "../../lib/appearance";
import { setLooked, useLooked } from "../../lib/looked";
import type { Brief, GitState, Session, WorkspaceChange } from "../../lib/protocol";
import { font, scaled, type Palette } from "../../lib/theme";
import { Loader } from "../Loader";
import { MotionPressable } from "../MotionPressable";
import { CardList, SectionHeading } from "./Rows";

export { useGitState } from "./gitState";

/**
 * Review, as the board draws it: what the agent did (Agentman's brief, its
 * first sentence as the headline and what it did as ticks), then the files
 * it changed, each ticked as looked at, and how many are.
 */
export function ReviewBody({
  session,
  changes,
  loading,
  brief,
  git,
  onOpen,
}: {
  session?: Session;
  changes: WorkspaceChange[];
  loading: boolean;
  brief?: Brief;
  /** The branch, to say what became of the work once nothing is left. */
  git?: GitState | null;
  onOpen(change: WorkspaceChange): void;
}) {
  const styles = useStyles(makeStyles);
  const { color } = useTheme();
  const isLooked = useLooked(session?.id ?? "");
  const added = changes.reduce((sum, change) => sum + (change.added ?? 0), 0);
  const removed = changes.reduce((sum, change) => sum + (change.removed ?? 0), 0);
  const seen = changes.filter(isLooked).length;
  const summary = brief?.summary?.trim() ?? "";
  const end = summary.indexOf(". ");
  const headline = end > 0 ? summary.slice(0, end + 1) : summary;
  const rest = end > 0 ? summary.slice(end + 2).trim() : "";

  return (
    <View>
      {session?.state === "busy" ? (
        <View style={styles.status}>
          <Loader size={12} />
          <Text style={styles.statusText}>Working</Text>
        </View>
      ) : headline && changes.length > 0 ? (
        <View style={styles.what}>
          <Text style={styles.headline}>{headline}</Text>
          {rest ? <Text style={styles.rest}>{rest}</Text> : null}
          {brief?.done?.length ? (
            <View style={styles.checks}>
              {brief.done.slice(0, 4).map((line, index) => (
                <View key={index} style={styles.check}>
                  <Feather name="check" size={14} color={color.quiet} />
                  <Text style={styles.checkText}>{line}</Text>
                </View>
              ))}
            </View>
          ) : null}
        </View>
      ) : null}

      {loading && changes.length === 0 ? (
        <ActivityIndicator style={{ marginTop: 32 }} color={color.quiet} />
      ) : changes.length === 0 ? (
        // Nothing left: committed just now, committed and not pushed, or
        // never changed at all; each said as it is.
        <View style={styles.what}>
          <Text style={styles.headline}>
            {git?.done === "committed" || git?.done === "pushed" || (git?.ahead ?? 0) > 0
              ? "All committed"
              : session?.state === "busy"
                ? "Nothing changed yet"
                : "Nothing changed"}
          </Text>
          <Text style={styles.rest}>
            {session?.state === "busy"
              ? "Files it changes show up here as it goes."
              : git?.done === "committed" || git?.done === "pushed" || (git?.ahead ?? 0) > 0
                ? "Nothing is left to review. What it changes next shows up here."
                : "The folder is as it was. What the agent changes shows up here, to review."}
          </Text>
        </View>
      ) : (
        <>
          <SectionHeading
            title="Files"
            count={changes.length}
            // Right under the tabs when nothing is said above it.
            first={session?.state !== "busy" && !headline}
            trailing={
              // Each side only when it has lines: no "−0".
              added > 0 || removed > 0 ? (
                <Text style={styles.totals}>
                  {added > 0 ? <Text style={{ color: color.added }}>+{added}</Text> : null}
                  {added > 0 && removed > 0 ? " " : ""}
                  {removed > 0 ? <Text style={{ color: color.removed }}>−{removed}</Text> : null}
                </Text>
              ) : undefined
            }
          />
          <CardList>
            {changes.map((change) => {
              const on = isLooked(change);
              const slash = change.path.lastIndexOf("/");
              const name = slash >= 0 ? change.path.slice(slash + 1) : change.path;
              const dir = slash >= 0 ? change.path.slice(0, slash + 1) : "";
              return (
                <View key={change.path} style={styles.file}>
                  <MotionPressable
                    onPress={() => session && setLooked(session.id, change, !on)}
                    hitSlop={10}
                    pressedScale={0.9}
                    style={[styles.box, on && styles.boxOn]}
                    accessibilityRole="checkbox"
                    accessibilityState={{ checked: on }}
                    accessibilityLabel={`Looked at ${name}`}
                  >
                    {on ? <Feather name="check" size={13} color={color.onPrimary} /> : null}
                  </MotionPressable>
                  <MotionPressable onPress={() => onOpen(change)} pressedScale={0.985} style={styles.fileOpen}
                    accessibilityRole="button" accessibilityLabel={`${change.path}, ${change.added ?? 0} added, ${change.removed ?? 0} removed`}>
                    <View style={styles.fileText}>
                      <Text style={[styles.fileName, on && styles.fileNameOn]} numberOfLines={1}>{name}</Text>
                      {dir ? <Text style={styles.fileDir} numberOfLines={1}>{dir}</Text> : null}
                    </View>
                    <Text style={styles.counts}>
                      {change.added ? <Text style={{ color: color.added }}>+{change.added}</Text> : null}
                      {change.added && change.removed ? " " : ""}
                      {change.removed ? <Text style={{ color: color.removed }}>−{change.removed}</Text> : null}
                    </Text>
                    <Feather name="chevron-right" size={15} color={color.hint} />
                  </MotionPressable>
                </View>
              );
            })}
          </CardList>
          <Text style={styles.seen}>{seen} of {changes.length} looked at</Text>
        </>
      )}
    </View>
  );
}

/** Review's foot: ask for changes, or commit (Agentman writes the message);
 *  with nothing left to commit, push what isn't pushed. */
export function ReviewActions({
  git,
  changes,
  busy,
  problem,
  message,
  onMessage,
  onAsk,
  onCommit,
  onPush,
}: {
  git: GitState | null;
  changes: number;
  busy: string | null;
  problem: string;
  /** The commit message being written here, when Agentman couldn't write
   *  one; null while Agentman writes it. */
  message: string | null;
  onMessage(text: string): void;
  onAsk(): void;
  onCommit(): void;
  onPush(): void;
}) {
  const styles = useStyles(makeStyles);
  const { color } = useTheme();
  const writing = message !== null && changes > 0;
  const branch = git?.branch;
  const ahead = git?.ahead ?? 0;
  const line = problem
    ? problem
    : git?.done === "committed" && git.commit
      ? `Committed ${git.commit}${git.message ? ` · ${git.message}` : ""}`
      : git?.done === "pushed"
        ? "Pushed"
        : ahead > 0
          ? `${ahead === 1 ? "1 commit" : `${ahead} commits`} not pushed`
          : git?.upstream
            ? "Up to date"
            : "Nothing is pushed";
  if (changes === 0 && ahead === 0 && !problem && !git?.done) return null;
  return (
    <View style={styles.actions}>
      {writing ? (
        <TextInput
          selectionColor={color.needsYou}
          value={message}
          onChangeText={onMessage}
          placeholder="Say what changed, in a line"
          placeholderTextColor={color.hint}
          style={styles.message}
          autoFocus
          returnKeyType="done"
          onSubmitEditing={() => message.trim() && onCommit()}
          editable={!busy}
          accessibilityLabel="Commit message"
        />
      ) : null}
      <View style={styles.actionRow}>
        <MotionPressable onPress={onAsk} pressedScale={0.96} style={[styles.button, styles.buttonOutline]} accessibilityRole="button">
          <Text style={styles.buttonOutlineText}>Ask for changes</Text>
        </MotionPressable>
        {changes > 0 ? (
          <MotionPressable onPress={onCommit} disabled={Boolean(busy) || (writing && !message.trim())} pressedScale={0.96}
            style={[styles.button, styles.buttonPrimary, busy || (writing && !message.trim()) ? styles.dim : null]} accessibilityRole="button">
            {busy ? <ActivityIndicator size="small" color={color.onPrimary} /> : null}
            <Text style={styles.buttonPrimaryText} numberOfLines={1}>
              {busy ?? (branch ? `Commit to ${branch}` : "Commit")}
            </Text>
          </MotionPressable>
        ) : ahead > 0 ? (
          <MotionPressable onPress={onPush} disabled={Boolean(busy)} pressedScale={0.96}
            style={[styles.button, styles.buttonPrimary, busy ? styles.dim : null]} accessibilityRole="button">
            {busy ? <ActivityIndicator size="small" color={color.onPrimary} /> : null}
            <Text style={styles.buttonPrimaryText} numberOfLines={1}>{busy ?? "Push"}</Text>
          </MotionPressable>
        ) : null}
      </View>
      <Text style={[styles.actionNote, problem ? { color: color.errorText } : null]} numberOfLines={2}>{line}</Text>
    </View>
  );
}

const makeStyles = (c: Palette) =>
  StyleSheet.create({
    status: { flexDirection: "row", alignItems: "center", gap: 9, paddingHorizontal: 4, paddingTop: 24 },
    statusText: { ...font.sansBold, fontSize: scaled(15.5), color: c.text },
    what: { paddingHorizontal: 4, paddingTop: 20, gap: 8 },
    headline: { ...font.sansBold, fontSize: scaled(19), lineHeight: scaled(24), letterSpacing: -0.3, color: c.text },
    rest: { ...font.sans, fontSize: scaled(14), lineHeight: scaled(20), color: c.subtle },
    checks: { gap: 8, marginTop: 8 },
    check: { flexDirection: "row", alignItems: "center", gap: 9 },
    checkText: { ...font.sans, fontSize: scaled(13.5), lineHeight: scaled(19), color: c.subtle, flex: 1 },
    totals: { ...font.sansMedium, fontSize: scaled(12.5) },
    file: { flexDirection: "row", alignItems: "center", paddingLeft: 16 },
    box: { width: 20, height: 20, borderRadius: 6, borderWidth: 1.5, borderColor: c.outline, alignItems: "center", justifyContent: "center" },
    boxOn: { backgroundColor: c.primary, borderColor: c.primary },
    fileOpen: { flex: 1, flexDirection: "row", alignItems: "center", gap: 12, paddingVertical: 12, paddingLeft: 12, paddingRight: 16 },
    fileText: { flex: 1, minWidth: 0, gap: 3 },
    fileName: { ...font.sansMedium, fontSize: scaled(15.5), color: c.text },
    fileNameOn: { color: c.quiet },
    fileDir: { ...font.mono, fontSize: scaled(12.5), color: c.hint },
    counts: { ...font.sansMedium, fontSize: scaled(12.5) },
    seen: { ...font.sans, fontSize: scaled(12.5), color: c.hint, paddingHorizontal: 4, paddingTop: 10 },
    actions: { gap: 10 },
    actionRow: { flexDirection: "row", gap: 10 },
    button: { height: 50, borderRadius: 25, flexDirection: "row", alignItems: "center", justifyContent: "center", gap: 8, paddingHorizontal: 20 },
    buttonOutline: { borderWidth: 1, borderColor: c.cardEdge, backgroundColor: c.card },
    buttonOutlineText: { ...font.sansBold, fontSize: scaled(14), color: c.text },
    buttonPrimary: { flex: 1, backgroundColor: c.primary },
    buttonPrimaryText: { ...font.sansBold, fontSize: scaled(15), color: c.onPrimary },
    dim: { opacity: 0.6 },
    actionNote: { ...font.sans, fontSize: scaled(12.5), color: c.hint, textAlign: "center" },
    message: {
      height: 48,
      borderRadius: 16,
      borderWidth: 1,
      borderColor: c.cardEdge,
      backgroundColor: c.card,
      paddingHorizontal: 14,
      ...font.sans,
      fontSize: scaled(14.5),
      color: c.text,
    },
  });
