import Feather from "@expo/vector-icons/Feather";
import * as Haptics from "expo-haptics";
import { useEffect, useMemo, useRef, useState } from "react";
import { ActivityIndicator, Platform, StyleSheet, Text, TextInput, View } from "react-native";

import { questionSnapshotIdentity } from "../../lib/action-state";
import { useStyles, useTheme } from "../../lib/appearance";
import { actionLabel, alwaysAllows, approvalActions, askHeadline, commandOf, isApproval } from "../../lib/ask-words";
import type { Question, QuestionAnswer, QuestionOption, SendStatus } from "../../lib/protocol";
import { noteAnswer, submitAnswer, tapAnswer } from "../../lib/question-answer";
import { font, type Palette, scaled } from "../../lib/theme";
import { MotionPressable } from "../MotionPressable";

/**
 * What an agent is asking, answered in place, as the board draws it: a
 * permission prompt as its ask, the command in a well and Allow / the next
 * way on / Deny; a question as its numbered choices with a line to type
 * your own. A form of several questions, or choices with previews, open the
 * conversation, where each is laid out.
 *
 * The detail — the command under review — is never cut short: approving
 * something you can't read is worse than not approving it.
 */
export function AskBody({
  question,
  onAnswer,
  onOpen,
  disabled = false,
  status,
  error,
  docked = false,
}: {
  question: Question;
  onAnswer(answer: QuestionAnswer): void;
  onOpen(): void;
  disabled?: boolean;
  status?: "sending" | SendStatus;
  error?: string;
  /** Docked under a conversation, where there is room: a permission
   *  prompt's choices as a numbered list, the way on first. */
  docked?: boolean;
}) {
  const styles = useStyles(makeStyles);
  const { color } = useTheme();
  const identity = useMemo(() => questionSnapshotIdentity(question), [question]);
  const [selected, setSelected] = useState<string[]>([]);
  const [custom, setCustom] = useState("");
  const lock = useRef(false);
  useEffect(() => {
    setSelected([]);
    setCustom("");
    lock.current = false;
  }, [identity]);
  useEffect(() => {
    if (status !== "sending" && status !== "delivered") lock.current = false;
  }, [status]);

  const busy = disabled || status === "sending" || status === "delivered";
  const commit = (answer: QuestionAnswer | null) => {
    if (!answer || busy || lock.current) return;
    lock.current = true;
    if (Platform.OS !== "web") void Haptics.impactAsync(Haptics.ImpactFeedbackStyle.Light).catch(() => {});
    onAnswer(answer);
  };
  // An option that takes a note ("No, and tell it what to do") is a plain
  // choice when tapped; the line under the choices adds the note.
  const choose = (option: QuestionOption) => commit(tapAnswer(option) ?? noteAnswer(option.key, ""));
  const [note, setNote] = useState("");
  useEffect(() => setNote(""), [identity]);
  const noted = [...question.options].reverse().find((option) => option.withText);

  const approval = isApproval(question);
  const command = commandOf(question);
  const elaborate = (question.steps?.length ?? 0) > 1 || question.options.some((option) => option.preview);
  // The way on, lit as the board draws it: a permission prompt's Allow, a
  // question's recommended choice (the agent puts it first). Not for a
  // question of several answers, where lit means chosen.
  const lead = approval
    ? approvalActions(question).primary?.key
    : question.multiple
      ? undefined
      : (question.options.find((option) => /\(recommended\)/i.test(option.label)) ?? question.options[0])?.key;

  return (
    <View style={styles.body}>
      <Text style={styles.ask}>{askHeadline(question)}</Text>
      {command ? (
        <View style={styles.well}>
          <Text style={styles.wellText} selectable>
            <Text style={styles.prompt}>$ </Text>
            {command.command}
          </Text>
          {command.about ? <Text style={styles.about}>{command.about}</Text> : null}
        </View>
      ) : question.detail ? (
        <View style={styles.well}>
          <Text style={styles.wellText} selectable>
            {question.detail}
          </Text>
        </View>
      ) : null}
      {question.notice ? <Text style={styles.notice}>{question.notice}</Text> : null}

      {elaborate ? (
        <MotionPressable onPress={onOpen} pressedScale={0.97} style={[styles.pill, styles.pillOutline, styles.openPill]} accessibilityRole="button">
          <Text style={styles.pillOutlineText}>Open to answer</Text>
        </MotionPressable>
      ) : approval && !docked ? (
        <Approval question={question} busy={busy} onChoose={choose} onOpen={onOpen} />
      ) : (
        <View style={styles.options}>
          {question.options.map((option, index) => {
            // Typing an answer of your own puts the lit choice out: that is
            // what gets sent.
            const on = selected.includes(option.key) ||
              (selected.length === 0 && !custom.trim() && !note.trim() && option.key === lead);
            return (
              <MotionPressable
                key={option.key}
                onPress={() => {
                  if (busy) return;
                  if (question.multiple) {
                    if (Platform.OS !== "web") void Haptics.selectionAsync().catch(() => {});
                    setSelected((current) => (current.includes(option.key) ? current.filter((key) => key !== option.key) : [...current, option.key]));
                  } else {
                    setSelected([option.key]);
                    choose(option);
                  }
                }}
                pressedScale={0.98}
                style={[styles.option, on ? styles.optionOn : styles.optionOff, busy && !on && styles.dim]}
                accessibilityRole={question.multiple ? "checkbox" : "button"}
                accessibilityState={{ checked: question.multiple ? on : undefined, disabled: busy }}
                accessibilityLabel={[approval ? actionLabel(option, true) : option.label, option.description].filter(Boolean).join(". ")}
                accessibilityHint={approval && actionLabel(option, true) !== option.label ? option.label : undefined}
              >
                <View style={[styles.number, on && styles.numberOn]}>
                  {question.multiple && on ? (
                    <Feather name="check" size={13} color={color.primary} />
                  ) : (
                    <Text style={[styles.numberText, on && styles.numberTextOn]}>{index + 1}</Text>
                  )}
                </View>
                <View style={styles.optionBody}>
                  <Text style={[styles.optionLabel, on && styles.optionLabelOn]}>
                    {approval && alwaysAllows(option) ? (
                      // A list has the room to say which commands, in full.
                      <>
                        Always allow <Text style={styles.optionCode}>{alwaysAllows(option)}</Text>
                      </>
                    ) : approval ? (
                      actionLabel(option, true)
                    ) : (
                      option.label
                    )}
                  </Text>
                  {option.description ? (
                    <Text style={[styles.optionDetail, on && styles.optionDetailOn]} numberOfLines={2}>
                      {option.description}
                    </Text>
                  ) : null}
                </View>
                {/* The way on, marked as the one Return would take. */}
                {docked && on && !question.multiple ? (
                  <Feather name="corner-down-left" size={14} color={color.quiet} />
                ) : null}
              </MotionPressable>
            );
          })}
          {question.custom ? (
            <View style={[styles.option, styles.optionOff]}>
              <View style={styles.number}>
                <Text style={styles.numberText}>{question.options.length + 1}</Text>
              </View>
              <TextInput
                selectionColor={color.needsYou}
                value={custom}
                onChangeText={setCustom}
                editable={!busy}
                placeholder="Or type your own answer…"
                placeholderTextColor={color.hint}
                style={styles.customInput}
                returnKeyType="send"
                onSubmitEditing={() => commit(submitAnswer(question, question.multiple ? selected : [], custom))}
                accessibilityLabel="Your own answer"
              />
              {custom.trim() ? (
                <MotionPressable
                  onPress={() => commit(submitAnswer(question, question.multiple ? selected : [], custom))}
                  hitSlop={8}
                  style={styles.send}
                  accessibilityRole="button"
                  accessibilityLabel="Send your answer"
                >
                  <Feather name="arrow-up" size={15} color={color.onPrimary} />
                </MotionPressable>
              ) : null}
            </View>
          ) : null}
          {noted && !question.custom ? (
            <View style={[styles.option, styles.optionOff]}>
              <View style={styles.number}>
                <Text style={styles.numberText}>{question.options.length + 1}</Text>
              </View>
              <TextInput
                selectionColor={color.needsYou}
                value={note}
                onChangeText={setNote}
                editable={!busy}
                placeholder="Or tell it what to do instead…"
                placeholderTextColor={color.hint}
                style={styles.customInput}
                returnKeyType="send"
                onSubmitEditing={() => note.trim() && commit(noteAnswer(noted.key, note))}
                accessibilityLabel={`${noted.label}, with what to do instead`}
              />
              {note.trim() ? (
                <MotionPressable
                  onPress={() => commit(noteAnswer(noted.key, note))}
                  hitSlop={8}
                  style={styles.send}
                  accessibilityRole="button"
                  accessibilityLabel="Send"
                >
                  <Feather name="arrow-up" size={15} color={color.onPrimary} />
                </MotionPressable>
              ) : null}
            </View>
          ) : null}
          {question.multiple ? (
            <MotionPressable
              onPress={() => commit(submitAnswer(question, selected, custom))}
              disabled={busy || !submitAnswer(question, selected, custom)}
              pressedScale={0.97}
              style={[styles.pill, styles.pillPrimary, styles.submit, (busy || !submitAnswer(question, selected, custom)) && styles.dim]}
              accessibilityRole="button"
            >
              <Text style={styles.pillPrimaryText}>Submit</Text>
            </MotionPressable>
          ) : null}
        </View>
      )}
      <Status status={status} error={error} offline={disabled} />
    </View>
  );
}

/** A permission prompt's buttons, in a row. */
function Approval({ question, busy, onChoose, onOpen }: {
  question: Question;
  busy: boolean;
  onChoose(option: QuestionOption): void;
  onOpen(): void;
}) {
  const styles = useStyles(makeStyles);
  const { color } = useTheme();
  const { primary, secondary, negative, more } = approvalActions(question);
  return (
    <View style={styles.actions}>
      {primary ? (
        <MotionPressable onPress={() => onChoose(primary)} disabled={busy} pressedScale={0.96}
          style={[styles.pill, styles.pillPrimary, busy && styles.dim]} accessibilityRole="button" {...spoken(primary)}>
          <Text style={styles.pillPrimaryText} numberOfLines={1}>{actionLabel(primary, true)}</Text>
        </MotionPressable>
      ) : null}
      {secondary ? (
        <MotionPressable onPress={() => onChoose(secondary)} disabled={busy} pressedScale={0.96}
          style={[styles.pill, styles.pillOutline, styles.shrink, busy && styles.dim]} accessibilityRole="button" {...spoken(secondary)}>
          <Text style={styles.pillOutlineText} numberOfLines={1}>{actionLabel(secondary, true)}</Text>
        </MotionPressable>
      ) : null}
      {more ? (
        <MotionPressable onPress={onOpen} pressedScale={0.94} hitSlop={6} style={styles.moreButton}
          accessibilityRole="button" accessibilityLabel="See every choice">
          <Feather name="more-horizontal" size={17} color={color.text} />
        </MotionPressable>
      ) : null}
      <View style={{ flex: 1 }} />
      {negative ? (
        <MotionPressable onPress={() => onChoose(negative)} disabled={busy} pressedScale={0.94} hitSlop={10}
          style={[styles.deny, busy && styles.dim]} accessibilityRole="button" {...spoken(negative)}>
          <Text style={styles.denyText}>{actionLabel(negative, true)}</Text>
        </MotionPressable>
      ) : null}
    </View>
  );
}

/** A choice is read out as it is shown ("Always allow npm"); the agent's
 *  own words, which say exactly what it covers, follow as the hint. */
function spoken(option: QuestionOption) {
  const shown = actionLabel(option, true);
  return { accessibilityLabel: shown, accessibilityHint: shown === option.label ? undefined : option.label };
}

/** Sending, sent, failed, or no Mac to send to. */
function Status({ status, error, offline }: { status?: "sending" | SendStatus; error?: string; offline: boolean }) {
  const styles = useStyles(makeStyles);
  const { color } = useTheme();
  const failed = status === "failed";
  const text = failed
    ? `Couldn't send the answer${error ? `: ${error}` : "."} Try again, or answer in the conversation.`
    : status === "sending"
      ? "Sending…"
      : status === "delivered"
        ? "Sent. Waiting for the agent to continue…"
        : offline
          ? "Reconnect to your Mac to answer."
          : "";
  if (!text) return null;
  return (
    <View style={styles.status} accessibilityRole={failed ? "alert" : "text"} accessibilityLiveRegion="polite">
      {status === "sending" ? <ActivityIndicator size="small" color={color.quiet} /> : null}
      <Text style={[styles.statusText, failed && { color: color.errorText }]}>{text}</Text>
    </View>
  );
}

const makeStyles = (c: Palette) =>
  StyleSheet.create({
    body: { gap: 12 },
    ask: { ...font.sansBold, fontSize: scaled(15.5), lineHeight: scaled(20), letterSpacing: -0.2, color: c.text },
    well: {
      backgroundColor: c.well,
      borderWidth: 1,
      borderColor: c.wellEdge,
      borderRadius: 12,
      paddingHorizontal: 12,
      paddingVertical: 10,
      gap: 4,
    },
    wellText: { ...font.mono, fontSize: scaled(12.5), lineHeight: scaled(18), color: c.wellText },
    prompt: { color: c.wellPrompt },
    about: { ...font.sans, fontSize: scaled(12.5), lineHeight: scaled(17), color: c.quiet },
    notice: { ...font.sans, fontSize: scaled(13), lineHeight: scaled(18), color: c.quiet },
    actions: { flexDirection: "row", alignItems: "center", gap: 8, marginTop: 2 },
    pill: { height: 36, borderRadius: 18, paddingHorizontal: 18, justifyContent: "center", alignItems: "center" },
    pillPrimary: { backgroundColor: c.primary, paddingHorizontal: 22 },
    pillPrimaryText: { ...font.sansBold, fontSize: scaled(14), color: c.onPrimary },
    pillOutline: { borderWidth: 1, borderColor: c.outline, paddingHorizontal: 16 },
    pillOutlineText: { ...font.sansMedium, fontSize: scaled(14), color: c.text },
    shrink: { flexShrink: 1 },
    openPill: { alignSelf: "flex-start" },
    moreButton: { width: 36, height: 36, borderRadius: 18, borderWidth: 1, borderColor: c.outline, alignItems: "center", justifyContent: "center" },
    deny: { paddingHorizontal: 6, height: 36, justifyContent: "center" },
    denyText: { ...font.sansMedium, fontSize: scaled(14), color: c.quiet },
    options: { gap: 6 },
    option: {
      minHeight: 42,
      borderRadius: 13,
      paddingHorizontal: 12,
      paddingVertical: 8,
      flexDirection: "row",
      alignItems: "center",
      gap: 12,
    },
    optionOff: { borderWidth: 1, borderColor: c.cardEdge },
    optionOn: { backgroundColor: c.primary },
    number: { width: 24, height: 24, borderRadius: 7, backgroundColor: c.tile, alignItems: "center", justifyContent: "center" },
    numberOn: { backgroundColor: c.onPrimary },
    numberText: { ...font.sansBold, fontSize: scaled(12), color: c.quiet },
    numberTextOn: { color: c.primary },
    optionBody: { flex: 1, gap: 1 },
    optionLabel: { ...font.sansMedium, fontSize: scaled(14), color: c.text },
    optionLabelOn: { ...font.sansBold, color: c.onPrimary },
    optionCode: { ...font.mono, fontSize: scaled(13.5) },
    optionDetail: { ...font.sans, fontSize: scaled(12), color: c.quiet },
    optionDetailOn: { color: c.onPrimary, opacity: 0.7 },
    customInput: { ...font.sans, flex: 1, fontSize: scaled(14), color: c.text, paddingVertical: 0 },
    send: { width: 26, height: 26, borderRadius: 13, backgroundColor: c.primary, alignItems: "center", justifyContent: "center" },
    submit: { alignSelf: "flex-start", marginTop: 6 },
    dim: { opacity: 0.45 },
    status: { flexDirection: "row", alignItems: "center", gap: 8 },
    statusText: { ...font.sans, fontSize: scaled(12.5), color: c.quiet, flexShrink: 1 },
  });
