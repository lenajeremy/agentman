import Feather from "@expo/vector-icons/Feather";
import * as Haptics from "expo-haptics";
import { Fragment, useEffect, useMemo, useRef, useState } from "react";
import {
  ActivityIndicator,
  Platform,
  StyleSheet,
  Text,
  TextInput,
  View,
} from "react-native";

import { questionSnapshotIdentity } from "../lib/action-state";
import { useStyles, useTheme } from "../lib/appearance";
import { Question, QuestionAnswer, SendStatus } from "../lib/protocol";
import { MAX_NOTE_CHARS, noteAnswer, reviewAnswers, submitAnswer, tapAnswer } from "../lib/question-answer";
import { font, Palette, radius, size, space, scaled } from "../lib/theme";
import { MotionPressable } from "./MotionPressable";
import { edged, hardShadow, heading } from "./Brand";

const AFFIRMATIVE = /^(yes|allow|approve|proceed)/i;

function terminalOptionKeys(question: Question): string[] {
  const checked = question.options.filter((option) => option.checked).map((option) => option.key);
  if (checked.length > 0) return checked;
  if (question.options.some((option) => option.preview)) {
    const highlighted = question.options.find((option) => option.selected);
    if (highlighted) return [highlighted.key];
  }
  return [];
}

/**
 * A decision the agent is blocked on.
 *
 * This is the app's reason to exist. Everything else can wait until you are
 * back at your desk; a permission prompt cannot, because the agent stops dead
 * until it is answered. So this is the one component allowed to be loud.
 *
 * The detail — the actual command under review — is never truncated away.
 * Approving something you cannot read is worse than not approving at all, and
 * a phone makes that mistake easy.
 */
export function QuestionCard({
  question,
  onAnswer,
  compact,
  onOpen,
  disabled = false,
  submissionStatus,
  submissionError,
  customPlaceholder = "Write another answer…",
  onMove,
  onClose,
}: {
  question: Question;
  onAnswer: (answer: QuestionAnswer) => void;
  /** In a list row: the question with at most two quick answers. */
  compact?: boolean;
  /** Where a compact card sends someone who needs every choice. */
  onOpen?: () => void;
  /** The daemon is unreachable, so no answer can safely leave the device. */
  disabled?: boolean;
  /** Result of the answer command currently associated with this question. */
  submissionStatus?: "sending" | SendStatus;
  submissionError?: string;
  /** The typed answer's box, which in Agentman's chat is for Agentman. */
  customPlaceholder?: string;
  /** Go to another question of a form (from 1), without answering. */
  onMove?: (step: number) => Promise<void>;
  /** Close a question the agent asked, unanswered. */
  onClose?: () => Promise<void>;
}) {
  const styles = useStyles(makeStyles);
  const { color } = useTheme();
  const [selected, setSelected] = useState<string[]>(() => terminalOptionKeys(question));
  const [custom, setCustom] = useState("");
  // The option whose note is open in the one-tap layout, and what is in it.
  const [noteFor, setNoteFor] = useState<string | null>(null);
  const [note, setNote] = useState("");
  const identity = useMemo(() => questionSnapshotIdentity(question), [question]);
  const terminalSelection = useMemo(() => terminalOptionKeys(question), [identity]);
  // React state does not update until after an event handler returns. This
  // synchronous latch closes the tiny window in which a fast double-tap could
  // type the same terminal answer twice.
  const commitLock = useRef(false);
  // The question a move was asked for, or that it is being closed, until the
  // Mac shows another; the choices wait meanwhile.
  const [moving, setMoving] = useState<number | null>(null);
  const [closing, setClosing] = useState(false);
  const [formError, setFormError] = useState("");
  useEffect(() => {
    setSelected(terminalSelection);
    setCustom("");
    setNoteFor(null);
    setNote("");
    setMoving(null);
    setClosing(false);
    setFormError("");
    commitLock.current = false;
  }, [identity, terminalSelection]);
  useEffect(() => {
    if (submissionStatus !== "sending" && submissionStatus !== "delivered") {
      commitLock.current = false;
    }
  }, [submissionStatus]);

  const hasPreviews = question.options.some((option) => Boolean(option.preview));
  const advanced = Boolean(question.multiple || question.custom || hasPreviews);
  const pendingSubmit = submitAnswer(question, selected, custom, note);
  const canSubmit = pendingSubmit !== null;
  const submitting = submissionStatus === "sending";
  const submitted = submissionStatus === "delivered";
  const interactionDisabled = disabled || submitting || submitted || moving !== null || closing;
  const steps = question.steps ?? [];
  const isForm = steps.length > 1 && (question.step ?? 0) > 0 && onMove !== undefined;
  const lastStep = steps.length + (question.reviewStep ? 1 : 0);
  const currentStep = moving ?? question.step ?? 0;
  // Claude names its questions in a word or two; Antigravity by the whole
  // question, which would only say the heading again.
  const namesSteps = steps.length > 0 && steps.every((step) => step.title.length > 0 && step.title.length <= 24);
  const onReview = question.reviewStep === true && steps.length > 1 && question.step === steps.length + 1;
  const review = onReview && question.detail ? reviewAnswers(question.detail) : null;

  const move = (step: number) => {
    if (!onMove || disabled || moving !== null || closing || step === question.step) return;
    if (step < 1 || step > lastStep) return;
    setMoving(step);
    setFormError("");
    onMove(step)
      // The next session list shows where it went; if it never does, the
      // choices come back rather than staying greyed.
      .then(() => setTimeout(() => setMoving(null), 4000))
      .catch((reason: Error) => {
        setMoving(null);
        setFormError(reason.message.replace(/^(daemon|source): /, ""));
      });
  };

  const close = () => {
    if (!onClose || disabled || closing) return;
    setClosing(true);
    setFormError("");
    onClose()
      .then(() => setTimeout(() => setClosing(false), 4000))
      .catch((reason: Error) => {
        setClosing(false);
        setFormError(reason.message.replace(/^(daemon|source): /, ""));
      });
  };
  const activePreview = question.options.find(
    (option) => selected.includes(option.key) && option.preview,
  )?.preview;

  const commit = (answer: QuestionAnswer) => {
    if (interactionDisabled || commitLock.current) return;
    commitLock.current = true;
    if (Platform.OS !== "web") {
      void Haptics.impactAsync(Haptics.ImpactFeedbackStyle.Light).catch(() => {});
    }
    onAnswer(answer);
  };

  const choose = (key: string) => {
    if (interactionDisabled || commitLock.current) return;
    if (!advanced) {
      const option = question.options.find((candidate) => candidate.key === key);
      const answer = option ? tapAnswer(option) : { optionKey: key };
      if (!answer) {
        // An option that takes a note opens it rather than answering, and a
        // second tap puts it away. Every other option is still one tap.
        setNoteFor((current) => (current === key ? null : key));
        return;
      }
      setNoteFor(null);
      setSelected([key]);
      commit(answer);
      return;
    }
    if (Platform.OS !== "web") {
      void Haptics.selectionAsync().catch(() => {});
    }
    if (!question.multiple) {
      setSelected([key]);
      setCustom("");
      return;
    }
    setSelected((current) =>
      current.includes(key) ? current.filter((value) => value !== key) : [...current, key],
    );
  };

  // A list row has no room for a note, so its buttons stay single taps; the
  // session, one tap away, is where the note is.
  const chooseQuick = (key: string) => {
    if (interactionDisabled || commitLock.current) return;
    setSelected([key]);
    commit({ optionKey: key });
  };

  const sendNote = (key: string) => {
    setSelected([key]);
    commit(noteAnswer(key, note));
  };

  const submit = () => {
    if (pendingSubmit) commit(pendingSubmit);
  };

  // The first affirmative choice is the one most people are reaching for, so
  // it is the filled button. Only in single-tap questions: when choices are
  // being assembled, nothing should look pre-chosen.
  const primaryKey = advanced
    ? undefined
    : question.options.find((option) => AFFIRMATIVE.test(option.label))?.key ??
      question.options[0]?.key;

  if (compact) {
    // Answering from the list is for the common two-way prompt. Anything
    // with more to weigh opens the session, where every choice is laid out.
    const quick = !advanced && question.options.length > 0;
    const shown = question.options.length <= 2 ? question.options : question.options.slice(0, 1);
    const more = !quick || question.options.length > 2;
    return (
      <View style={styles.compact}>
        <Text style={styles.compactTitle}>{question.title || "Decision needed"}</Text>
        {question.detail ? (
          // Never truncated: approving a command you cannot fully read is worse
          // than not approving it, and a quick answer makes that easy.
          <View style={styles.detailBox}>
            <Text style={styles.detail} selectable>
              {question.detail}
            </Text>
          </View>
        ) : null}
        {question.notice ? <Text style={styles.compactPrompt}>{question.notice}</Text> : null}
        {question.prompt ? <Text style={styles.compactPrompt}>{question.prompt}</Text> : null}
        <View style={styles.quickRow}>
          {quick
            ? shown.map((option) => {
                const primary = option.key === primaryKey;
                return (
                  <MotionPressable
                    key={option.key}
                    onPress={() => chooseQuick(option.key)}
                    disabled={interactionDisabled}
                    style={[
                      styles.quick,
                      primary ? styles.quickPrimary : styles.quickSecondary,
                      interactionDisabled && styles.controlDisabled,
                    ]}
                    pressedScale={0.97}
                    accessibilityRole="button"
                    accessibilityLabel={option.label}
                    accessibilityState={{ disabled: interactionDisabled }}
                  >
                    <Text
                      style={[styles.quickLabel, primary && styles.quickLabelPrimary]}
                      numberOfLines={1}
                    >
                      {option.label}
                    </Text>
                  </MotionPressable>
                );
              })
            : null}
          {more ? (
            <MotionPressable
              onPress={onOpen}
              disabled={!onOpen}
              style={[styles.quick, styles.quickSecondary, quick ? styles.quickMore : null]}
              pressedScale={0.97}
              accessibilityRole="button"
              accessibilityLabel="See every choice"
            >
              {quick ? (
                <Feather name="more-horizontal" size={18} color={color.text} />
              ) : (
                <Text style={styles.quickLabel}>Choose an answer</Text>
              )}
            </MotionPressable>
          ) : null}
        </View>
        {submissionStatus || disabled ? (
          <AnswerStatus status={submissionStatus} error={submissionError} offline={disabled} />
        ) : null}
      </View>
    );
  }

  return (
    <View style={styles.full}>
      <View style={styles.eyebrowRow}>
        <View style={styles.pill}>
          <View style={styles.pillDot} />
          <Text style={styles.pillLabel}>Needs you</Text>
        </View>
        <View style={styles.formControls}>
          {isForm ? (
            <>
              <MotionPressable
                onPress={() => move(currentStep - 1)}
                disabled={disabled || currentStep <= 1 || moving !== null}
                style={[styles.formButton, (currentStep <= 1 || moving !== null) && styles.controlDisabled]}
                hitSlop={8}
                accessibilityRole="button"
                accessibilityLabel="Previous question"
              >
                <Feather name="chevron-left" size={18} color={color.muted} />
              </MotionPressable>
              <Text style={styles.formCount}>
                {currentStep > steps.length ? "Review" : `${currentStep} of ${steps.length}`}
              </Text>
              <MotionPressable
                onPress={() => move(currentStep + 1)}
                disabled={disabled || currentStep >= lastStep || moving !== null}
                style={[styles.formButton, (currentStep >= lastStep || moving !== null) && styles.controlDisabled]}
                hitSlop={8}
                accessibilityRole="button"
                accessibilityLabel={currentStep === steps.length ? "Review your answers" : "Next question"}
              >
                <Feather name="chevron-right" size={18} color={color.muted} />
              </MotionPressable>
            </>
          ) : null}
          {question.closable && onClose ? (
            <MotionPressable
              onPress={close}
              disabled={disabled || closing}
              style={[styles.formButton, closing && styles.controlDisabled]}
              hitSlop={8}
              accessibilityRole="button"
              accessibilityLabel="Close the question unanswered"
              accessibilityHint="The agent waits for your message instead"
            >
              <Feather name="x" size={18} color={color.muted} />
            </MotionPressable>
          ) : null}
        </View>
      </View>
      <Text style={styles.title}>{question.title || "Decision needed"}</Text>
      {isForm && namesSteps ? (
        <View style={styles.stepChips}>
          {steps.map((step, index) => {
            const current = currentStep === index + 1;
            return (
              <MotionPressable
                key={`${index}-${step.title}`}
                onPress={() => move(index + 1)}
                disabled={disabled || moving !== null}
                style={[styles.stepChip, current && styles.stepChipCurrent]}
                accessibilityRole="button"
                accessibilityLabel={step.answered ? `${step.title}, answered` : step.title}
                accessibilityState={{ selected: current }}
              >
                {step.answered ? <Feather name="check" size={12} color={color.ok} /> : null}
                <Text style={[styles.stepChipLabel, current && styles.stepChipLabelCurrent]} numberOfLines={1}>
                  {step.title}
                </Text>
              </MotionPressable>
            );
          })}
          {question.reviewStep ? (
            <MotionPressable
              onPress={() => move(steps.length + 1)}
              disabled={disabled || moving !== null}
              style={[styles.stepChip, currentStep === steps.length + 1 && styles.stepChipCurrent]}
              accessibilityRole="button"
              accessibilityLabel="Review your answers"
              accessibilityState={{ selected: currentStep === steps.length + 1 }}
            >
              <Text style={[styles.stepChipLabel, currentStep === steps.length + 1 && styles.stepChipLabelCurrent]}>
                Review
              </Text>
            </MotionPressable>
          ) : null}
        </View>
      ) : null}
      {formError ? <Text style={styles.formError}>{formError}</Text> : null}

      {review ? (
        // A form's review: the answers given, as rows to read.
        <View style={styles.reviewBox}>
          {review.answers.map((row, index) => (
            <View key={index} style={styles.reviewRow}>
              <Text style={styles.reviewQuestion}>{row.question}</Text>
              <Text style={styles.reviewAnswer}>{row.answer}</Text>
            </View>
          ))}
          {review.warning ? (
            <View style={styles.reviewWarning}>
              <Feather name="alert-triangle" size={13} color={color.needsYouText} />
              <Text style={styles.reviewWarningText}>{review.warning}</Text>
            </View>
          ) : null}
        </View>
      ) : question.detail ? (
        <View style={styles.detailBox}>
          <Text style={styles.detail} selectable>
            {question.detail}
          </Text>
        </View>
      ) : null}

      {question.notice ? <Text style={styles.prompt}>{question.notice}</Text> : null}
      {question.prompt ? <Text style={styles.prompt}>{question.prompt}</Text> : null}

      <View style={styles.options}>
        {question.options.map((option, index) => {
          // The CLI's own highlighted choice is its default. Marking it
          // helps, but nothing is preselected here — a tap is a decision.
          const isSelected = selected.includes(option.key);
          const primary = option.key === primaryKey;
          // One tap opens the note in the one-tap layout; in the full form it
          // opens under the chosen option, and Submit sends it.
          const tapOpensNote = !advanced && option.withText === true;
          const noteOpen =
            (tapOpensNote && noteFor === option.key) ||
            (advanced && !question.multiple && option.withText === true && isSelected);
          return (
            <Fragment key={option.key}>
              <MotionPressable
                onPress={() => choose(option.key)}
                disabled={interactionDisabled}
                style={[
                  styles.option,
                  primary && styles.optionPrimary,
                  advanced && isSelected && styles.optionSelected,
                  interactionDisabled && styles.controlDisabled,
                ]}
                pressedScale={0.985}
                accessibilityRole={question.multiple ? "checkbox" : "radio"}
                accessibilityLabel={
                  option.description ? `${option.label}. ${option.description}` : option.label
                }
                accessibilityHint={
                  tapOpensNote
                    ? "Opens a note to send with this choice. You can leave it empty."
                    : undefined
                }
                accessibilityState={
                  question.multiple
                    ? { checked: isSelected, disabled: interactionDisabled }
                    : {
                        selected: isSelected,
                        disabled: interactionDisabled,
                        ...(tapOpensNote ? { expanded: noteOpen } : {}),
                      }
                }
              >
                {/* Its place in the list, as the Mac shows it. The key is what
                    the answer sends: a menu number for a terminal agent, but
                    the whole label or an id for agents answered over an API,
                    which squeezed the label out of its own row. */}
                <View style={[styles.optionKeyWrap, primary && styles.optionKeyWrapPrimary]}>
                  <Text style={[styles.optionKey, primary && styles.optionKeyPrimary]}>
                    {index + 1}
                  </Text>
                </View>
                <View style={styles.optionCopy}>
                  <Text style={[styles.optionLabel, primary && styles.optionLabelPrimary]}>
                    {option.label}
                  </Text>
                  {option.description ? (
                    <Text
                      style={[styles.optionDescription, primary && styles.optionDescriptionPrimary]}
                    >
                      {option.description}
                    </Text>
                  ) : null}
                </View>
                {tapOpensNote ? (
                  <Feather
                    name={noteOpen ? "chevron-up" : "message-square"}
                    size={15}
                    color={primary ? color.onInverse : color.muted}
                    style={styles.noteIcon}
                  />
                ) : isSelected ? (
                  <View style={[styles.checkMark, primary && styles.checkMarkPrimary]}>
                    <Feather
                      name="check"
                      size={13}
                      color={primary ? color.inverse : color.onInverse}
                    />
                  </View>
                ) : null}
              </MotionPressable>
              {noteOpen ? (
                <NoteField
                  label={option.label}
                  value={note}
                  onChange={setNote}
                  onSend={tapOpensNote ? () => sendNote(option.key) : undefined}
                  sending={submitting}
                  disabled={interactionDisabled}
                />
              ) : null}
            </Fragment>
          );
        })}
        {question.custom ? (
          <TextInput
            selectionColor={color.needsYou}
            style={styles.customInput}
            value={custom}
            editable={!interactionDisabled}
            onChangeText={(value) => {
              setCustom(value);
              if (!question.multiple && value.trim()) setSelected([]);
            }}
            placeholder={customPlaceholder}
            placeholderTextColor={color.faint}
            multiline
            accessibilityLabel="Custom answer"
            accessibilityState={{ disabled: interactionDisabled }}
          />
        ) : null}
        {activePreview ? (
          <View style={styles.previewBox}>
            <Text style={styles.previewEyebrow}>Preview</Text>
            <Text style={styles.previewText} selectable>
              {activePreview}
            </Text>
          </View>
        ) : null}
        {advanced ? (
          <MotionPressable
            onPress={submit}
            disabled={!canSubmit || interactionDisabled}
            style={[
              styles.submit,
              (!canSubmit || interactionDisabled) && styles.submitDisabled,
            ]}
            accessibilityRole="button"
            accessibilityLabel="Submit answer"
            accessibilityState={{
              disabled: !canSubmit || interactionDisabled,
              busy: submitting,
            }}
          >
            {submitting ? (
              <ActivityIndicator color={color.onInverse} />
            ) : (
              <Text style={styles.submitLabel}>
                {submitted ? "Answer sent" : "Submit answer"}
              </Text>
            )}
          </MotionPressable>
        ) : null}
        {submissionStatus || disabled ? (
          <AnswerStatus
            status={submissionStatus}
            error={submissionError}
            offline={disabled}
          />
        ) : null}
      </View>
    </View>
  );
}

/**
 * A short note sent with one option: "No — use the staging database instead".
 *
 * Under the option it belongs to, in the custom answer's own fill, so it reads
 * as part of that choice rather than as a second question. Sending it empty
 * is the plain choice, so opening it never forces anyone to write.
 */
function NoteField({
  label,
  value,
  onChange,
  onSend,
  sending,
  disabled,
}: {
  label: string;
  value: string;
  onChange(text: string): void;
  /** Absent in the full form, where Submit sends the note. */
  onSend?: () => void;
  sending: boolean;
  disabled: boolean;
}) {
  const styles = useStyles(makeStyles);
  const { color } = useTheme();
  const hasNote = value.trim().length > 0;
  return (
    <View style={styles.note}>
      <TextInput
        selectionColor={color.needsYou}
        style={styles.noteInput}
        value={value}
        onChangeText={onChange}
        editable={!disabled}
        placeholder="Why, or what to do instead (optional)"
        placeholderTextColor={color.faint}
        // Wraps as it grows, but Return sends: the agent takes the note on
        // one line, and a line break would submit half of it.
        multiline
        submitBehavior="blurAndSubmit"
        returnKeyType={onSend ? "send" : "done"}
        onSubmitEditing={onSend}
        maxLength={MAX_NOTE_CHARS}
        autoFocus
        accessibilityLabel={`Note for ${label}, optional`}
        accessibilityState={{ disabled }}
      />
      {onSend ? (
        <View style={styles.noteActions}>
          <Text style={styles.noteHint} numberOfLines={2}>
            Leave blank to select this option without extra notes.
          </Text>
          <MotionPressable
            onPress={onSend}
            disabled={disabled}
            style={[styles.noteSend, disabled && styles.submitDisabled]}
            pressedScale={0.96}
            accessibilityRole="button"
            accessibilityLabel={hasNote ? `Send ${label} with your note` : `Send ${label}`}
            accessibilityState={{ disabled, busy: sending }}
          >
            {sending ? (
              <ActivityIndicator size="small" color={color.onInverse} />
            ) : (
              <Text style={styles.noteSendLabel}>Send</Text>
            )}
          </MotionPressable>
        </View>
      ) : null}
    </View>
  );
}

function AnswerStatus({
  status,
  error,
  offline,
}: {
  status?: "sending" | SendStatus;
  error?: string;
  offline: boolean;
}) {
  const styles = useStyles(makeStyles);
  const { color } = useTheme();
  const failed = status === "failed";
  const text = failed
    ? `Couldn’t submit the answer${error ? `: ${error}` : "."} Check the terminal, then choose an answer to retry.`
    : status === "sending"
      ? "Submitting answer…"
      : status === "delivered"
        ? "Answer sent. Waiting for the agent to continue…"
        : offline
          ? "Reconnect to your Mac to answer."
          : "";

  if (!text) return null;
  return (
    <View
      style={[styles.answerStatus, failed && styles.answerStatusFailed]}
      accessibilityRole={failed ? "alert" : "text"}
      accessibilityLiveRegion="polite"
    >
      {status === "sending" ? (
        <ActivityIndicator size="small" color={color.needsYouText} />
      ) : null}
      <Text style={[styles.answerStatusText, failed && styles.answerStatusTextFailed]}>
        {text}
      </Text>
    </View>
  );
}

const makeSiteStyles = (c: Palette) =>
  StyleSheet.create({

    reviewBox: { gap: space.sm, backgroundColor: c.fill, borderRadius: radius.md, paddingHorizontal: space.md, paddingVertical: 12 },
    reviewRow: { gap: 2 },
    reviewQuestion: { ...font.sans, fontSize: size.caption, lineHeight: scaled(18), color: c.muted },
    reviewAnswer: { ...font.sansMedium, fontSize: size.body, lineHeight: scaled(21), color: c.text },
    reviewWarning: { flexDirection: "row", alignItems: "center", gap: 6 },
    reviewWarningText: { flex: 1, ...font.sans, fontSize: size.caption, lineHeight: scaled(18), color: c.needsYouText },
    full: { gap: space.md },
    compact: { gap: space.sm },

    formControls: { flex: 1, flexDirection: "row", alignItems: "center", justifyContent: "flex-end", gap: 2 },
    formButton: { width: 32, height: 28, alignItems: "center", justifyContent: "center", borderRadius: radius.sm },
    formCount: { ...font.sans, fontSize: size.caption, color: c.muted, fontVariant: ["tabular-nums"] },
    stepChips: { flexDirection: "row", flexWrap: "wrap", gap: 6, marginTop: -space.xs },
    stepChip: {
      flexDirection: "row",
      alignItems: "center",
      gap: 4,
      height: 28,
      paddingHorizontal: 10,
      borderRadius: radius.pill,
      backgroundColor: c.fill,
    },
    stepChipCurrent: { backgroundColor: c.inverse },
    stepChipLabel: { ...font.sansMedium, fontSize: size.caption, color: c.muted },
    stepChipLabelCurrent: { color: c.onInverse },
    formError: { ...font.sans, fontSize: size.caption, lineHeight: scaled(18), color: c.errorText },

    eyebrowRow: { flexDirection: "row" },
    pill: {
      flexDirection: "row",
      alignItems: "center",
      gap: 6,
      height: 24,
      paddingHorizontal: 10,
      borderRadius: radius.pill,
      backgroundColor: c.needsYouWash,
    },
    pillDot: { width: 6, height: 6, borderRadius: 3, backgroundColor: c.needsYou },
    pillLabel: { ...font.sansBold, fontSize: size.label, color: c.needsYouText },

    title: { ...heading(c, size.heading), lineHeight: scaled(28) },
    compactTitle: heading(c, size.title),
    // Machine text, set in mono like every other command in the app.
    detail: {
      ...font.mono,
      fontSize: size.caption,
      color: c.text,
      lineHeight: scaled(19),
    },
    detailBox: {
      backgroundColor: c.fill,
      borderRadius: radius.md,
      paddingHorizontal: space.md,
      paddingVertical: 10,
    },
    prompt: {
      ...font.sans,
      fontSize: size.body,
      lineHeight: scaled(21),
      color: c.textSecondary,
    },
    compactPrompt: {
      ...font.sans,
      fontSize: size.caption,
      lineHeight: scaled(18),
      color: c.muted,
    },

    quickRow: { flexDirection: "row", gap: space.sm, marginTop: space.xs },
    quick: {
      flex: 1,
      minHeight: 44,
      paddingHorizontal: space.md,
      borderRadius: radius.pill,
      alignItems: "center",
      justifyContent: "center",
    },
    quickPrimary: { backgroundColor: c.inverse, ...hardShadow(c.inverseShadow) },
    quickSecondary: { backgroundColor: c.surface, ...edged(c, 2) },
    // Fixed square: flex-basis must be set too, or web keeps the 0% basis
    // from `flex: 1` above and collapses it.
    quickMore: { flexGrow: 0, flexShrink: 0, flexBasis: 44, width: 44, paddingHorizontal: 0 },
    quickLabel: { ...font.sansBold, fontSize: size.body, color: c.text },
    quickLabelPrimary: { color: c.onInverse },

    options: { gap: space.sm, marginTop: space.xs },
    // The number sits on the label's first line, not halfway down a long
    // description; a one-line option is as tall as before and stays even.
    option: {
      flexDirection: "row",
      alignItems: "flex-start",
      gap: space.md,
      minHeight: 54,
      paddingHorizontal: space.lg,
      paddingVertical: 15,
      borderRadius: radius.lg,
      backgroundColor: c.surface,
      ...edged(c, 3),
    },
    optionPrimary: { backgroundColor: c.inverse, borderColor: c.inverse, ...hardShadow(c.inverseShadow) },
    optionSelected: { backgroundColor: c.cream },
    controlDisabled: { opacity: 0.5 },
    optionKeyWrap: {
      minWidth: 24,
      height: 24,
      paddingHorizontal: space.xs,
      borderRadius: 7,
      alignItems: "center",
      justifyContent: "center",
      backgroundColor: c.fill,
    },
    // Neutral grey reads on the ink fill in both themes (dark ink in light,
    // light ink in dark).
    optionKeyWrapPrimary: { backgroundColor: "rgba(128,128,128,0.22)" },
    optionKey: {
      ...font.monoMedium,
      fontSize: size.label,
      color: c.muted,
    },
    optionKeyPrimary: { color: c.onInverse },
    // Centres the label's first line on the 24-point number beside it.
    optionCopy: { flex: 1, gap: space.xxs, paddingTop: 2 },
    optionLabel: { ...font.sansMedium, fontSize: size.body, color: c.text },
    optionLabelPrimary: { ...font.sansBold, color: c.onInverse },
    optionDescription: {
      ...font.sans,
      fontSize: size.caption,
      lineHeight: scaled(18),
      color: c.muted,
    },
    optionDescriptionPrimary: { color: c.onInverse, opacity: 0.72 },
    previewBox: {
      gap: space.sm,
      padding: space.md,
      borderRadius: radius.md,
      backgroundColor: c.fill,
    },
    previewEyebrow: {
      ...font.sansBold,
      fontSize: size.label,
      color: c.muted,
    },
    previewText: {
      ...font.mono,
      fontSize: size.caption,
      lineHeight: scaled(19),
      color: c.text,
    },
    checkMark: {
      width: 22,
      height: 22,
      marginTop: 1,
      borderRadius: 11,
      alignItems: "center",
      justifyContent: "center",
      backgroundColor: c.working,
    },
    checkMarkPrimary: { backgroundColor: c.onInverse },
    noteIcon: { marginTop: 4 },
    customInput: {
      minHeight: 54,
      borderRadius: radius.lg,
      backgroundColor: c.fill,
      color: c.text,
      ...font.sans,
      fontSize: size.body,
      paddingHorizontal: space.lg,
      paddingVertical: 14,
    },
    note: {
      gap: space.sm,
      padding: space.sm,
      borderRadius: radius.lg,
      backgroundColor: c.fill,
    },
    noteInput: {
      minHeight: 44,
      maxHeight: 120,
      borderRadius: radius.md,
      backgroundColor: c.surface,
      color: c.text,
      ...font.sans,
      fontSize: size.body,
      paddingHorizontal: space.md,
      paddingTop: space.sm + 2,
      paddingBottom: space.sm + 2,
      textAlignVertical: "top",
    },
    noteActions: {
      flexDirection: "row",
      alignItems: "center",
      gap: space.md,
      paddingLeft: space.xs,
    },
    noteHint: {
      flex: 1,
      ...font.sans,
      fontSize: size.label,
      lineHeight: scaled(16),
      color: c.muted,
    },
    noteSend: {
      minWidth: 76,
      minHeight: 40,
      paddingHorizontal: space.lg,
      borderRadius: radius.pill,
      alignItems: "center",
      justifyContent: "center",
      backgroundColor: c.inverse,
    },
    noteSendLabel: { ...font.sansBold, fontSize: size.body, color: c.onInverse },
    submit: {
      minHeight: 52,
      alignItems: "center",
      justifyContent: "center",
      borderRadius: 14,
      backgroundColor: c.inverse,
      ...hardShadow(c.inverseShadow),
      paddingHorizontal: space.lg,
    },
    submitDisabled: { opacity: 0.35 },
    submitLabel: {
      color: c.onInverse,
      ...font.sansBold,
      fontSize: size.body,
    },
    answerStatus: {
      minHeight: 40,
      flexDirection: "row",
      alignItems: "center",
      gap: space.sm,
      paddingHorizontal: space.md,
      paddingVertical: space.sm,
      borderRadius: radius.md,
      backgroundColor: c.fill,
    },
    answerStatusFailed: {
      backgroundColor: c.errorWash,
    },
    answerStatusText: {
      flex: 1,
      ...font.sans,
      fontSize: size.caption,
      lineHeight: scaled(18),
      color: c.muted,
    },
    answerStatusTextFailed: { color: c.errorText },
  });

const makeClassicStyles = (c: Palette) =>
  StyleSheet.create({

    reviewBox: { gap: space.sm, backgroundColor: c.fill, borderRadius: radius.md, paddingHorizontal: space.md, paddingVertical: 12 },
    reviewRow: { gap: 2 },
    reviewQuestion: { ...font.sans, fontSize: size.caption, lineHeight: scaled(18), color: c.muted },
    reviewAnswer: { ...font.sansMedium, fontSize: size.body, lineHeight: scaled(21), color: c.text },
    reviewWarning: { flexDirection: "row", alignItems: "center", gap: 6 },
    reviewWarningText: { flex: 1, ...font.sans, fontSize: size.caption, lineHeight: scaled(18), color: c.needsYouText },
    full: { gap: space.md },
    compact: { gap: space.sm },

    formControls: { flex: 1, flexDirection: "row", alignItems: "center", justifyContent: "flex-end", gap: 2 },
    formButton: { width: 32, height: 28, alignItems: "center", justifyContent: "center", borderRadius: radius.sm },
    formCount: { ...font.sans, fontSize: size.caption, color: c.muted, fontVariant: ["tabular-nums"] },
    stepChips: { flexDirection: "row", flexWrap: "wrap", gap: 6, marginTop: -space.xs },
    stepChip: {
      flexDirection: "row",
      alignItems: "center",
      gap: 4,
      height: 28,
      paddingHorizontal: 10,
      borderRadius: radius.pill,
      backgroundColor: c.fill,
    },
    stepChipCurrent: { backgroundColor: c.inverse },
    stepChipLabel: { ...font.sansMedium, fontSize: size.caption, color: c.muted },
    stepChipLabelCurrent: { color: c.onInverse },
    formError: { ...font.sans, fontSize: size.caption, lineHeight: scaled(18), color: c.errorText },

    eyebrowRow: { flexDirection: "row" },
    pill: {
      flexDirection: "row",
      alignItems: "center",
      gap: 6,
      height: 24,
      paddingHorizontal: 10,
      borderRadius: radius.pill,
      backgroundColor: c.needsYouWash,
    },
    pillDot: { width: 6, height: 6, borderRadius: 3, backgroundColor: c.needsYou },
    pillLabel: { ...font.sansBold, fontSize: size.label, color: c.needsYouText },

    title: {
      ...font.sansBold,
      fontSize: size.heading,
      lineHeight: scaled(27),
      letterSpacing: -0.5,
      color: c.text,
    },
    compactTitle: {
      ...font.sansBold,
      fontSize: size.title,
      letterSpacing: -0.3,
      color: c.text,
    },
    // Machine text, set in mono like every other command in the app.
    detail: {
      ...font.mono,
      fontSize: size.caption,
      color: c.text,
      lineHeight: scaled(19),
    },
    detailBox: {
      backgroundColor: c.fill,
      borderRadius: radius.md,
      paddingHorizontal: space.md,
      paddingVertical: 10,
    },
    prompt: {
      ...font.sans,
      fontSize: size.body,
      lineHeight: scaled(21),
      color: c.textSecondary,
    },
    compactPrompt: {
      ...font.sans,
      fontSize: size.caption,
      lineHeight: scaled(18),
      color: c.muted,
    },

    quickRow: { flexDirection: "row", gap: space.sm, marginTop: space.xs },
    quick: {
      flex: 1,
      minHeight: 44,
      paddingHorizontal: space.md,
      borderRadius: radius.pill,
      alignItems: "center",
      justifyContent: "center",
    },
    quickPrimary: { backgroundColor: c.inverse },
    quickSecondary: { backgroundColor: c.surface, borderWidth: 1, borderColor: c.fillStrong },
    // Fixed square: flex-basis must be set too, or web keeps the 0% basis
    // from `flex: 1` above and collapses it.
    quickMore: { flexGrow: 0, flexShrink: 0, flexBasis: 44, width: 44, paddingHorizontal: 0 },
    quickLabel: { ...font.sansBold, fontSize: size.body, color: c.text },
    quickLabelPrimary: { color: c.onInverse },

    options: { gap: space.sm, marginTop: space.xs },
    // The number sits on the label's first line, not halfway down a long
    // description; a one-line option is as tall as before and stays even.
    option: {
      flexDirection: "row",
      alignItems: "flex-start",
      gap: space.md,
      minHeight: 54,
      paddingHorizontal: space.lg,
      paddingVertical: 15,
      borderRadius: radius.lg,
      backgroundColor: c.surface,
      borderWidth: 1,
      borderColor: c.fillStrong,
    },
    optionPrimary: { backgroundColor: c.inverse, borderColor: c.inverse },
    optionSelected: { backgroundColor: c.workingWash, borderColor: c.working },
    controlDisabled: { opacity: 0.5 },
    optionKeyWrap: {
      minWidth: 24,
      height: 24,
      paddingHorizontal: space.xs,
      borderRadius: 7,
      alignItems: "center",
      justifyContent: "center",
      backgroundColor: c.fill,
    },
    // Neutral grey reads on the ink fill in both themes (dark ink in light,
    // light ink in dark).
    optionKeyWrapPrimary: { backgroundColor: "rgba(128,128,128,0.22)" },
    optionKey: {
      ...font.monoMedium,
      fontSize: size.label,
      color: c.muted,
    },
    optionKeyPrimary: { color: c.onInverse },
    // Centres the label's first line on the 24-point number beside it.
    optionCopy: { flex: 1, gap: space.xxs, paddingTop: 2 },
    optionLabel: { ...font.sansMedium, fontSize: size.body, color: c.text },
    optionLabelPrimary: { ...font.sansBold, color: c.onInverse },
    optionDescription: {
      ...font.sans,
      fontSize: size.caption,
      lineHeight: scaled(18),
      color: c.muted,
    },
    optionDescriptionPrimary: { color: c.onInverse, opacity: 0.72 },
    previewBox: {
      gap: space.sm,
      padding: space.md,
      borderRadius: radius.md,
      backgroundColor: c.fill,
    },
    previewEyebrow: {
      ...font.sansBold,
      fontSize: size.label,
      color: c.muted,
    },
    previewText: {
      ...font.mono,
      fontSize: size.caption,
      lineHeight: scaled(19),
      color: c.text,
    },
    checkMark: {
      width: 22,
      height: 22,
      marginTop: 1,
      borderRadius: 11,
      alignItems: "center",
      justifyContent: "center",
      backgroundColor: c.working,
    },
    checkMarkPrimary: { backgroundColor: c.onInverse },
    noteIcon: { marginTop: 4 },
    customInput: {
      minHeight: 54,
      borderRadius: radius.lg,
      backgroundColor: c.fill,
      color: c.text,
      ...font.sans,
      fontSize: size.body,
      paddingHorizontal: space.lg,
      paddingVertical: 14,
    },
    note: {
      gap: space.sm,
      padding: space.sm,
      borderRadius: radius.lg,
      backgroundColor: c.fill,
    },
    noteInput: {
      minHeight: 44,
      maxHeight: 120,
      borderRadius: radius.md,
      backgroundColor: c.surface,
      color: c.text,
      ...font.sans,
      fontSize: size.body,
      paddingHorizontal: space.md,
      paddingTop: space.sm + 2,
      paddingBottom: space.sm + 2,
      textAlignVertical: "top",
    },
    noteActions: {
      flexDirection: "row",
      alignItems: "center",
      gap: space.md,
      paddingLeft: space.xs,
    },
    noteHint: {
      flex: 1,
      ...font.sans,
      fontSize: size.label,
      lineHeight: scaled(16),
      color: c.muted,
    },
    noteSend: {
      minWidth: 76,
      minHeight: 40,
      paddingHorizontal: space.lg,
      borderRadius: radius.pill,
      alignItems: "center",
      justifyContent: "center",
      backgroundColor: c.inverse,
    },
    noteSendLabel: { ...font.sansBold, fontSize: size.body, color: c.onInverse },
    submit: {
      minHeight: 52,
      alignItems: "center",
      justifyContent: "center",
      borderRadius: radius.pill,
      backgroundColor: c.inverse,
      paddingHorizontal: space.lg,
    },
    submitDisabled: { opacity: 0.35 },
    submitLabel: {
      color: c.onInverse,
      ...font.sansBold,
      fontSize: size.body,
    },
    answerStatus: {
      minHeight: 40,
      flexDirection: "row",
      alignItems: "center",
      gap: space.sm,
      paddingHorizontal: space.md,
      paddingVertical: space.sm,
      borderRadius: radius.md,
      backgroundColor: c.fill,
    },
    answerStatusFailed: {
      backgroundColor: c.errorWash,
    },
    answerStatusText: {
      flex: 1,
      ...font.sans,
      fontSize: size.caption,
      lineHeight: scaled(18),
      color: c.muted,
    },
    answerStatusTextFailed: { color: c.errorText },
  });

// Today's styles for the Classic theme, the website's look's above them
// (see lib/theme: a palette's look). Keys only the new look has keep its
// values, for what only the new look shows.
type Styles = ReturnType<typeof makeSiteStyles> & ReturnType<typeof makeClassicStyles>;
const makeStyles = (c: Palette): Styles =>
  (c.look === "site" ? makeSiteStyles(c) : { ...makeSiteStyles(c), ...makeClassicStyles(c) }) as Styles;

