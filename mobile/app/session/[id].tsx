import { useFleet } from "../../lib/fleet";
import * as Clipboard from "expo-clipboard";
import * as Haptics from "expo-haptics";
import Feather from "@expo/vector-icons/Feather";
import { Redirect, useFocusEffect, useLocalSearchParams, useRouter } from "expo-router";
import { type ComponentRef, useCallback, useEffect, useMemo, useRef, useState } from "react";
import {
  ActivityIndicator,
  Alert,
  FlatList,
  Keyboard,
  KeyboardAvoidingView,
  Platform,
  Pressable,
  ScrollView,
  Share,
  StyleSheet,
  Text,
  TextInput,
  useWindowDimensions,
  View,
} from "react-native";
import Animated, { Easing, FadeOut, withTiming } from "react-native-reanimated";
import { useSafeAreaInsets } from "react-native-safe-area-context";

import { AgentIcon } from "../../components/AgentIcon";
import { Appear } from "../../components/Appear";
import { addPastedImagesListener, pasteTakesImages } from "../../modules/image-paste";
import { MessageMenu, type MessageMenuItem } from "../../components/MessageMenu";
import { Toast } from "../../components/Toast";
import { ContentColumn } from "../../components/ContentColumn";
import { Markdown } from "../../components/Markdown";
import { FindContext, Marked } from "../../components/FindMarks";
import { markWords, searchable } from "../../lib/search";
import type { PullRequest, SearchHit } from "../../lib/protocol";
import { HandoffRow } from "../../components/HandoffRow";
import { NoticeRow } from "../../components/NoticeRow";
import { TurnNotice } from "../../components/TurnNotice";
import { liveLimitNotice } from "../../lib/out-of-usage";
import { SentImages } from "../../components/SentImages";
import { SentFileChips } from "../../components/SentFileChips";
import { ToolGroup } from "../../components/ToolGroup";
import { KEEP_READING, ScrollToLatest, SCROLL_AWAY } from "../../components/ScrollToLatest";
import { groupTools, latestTurn, turnSeconds } from "../../lib/toolgroups";
import { readImage } from "../../lib/imagepath";
import { sentMessageParts, splitSentMessage } from "../../lib/sentimages";
import { splitSentContext } from "../../lib/sent-context";
import { SentContextChips } from "../../components/SentContextChips";
import { MotionPressable } from "../../components/MotionPressable";
import { FolderInitials, FolderPicture, useFolderIcon } from "../../components/FolderBadge";
import { Loader } from "../../components/Loader";
import { Pulse } from "../../components/Pulse";
import { QuestionCard } from "../../components/QuestionCard";
import { QuestionSheet } from "../../components/QuestionSheet";
import { WorkedLine, WorkingFor } from "../../components/WorkedLine";
import { ToolRow } from "../../components/ToolRow";
import { AttachmentStrip } from "../../components/AttachmentStrip";
import { Popover, type PopoverItem } from "../../components/Popover";
import { VoiceButton } from "../../components/VoiceButton";
import { SlashMenu } from "../../components/SlashMenu";
import { FileMenu, PRMenu } from "../../components/FileMenu";
import { OutputViewer } from "../../components/OutputViewer";
import { type Frame } from "../../lib/message-menu";
import { artifactsButtonLabel } from "../../lib/artifacts";
import { simulatorOpensSessionMenu } from "../../lib/simulator";
import { canEnd, endNote, shouldResume } from "../../lib/resume";
import { folderName, modeLabel, modelLabel, modeWord, showsInFeed, statusChip } from "../../lib/session-view";
import {
  defaultScopeWarning,
  switchChoices,
  switchFailure,
  type SwitchKind,
} from "../../lib/switching";
import { chooseImageSource } from "../../lib/image-source-sheet";
import { draftNamespace } from "../../lib/draft-policy";
import { forkError, sideChatError, switchAgentError, switchTargets, type LaunchKind } from "../../lib/agents";
import { clearDraft, loadDraft, saveDraft } from "../../lib/drafts";
import { useAttachments } from "../../lib/use-attachments";
import { Message, isHiddenFromLists, isSideChat, type AgentChoice, type Question, type SlashCommand } from "../../lib/protocol";
import {
  commandSend,
  listCommands,
  matchCommands,
  menuQuery as commandMenu,
  pickedCommand,
  runPanel,
  sideCommands,
  sideQuestion,
  takesCommands,
} from "../../lib/commands";
import { findFiles, mentionAt, withMention } from "../../lib/mentions";
import { expandPRMentions, findPRs, prMentionAt, withPRMention } from "../../lib/pr-mentions";
import { withFiles } from "../../lib/files";
import { sessionNeedsAnswer } from "../../lib/question-alerts";
import { Handoff, handoffError, handoffItem } from "../../lib/handoff";
import { useStyles, useTheme } from "../../lib/appearance";
import { PendingSend, useStore } from "../../lib/store";
import { isArchived, projectFolder, projectTitle, when } from "../../lib/today";
import { AskBody } from "../../components/home/AskBody";
import { askHeadline } from "../../lib/ask-words";
import { takeComposeRequest, type PendingQuote } from "../../lib/compose";
import {
  composeQuotedMessage,
  formatLocationPill,
  parseQuotedMessage,
} from "../../lib/review-guide";
import { GlassButton } from "../../components/home/Glass";
import type { ChangeTotals } from "../../components/home/changeTotals";
import { useGitState } from "../../components/home/gitState";
import { TopFade } from "../../components/home/TopFade";
import { markSeen } from "../../lib/seen";
import { addSpoken } from "../../lib/voice";
import { edged, eyebrow, heading } from "../../components/Brand";
import {
  ago,
  agentLabel,
  font,
  layout,
  Palette,
  radius,
  shortPath,
  size,
  space,
  stateStyle,
  scaled,
} from "../../lib/theme";

type Row =
  | { kind: "message"; message: Message }
  | { kind: "tools"; key: string; calls: Message[]; said: string; pictures?: boolean }
  | { kind: "worked"; key: string; seconds: number }
  | { kind: "pending"; pending: PendingSend }
  // A message the agent is holding until its current step ends, sent from
  // the phone or typed at the Mac.
  | { kind: "queued"; key: string; text: string };

/**
 * Where the popover hangs from: the header's own height, so the menu opens
 * directly under the control that summoned it. space.sm above the row, a 36pt
 * control, space.md below, and a few points of air.
 */
const HEADER_HEIGHT = space.sm + 36 + space.md + 4;

/** Points of scroll within which the foot of the thread, and the Working
 *  line under the last message, are still on screen. */
const AT_LATEST = 40;
/** How a Working label comes and goes: a short fade with a small drift. */
const STATE_IN = () => {
  "worklet";
  const timing = { duration: 220, easing: Easing.out(Easing.cubic) };
  return {
    initialValues: { opacity: 0, transform: [{ translateX: 6 }] },
    animations: { opacity: withTiming(1, timing), transform: [{ translateX: withTiming(0, timing) }] },
  };
};
const STATE_OUT = FadeOut.duration(160);

/** The find bar, while it is open: the words, what the Mac found for them
 *  in the whole conversation, oldest first, and which match is shown. */
interface Finding {
  query: string;
  searched: string | null;
  matches: SearchHit[];
  index: number | null;
  problem?: string;
}

export default function SessionRoute() {
  const { device } = useLocalSearchParams<{ device?: string }>();
  const { active, hosts, select } = useFleet();
  const paired = !!device && hosts.some(host => host.id === device);
  useFocusEffect(useCallback(() => {
    if (device && paired && device !== active) select(device);
  }, [device, paired, active, select]));
  if (device && !paired) return <Redirect href="/" />;
  if (device && device !== active) return null;
  return <SessionScreen key={active} />;
}

function SessionScreen() {
  // A search opens the conversation at a message, with its words found.
  const { id, message: foundMessage, find } = useLocalSearchParams<{ id: string; message?: string; find?: string }>();
  const sessionId = decodeURIComponent(String(id));
  const { active } = useFleet();
  const store = useStore();
  const router = useRouter();
  const insets = useSafeAreaInsets();
  const styles = useStyles(makeStyles);
  const { color } = useTheme();
  const { height: viewportHeight } = useWindowDimensions();
  const listRef = useRef<FlatList<Row>>(null);
  const [scrolledAway, setScrolledAway] = useState(false);
  /** The foot of the thread is on screen, its Working line with it. */
  const [atLatest, setAtLatest] = useState(true);
  const [draft, setDraft] = useState("");
  const images = useAttachments(store.credentials, store.sealed);
  // The confirmation for a copy made from a message's menu. Held here rather
  // than in the row so it survives the row re-rendering, and so there is only
  // ever one on screen.
  const [toast, setToast] = useState<string | null>(null);
  // The "/" menu: the agent's commands, asked for when "/" is first typed,
  // and a panel command's answer while it is being read and once it is.
  const [commands, setCommands] = useState<SlashCommand[]>([]);
  const [commandsLoading, setCommandsLoading] = useState(false);
  const [commandsError, setCommandsError] = useState("");
  // The command just picked from the "/" menu, while the box holds only it:
  // the menu closes, and the send button is a tap away.
  const [pickedFromMenu, setPickedFromMenu] = useState<string | null>(null);
  const commandsAsked = useRef<{ sessionId: string; at: number } | null>(null);
  const [panelBusy, setPanelBusy] = useState(false);
  const [panelView, setPanelView] = useState<{ name: string; output: string } | null>(null);
  // `@` and a file's name: where the caret is, the files that match, and
  // where to put the caret once one is picked.
  const [caret, setCaret] = useState(0);
  const [mentionFiles, setMentionFiles] = useState<string[]>([]);
  const [mentionLoading, setMentionLoading] = useState(false);
  // `#` mentions: the pull requests that match, and those picked, by number,
  // to send each as its title and a reference.
  const [mentionPRs, setMentionPRs] = useState<PullRequest[]>([]);
  const pickedPRs = useRef(new Map<number, PullRequest>());
  const [pickedSelection, setPickedSelection] = useState<{ start: number; end: number } | undefined>();
  const showCopied = useCallback(() => setToast("Copied"), []);
  const hideToast = useCallback(() => setToast(null), []);
  const [sendingImages, setSendingImages] = useState(false);
  const [draftReady, setDraftReady] = useState(false);
  const [submittedClientId, setSubmittedClientId] = useState<string | null>(
    null,
  );
  const [inputFocused, setInputFocused] = useState(false);
  const [pendingQuote, setPendingQuote] = useState<PendingQuote | null>(null);
  const inputRef = useRef<ComponentRef<typeof TextInput>>(null);
  // Carrying the thread on with another agent, as on the Mac: picked from
  // the menu, and done with the next message, which goes to that agent with
  // the conversation so far. The thread is that agent's session after.
  const [switchTo, setSwitchTo] = useState<LaunchKind | null>(null);
  const [agentMenu, setAgentMenu] = useState(false);
  // Or a side chat: the next message is asked beside the thread, by a new
  // agent that knows it, and nothing is added to the thread.
  const [sideNext, setSideNext] = useState(false);
  const [sideMenu, setSideMenu] = useState(false);
  // A copy of the thread to try another way, the original left as it is.
  const [forking, setForking] = useState(false);
  const [handingOver, setHandingOver] = useState(false);
  const [handoverError, setHandoverError] = useState("");
  useEffect(() => {
    setSwitchTo(null);
    setAgentMenu(false);
    setSideNext(false);
    setSideMenu(false);
    setHandoverError("");
    pickedPRs.current.clear();
  }, [sessionId]);
  // On screen while focused, so Agentman doesn't tell you about the agent
  // you're looking at.
  const { setViewing } = store;
  useFocusEffect(useCallback(() => {
    setViewing([sessionId]);
    return () => setViewing([]);
  }, [sessionId, setViewing]));
  // Back from Review's "Ask for changes" or "Quote in chat": ready to write in.
  useFocusEffect(useCallback(() => {
    const req = takeComposeRequest(sessionId);
    if (!req) return;
    if (req.quote) setPendingQuote(req.quote);
    if (req.prefill) {
      setDraft((prev) => (prev.trim() ? prev : req.prefill ?? ""));
    }
    const timer = setTimeout(() => inputRef.current?.focus(), 350);
    return () => clearTimeout(timer);
  }, [sessionId]));
  // The text box, measured when the model menu opens so the menu sits on it.
  const fieldRef = useRef<ComponentRef<typeof View>>(null);
  const [modelMenuBottom, setModelMenuBottom] = useState<number | null>(null);
  // Paste in the text box takes an image only while it is focused: a paste
  // goes to whichever box has focus, and this one is where images belong.
  const { addPasted } = images;
  useEffect(() => {
    if (!inputFocused) return;
    const subscription = addPastedImagesListener((pasted) => void addPasted(pasted));
    return () => subscription?.remove();
  }, [inputFocused, addPasted]);
  const [keyboardVisible, setKeyboardVisible] = useState(
    () => Platform.OS !== "web" && Keyboard.isVisible(),
  );
  // Restored before the user can type, so an in-progress instruction survives
  // leaving the screen, backgrounding the app, or a reconnect.
  const draftRef = useRef("");
  const draftReadyRef = useRef(false);
  const draftWriteTimer = useRef<ReturnType<typeof setTimeout> | null>(null);
  // Rows present on first render are the backlog and must not animate in;
  // otherwise opening a session is a cascade of fades.
  const settled = useRef<Set<string> | null>(null);
  const [finding, setFinding] = useState<Finding | null>(
    find ? { query: find, searched: null, matches: [], index: null } : null,
  );
  /** A message to scroll to once it has been read back to. */
  const [target, setTarget] = useState<string | null>(foundMessage ?? null);

  const session = store.findSession(sessionId);
  // What it did is seen while it's open: Today stops offering it to review.
  const seenAt = session?.lastActivityAt;
  useFocusEffect(useCallback(() => {
    if (session && active) markSeen(active, session, store);
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [active, session?.id, seenAt, Boolean(store.prefs)]));
  // A conversation cleared (/clear) or switched away from (/resume) in its
  // terminal goes on as another, and one moved to another agent goes on as
  // that agent's session: the thread follows it there.
  const successor =
    session?.supersededBy ?? store.sessions.find((candidate) => candidate.previous === sessionId)?.id;
  useEffect(() => {
    if (successor) {
      router.replace({ pathname: "/session/[id]", params: { id: successor, ...(active ? { device: active } : {}) } });
    }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [successor]);
  const messages = store.messages[sessionId] ?? [];
  // The limit notice still in force; one from a limit that has passed reads
  // as a quiet line instead of a red card.
  const liveLimit = liveLimitNotice(messages, session?.limit);
  const paging = store.pageState[sessionId];
  const answerAction = store.actions.find(
    (action) => action.sessionId === sessionId && action.kind === "answer",
  );
  const interruptAction = store.actions.find(
    (action) => action.sessionId === sessionId && action.kind === "interrupt",
  );
  const effectiveState =
    session && sessionNeedsAnswer(session) ? "waiting_input" : session?.state;
  const draftScope = useMemo(
    () => (store.credentials ? draftNamespace(store.credentials) : null),
    [store.credentials],
  );

  // Subscribe on focus, unsubscribe on blur. This is what keeps the whole
  // zero-storage design affordable: the daemon only tails the one transcript
  // someone is actually looking at.
  useEffect(() => {
    store.openSession(sessionId);
    return () => store.closeSession(sessionId);
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [sessionId, session?.id]);

  useEffect(() => {
    setDraftReady(false);
    draftReadyRef.current = false;
    setDraft("");
    draftRef.current = "";
    if (!draftScope) return;
    let active = true;
    void loadDraft(draftScope, sessionId).then((saved) => {
      if (!active) return;
      // Do not clobber anything typed while the read was in flight.
      setDraft((current) => {
        const restored = current === "" ? saved : current;
        draftRef.current = restored;
        return restored;
      });
      draftReadyRef.current = true;
      setDraftReady(true);
    });
    return () => {
      active = false;
    };
  }, [draftScope, sessionId]);

  useEffect(() => {
    draftRef.current = draft;
    draftReadyRef.current = draftReady;
    // Skip writes until restore lands, or the initial empty state would erase
    // the saved value. Coalesce phone keystrokes instead of hitting storage on
    // every character.
    if (!draftReady || !draftScope) return;
    if (draftWriteTimer.current) clearTimeout(draftWriteTimer.current);
    draftWriteTimer.current = setTimeout(() => {
      draftWriteTimer.current = null;
      void saveDraft(draftScope, sessionId, draftRef.current);
    }, 350);
  }, [draft, draftReady, draftScope, sessionId]);

  useEffect(
    () => () => {
      // Navigation can happen inside the debounce window; flush the final value
      // so leaving quickly never loses the last few characters.
      if (draftWriteTimer.current) clearTimeout(draftWriteTimer.current);
      draftWriteTimer.current = null;
      if (draftReadyRef.current && draftScope) {
        void saveDraft(draftScope, sessionId, draftRef.current);
      }
    },
    [draftScope, sessionId],
  );

  useEffect(() => {
    if (settled.current === null && messages.length > 0) {
      settled.current = new Set(messages.map((m) => m.id));
    }
  }, [messages]);

  // The question sheet's scroll view. A note opened on a "No, and say why"
  // option brings the keyboard up, and the sheet moves above it — but its
  // content stayed where it was, which left the box being typed into below
  // the visible part of the sheet. Scrolling to the end shows it: the note
  // sits under the last option.
  const sheetScroll = useRef<ComponentRef<typeof ScrollView>>(null);
  // How tall the docked question sheet is: the gap the conversation keeps.
  const [questionDock, setQuestionDock] = useState(0);
  // The docked question put away (its ×) to read the conversation: a bar
  // that brings it back stays. A new question docks in full again.
  const [askAway, setAskAway] = useState(false);
  const askKey = session?.question ? (session.question.id ?? session.question.prompt) : "";
  useEffect(() => setAskAway(false), [askKey]);
  useEffect(() => {
    if (Platform.OS === "web") return;
    const shown = Keyboard.addListener("keyboardDidShow", () => {
      sheetScroll.current?.scrollToEnd({ animated: true });
    });
    return () => shown.remove();
  }, []);

  useEffect(() => {
    if (Platform.OS === "web") return;
    const show = Keyboard.addListener(
      Platform.OS === "ios" ? "keyboardWillShow" : "keyboardDidShow",
      () => setKeyboardVisible(true),
    );
    const hide = Keyboard.addListener(
      Platform.OS === "ios" ? "keyboardWillHide" : "keyboardDidHide",
      () => setKeyboardVisible(false),
    );
    return () => {
      show.remove();
      hide.remove();
    };
  }, []);

  const queued = session?.queued;
  const queuedRows = session?.queuedMessageIds;
  const rows = useMemo<Row[]>(() => {
    const sent = store.pending
      .filter((p) => p.sessionId === sessionId)
      .map((pending) => ({ kind: "pending" as const, pending }));
    const waiting = (queued ?? []).map((text, index) => ({
      kind: "queued" as const,
      key: `queued:${index}:${text}`,
      text,
    }));
    // An agent that saves a message before reading it (OpenCode) has it in
    // the feed already; it is drawn below as waiting instead, until read.
    const waitingIds = new Set(queuedRows ?? []);
    const chronological: Row[] = [
      // Filtered here rather than drawn as nothing: an empty cell still takes
      // the list's gap, and a withdrawn preview would leave a hole.
      // Calls in a row read as one line saying what was done. Calls that
      // read pictures run apart, with the pictures under them.
      ...groupTools(messages.filter((message) => showsInFeed(message) && !waitingIds.has(message.id)), (message) =>
        Boolean(message.tool && readImage(message.tool.name, message.tool.summary ?? "", session?.cwd ?? "")),
      ),
      // What the latest turn came to, once the agent has stopped; nothing
      // while it waits on the user.
      ...(() => {
        const seconds = session && session.state !== "busy" && session.state !== "waiting_input" && !session.question
          ? turnSeconds(latestTurn(messages))
          : null;
        return seconds === null ? [] : [{ kind: "worked" as const, key: "worked-latest", seconds }];
      })(),
      ...sent,
      ...waiting,
    ];
    // Reversed to feed an inverted list — see the FlatList below.
    return chronological.reverse();
  }, [messages, store.pending, sessionId, queued, queuedRows, session?.cwd, session?.state, session?.question]);
  // The find bar's words, and the message whose match is shown.
  const words = useMemo(() => markWords(finding?.searched ?? ""), [finding?.searched]);
  const currentMatch = finding && finding.index !== null ? finding.matches[finding.index]?.messageId : undefined;

  // The whole conversation is searched on the Mac, a moment after typing
  // stops; opened from a search, the match it came from is the one shown.
  const findQuery = finding?.query;
  useEffect(() => {
    if (findQuery === undefined) return;
    const query = findQuery.trim();
    if (!searchable(query)) {
      setFinding((current) => current && { ...current, searched: null, matches: [], index: null, problem: undefined });
      return;
    }
    let current = true;
    const timer = setTimeout(() => {
      store.search(query, sessionId).then(
        (results) => {
          if (!current) return;
          const matches = results.hits;
          const opened = foundMessage && find === findQuery ? matches.findIndex((hit) => hit.messageId === foundMessage) : -1;
          const index = opened >= 0 ? opened : matches.length > 0 ? matches.length - 1 : null;
          setFinding((now) => now && { ...now, searched: query, matches, index, problem: undefined });
          if (opened < 0 && index !== null) setTarget(matches[index].messageId);
        },
        (error: Error) => {
          if (current) setFinding((now) => now && { ...now, problem: error.message });
        },
      );
    }, find === findQuery ? 0 : 400);
    return () => {
      current = false;
      clearTimeout(timer);
    };
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [findQuery, sessionId]);

  // Read back until the message is here, then bring it to the middle.
  const targetLoaded = target !== null && messages.some((message) => message.id === target);
  useEffect(() => {
    if (target === null) return;
    if (!targetLoaded) {
      if (!paging) return;
      if (paging.hasMore && !paging.loading && !paging.retentionLimited) store.loadOlder(sessionId);
      else if (!paging.hasMore || paging.retentionLimited) setTarget(null);
      return;
    }
    const index = rows.findIndex((row) => row.kind === "message" && row.message.id === target);
    setTarget(null);
    if (index < 0) return;
    setTimeout(() => listRef.current?.scrollToIndex({ index, viewPosition: 0.5, animated: true }), 80);
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [target, targetLoaded, paging?.loading, paging?.hasMore]);

  const stepFinding = (delta: number) => {
    if (!finding || finding.matches.length === 0) return;
    const count = finding.matches.length;
    const index = finding.index === null ? (delta > 0 ? 0 : count - 1) : (finding.index + delta + count) % count;
    setFinding({ ...finding, index });
    setTarget(finding.matches[index].messageId);
  };

  // What a message waiting in the agent's queue says under it, the same
  // whether the phone or the Mac sent it.
  const waitingLabel = session ? pendingLabel(session.kind, session.state) : undefined;
  // The agent's send-now key has to be pressed in its own terminal, which
  // the Mac says it can do. Daemons before 0.18 said nothing and offered it
  // for Claude in tmux only.
  const canSendNow = Boolean(
    session?.canSendQueued || (session?.kind === "claude" && session.inject === "tmux"),
  );
  const sendNowAction = store.actions.find(
    (action) => action.sessionId === sessionId && action.kind === "send_queued",
  );
  // A failed Send now says why once, where the copy confirmation appears; the
  // messages stay waiting, and the button is there to try again.
  const sendNowFailure = sendNowAction?.status === "failed" ? sendNowAction : undefined;
  useEffect(() => {
    if (sendNowFailure) setToast(`Couldn't send now${sendNowFailure.error ? `: ${sendNowFailure.error}` : ""}`);
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [sendNowFailure?.clientId]);

  // A blocked agent will not read a new instruction until the question is
  // resolved, so the composer steps aside rather than accepting text that
  // would sit unread.
  const blocked = Boolean(session?.question);
  // A switch staged for the next message takes it even from a session that
  // can no longer be typed to, as on the Mac: the message starts the other agent.
  const canSend = session ? (session.inject !== "none" || switchTo !== null || sideNext) && !blocked : false;
  const submittedSend = submittedClientId
    ? store.pending.find((item) => item.clientId === submittedClientId)
    : undefined;
  const awaitingSend = submittedClientId !== null;

  useEffect(() => {
    if (!submittedClientId) return;
    if (submittedSend?.status === "failed") {
      // The exact text stays in the composer for a deliberate retry.
      setSubmittedClientId(null);
      return;
    }
    if (submittedSend && submittedSend.status !== "delivered") return;
    if (!session) {
      // A removed session also drops its pending row, but that is not proof the
      // text landed. Keep the account-scoped draft for inspection/recovery.
      setSubmittedClientId(null);
      return;
    }
    // Cursor keeps its delivered bubble until the local transcript catches up.
    // Delivery still settles the composer immediately.
    setSubmittedClientId(null);
    setDraft("");
    draftRef.current = "";
    if (draftScope) void clearDraft(draftScope, sessionId);
  }, [draftScope, session, sessionId, submittedClientId, submittedSend]);

  // An image on its own is enough to send.
  const nothingToSend =
    draft.trim().length === 0 && images.attachments.length === 0;

  // Asked on open and again each time the agent settles, because finishing a
  // turn is exactly when files appear. Polling would cost a git status a
  // second per session for an answer that only changes when work stops.
  const settledState = session?.state;
  const sessionCwd = session?.cwd;
  useEffect(() => {
    if (!sessionId || !store.daemonOnline) {
      setChanges(null);
      return;
    }
    let current = true;
    void store
      .workspace(sessionId, "list_changes")
      .then((result) => {
        const list = result.changes ?? [];
        if (current) {
          setChanges({
            files: list.length,
            added: list.reduce((sum, change) => sum + (change.added ?? 0), 0),
            removed: list.reduce((sum, change) => sum + (change.removed ?? 0), 0),
          });
        }
      })
      .catch(() => {
        // A session outside a repository, or a Mac that went away. Either way
        // there is nothing to review, and saying so loudly helps nobody.
        if (current) setChanges(null);
      });
    return () => {
      current = false;
    };
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [sessionId, settledState, sessionCwd, store.daemonOnline]);
  // Its branch, for the header, read again as it settles or moves working directory.
  const { git } = useGitState(store, sessionId, `${settledState ?? ""}\0${sessionCwd ?? ""}`);

  // `side` is a question asked with /btw: a side chat whatever is staged.
  const submit = useCallback(async (side?: string) => {
    const text = side ?? draft.trim();
    // An image or quote with no extra words is still a valid message.
    if ((!text && images.attachments.length === 0 && !pendingQuote) || !canSend || awaitingSend || handingOver)
      return;
    if (sendingImages) return;
    if (Platform.OS !== "web") {
      void Haptics.impactAsync(Haptics.ImpactFeedbackStyle.Light).catch(
        () => {},
      );
    }

    let uploadIds: string[] = [];
    // A picked `#12` goes as `PR #12 ("Its title")`, its details added on the Mac.
    const named = expandPRMentions(text, pickedPRs.current);
    const references = named.references.length > 0 ? named.references : undefined;
    let message = pendingQuote ? composeQuotedMessage(pendingQuote, named.text) : named.text;
    if (images.attachments.length > 0) {
      setSendingImages(true);
      try {
        uploadIds = await images.upload();
        message = withFiles(message, await images.sendFiles(store.ask, sessionId));
      } catch (reason) {
        images.setError(
          reason instanceof Error ? reason.message : String(reason),
        );
        setSendingImages(false);
        return;
      }
      setSendingImages(false);
    }

    if (side !== undefined || sideNext) {
      // Said above the box while it starts, and why if it can't.
      setSideNext(true);
      setSwitchTo(null);
      setHandingOver(true);
      setHandoverError("");
      store
        .startSideChat(sessionId, message, uploadIds, references)
        .then((id) => {
          setDraft("");
          draftRef.current = "";
          if (draftScope) void clearDraft(draftScope, sessionId);
          setPendingQuote(null);
          images.clear();
          setSideNext(false);
          // Over the thread, so Back comes back to it.
          router.push({ pathname: "/session/[id]", params: { id, ...(active ? { device: active } : {}) } });
        })
        .catch((reason: Error) => setHandoverError(sideChatError(reason.message)))
        .finally(() => setHandingOver(false));
      return;
    }

    if (switchTo) {
      const to = switchTo;
      setHandingOver(true);
      setHandoverError("");
      store
        .switchAgent(sessionId, to, message, uploadIds, references)
        .then((id) => {
          setDraft("");
          draftRef.current = "";
          if (draftScope) void clearDraft(draftScope, sessionId);
          setPendingQuote(null);
          images.clear();
          setSwitchTo(null);
          router.replace({ pathname: "/session/[id]", params: { id, ...(active ? { device: active } : {}) } });
        })
        .catch((reason: Error) => setHandoverError(switchAgentError(reason.message, agentLabel(to).name)))
        .finally(() => setHandingOver(false));
      return;
    }

    setSubmittedClientId(store.sendMessage(sessionId, message, uploadIds, references));
    setPendingQuote(null);
    images.clear();
    // Sending always comes back to the latest, wherever the reader was.
    listRef.current?.scrollToOffset({ offset: 0, animated: true });
  }, [draft, pendingQuote, canSend, awaitingSend, handingOver, sessionId, store, images, sendingImages, switchTo, sideNext, draftScope, active, router]);

  const requestInterrupt = useCallback(() => {
    if (!store.daemonOnline) return;
    if (
      interruptAction?.status === "sending" ||
      interruptAction?.status === "delivered"
    ) {
      return;
    }
    const perform = () => store.interruptSession(sessionId);
    if (Platform.OS === "web") {
      if (globalThis.confirm("Stop the agent’s current turn?")) perform();
      return;
    }
    Alert.alert(
      "Stop the current turn?",
      "The agent will be interrupted immediately. Work already completed stays in the transcript.",
      [
        { text: "Keep working", style: "cancel" },
        { text: "Stop turn", style: "destructive", onPress: perform },
      ],
    );
  }, [interruptAction?.status, session?.inject, sessionId, store]);

  const interruptLocked =
    !store.daemonOnline ||
    // A session the daemon cannot type into cannot be interrupted either.
    session?.inject === "none" ||
    interruptAction?.status === "sending" ||
    interruptAction?.status === "delivered";

  const [menuOpen, setMenuOpen] = useState(false);
  // For screenshots in the simulator (lib/simulator): the menu open once the
  // session has arrived.
  const sessionArrived = session !== undefined;
  useEffect(() => {
    if (!sessionArrived || !simulatorOpensSessionMenu()) return;
    const timer = setTimeout(() => setMenuOpen(true), 800);
    return () => clearTimeout(timer);
  }, [sessionArrived, sessionId]);
  // Opening a read-only session reopens it on the Mac.
  //
  // Most of what a folder holds has already ended, and every CLI can reopen
  // one of its own sessions by id — so "read-only" was never a property of
  // the session, only of whether anything was running. Attempted once per
  // session, because a failure that retries on every render would be a loop
  // that launches processes.
  const [resuming, setResuming] = useState(false);
  const [resumeError, setResumeError] = useState("");
  const resumeTried = useRef<string | null>(null);

  useEffect(() => {
    if (!session || !store.daemonOnline) return;
    if (!shouldResume(session)) return;
    if (resumeTried.current === session.id) return;
    resumeTried.current = session.id;
    setResuming(true);
    setResumeError("");
    store
      .resumeSession(session.id)
      .then((id) => {
        // Claude, Kiro, Antigravity and Cursor keep writing the transcript
        // they were pointed at, so the id survives. Codex opens a rollout of
        // its own, so the reopened session is a different one to watch.
        if (id && id !== session.id) {
          router.replace({ pathname: "/session/[id]", params: { id, ...(active ? { device: active } : {}) } });
        }
      })
      // Only a failure ends "reopening" here. Success does not: the request
      // returns when the pane exists, but the agent inside it takes a few
      // seconds more to start and register, and until discovery sees it the
      // session still reads as unreachable. Clearing the note on success
      // flashed the old "start this with am claude" advice at exactly the
      // moment the session was coming up.
      .catch((err: Error) => {
        setResumeError(err.message);
        setResuming(false);
      });
    // store methods change identity as sessions update; this must run once
    // per session, not once per update.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [session?.id, session?.inject, store.daemonOnline]);

  // Reopening is over when the session can actually be reached.
  useEffect(() => {
    if (resuming && session && session.inject !== "none") setResuming(false);
  }, [resuming, session]);

  // An agent that never comes up should not leave the note spinning forever.
  // Long enough for a cold start with a trust prompt; short enough that a
  // missing login is reported while the person is still looking.
  useEffect(() => {
    if (!resuming) return;
    const timer = setTimeout(() => {
      setResuming(false);
      setResumeError(
        "The session did not come back up. Check the agent's login on your Mac, then open it again.",
      );
    }, 30_000);
    return () => clearTimeout(timer);
  }, [resuming]);
  // null until asked, so the bar is absent rather than flickering in and out
  // while the answer is in flight.
  const [changes, setChanges] = useState<ChangeTotals | null>(null);
  const changedFiles = changes?.files ?? null;
  const menuServers = session?.servers?.length ?? 0;

  // Moving a session between Agentman and a terminal on the Mac. The thread
  // stays: the conversation carries on on the other side, under the same id
  // or followed to its new one. Where it is going while it moves; the session
  // itself stops offering a move until it arrives.
  const [moving, setMoving] = useState<Handoff | null>(null);
  const [moveError, setMoveError] = useState("");
  useEffect(() => {
    setMoving(null);
    setMoveError("");
  }, [sessionId]);
  const requestHandoff = (to: Handoff) => {
    if (!session || moving) return;
    setMoving(to);
    setMoveError("");
    store
      .handoffSession(session.id)
      .then((id) => {
        if (id && id !== session.id) {
          router.replace({ pathname: "/session/[id]", params: { id, ...(active ? { device: active } : {}) } });
        }
      })
      .catch((err: Error) => setMoveError(handoffError(err.message)))
      .finally(() => setMoving(null));
  };

  // Built here rather than in the header so every entry sits beside the action
  // it performs. An idle session simply has fewer rows — which is a popover
  // shrinking, not a control changing shape.
  const parentName = session?.parentSessionId
    ? store.sessions.find((candidate) => candidate.id === session.parentSessionId)?.name ?? ""
    : "";
  // This thread's side chats, newest first, for its menu.
  const sideChats = store.sideChats(sessionId);
  // The ended ones are looked for as its menu opens.
  useEffect(() => {
    if (menuOpen && session && !isSideChat(session)) store.findSideChats(session);
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [menuOpen, sessionId]);
  const stageSideChat = () => {
    setSwitchTo(null);
    setHandoverError("");
    setSideNext(true);
    setTimeout(() => inputRef.current?.focus(), 250);
  };

  const sessionMenuItems: PopoverItem[] = [];
  if (session) {
    sessionMenuItems.push({
      key: "find",
      label: "Find in conversation",
      icon: "search",
      onPress: () => setFinding((current) => current ?? { query: "", searched: null, matches: [], index: null }),
    });
    // Inline rather than an alert: an alert raised as the menu's Modal closes
    // is dismissed with it on iOS.
    sessionMenuItems.push({
      key: "rename",
      label: "Rename",
      icon: "edit-2",
      disabled: !store.daemonOnline,
      onPress: () => {
        setRenameError("");
        setRenaming(session.name);
      },
    });
    // Its own name back, after a rename, as on the Mac.
    if (session.originalName && session.originalName !== session.name) {
      sessionMenuItems.push({
        key: "own-name",
        label: `Reset to “${session.originalName}”`,
        icon: "rotate-ccw",
        disabled: !store.daemonOnline,
        onPress: () => void store.renameSession(session.id, ""),
      });
    }
    sessionMenuItems.push({
      key: "files",
      label: "Files & changes",
      icon: "folder",
      onPress: () =>
        router.push(`/workspace/${encodeURIComponent(session.id)}`),
    });
    if (menuServers > 0) {
      sessionMenuItems.push({
        key: "servers",
        label: menuServers === 1 ? "Server" : "Servers",
        icon: "globe",
        detail: String(menuServers),
        onPress: () =>
          router.push(`/servers/${encodeURIComponent(session.id)}`),
      });
    }
    // Agentman speaks for the agents while it is on; this one can speak for
    // itself as well, on every device.
    if (store.daemonInfo?.agentman === true) {
      const alerts = session.alerts === true;
      sessionMenuItems.push({
        key: "alerts",
        label: alerts ? "Mute notifications for this agent" : "Notify me about this agent",
        icon: alerts ? "bell-off" : "bell",
        onPress: () => void store.setAgentAlerts(session.id, !alerts),
      });
    }
    // Pinned first in its project, archived out of the lists until it works
    // or asks again: as on the Mac, and kept for both. Not for one the lists
    // leave out anyway (a side chat).
    if (store.prefs && !store.prefsOutdated && !isHiddenFromLists(session)) {
      const pinned = store.prefs.pinned?.includes(session.id) === true;
      const archived = isArchived(session, store.prefs);
      const choose = (choice: AgentChoice) => void store.changePrefs({ sessionId: session.id, choice }).catch(() => {});
      sessionMenuItems.push({
        key: "pin",
        label: pinned ? "Unpin" : "Pin",
        icon: "bookmark",
        disabled: !store.daemonOnline,
        onPress: () => choose(pinned ? "unpin" : "pin"),
      });
      // Working or asking, it is never archived: nothing to do then.
      if (session.state !== "busy" && !session.question && session.state !== "waiting_input") {
        sessionMenuItems.push({
          key: "archive",
          label: archived ? "Unarchive" : "Archive",
          icon: "archive",
          disabled: !store.daemonOnline,
          onPress: () => choose(archived ? "unarchive" : "archive"),
        });
      }
    }
    // Only between turns: the Mac refuses mid-turn, so the row is dimmed
    // until the turn ends, with Stop just below it.
    const move = handoffItem(session, moving !== null, store.daemonOnline);
    if (move) {
      sessionMenuItems.push({
        key: "handoff",
        label: move.label,
        icon: move.icon,
        disabled: move.disabled,
        onPress: () => requestHandoff(move.to),
      });
    }
    // A question beside the thread, by a new agent that knows it: the next
    // message asks it. Its side chats are listed here once it has some.
    // Both this and a switch are typed in the message box, which a question
    // takes the place of until it's answered.
    if (!isSideChat(session)) {
      sessionMenuItems.push({
        key: "side-chat",
        label: sideChats.length > 0 ? "Side chats" : "Side chat",
        icon: "message-circle",
        detail: sideChats.length > 0 ? String(sideChats.length) : undefined,
        disabled: sideChats.length > 0 ? false : !store.daemonOnline || handingOver || blocked,
        onPress: () => (sideChats.length > 0 ? setSideMenu(true) : stageSideChat()),
      });
    }
    // A copy of the thread, to try another way: a new agent with the
    // conversation so far, opened once it starts.
    sessionMenuItems.push({
      key: "fork",
      label: forking ? "Forking…" : "Fork thread",
      icon: "git-branch",
      disabled: !store.daemonOnline || forking,
      onPress: () => {
        setForking(true);
        store
          .forkSession(session.id)
          .then((id) =>
            router.push({ pathname: "/session/[id]", params: { id, ...(active ? { device: active } : {}) } }),
          )
          .catch((reason: Error) => setToast(forkError(reason.message)))
          .finally(() => setForking(false));
      },
    });
    // Carry the thread on with another agent: the next message goes to it,
    // with the conversation so far. Not from a side chat, as on the Mac.
    if (!isSideChat(session)) {
      sessionMenuItems.push({
        key: "switch-agent",
        label: switchTo ? "Switch to another agent" : "Switch agent",
        icon: "repeat",
        disabled: !store.daemonOnline || handingOver || blocked,
        onPress: () => setAgentMenu(true),
      });
    }
    if (session.state === "busy") {
      sessionMenuItems.push({
        key: "stop",
        label: "Stop this turn",
        icon: "square",
        destructive: true,
        disabled: interruptLocked,
        onPress: requestInterrupt,
      });
    }
    // Ending is what keeps opening sessions freely from leaving a dozen of
    // them running. The transcript survives, so this is reversible: the
    // session stays in its folder and opening it starts it again. As on the
    // Mac it asks first, saying what ending this one does. Back to the list
    // after: an ended session's page reopens it as it opens.
    if (canEnd(session)) {
      const end = () => {
        void store.endSession(session.id).catch(() => {});
        router.back();
      };
      sessionMenuItems.push({
        key: "end",
        label: "End session",
        icon: "x-circle",
        destructive: true,
        onPress: () => {
          if (Platform.OS === "web") {
            if (globalThis.confirm(`End ${session.name}? ${endNote(session)}`)) end();
            return;
          }
          Alert.alert(`End ${session.name}?`, endNote(session), [
            { text: "Keep it", style: "cancel" },
            { text: "End session", style: "destructive", onPress: end },
          ]);
        },
      });
    }
  }

  // Mode and model switching. Only what the agent listed is offered, and a
  // switch is one request at a time: the Mac presses keys and reads the
  // result back, and a second tap mid-way would race it.
  const [switchMenu, setSwitchMenu] = useState<SwitchKind | null>(null);
  const [headerHeight, setHeaderHeight] = useState(HEADER_HEIGHT);
  // sent: the Mac has seen the switch take, and the next sweep will say so.
  const [switching, setSwitching] = useState<{
    kind: SwitchKind;
    value: string;
    sent?: boolean;
  } | null>(null);
  const [switchConfirm, setSwitchConfirm] = useState<{
    kind: SwitchKind;
    value: string;
    warning: string;
  } | null>(null);
  const [switchError, setSwitchError] = useState("");
  // The name being written, while the rename field is open; why the last
  // rename failed, if it did.
  const [renaming, setRenaming] = useState<string | null>(null);
  const [renameError, setRenameError] = useState("");
  const [renameSaving, setRenameSaving] = useState(false);
  const saveName = (name: string) => {
    if (!session || renameSaving) return;
    setRenameSaving(true);
    setRenameError("");
    void store.renameSession(session.id, name).then((problem) => {
      setRenameSaving(false);
      if (problem) {
        const reason = problem.replace(/^daemon: /, "");
        setRenameError(reason.charAt(0).toUpperCase() + reason.slice(1));
        return;
      }
      setRenaming(null);
    });
  };
  useEffect(() => {
    setSwitchMenu(null);
    setSwitchConfirm(null);
    setSwitchError("");
  }, [sessionId]);
  const modeChoices = session ? switchChoices(session, "mode") : null;
  const modelChoices = session ? switchChoices(session, "model") : null;
  // The daemon refuses a switch during a question too; disabling it here
  // says so before anyone taps.
  const switchLocked = !store.daemonOnline || Boolean(session?.question) || switching !== null;

  const performSwitch = (kind: SwitchKind, value: string) => {
    if (!session) return;
    setSwitchConfirm(null);
    setSwitchError("");
    setSwitching({ kind, value });
    store
      .switchSession(session.id, kind, value)
      .then(() => setSwitching((current) => (current?.value === value ? { ...current, sent: true } : current)))
      .catch((reason: Error) => {
        setSwitchError(switchFailure(kind, value, reason.message));
        setSwitching(null);
      });
  };

  // The Mac answers once the agent shows the switch, a moment before the next
  // sweep brings the session's new mode or model. The pending value stays on
  // screen until then, rather than the old one flashing back in between —
  // and for no more than a few seconds, in case the agent names it otherwise.
  useEffect(() => {
    if (!switching?.sent || !session) return;
    const current = switching.kind === "mode" ? session.mode : session.model;
    if (current === switching.value) {
      setSwitching(null);
      return;
    }
    const timer = setTimeout(() => setSwitching(null), 4000);
    return () => clearTimeout(timer);
  }, [switching, session?.mode, session?.model]);

  const requestSwitch = (kind: SwitchKind, value: string) => {
    if (!session || switchLocked) return;
    const current = kind === "mode" ? session.mode : session.model;
    if (value === current) return;
    // A model the CLI also saves as its default changes the Mac's next
    // session as well, so that is said, naming the agent, before anything is
    // sent. Inline rather than an alert: an alert raised as the menu's Modal
    // closes is dismissed with it on iOS.
    const warning = defaultScopeWarning(session, kind, agentLabel(session.kind).name, value);
    if (warning) {
      setSwitchError("");
      setSwitchConfirm({ kind, value, warning });
      return;
    }
    performSwitch(kind, value);
  };

  const switchItems: PopoverItem[] = [];
  const openChoices = switchMenu === "mode" ? modeChoices : switchMenu === "model" ? modelChoices : null;
  if (switchMenu && openChoices) {
    for (const value of openChoices.values) {
      switchItems.push({
        key: value,
        label: switchMenu === "mode" ? modeLabel(value) : modelLabel(value),
        checked: value === openChoices.current,
        onPress: () => requestSwitch(switchMenu, value),
      });
    }
  }
  const switchTitle =
    switchMenu === "mode"
      ? modeWord(session?.kind)
      : session?.modelScope === "default"
        ? "Model · also the default for new sessions"
        : "Model for this session";

  const displayState = effectiveState ?? session?.state ?? "ended";
  // Idle because its plan ran out: the header says that, in the notice's red.
  const state = displayState === "idle" && session?.limit
    ? { ...stateStyle(displayState, color), label: "Out of usage", color: color.error, text: color.errorText }
    : stateStyle(displayState, color);
  const folderPicture = useFolderIcon(sessionId, session?.cwd ?? "", session?.folderIcon);
  const chip = session
    ? statusChip(session.mode, session.contextPercent, modeChoices !== null)
    : null;
  const headerControls = session
    ? shownHeaderControls({
        mode: chip?.mode && chip.mode !== "mode" ? chip.mode : undefined,
        modePending: switching?.kind === "mode" ? switching.value : undefined,
        onMode: modeChoices ? () => openSwitchMenu("mode") : undefined,
        modeWord: modeWord(session.kind),
        contextPercent: session.contextPercent,
      })
    : null;
  const openSwitchMenu = (kind: SwitchKind) => {
    const open = () =>
      fieldRef.current?.measureInWindow((_x, y) => {
        setModelMenuBottom(viewportHeight - y + space.xs);
        setSwitchMenu(kind);
      });
    // The text box drops when the keyboard goes, so it is measured after.
    if (Keyboard.isVisible()) {
      const subscription = Keyboard.addListener("keyboardDidHide", () => {
        subscription.remove();
        open();
      });
      Keyboard.dismiss();
    } else {
      open();
    }
  };

  // The "/" menu. The list is asked for when "/" is first typed in a session,
  // and again after a minute, as skills come and go on the Mac.
  const commandsOn = takesCommands(session) && canSend && !switchTo;
  // /btw and /side are Agentman's, so every agent has them but a side chat.
  const sideCommandsOn = Boolean(session && !isSideChat(session)) && canSend && !switchTo && !sideNext;
  const menuQuery =
    (commandsOn || sideCommandsOn) && !awaitingSend ? commandMenu(draft, pickedFromMenu, session?.kind === "codex") : null;
  const slashMenuShown = menuQuery !== null;
  useEffect(() => {
    if (!slashMenuShown || !commandsOn || !store.daemonOnline || commandsLoading) return;
    const asked = commandsAsked.current;
    if (asked?.sessionId === sessionId && Date.now() - asked.at < 60_000) return;
    commandsAsked.current = { sessionId, at: Date.now() };
    setCommandsLoading(true);
    setCommandsError("");
    listCommands(store.ask, sessionId)
      .then((list) => setCommands(list))
      .catch((reason: Error) => {
        // Asked again the next time "/" is typed.
        commandsAsked.current = null;
        setCommandsError(
          /unsupported request/.test(reason.message)
            ? "Update agentman on your Mac to use commands from your phone."
            : reason.message,
        );
      })
      .finally(() => setCommandsLoading(false));
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [slashMenuShown, commandsOn, sessionId, store.daemonOnline]);
  useEffect(() => {
    setCommands([]);
    setCommandsError("");
    commandsAsked.current = null;
    setPanelView(null);
    setPickedFromMenu(null);
  }, [sessionId]);
  const menuMatches = useMemo(
    () =>
      menuQuery === null
        ? []
        : matchCommands(
            [...(sideCommandsOn ? sideCommands : []), ...(commandsOn ? commands : [])],
            menuQuery.query,
            undefined,
            menuQuery.prefix,
          ),
    [commands, menuQuery, commandsOn, sideCommandsOn],
  );

  // `@` mentions. The Mac is asked once typing pauses, and an answer for
  // what is no longer typed is dropped.
  const mention =
    canSend && !awaitingSend && menuQuery === null ? mentionAt(draft, Math.min(caret, draft.length)) : null;
  const mentionQuery = mention?.query ?? null;
  useEffect(() => {
    if (mentionQuery === null || !store.daemonOnline) {
      setMentionFiles([]);
      setMentionLoading(false);
      return;
    }
    let current = true;
    setMentionLoading(true);
    const timer = setTimeout(() => {
      findFiles(store.ask, sessionId, mentionQuery)
        .then((files) => {
          if (current) setMentionFiles(files);
        })
        .catch(() => {
          if (current) setMentionFiles([]);
        })
        .finally(() => {
          if (current) setMentionLoading(false);
        });
    }, 180);
    return () => {
      current = false;
      clearTimeout(timer);
    };
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [mentionQuery, sessionId, store.daemonOnline]);
  // `#` mentions, asked for as `@` ones are; only after a word's start, and
  // never while an `@` or `/` menu is open.
  const prMention =
    canSend && !awaitingSend && menuQuery === null && !mention
      ? prMentionAt(draft, Math.min(caret, draft.length))
      : null;
  const prQuery = prMention?.query ?? null;
  useEffect(() => {
    if (prQuery === null || !store.daemonOnline) {
      setMentionPRs([]);
      return;
    }
    let current = true;
    const timer = setTimeout(() => {
      findPRs(store.ask, sessionId, prQuery)
        .then((prs) => {
          if (current) setMentionPRs(prs.slice(0, 8));
        })
        .catch(() => {
          if (current) setMentionPRs([]);
        });
    }, 180);
    return () => {
      current = false;
      clearTimeout(timer);
    };
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [prQuery, sessionId, store.daemonOnline]);
  const pickPRMention = (pr: PullRequest) => {
    if (!prMention) return;
    pickedPRs.current.set(pr.number, pr);
    const next = withPRMention(draft, prMention, pr);
    setDraft(next.text);
    draftRef.current = next.text;
    setCaret(next.caret);
    setPickedSelection({ start: next.caret, end: next.caret });
    setTimeout(() => setPickedSelection(undefined), 50);
  };
  const pickMention = (path: string) => {
    if (!mention) return;
    const next = withMention(draft, mention, path);
    setDraft(next.text);
    draftRef.current = next.text;
    setCaret(next.caret);
    // The caret is put after the path once, then left to the user.
    setPickedSelection({ start: next.caret, end: next.caret });
    setTimeout(() => setPickedSelection(undefined), 50);
  };

  const clearComposer = () => {
    setDraft("");
    draftRef.current = "";
    if (draftScope) void clearDraft(draftScope, sessionId);
  };

  // Sending, with the two commands the phone answers itself: a panel command
  // sent bare is read off the Mac's terminal and shown here, since it never
  // reaches the transcript, and a bare /model opens the model menu, which is
  // the picker it would open in the terminal.
  const sendDraft = () => {
    if (sideCommandsOn) {
      const question = sideQuestion(draft);
      // The command alone opens a side chat to ask in; with a question, it
      // asks it.
      if (question === "" && images.attachments.length === 0 && !pendingQuote) {
        clearComposer();
        stageSideChat();
        return;
      }
      if (question !== null) {
        void submit(question);
        return;
      }
    }
    if (commandsOn && images.attachments.length === 0 && !panelBusy) {
      const action = commandSend(draft, commands);
      if (action.kind === "panel") {
        setPanelBusy(true);
        runPanel(store.ask, sessionId, action.name)
          .then((panel) => {
            clearComposer();
            setPanelView({ name: panel.command, output: panel.text });
          })
          .catch((reason: Error) => setToast(reason.message))
          .finally(() => setPanelBusy(false));
        return;
      }
      if (action.kind === "model" && modelChoices && !switchLocked) {
        clearComposer();
        openSwitchMenu("model");
        return;
      }
    }
    void submit();
  };

  const artifactCount = session?.artifacts ?? 0;
  const artifactsToReview = session?.artifactsToReview ?? 0;

  return (
    <View style={[styles.page, { paddingTop: insets.top }]}>
      {/* Measured, not assumed: the chip row makes the header taller than
          the constant it replaced, and menus anchored to the constant opened
          on top of the very chips that opened them. */}
      {/* Over the conversation, so the glass buttons' shadows fall on it
          rather than stopping in a line where it starts. */}
      <View style={{ zIndex: 2 }} onLayout={(event) => setHeaderHeight(event.nativeEvent.layout.height)}>
        <ContentColumn style={styles.header}>
          <GlassButton icon="chevron-left" iconSize={22} label="Back" onPress={() => router.back()} />
          <View style={styles.headerBody}>
            {/* Two lines before it gives way: three round buttons leave a
                task's name little more than half the row. */}
            <Text style={styles.title} numberOfLines={2}>
              {session?.name ?? "Session"}
            </Text>
            {session ? (
              // As the board has it: its project, its branch and what it has
              // changed. How it stands is said where it shows (the question
              // docked, "Working for" at the foot), so the header says it only
              // when that can't be seen: scrolled up while it works, ended,
              // out of usage.
              <View style={styles.subtitleRow}>
                {/* A side chat or fork says whose it is, and goes to it. */}
                {(isSideChat(session) || session.relation === "fork") && session.parentSessionId ? (
                  <MotionPressable
                    style={styles.parentLink}
                    hitSlop={{ top: 8, bottom: 8 }}
                    accessibilityRole="link"
                    accessibilityLabel={`${isSideChat(session) ? "Side chat of" : "Forked from"} ${parentName || "its thread"}. Go to the thread`}
                    onPress={() =>
                      router.dismissTo({
                        pathname: "/session/[id]",
                        params: { id: session.parentSessionId!, ...(active ? { device: active } : {}) },
                      })
                    }
                  >
                    <Feather name={isSideChat(session) ? "message-circle" : "git-branch"} size={11} color={color.subtle} />
                    <Text style={[styles.subtitle, styles.subtitlePath]} numberOfLines={1}>
                      {isSideChat(session)
                        ? parentName ? `Side chat · ${parentName}` : "Side chat"
                        : parentName ? `Forked from ${parentName}` : "Forked thread"}
                    </Text>
                  </MotionPressable>
                ) : (
                  <Text style={[styles.subtitle, styles.subtitlePath]} numberOfLines={1}>
                    {[projectTitle(store.prefs, projectFolder(session)), git?.branch].filter(Boolean).join(" · ")}
                  </Text>
                )}
                  {(displayState === "busy" && !atLatest) || displayState === "ended" || state.label === "Out of usage" ? (
                    <Animated.View
                      key={displayState}
                      entering={STATE_IN}
                      exiting={STATE_OUT}
                      style={styles.stateLine}
                      accessible
                      accessibilityRole="text"
                      accessibilityLabel={state.label}
                    >
                      <Text style={[styles.subtitle, styles.subtitleModel]}>{" · "}</Text>
                      {displayState === "busy" ? <Loader size={10} /> : null}
                      <Text style={[styles.subtitle, styles.subtitleModel, { color: state.text }]}>
                        {state.label}
                      </Text>
                    </Animated.View>
                  ) : null}
              </View>
            ) : (
              <Text style={styles.subtitle} numberOfLines={1}>
                {sessionId}
              </Text>
            )}
          </View>
          {/* Its own button rather than a row in the menu: an agent waiting on
              you to approve its plan is going nowhere until you do, and a badge
              behind "…" is one nobody sees. */}
          {session && artifactCount > 0 ? (
            <View>
              <GlassButton
                icon="file-text"
                label={artifactsButtonLabel(artifactCount, artifactsToReview)}
                onPress={() => router.push(`/artifacts/${encodeURIComponent(session.id)}`)}
              />
              {artifactsToReview > 0 ? (
                <View style={[styles.glassBadge, styles.glassBadgeAsk]} pointerEvents="none">
                  <Text style={styles.glassBadgeText}>{artifactsToReview}</Text>
                </View>
              ) : null}
            </View>
          ) : null}
          {/* Its files and history; what it changed has its own bar below. */}
          {session ? (
            <GlassButton
              icon="sidebar"
              label="Files and history"
              onPress={() => router.push(`/workspace/${encodeURIComponent(session.id)}?tab=${changedFiles ? "review" : "files"}`)}
            />
          ) : null}
          {/* Servers and stop live behind this rather than beside the title. */}
          {session && sessionMenuItems.length > 0 ? (
            <View>
              <GlassButton
                icon="more-horizontal"
                label={
                  menuServers > 0
                    ? `Session actions. ${menuServers} server${menuServers === 1 ? "" : "s"} running`
                    : "Session actions"
                }
                onPress={() => setMenuOpen(true)}
              />
              {/* A running server is a fact about the session, not an
                  action: its count shows without opening anything. */}
              {menuServers > 0 ? (
                <View style={[styles.glassBadge, styles.glassBadgeServer]} pointerEvents="none">
                  <Text style={styles.glassBadgeText}>{menuServers}</Text>
                </View>
              ) : interruptAction?.status === "sending" ? (
                <View style={styles.glassBadge} pointerEvents="none">
                  <ActivityIndicator size="small" color={color.onPrimary} />
                </View>
              ) : null}
            </View>
          ) : null}
        </ContentColumn>
      </View>

      {/* What it changed, under its name while there is something to look
          over: one tap to the review, as the phone had it before tabs. */}
      {session && changes && changes.files > 0 ? (
        <ContentColumn style={styles.changesBarRow}>
          <MotionPressable
            onPress={() => router.push(`/workspace/${encodeURIComponent(session.id)}?tab=review`)}
            style={styles.changesBar}
            pressedScale={0.98}
            accessibilityRole="button"
            accessibilityLabel={`Review ${changes.files} changed file${changes.files === 1 ? "" : "s"}`}
          >
            <Feather name="file-text" size={15} color={color.subtle} />
            <Text style={styles.changesBarText} numberOfLines={1}>
              {changes.files === 1 ? "1 file changed" : `${changes.files} files changed`}
              {changes.added > 0 ? <Text style={{ color: color.added }}>{`  +${changes.added}`}</Text> : null}
              {changes.removed > 0 ? <Text style={{ color: color.removed }}>{` −${changes.removed}`}</Text> : null}
            </Text>
            <Text style={styles.changesBarAction}>Review</Text>
            <Feather name="chevron-right" size={15} color={color.quiet} />
          </MotionPressable>
        </ContentColumn>
      ) : null}

      {session ? (
        <Popover
          visible={menuOpen}
          onDismiss={() => setMenuOpen(false)}
          top={headerHeight}
          items={sessionMenuItems}
        />
      ) : null}
      {session && agentMenu ? (
        <Popover
          visible
          onDismiss={() => setAgentMenu(false)}
          top={headerHeight}
          title="Continue this thread on"
          items={switchTargets(session.kind).map((agent) => ({
            key: agent.kind,
            // The names the thread uses everywhere else ("Kiro").
            label: agentLabel(agent.kind).name,
            mark: <AgentIcon kind={agent.kind} size={16} />,
            checked: agent.kind === switchTo,
            onPress: () => {
              setAgentMenu(false);
              setHandoverError("");
              setSideNext(false);
              setSwitchTo(agent.kind);
              setTimeout(() => inputRef.current?.focus(), 250);
            },
          }))}
        />
      ) : null}
      {session && sideMenu ? (
        <Popover
          visible
          onDismiss={() => setSideMenu(false)}
          top={headerHeight}
          title="Side chats"
          width={300}
          items={[
            {
              key: "new",
              label: "New side chat",
              icon: "plus",
              disabled: !store.daemonOnline || handingOver || blocked,
              onPress: () => {
                setSideMenu(false);
                stageSideChat();
              },
            },
            ...sideChats.map(
              (side): PopoverItem => ({
                key: side.id,
                label: side.name,
                icon: "message-circle",
                detail: side.question ? "Needs you" : side.state === "busy" ? "Working" : ago(side.lastActivityAt),
                onPress: () => {
                  setSideMenu(false);
                  router.push({ pathname: "/session/[id]", params: { id: side.id, ...(active ? { device: active } : {}) } });
                },
              }),
            ),
          ]}
        />
      ) : null}
      {session && switchMenu ? (
        <Popover
          visible
          onDismiss={() => setSwitchMenu(null)}
          {...(modelMenuBottom !== null
            ? { bottom: modelMenuBottom, align: switchMenu === "model" ? ("right" as const) : ("left" as const) }
            : { top: headerHeight, align: "left" as const })}
          title={switchTitle}
          items={switchItems}
        />
      ) : null}

      <KeyboardAvoidingView
        style={styles.keyboardAvoider}
        behavior={Platform.OS === "ios" ? "padding" : undefined}
      >
        {!store.daemonOnline ? (
          <ContentColumn>
            <ConnectionNote />
          </ContentColumn>
        ) : null}
        {interruptAction ? (
          <ContentColumn>
            <InterruptNote
              status={interruptAction.status}
              error={interruptAction.error}
            />
          </ContentColumn>
        ) : null}
        {session && renaming !== null ? (
          <ContentColumn>
            <RenameNote
              value={renaming}
              ownName={session.originalName}
              error={renameError}
              saving={renameSaving}
              disabled={!store.daemonOnline}
              onChange={(text) => {
                setRenaming(text);
                setRenameError("");
              }}
              onCancel={() => {
                setRenaming(null);
                setRenameError("");
              }}
              onSave={() => saveName(renaming)}
              onUseOwnName={() => saveName("")}
            />
          </ContentColumn>
        ) : null}
        {switchConfirm ? (
          <ContentColumn>
            <SwitchConfirmNote
              warning={switchConfirm.warning}
              value={switchConfirm.value}
              disabled={switchLocked}
              onCancel={() => setSwitchConfirm(null)}
              onConfirm={() => performSwitch(switchConfirm.kind, switchConfirm.value)}
            />
          </ContentColumn>
        ) : null}
        {switchError ? (
          <ContentColumn>
            <SwitchErrorNote error={switchError} onDismiss={() => setSwitchError("")} />
          </ContentColumn>
        ) : null}
        {moving ? (
          <ContentColumn>
            <MovingNote toTerminal={moving === "terminal"} />
          </ContentColumn>
        ) : moveError ? (
          <ContentColumn>
            <SwitchErrorNote error={moveError} onDismiss={() => setMoveError("")} />
          </ContentColumn>
        ) : null}
        {session && !session.question && (
          <ContentColumn>
            <DeliveryNote
              kind={session.kind}
              inject={session.inject}
              state={session.state}
              resuming={resuming}
              resumeError={resumeError}
            />
          </ContentColumn>
        )}

        {/* Inverted so the feed opens on the newest message and stays pinned
          there as more arrive. Opening a long session at its beginning means
          scrolling through hours of history to find out what just happened,
          which is the opposite of what someone checking their phone wants.
          Inverting also makes "load older" the natural end-of-list action.
          KEEP_READING leaves the reader where they are when they have
          scrolled up, as messages arrive below them. */}
        {finding ? (
          <FindBar
            finding={finding}
            onChange={(query) => setFinding((current) => current && { ...current, query })}
            onStep={stepFinding}
            onClose={() => {
              setFinding(null);
              setTarget(null);
            }}
          />
        ) : null}
        <View style={styles.feed}>
        <FlatList
          style={styles.feed}
          ref={listRef}
          data={rows}
          inverted
          maintainVisibleContentPosition={KEEP_READING}
          // Inverted, so how far up the reader is counts from the latest.
          onScroll={(event) => {
            const offset = event.nativeEvent.contentOffset.y;
            const away = offset > SCROLL_AWAY;
            if (away !== scrolledAway) setScrolledAway(away);
            const latest = offset < AT_LATEST;
            if (latest !== atLatest) setAtLatest(latest);
          }}
          scrollEventThrottle={64}
          keyExtractor={(row) =>
            row.kind === "message"
              ? row.message.id
              : row.kind === "tools"
                ? row.key
                : row.kind === "pending"
                ? row.pending.clientId
                : row.key
          }
          onScrollToIndexFailed={(info) => {
            // Rows differ in height, so a far one is reached in two steps:
            // near it by the average, then exactly once it is laid out.
            listRef.current?.scrollToOffset({ offset: info.averageItemLength * info.index, animated: false });
            setTimeout(() => {
              listRef.current?.scrollToIndex({ index: info.index, viewPosition: 0.5, animated: true });
            }, 120);
          }}
          renderItem={({ item }) =>
            item.kind === "message" ? (
              <FindContext.Provider
                value={finding && words.length > 0 ? { words, current: item.message.id === currentMatch } : null}
              >
                <MessageRow
                  message={item.message}
                  cwd={session?.cwd ?? ""}
                  liveLimit={item.message.id === liveLimit}
                  fresh={
                    settled.current !== null &&
                    !settled.current.has(item.message.id)
                  }
                  onCopied={showCopied}
                />
              </FindContext.Provider>
            ) : item.kind === "tools" ? (
              <ToolGroup calls={item.calls} said={item.said} cwd={session?.cwd ?? ""} pictures={item.pictures} />
            ) : item.kind === "worked" ? (
              <WorkedLine seconds={item.seconds} />
            ) : item.kind === "pending" ? (
              <PendingRow
                pending={item.pending}
                waitingLabel={item.pending.retainUntilTranscript ? waitingLabel : undefined}
                onDismiss={store.dismissPending}
                onCopied={showCopied}
              />
            ) : (
              <PendingRow
                pending={{ clientId: item.key, sessionId, text: item.text, status: "delivered" }}
                waitingLabel={waitingLabel ?? "Pending"}
                onSendNow={canSendNow ? () => store.sendQueuedNow(sessionId) : undefined}
                sendingNow={sendNowAction?.status === "sending" || sendNowAction?.status === "delivered"}
                onDismiss={() => {}}
                onCopied={showCopied}
              />
            )
          }
          contentContainerStyle={styles.list}
          keyboardDismissMode="interactive"
          keyboardShouldPersistTaps="handled"
          // Inverted, so the header renders at the visual bottom — which is
          // where a "still working" indicator belongs, under the last message.
          ListHeaderComponent={
            session?.state === "busy" ? (
              <Animated.View style={styles.thinking} entering={STATE_IN} exiting={STATE_OUT}>
                <WorkingFor since={latestTurn(messages).start?.ts ?? null} />
              </Animated.View>
            ) : undefined
          }
          // With the list inverted, the "end" is the oldest message.
          onEndReached={() => store.loadOlder(sessionId)}
          onEndReachedThreshold={0.4}
          ListFooterComponent={
            paging?.loading ? (
              <ActivityIndicator style={styles.spinner} color={color.faint} />
            ) : paging?.retentionLimited ? (
              <Text style={styles.startOfSession}>
                Older messages remain available on your Mac.
              </Text>
            ) : paging && !paging.hasMore && messages.length > 0 ? (
              <Text style={styles.startOfSession}>Start of session</Text>
            ) : undefined
          }
          ListEmptyComponent={
            paging?.loading ? undefined : (
              <Text style={styles.emptyFeed}>
                {session ? "No messages yet." : "Waiting for session status from your Mac…"}
              </Text>
            )
          }
        />
        <ScrollToLatest
          visible={scrolledAway}
          onPress={() => listRef.current?.scrollToOffset({ offset: 0, animated: true })}
        />
        </View>

        {/* A blocked agent reads nothing else until this is answered, so the
            question takes the composer's place as a sheet docked to the
            bottom: impossible to miss, but the transcript above stays
            readable for context. */}
        {session?.question ? (
          // The sheet is drawn over the screen (below), so pulled up it can
          // cover the header; this keeps the conversation ending above it.
          <View style={{ height: questionDock }} />
        ) : (
          <View style={styles.composerShell}>
            <ContentColumn
              style={[
                styles.composer,
                {
                  paddingBottom:
                    (keyboardVisible ? 0 : insets.bottom) + space.sm,
                },
              ]}
            >
              {images.error ? (
                <Text style={styles.attachError}>{images.error}</Text>
              ) : null}
              {mention ? (
                <FileMenu
                  files={mentionFiles}
                  loading={mentionLoading}
                  typed={mention.query.length > 0}
                  onPick={pickMention}
                />
              ) : null}
              {prMention ? (
                <PRMenu prs={mentionPRs} typed={prMention.query.length > 0} onPick={pickPRMention} />
              ) : null}
              {/* "$" is also how a price starts: its menu only shows a match. */}
              {menuQuery !== null && (menuQuery.prefix === "/" || menuMatches.length > 0) ? (
                <SlashMenu
                  commands={menuMatches}
                  loading={commandsOn && commandsLoading}
                  error={(commandsOn && commandsError) || undefined}
                  onPick={(command) => {
                    const picked = pickedCommand(command);
                    setDraft(picked);
                    draftRef.current = picked;
                    setPickedFromMenu(picked);
                  }}
                />
              ) : null}
              <View
                ref={fieldRef}
                style={[
                  styles.field,
                  images.attachments.length > 0 && styles.fieldWithImages,
                  inputFocused && canSend && styles.fieldFocused,
                  !canSend && styles.fieldDisabled,
                ]}
              >
                <AttachmentStrip
                  attachments={images.attachments}
                  onRemove={images.remove}
                />
                {/* What the next message does, while it isn't the usual:
                    another agent carries the thread on, or a side chat. */}
                {session && (switchTo || sideNext) ? (
                  <View style={styles.switchNoteWrap}>
                    <View style={styles.switchNote}>
                      {switchTo ? (
                        <View style={styles.switchNoteMarks}>
                          <AgentIcon kind={session.kind} size={13} />
                          <Feather name="arrow-right" size={11} color={color.subtle} />
                          <AgentIcon kind={switchTo} size={14} />
                        </View>
                      ) : (
                        <View style={styles.switchNoteMarks}>
                          <Feather name="message-circle" size={15} color={color.text} />
                        </View>
                      )}
                      <View style={styles.switchNoteWords}>
                        <Text style={styles.switchNoteText} numberOfLines={1}>
                          {switchTo
                            ? `Next message continues on ${agentLabel(switchTo).name}`
                            : "Next message starts a side chat"}
                        </Text>
                        <Text style={styles.switchNoteQuiet} numberOfLines={1}>
                          {switchTo ? "The conversation so far goes with it" : "It knows this thread, and adds nothing to it"}
                        </Text>
                      </View>
                      <MotionPressable
                        onPress={() => {
                          setSwitchTo(null);
                          setSideNext(false);
                          setHandoverError("");
                        }}
                        disabled={handingOver}
                        hitSlop={10}
                        accessibilityRole="button"
                        accessibilityLabel={switchTo ? `Don't switch to ${agentLabel(switchTo).name}` : "Don't start a side chat"}
                      >
                        <Feather name="x" size={14} color={color.subtle} />
                      </MotionPressable>
                    </View>
                    {handingOver ? (
                      <Text style={styles.switchNoteStatus}>
                        {switchTo ? `Starting ${agentLabel(switchTo).name}…` : "Starting side chat…"}
                      </Text>
                    ) : handoverError ? (
                      <Text style={styles.switchNoteError}>{handoverError}</Text>
                    ) : null}
                  </View>
                ) : null}
                {pendingQuote ? (
                  <View style={styles.quoteComposerWrap}>
                    <View style={styles.quoteChip}>
                      <View style={styles.quoteChipDot} />
                      <Text style={styles.quoteChipText} numberOfLines={1}>
                        {formatLocationPill(pendingQuote.path, pendingQuote.startLine, pendingQuote.endLine)}
                      </Text>
                      <MotionPressable
                        onPress={() => setPendingQuote(null)}
                        hitSlop={8}
                        accessibilityRole="button"
                        accessibilityLabel="Remove quoted file"
                      >
                        <Feather name="x" size={13} color={color.needsYouText} />
                      </MotionPressable>
                    </View>
                  </View>
                ) : null}
                {/* Where the text box's own Paste can take an image (iOS, via
                  modules/image-paste), holding it brings up Paste like any
                  other text box. Elsewhere a long press here pastes the image
                  instead, in the place the gesture already suggests; on iOS
                  it would attach the image a second time. */}
                <Pressable
                  onLongPress={
                    pasteTakesImages
                      ? undefined
                      : () => {
                          if (!images.clipboardReady || !images.canAdd) return;
                          void images.paste();
                        }
                  }
                  delayLongPress={400}
                  style={styles.inputWrap}
                  accessibilityLabel={
                    images.clipboardReady && !pasteTakesImages
                      ? "Hold to paste the image on the clipboard"
                      : undefined
                  }
                >
                  <TextInput
                    selectionColor={color.needsYou}
                    ref={inputRef}
                    style={styles.input}
                    value={draft}
                    onChangeText={(text) => {
                      setDraft(text);
                      // Typing again forgets the pick: the menu follows the box.
                      if (text !== pickedFromMenu) setPickedFromMenu(null);
                    }}
                    selection={pickedSelection}
                    onSelectionChange={(event) => setCaret(event.nativeEvent.selection.end)}
                    onFocus={() => setInputFocused(true)}
                    onBlur={() => setInputFocused(false)}
                    editable={canSend && !awaitingSend}
                    placeholder={
                      awaitingSend
                        ? "Waiting for delivery…"
                        : canSend
                          ? sideNext
                            ? "Ask on the side…"
                            : `Message ${switchTo ? agentLabel(switchTo).name : session ? agentLabel(session.kind).name : "the agent"}…`
                          : "This session can't receive messages"
                    }
                    placeholderTextColor={color.faint}
                    multiline
                    onSubmitEditing={sendDraft}
                    returnKeyType="send"
                    accessibilityLabel="Instruction"
                  />
                </Pressable>
                <View style={styles.toolbar}>
                  {/* Ways in that are different habits: a copied screenshot, the
                    photos, or any file for the agent to read. Paste only
                    appears when there is an image on the clipboard. */}
                  <MotionPressable
                    onPress={() =>
                      chooseImageSource(
                        images.clipboardReady,
                        (source) =>
                          void (source === "paste"
                            ? images.paste()
                            : source === "file"
                              ? images.pickFile()
                              : images.pick()),
                        true,
                      )
                    }
                    disabled={
                      !canSend || awaitingSend || !images.canAdd || images.busy
                    }
                    style={styles.attach}
                    pressedScale={0.92}
                    hitSlop={8}
                    accessibilityRole="button"
                    accessibilityLabel="Attach an image or a file"
                    accessibilityState={{ disabled: !images.canAdd }}
                  >
                    {images.busy ? (
                      <ActivityIndicator size="small" color={color.faint} />
                    ) : (
                      <Feather
                        name="plus"
                        size={19}
                        color={
                          !canSend || awaitingSend || !images.canAdd
                            ? color.faint
                            : color.muted
                        }
                      />
                    )}
                  </MotionPressable>
                  {session && headerControls ? <ModeControl {...headerControls} disabled={switchLocked} /> : null}
                  {/* Beside send, as in Claude's and ChatGPT's apps: the model
                    is part of what you are about to send, and choosing it
                    belongs where the message is written, not in the header.
                    A flex slot owns the space between mode and voice so a
                    long model name truncates inside it instead of pushing
                    send past the edge of the field. */}
                  <View
                    style={[
                      styles.modelSlot,
                      Boolean(!switchTo && !sideNext && (session?.model || switching?.kind === "model")) && styles.modelSlotFilled,
                    ]}
                  >
                    {/* This agent's model, not the one a staged switch or
                        side chat starts with (its agent's default). */}
                    {!switchTo && !sideNext && (session?.model || switching?.kind === "model") ? (
                      <ModelButton
                        agent={session?.kind}
                        model={modelLabel(
                          (switching?.kind === "model" ? switching.value : session?.model) ?? "",
                        )}
                        pending={switching?.kind === "model"}
                        onPress={modelChoices ? () => openSwitchMenu("model") : undefined}
                        disabled={switchLocked}
                      />
                    ) : null}
                  </View>
                  <VoiceButton
                    disabled={!canSend || awaitingSend}
                    onText={(spoken) => setDraft((current) => addSpoken(current, spoken))}
                    onProblem={(message) => Alert.alert("Voice", message)}
                  />
                  <MotionPressable
                    onPress={sendDraft}
                    disabled={!canSend || awaitingSend || handingOver || nothingToSend || panelBusy}
                    style={[
                      styles.send,
                      (!canSend || awaitingSend || handingOver || nothingToSend) &&
                        styles.sendDisabled,
                    ]}
                    pressedScale={0.92}
                    hitSlop={8}
                    accessibilityRole="button"
                    accessibilityLabel="Send instruction"
                    accessibilityState={{
                      disabled: !canSend || awaitingSend || nothingToSend,
                      busy:
                        submittedSend?.status === "sending" || sendingImages || panelBusy,
                    }}
                  >
                    {submittedSend?.status === "sending" || sendingImages || panelBusy ? (
                      <ActivityIndicator size="small" color={color.faint} />
                    ) : (
                      <Feather
                        name="arrow-up"
                        size={18}
                        color={
                          !canSend || awaitingSend || nothingToSend
                            ? color.faint
                            : "#FFFFFF"
                        }
                      />
                    )}
                  </MotionPressable>
                </View>
              </View>
            </ContentColumn>
          </View>
        )}
      </KeyboardAvoidingView>
      {headerHeight > 0 ? <TopFade top={insets.top + headerHeight} height={28} /> : null}

      {session?.question ? (
        <QuestionSheet
          card={dockable(session.question)}
          dockedHeight={Math.max(260, Math.min(520, viewportHeight * 0.62))}
          bottomPadding={dockable(session.question) ? 12 : (keyboardVisible ? 0 : insets.bottom) + space.md}
          resetKey={`${session.question.id ?? session.question.prompt}${askAway ? ":away" : ""}`}
          scrollRef={sheetScroll}
          onDockHeight={setQuestionDock}
        >
          <ContentColumn>
            {dockable(session.question) && askAway ? (
              // Put away: who is waiting, on what, and the way back.
              <MotionPressable
                onPress={() => setAskAway(false)}
                pressedScale={0.98}
                style={styles.dockAway}
                accessibilityRole="button"
                accessibilityLabel={`${agentLabel(session.kind).name} is waiting: ${askHeadline(session.question)}. Show`}
              >
                <View style={styles.dockAwayDot} />
                <Text style={styles.dockAwayText} numberOfLines={1}>
                  {askHeadline(session.question)}
                </Text>
                <Text style={styles.dockAwayShow}>Answer</Text>
                <Feather name="chevron-up" size={16} color={color.text} />
              </MotionPressable>
            ) : dockable(session.question) ? (
              // As the board docks it: who is waiting and for how long, then
              // the ask and its numbered choices; × puts it away.
              <View style={styles.dock}>
                <View style={styles.dockTop}>
                  <Text style={styles.dockWho} numberOfLines={1}>
                    {agentLabel(session.kind).name} is waiting · {when(session.lastActivityAt)}
                  </Text>
                  {session.question.closable ? (
                    <MotionPressable
                      onPress={() => void store.closeQuestion(sessionId)}
                      hitSlop={10}
                      pressedScale={0.94}
                      style={styles.dockSkip}
                      accessibilityRole="button"
                      accessibilityLabel="Skip: close the question unanswered"
                    >
                      <Text style={styles.dockSkipText}>Skip</Text>
                    </MotionPressable>
                  ) : null}
                  <MotionPressable
                    onPress={() => setAskAway(true)}
                    hitSlop={10}
                    pressedScale={0.9}
                    style={styles.dockClose}
                    accessibilityRole="button"
                    accessibilityLabel="Put the question away to read the conversation"
                  >
                    <Feather name="x" size={14} color={color.subtle} />
                  </MotionPressable>
                </View>
                <AskBody
                  docked
                  question={session.question}
                  onAnswer={(answer) => store.answerQuestion(sessionId, answer)}
                  onOpen={() => {}}
                  disabled={!store.daemonOnline}
                  status={answerAction?.status}
                  error={answerAction?.error}
                />
              </View>
            ) : (
              <QuestionCard
                question={session.question}
                onAnswer={(answer) => store.answerQuestion(sessionId, answer)}
                onMove={(step) => store.moveQuestion(sessionId, step)}
                onClose={() => store.closeQuestion(sessionId)}
                disabled={!store.daemonOnline}
                submissionStatus={answerAction?.status}
                submissionError={answerAction?.error}
              />
            )}
          </ContentColumn>
        </QuestionSheet>
      ) : null}

      <Toast message={toast} onHidden={hideToast} top={insets.top + headerHeight + space.sm} />
      {panelView ? (
        <OutputViewer
          visible
          onClose={() => setPanelView(null)}
          name={panelView.name}
          output={panelView.output}
        />
      ) : null}
    </View>
  );
}

interface HeaderControlsProps {
  mode?: string;
  modePending?: string;
  onMode?: () => void;
  /** What the chip says before a mode is known: "Mode", or Muse's "Effort". */
  modeWord?: string;
  contextPercent?: number;
}

/** The header's chips, or null when there is nothing to put in the row. */
function shownHeaderControls(props: HeaderControlsProps): HeaderControlsProps | null {
  const { mode, modePending, onMode, contextPercent } = props;
  const context = contextPercent !== undefined && contextPercent > 0;
  return mode || modePending || onMode || context ? props : null;
}

/**
 * Which mode the agent is in, and how full its context is, at the foot of the
 * text box beside the model: quiet text, as the model is, so the header is
 * one row and these sit with the message they shape. They used to be a row
 * of chips under the title, which left the header two rows tall.
 */
function ModeControl({
  mode,
  modePending,
  onMode,
  modeWord: unsetWord,
  contextPercent,
  disabled,
}: HeaderControlsProps & { disabled?: boolean }) {
  const styles = useStyles(makeStyles);
  const shownMode = modePending ?? mode;
  const context = contextPercent && contextPercent > 0 ? Math.min(100, Math.round(contextPercent)) : undefined;
  return (
    <>
      {shownMode || onMode ? (
        <ModelButton
          kind="Mode"
          model={shownMode ? modeLabel(shownMode) : (unsetWord ?? "Mode")}
          pending={Boolean(modePending)}
          onPress={onMode}
          disabled={disabled}
        />
      ) : null}
      {context !== undefined ? (
        <Text style={styles.contextText} accessibilityLabel={`${context}% of its context used`}>
          {`${context}%`}
        </Text>
      ) : null}
    </>
  );
}

/**
 * The model, at the foot of the text box beside send.
 *
 * Quiet text with a chevron rather than a filled chip, as in Claude's and
 * ChatGPT's apps: it is read far more often than it is changed, and send is
 * the one thing in the row that should look pressable first. Without a list
 * to choose from it is only the name.
 */
function ModelButton({
  model,
  pending,
  onPress,
  disabled,
  kind = "Model",
  agent,
}: {
  /** The agent's kind, whose mark leads the model's name, as on the Mac. */
  agent?: string;
  model: string;
  pending: boolean;
  onPress?: () => void;
  disabled?: boolean;
  /** What it switches, for VoiceOver. */
  kind?: "Model" | "Mode";
}) {
  const styles = useStyles(makeStyles);
  const { color } = useTheme();
  const body = (
    <>
      {agent ? (
        <View style={styles.modelIcon}>
          <AgentIcon kind={agent} size={14} />
        </View>
      ) : null}
      <Text style={[styles.modelText, pending && styles.switchPending]} numberOfLines={1} ellipsizeMode="tail">
        {pending ? `${model}…` : model}
      </Text>
      {onPress ? <Feather name="chevron-down" size={13} color={color.muted} style={styles.modelChevron} /> : null}
    </>
  );
  if (!onPress) {
    return (
      <View style={styles.modelButton} accessible accessibilityRole="text" accessibilityLabel={`${kind} ${model}`}>
        {body}
      </View>
    );
  }
  return (
    <Pressable
      onPress={onPress}
      disabled={disabled}
      hitSlop={6}
      style={({ pressed }) => [styles.modelButton, pressed && styles.modelButtonPressed]}
      accessibilityRole="button"
      accessibilityLabel={
        pending ? `Switching ${kind.toLowerCase()} to ${model}` : `${kind} ${model}. Switch ${kind.toLowerCase()}`
      }
      accessibilityState={{ disabled, busy: pending }}
    >
      {body}
    </Pressable>
  );
}

/**
 * Confirms a model switch the CLI also saves as its default. The sentence
 * names the agent, because "the default" means nothing without saying whose.
 */
/**
 * A name of your own for this session, everywhere it shows: on the Mac,
 * here and in Agentman's chat. The agent keeps its own; a renamed session
 * offers it back.
 */
function RenameNote({
  value,
  ownName,
  error,
  saving,
  disabled,
  onChange,
  onCancel,
  onSave,
  onUseOwnName,
}: {
  value: string;
  ownName?: string;
  error: string;
  saving: boolean;
  disabled: boolean;
  onChange(text: string): void;
  onCancel(): void;
  onSave(): void;
  onUseOwnName(): void;
}) {
  const styles = useStyles(makeStyles);
  const { color } = useTheme();
  const empty = value.trim().length === 0;
  const blocked = disabled || saving;
  return (
    <View style={[styles.note, styles.switchConfirm]} accessibilityLiveRegion="polite">
      <TextInput
        selectionColor={color.needsYou}
        style={styles.renameInput}
        value={value}
        onChangeText={onChange}
        autoFocus
        selectTextOnFocus
        maxLength={80}
        returnKeyType="done"
        onSubmitEditing={() => {
          if (!empty && !blocked) onSave();
        }}
        editable={!saving}
        placeholder="Name this session"
        placeholderTextColor={color.faint}
        accessibilityLabel="Session name"
      />
      {error ? <Text style={styles.renameError}>{error}</Text> : null}
      <View style={styles.switchConfirmButtons}>
        {ownName ? (
          <MotionPressable
            onPress={onUseOwnName}
            disabled={blocked}
            style={[styles.renameOwn, blocked && styles.switchButtonDisabled]}
            accessibilityRole="button"
            accessibilityLabel={`Use the agent's own name, ${ownName}`}
          >
            <Text style={styles.renameOwnLabel} numberOfLines={1}>
              Use “{ownName}”
            </Text>
          </MotionPressable>
        ) : null}
        <MotionPressable
          onPress={onCancel}
          style={[styles.switchButton, styles.switchButtonSecondary]}
          accessibilityRole="button"
        >
          <Text style={styles.switchButtonLabel}>Cancel</Text>
        </MotionPressable>
        <MotionPressable
          onPress={onSave}
          disabled={empty || blocked}
          style={[styles.switchButton, styles.switchButtonPrimary, (empty || blocked) && styles.switchButtonDisabled]}
          accessibilityRole="button"
          accessibilityLabel="Save the name"
          accessibilityState={{ disabled: empty || blocked, busy: saving }}
        >
          {saving ? (
            <ActivityIndicator size="small" color={color.onInverse} />
          ) : (
            <Text style={[styles.switchButtonLabel, styles.switchButtonLabelPrimary]}>Save</Text>
          )}
        </MotionPressable>
      </View>
    </View>
  );
}

function SwitchConfirmNote({
  warning,
  value,
  disabled,
  onCancel,
  onConfirm,
}: {
  warning: string;
  value: string;
  disabled: boolean;
  onCancel(): void;
  onConfirm(): void;
}) {
  const styles = useStyles(makeStyles);
  const { color } = useTheme();
  return (
    <View style={[styles.note, styles.switchConfirm]} accessibilityLiveRegion="polite">
      <View style={styles.switchConfirmTop}>
        <View style={styles.noteIcon}>
          <Feather name="alert-circle" size={13} color={color.needsYouText} />
        </View>
        <Text style={styles.noteText}>{warning}</Text>
      </View>
      <View style={styles.switchConfirmButtons}>
        <MotionPressable
          onPress={onCancel}
          style={[styles.switchButton, styles.switchButtonSecondary]}
          accessibilityRole="button"
        >
          <Text style={styles.switchButtonLabel}>Cancel</Text>
        </MotionPressable>
        <MotionPressable
          onPress={onConfirm}
          disabled={disabled}
          style={[styles.switchButton, styles.switchButtonPrimary, disabled && styles.switchButtonDisabled]}
          accessibilityRole="button"
          accessibilityLabel={`Switch to ${value}, and make it the default`}
          accessibilityState={{ disabled }}
        >
          <Text style={[styles.switchButtonLabel, styles.switchButtonLabelPrimary]} numberOfLines={1}>
            Switch
          </Text>
        </MotionPressable>
      </View>
    </View>
  );
}

function SwitchErrorNote({ error, onDismiss }: { error: string; onDismiss(): void }) {
  const styles = useStyles(makeStyles);
  const { color } = useTheme();
  return (
    <View style={[styles.note, styles.interruptFailed]} accessibilityRole="alert" accessibilityLiveRegion="polite">
      <View style={styles.noteIcon}>
        <Feather name="alert-circle" size={13} color={color.errorText} />
      </View>
      <Text style={[styles.noteText, { color: color.errorText }]}>{error}</Text>
      <Pressable onPress={onDismiss} hitSlop={10} accessibilityRole="button" accessibilityLabel="Dismiss">
        <Feather name="x-circle" size={16} color={color.faint} />
      </Pressable>
    </View>
  );
}

/** While a session moves to a terminal on the Mac, or back into Agentman. */
function MovingNote({ toTerminal }: { toTerminal: boolean }) {
  const styles = useStyles(makeStyles);
  const { color } = useTheme();
  return (
    <View style={styles.note} accessibilityLiveRegion="polite">
      <View style={styles.noteIcon}>
        <Feather name={toTerminal ? "terminal" : "log-in"} size={13} color={color.muted} />
      </View>
      <Text style={styles.noteText}>
        {toTerminal
          ? "Opening this session in a terminal on your Mac…"
          : "Taking this session over from its terminal…"}
      </Text>
    </View>
  );
}

function ConnectionNote() {
  const styles = useStyles(makeStyles);
  const { color } = useTheme();
  return (
    <View
      style={[styles.note, styles.connectionNote]}
      accessibilityRole="alert"
      accessibilityLiveRegion="polite"
    >
      <View style={styles.noteIcon}>
        <Feather name="wifi-off" size={13} color={color.errorText} />
      </View>
      <Text style={styles.noteText}>
        Your Mac is offline. Answers and turn controls unlock when it
        reconnects.
      </Text>
    </View>
  );
}

function InterruptNote({
  status,
  error,
}: {
  status: "sending" | "delivered" | "queued" | "failed";
  error?: string;
}) {
  const styles = useStyles(makeStyles);
  const { color } = useTheme();
  const failed = status === "failed";
  const text = failed
    ? `Couldn’t stop the turn${error ? `: ${error}` : "."} Use Stop to try again.`
    : status === "delivered"
      ? "Stop signal sent. Waiting for the agent to stop…"
      : "Stopping the current turn…";
  return (
    <View
      style={[styles.note, failed && styles.interruptFailed]}
      accessibilityRole={failed ? "alert" : "text"}
      accessibilityLiveRegion="polite"
    >
      <View style={styles.noteIcon}>
        {status === "sending" ? (
          <ActivityIndicator size="small" color={color.errorText} />
        ) : (
          <Feather
            name="square"
            size={12}
            color={failed ? color.errorText : color.muted}
          />
        )}
      </View>
      <Text style={[styles.noteText, failed && { color: color.errorText }]}>
        {text}
      </Text>
    </View>
  );
}

/**
 * Says how a message will actually be delivered.
 *
 * The three paths are not equally good and the app refuses to imply otherwise:
 * a queued message is not a sent one, and someone who walked away from their
 * desk deserves to know which they are getting before they rely on it.
 */
function DeliveryNote({
  kind,
  inject,
  state,
  resuming,
  resumeError,
}: {
  kind: string;
  inject: string;
  state: string;
  resuming: boolean;
  resumeError: string;
}) {
  const styles = useStyles(makeStyles);
  const { color } = useTheme();
  if (inject === "tmux" || inject === "api") return null;

  let text: string;
  if (resuming) {
    // Reopening replaces the old advice entirely. Telling someone to run
    // `am claude` on a Mac they are not sitting at was never useful, and it
    // is now describing something already happening.
    text = "Reopening this session on your Mac…";
  } else if (resumeError) {
    text = resumeError.charAt(0).toUpperCase() + resumeError.slice(1);
  } else if (inject === "hook") {
    text =
      state === "busy"
        ? "Messages wait until this turn ends — it can't be interrupted."
        : "Messages are delivered after the current turn finishes.";
  } else if (kind === "cursor") {
    text =
      "Cursor IDE chats are read-only here. Continue in the IDE on your Mac.";
  } else if (kind === "cursor-cli") {
    text =
      "Start Cursor Agent CLI with am cursor to send this chat messages remotely.";
  } else if (kind === "muse" && state !== "ended") {
    // Muse lets one client drive a session at a time: a terminal has it.
    text = "Open in a terminal on your Mac. Close it there to send from here.";
  } else if (kind === "claude" || kind === "codex" || kind === "kiro" || kind === "antigravity") {
    text = `Start this session with am ${kind} to send it messages.`;
  } else {
    text =
      "This session is read-only on mobile. Continue it on your Mac.";
  }

  return (
    <View style={styles.note}>
      <View style={styles.noteIcon}>
        <Feather name="info" size={13} color={color.muted} />
      </View>
      <Text style={styles.noteText}>{text}</Text>
    </View>
  );
}

function MessageRow({
  message,
  cwd,
  liveLimit,
  fresh,
  onCopied,
}: {
  message: Message;
  cwd: string;
  /** This is the usage-limit notice still in force. */
  liveLimit: boolean;
  fresh: boolean;
  onCopied(): void;
}) {
  const styles = useStyles(makeStyles);
  if (!showsInFeed(message)) return null;
  if (message.role === "tool" && message.tool) {
    return (
      <Appear enabled={fresh}>
        <ToolRow message={message} cwd={cwd} standalone />
      </Appear>
    );
  }

  if (message.role === "user") {
    if (isCompactionSummary(message.text ?? "")) {
      return <FoldedSummary text={message.text ?? ""} fresh={fresh} />;
    }
    return (
      <SentMessage
        sessionId={message.sessionId}
        text={message.text ?? ""}
        attached={message.images}
        fresh={fresh}
        onCopied={onCopied}
      />
    );
  }

  if (message.role === "system") {
    if (message.notice === "handoff") {
      return (
        <Appear enabled={fresh}>
          <HandoffRow text={message.text ?? ""} handoff={message.handoff} />
        </Appear>
      );
    }
    if (message.notice === "limit" && !liveLimit) {
      return (
        <Appear enabled={fresh}>
          <NoticeRow text="Usage limit reached" />
        </Appear>
      );
    }
    if (message.notice === "limit" || message.notice === "error") {
      return (
        <Appear enabled={fresh}>
          <TurnNotice text={message.text ?? ""} limit={message.notice === "limit"} />
        </Appear>
      );
    }
    return (
      <Appear enabled={fresh}>
        <NoticeRow text={message.text ?? ""} />
      </Appear>
    );
  }

  return (
    <Appear enabled={fresh}>
      <View style={styles.assistantRow}>
        {message.isSidechain && <Text style={styles.sidechain}>subagent</Text>}
        {/* Agents write markdown constantly — backticked paths, fenced diffs,
            bulleted change lists. Rendering the source would mean reading
            `**done**` and counting backticks on a phone. */}
        <Markdown>{message.text ?? ""}</Markdown>
      </View>
    </Appear>
  );
}

/**
 * Find in one conversation, under its header: the words, which match is
 * shown of how many, the one before and the next. The Mac finds them in the
 * whole conversation, not just what the phone has loaded.
 */
function FindBar({
  finding,
  onChange,
  onStep,
  onClose,
}: {
  finding: Finding;
  onChange(query: string): void;
  onStep(delta: number): void;
  onClose(): void;
}) {
  const styles = useStyles(makeStyles);
  const { color } = useTheme();
  const searched = finding.searched !== null;
  const none = searched && finding.matches.length === 0;
  const count = finding.problem
    ? "!"
    : !searched
      ? "–"
      : none
        ? "0/0"
        : `${finding.index === null ? "–" : finding.index + 1}/${finding.matches.length}`;
  return (
    <ContentColumn style={styles.findBar}>
      <Feather name="search" size={15} color={color.muted} />
      <TextInput
        selectionColor={color.needsYou}
        value={finding.query}
        onChangeText={onChange}
        placeholder="Find in conversation"
        placeholderTextColor={color.faint}
        style={styles.findInput}
        autoFocus={!finding.query}
        returnKeyType="search"
        onSubmitEditing={() => onStep(1)}
        autoCorrect={false}
        autoCapitalize="none"
        accessibilityLabel="Find in conversation"
      />
      <Text
        style={[styles.findCount, (none || finding.problem) && { color: color.errorText }]}
        accessibilityLabel={finding.problem ?? undefined}
      >
        {count}
      </Text>
      <MotionPressable hitSlop={8} onPress={() => onStep(-1)} disabled={finding.matches.length === 0}
        accessibilityRole="button" accessibilityLabel="Previous match">
        <Feather name="chevron-up" size={20} color={finding.matches.length ? color.text : color.faint} />
      </MotionPressable>
      <MotionPressable hitSlop={8} onPress={() => onStep(1)} disabled={finding.matches.length === 0}
        accessibilityRole="button" accessibilityLabel="Next match">
        <Feather name="chevron-down" size={20} color={finding.matches.length ? color.text : color.faint} />
      </MotionPressable>
      <MotionPressable hitSlop={8} onPress={onClose} accessibilityRole="button" accessibilityLabel="Close find">
        <Feather name="x" size={18} color={color.muted} />
      </MotionPressable>
    </ContentColumn>
  );
}

/**
 * How long a message has to be held before its menu opens. Long enough that a
 * scroll which starts on a bubble never opens it; short enough not to feel
 * like waiting.
 */
const HOLD_MS = 350;

/**
 * A message that can be held to lift it out of the conversation.
 *
 * Measures the message where it sits, so the menu can lift it from exactly
 * there. A keyboard that is up is put away first and the message measured
 * once it has gone: measured mid-slide, the lifted copy would land where the
 * message was a moment earlier rather than where it ends up.
 */
function useHeldMessage() {
  const ref = useRef<ComponentRef<typeof View>>(null);
  const [anchor, setAnchor] = useState<Frame | null>(null);

  const open = useCallback(() => {
    const measure = () =>
      ref.current?.measureInWindow((x, y, width, height) => {
        if (!width || !height) return;
        // A firmer tap than a button press: something came up out of the
        // page, which is what this weight of haptic means elsewhere on iOS.
        void Haptics.impactAsync(Haptics.ImpactFeedbackStyle.Medium).catch(() => {});
        setAnchor({ x, y, width, height });
      });
    if (Keyboard.isVisible()) {
      const hidden = Keyboard.addListener("keyboardDidHide", () => {
        hidden.remove();
        measure();
      });
      Keyboard.dismiss();
    } else {
      measure();
    }
  }, []);
  const close = useCallback(() => setAnchor(null), []);
  return { ref, anchor, open, close };
}

/** Copy a message, and let the screen say so — a clipboard write is silent. */
function copyMessage(text: string, onCopied: () => void) {
  if (!text) return;
  void Clipboard.setStringAsync(text)
    .then(() => {
      void Haptics.notificationAsync(Haptics.NotificationFeedbackType.Success).catch(() => {});
      onCopied();
    })
    .catch(() => {});
}

/** What can be done with a message you sent. */
function sentMessageActions(text: string, onCopied: () => void): MessageMenuItem[] {
  return [
    { key: "copy", label: "Copy", icon: "copy", onPress: () => copyMessage(text, onCopied) },
    {
      // For when the prompt is wanted somewhere other than the clipboard:
      // a note, a different agent, a message to someone.
      key: "share",
      label: "Share…",
      icon: "share",
      onPress: () => void Share.share({ message: text }).catch(() => {}),
    },
  ];
}

/** The summary Claude Code writes when it compacts a conversation, which
 *  arrives as a message from the user. */
function isCompactionSummary(text: string): boolean {
  return text.startsWith("This session is being continued from a previous conversation");
}

/** Claude's summary of a compacted conversation: one quiet line, opened to
 *  read it. It is the agent's note to itself, not something the user said. */
function FoldedSummary({ text, fresh }: { text: string; fresh: boolean }) {
  const styles = useStyles(makeStyles);
  const { color } = useTheme();
  const [open, setOpen] = useState(false);
  return (
    <Appear enabled={fresh}>
      <Pressable
        onPress={() => setOpen((value) => !value)}
        style={styles.summaryHeader}
        accessibilityRole="button"
        accessibilityState={{ expanded: open }}
      >
        <Feather name="align-left" size={13} color={color.muted} />
        <Text style={styles.summaryLabel}>Summary of the earlier conversation</Text>
        <Feather name={open ? "chevron-down" : "chevron-right"} size={13} color={color.faint} />
      </Pressable>
      {open ? <Text style={styles.summaryText}>{text}</Text> : null}
    </Appear>
  );
}

function SentMessage({
  sessionId,
  text: message,
  attached,
  fresh,
  onCopied,
}: {
  sessionId: string;
  text: string;
  /** Pictures the agent's record of the message says went with it. */
  attached?: string[];
  fresh: boolean;
  onCopied(): void;
}) {
  const styles = useStyles(makeStyles);
  const held = useHeldMessage();
  // What the Mac sent along with it shows as chips, not pages of text.
  const context = useMemo(() => splitSentContext(message), [message]);
  // Images sent with it show as pictures, not as the paths the agent got.
  const { images, files, text } = useMemo(() => sentMessageParts(context.text, attached), [context.text, attached]);
  const quoted = useMemo(() => parseQuotedMessage(text), [text]);
  return (
    <Appear enabled={fresh}>
      {(context.handoff || context.references.length > 0) && (
        <SentContextChips handoff={context.handoff} references={context.references} />
      )}
      {images.length > 0 && <SentImages sessionId={sessionId} paths={images} />}
      {files.length > 0 && <SentFileChips paths={files} />}
      {/* The bubble itself is the target, so holding the space beside it does
          nothing. A plain Pressable rather than MotionPressable: a tap does
          nothing here, and shrinking on one would promise an action that is
          not there. */}
      {text.length > 0 && (
      <Pressable
        ref={held.ref}
        onLongPress={held.open}
        delayLongPress={HOLD_MS}
        // Hidden while its lifted copy is up, or the blur shows a ghost of it.
        style={[styles.userRow, held.anchor && styles.heldSource]}
        accessibilityRole="text"
        accessibilityHint="Touch and hold for options."
        accessibilityActions={[{ name: "copy", label: "Copy" }]}
        onAccessibilityAction={(event) =>
          event.nativeEvent.actionName === "copy" && copyMessage(text, onCopied)
        }
      >
        {quoted ? (
          <View style={styles.bubbleQuoteWrap}>
            <View style={styles.quoteChip}>
              <View style={styles.quoteChipDot} />
              <Text style={styles.quoteChipText} numberOfLines={1}>
                {formatLocationPill(quoted.path, quoted.startLine, quoted.endLine)}
              </Text>
            </View>
            {quoted.body ? (
              <Text style={styles.userText}><Marked text={quoted.body} /></Text>
            ) : null}
          </View>
        ) : (
          <Text style={styles.userText}><Marked text={text} /></Text>
        )}
      </Pressable>
      )}
      <MessageMenu
        anchor={held.anchor}
        items={sentMessageActions(text, onCopied)}
        onClose={held.close}
        bubbleStyle={styles.userRow}
      >
        <Text style={styles.userText}>{text}</Text>
      </MessageMenu>
    </Appear>
  );
}

/**
 * What a message an agent is holding says under it. Claude and Antigravity
 * hold one until the turn ends; Codex and OpenCode only until the step under
 * way does, which the words say, so a wait of seconds isn't read as minutes.
 */
function pendingLabel(kind: string, state: string): string | undefined {
  const name = { claude: "Claude", antigravity: "Antigravity", codex: "Codex", opencode: "OpenCode" }[kind];
  if (!name) return undefined;
  if (state === "waiting_input") return `Pending · ${name} reads it once you answer`;
  if (state !== "busy") return undefined;
  return kind === "codex" || kind === "opencode"
    ? `Pending · ${name} reads it after this step`
    : `Pending · ${name} is working`;
}

function PendingRow({
  pending,
  waitingLabel,
  onSendNow,
  sendingNow,
  onDismiss,
  onCopied,
}: {
  pending: PendingSend;
  /** Set while the agent is holding this message until its step ends: said
   *  under it in place of "Sent", and nothing to dismiss until it is read. */
  waitingLabel?: string;
  /** Sends everything the agent is holding now (Ctrl-X Ctrl-S at the Mac).
   *  Absent where the agent can't be told to. */
  onSendNow?: () => void;
  sendingNow?: boolean;
  onDismiss: (clientId: string) => void;
  onCopied(): void;
}) {
  const styles = useStyles(makeStyles);
  const { color } = useTheme();
  const held = useHeldMessage();
  const failed = pending.status === "failed";
  const queued = pending.status === "queued";
  const delivered = pending.status === "delivered";
  const waiting = delivered && waitingLabel !== undefined;
  const dismissable = failed || (delivered && !waiting);

  const actions = sentMessageActions(pending.text, onCopied);
  if (dismissable) {
    actions.push({
      key: "dismiss",
      label: "Dismiss",
      icon: "x",
      onPress: () => onDismiss(pending.clientId),
    });
  }

  const status =
    pending.status === "sending"
      ? "Sending…"
      : queued
        ? "Queued — arrives when this turn ends"
        : failed
          ? `Didn't send${pending.error ? `: ${pending.error}` : ""} · tap to dismiss`
          : waiting
            ? waitingLabel
            : delivered
              ? "Sent · syncing…"
              : "";
  const sendNow = waiting && onSendNow;
  // Files sent with it read as their names, as they will once it lands.
  const sent = splitSentMessage(pending.text);
  const body = (
    <>
      {sent.files.length > 0 ? <SentFileChips paths={sent.files} /> : null}
      {sent.text ? <Text style={[styles.userText, sendNow && styles.pendingFaded]}>{sent.text}</Text> : null}
      {sendNow ? (
        <View style={styles.pendingFooter}>
          <Text style={[styles.pendingStatus, styles.pendingFooterLabel, styles.pendingFaded]} numberOfLines={2}>
            {status}
          </Text>
          {/* Plain words rather than a button: the bubble is the thing being
              read, and this is a quiet way to hurry it. It sends the whole
              queue, as the keys at the Mac do, not just this one. */}
          <Pressable
            onPress={onSendNow}
            disabled={sendingNow}
            hitSlop={10}
            style={({ pressed }) => [styles.sendNow, (pressed || sendingNow) && styles.sendNowPressed]}
            accessibilityRole="button"
            accessibilityLabel="Send now"
            accessibilityHint="Sends every waiting message now instead of when this step ends"
            accessibilityState={{ disabled: sendingNow, busy: sendingNow }}
          >
            <Text style={styles.sendNowText}>{sendingNow ? "Sending…" : "Send now"}</Text>
          </Pressable>
        </View>
      ) : (
        <Text style={[styles.pendingStatus, failed && { color: color.errorText }]}>{status}</Text>
      )}
    </>
  );
  // With Send now in it the bubble keeps full strength and only its words
  // fade: faded, Send now would read as something that can't be pressed.
  const bubble = [styles.userRow, !sendNow && styles.pendingRow, failed && styles.pendingFailed];

  return (
    <>
      <Pressable
        ref={held.ref}
        // Held works in every state, tap only once it can dismiss: a message
        // that failed or is stuck sending is the one you most want to copy
        // and try again.
        onPress={() => dismissable && onDismiss(pending.clientId)}
        onLongPress={held.open}
        delayLongPress={HOLD_MS}
        style={({ pressed }) => [
          ...bubble,
          pressed && dismissable && styles.pendingPressed,
          held.anchor && styles.heldSource,
        ]}
        accessibilityRole={dismissable ? "button" : "text"}
        accessibilityHint={
          dismissable ? "Double tap to dismiss. Touch and hold for options." : "Touch and hold for options."
        }
        accessibilityActions={[{ name: "copy", label: "Copy" }]}
        onAccessibilityAction={(event) =>
          event.nativeEvent.actionName === "copy" && copyMessage(pending.text, onCopied)
        }
      >
        {body}
      </Pressable>
      <MessageMenu anchor={held.anchor} items={actions} onClose={held.close} bubbleStyle={bubble}>
        {body}
      </MessageMenu>
    </>
  );
}

const makeSiteStyles = (c: Palette) =>
  StyleSheet.create({
    page: { flex: 1, backgroundColor: c.paper },
    keyboardAvoider: { flex: 1 },
    feed: { flex: 1 },
    findBar: {
      flexDirection: "row",
      alignItems: "center",
      gap: space.md,
      paddingHorizontal: space.lg,
      paddingVertical: space.sm,
      borderBottomWidth: StyleSheet.hairlineWidth,
      borderBottomColor: c.line,
      backgroundColor: c.surface,
    },
    findInput: {
      flex: 1,
      ...font.sans,
      fontSize: size.body,
      color: c.text,
      paddingVertical: space.xs,
    },
    findCount: { ...font.mono, fontSize: size.caption, color: c.muted, minWidth: 34, textAlign: "right" },

    // Top-aligned: the controls row makes the body three lines tall, and
    // centred buttons ended up beside the folder instead of the title.
    header: {
      flexDirection: "row",
      alignItems: "flex-start",
      gap: space.xs,
      paddingHorizontal: space.md,
      paddingTop: space.xs,
      paddingBottom: space.sm,
    },
    // No circle and no border: the chevron is unmistakable on its own, and the
    // chrome around it was pushing the title a quarter of the way across the
    // row before it started.
    backButton: {
      width: 30,
      // The logo's height, so the chevron sits level with its middle.
      height: 38,
      alignItems: "center",
      justifyContent: "center",
    },
    iconButton: {
      width: 40,
      height: 40,
      // Centred on the logo, like the back button: a point taller than it,
      // so a point above it.
      marginTop: -1,
      borderRadius: radius.pill,
      alignItems: "center",
      justifyContent: "center",
      backgroundColor: c.surface,
      ...edged(c, 2),
    },
    // Spans the title and the line under it, as an avatar does beside a
    // name, so it sits level with both rather than with one.
    agentTile: {
      width: 38,
      height: 38,
      marginRight: space.xs,
      borderRadius: radius.md,
      overflow: "hidden",
      alignItems: "center",
      justifyContent: "center",
      backgroundColor: c.fill,
    },
    headerBody: { flex: 1 },
    // Full width rather than indented under the title. It is a banner about
    // the session, not another line of the header's text, and inset it read as
    // a stray tab stop.
    workspaceBar: { paddingHorizontal: space.md, paddingBottom: space.sm },
    workspaceButton: {
      flexDirection: "row",
      alignItems: "center",
      gap: space.sm,
      minHeight: 38,
      paddingHorizontal: space.md,
      borderRadius: radius.md,
      backgroundColor: c.surface,
      ...edged(c, 2),
    },
    workspaceLabel: {
      flex: 1,
      color: c.text,
      ...font.sansMedium,
      fontSize: size.caption,
    },
    // A count on the overflow control, so a running server is still visible
    // without opening anything: it is a fact about the session, not an action.
    serverDot: {
      position: "absolute",
      top: 0,
      right: 0,
      minWidth: 15,
      height: 15,
      borderRadius: 8,
      paddingHorizontal: 3,
      alignItems: "center",
      justifyContent: "center",
      backgroundColor: c.working,
    },
    serverDotText: {
      ...font.sansMedium,
      fontSize: scaled(9.5),
      lineHeight: scaled(12),
      color: "#FFFFFF",
    },
    // The same badge as the server count, in the colour that asks for a tap:
    // a review is the agent waiting on you.
    reviewBadge: {
      position: "absolute",
      top: 0,
      right: 0,
      minWidth: 15,
      height: 15,
      borderRadius: 8,
      paddingHorizontal: 3,
      alignItems: "center",
      justifyContent: "center",
      backgroundColor: c.needsYou,
    },
    reviewBadgeText: {
      ...font.sansMedium,
      fontSize: scaled(9.5),
      lineHeight: scaled(12),
      color: c.onAccent,
    },
    title: heading(c, scaled(17)),
    subtitleRow: { flexDirection: "row", alignItems: "center", marginTop: 2 },
    subtitle: {
      ...font.sans,
      fontSize: size.label,
      color: c.muted,
    },
    // The model holds its width and the path gives way. Without the explicit
    // 0 both shrink, and you end up with two half-truncated facts instead of
    // one whole one.
    subtitleModel: { flexShrink: 0 },
    subtitlePath: { flexShrink: 1 },
    parentLink: { flexDirection: "row", alignItems: "center", gap: 5, flexShrink: 1 },
    // Gives way with the path when the row runs out, and inside it the mode
    // name gives way first: the percentage is the part worth keeping whole.
    // Starts under the logo, past the screen edge and the back button, so
    // the logo, the title and the chips read as one block.
    // A fact, not a control: outlined rather than filled, and quieter.
    switchPressed: { opacity: 0.6 },
    // On its way: the value being switched to, in the working colour.
    switchPending: { color: c.workingText },
    switchConfirm: { flexDirection: "column", alignItems: "stretch", gap: space.sm },
    renameInput: {
      ...font.sans,
      fontSize: size.body,
      color: c.text,
      minHeight: 40,
      paddingHorizontal: space.md,
      paddingVertical: 8,
      borderRadius: radius.md,
      backgroundColor: c.surface,
    },
    renameError: { ...font.sans, fontSize: size.caption, lineHeight: scaled(18), color: c.errorText },
    renameOwn: { flexShrink: 1, minHeight: 36, justifyContent: "center", paddingHorizontal: space.sm, marginRight: "auto" },
    renameOwnLabel: { ...font.sansMedium, fontSize: size.caption, color: c.muted },
    switchConfirmTop: { flexDirection: "row", alignItems: "center", gap: 10 },
    switchConfirmButtons: { flexDirection: "row", justifyContent: "flex-end", gap: space.sm },
    switchButton: {
      minHeight: 36,
      minWidth: 84,
      paddingHorizontal: space.lg,
      borderRadius: radius.pill,
      alignItems: "center",
      justifyContent: "center",
    },
    switchButtonPrimary: { backgroundColor: c.inverse },
    switchButtonSecondary: { backgroundColor: c.surface, ...edged(c, 2) },
    switchButtonDisabled: { opacity: 0.4 },
    switchButtonLabel: { ...font.sansBold, fontSize: size.caption, color: c.text },
    switchButtonLabelPrimary: { color: c.onInverse },
    // No box around it. This was a 28pt touch target from when the dot was a
    // control in the top row; on a line of text it centred a six point dot in
    // twenty-eight, which pushed it clear of the title's left edge. It is a
    // fact now, not a control, so it occupies exactly itself and starts where
    // the title starts.
    stateDot: { marginRight: 6 },
    stateLine: { flexDirection: "row", alignItems: "center", gap: 5, flexShrink: 0 },
    stateDotSmall: { width: 6, height: 6, borderRadius: 3 },
    folderBadge: { width: 16, height: 16, marginRight: 6, alignItems: "center", justifyContent: "center" },

    note: {
      flexDirection: "row",
      alignItems: "center",
      gap: 10,
      marginHorizontal: space.lg,
      marginBottom: space.sm,
      paddingHorizontal: space.md,
      paddingVertical: 10,
      borderRadius: radius.lg,
      backgroundColor: c.cream,
      ...edged(c),
    },
    noteIcon: {
      width: 24,
      height: 24,
      borderRadius: 8,
      alignItems: "center",
      justifyContent: "center",
      backgroundColor: c.surface,
    },
    noteText: {
      flex: 1,
      ...font.sans,
      fontSize: size.caption,
      lineHeight: scaled(18),
      color: c.textSecondary,
    },
    connectionNote: { backgroundColor: c.errorWash },
    interruptFailed: { backgroundColor: c.errorWash },

    // Inverted, so paddingTop is the gap under the newest row. Without it the
    // last message sits behind the composer and gets clipped.
    list: {
      alignSelf: "center",
      width: "100%",
      maxWidth: layout.contentMax,
      padding: space.lg,
      paddingTop: space.md,
      gap: 18,
    },
    spinner: { marginVertical: space.lg },
    startOfSession: {
      ...eyebrow(c),
      color: c.faint,
      textAlign: "center",
      marginBottom: space.lg,
    },
    emptyFeed: {
      ...font.sans,
      fontSize: size.body,
      color: c.faint,
      textAlign: "center",
      marginTop: space.xxl,
    },

    // The user's own words get a bubble; the agent's sit on the page. That is
    // enough to tell them apart without turning a transcript into a chat app.
    userRow: {
      alignSelf: "flex-end",
      maxWidth: "84%",
      backgroundColor: c.bubble,
      borderRadius: 18,
      paddingHorizontal: 15,
      paddingVertical: 10,
    },
    userText: {
      ...font.sans,
      fontSize: size.reading,
      color: c.text,
      lineHeight: scaled(23),
    },
    summaryHeader: { flexDirection: "row", alignItems: "center", gap: 7, paddingVertical: 4 },
    summaryLabel: { ...font.sans, fontSize: size.caption, color: c.muted },
    summaryText: {
      ...font.sans,
      fontSize: size.caption,
      lineHeight: scaled(19),
      color: c.muted,
      marginTop: 6,
    },
    // The message in the list while its lifted copy is showing.
    heldSource: { opacity: 0 },
    pendingPressed: { opacity: 0.85 },

    assistantRow: { gap: space.xs },
    sidechain: {
      alignSelf: "flex-start",
      ...font.sansBold,
      fontSize: scaled(11),
      color: c.muted,
      backgroundColor: c.fill,
      borderRadius: radius.pill,
      overflow: "hidden",
      paddingHorizontal: space.sm,
      paddingVertical: 2,
    },

    systemText: {
      ...font.sans,
      fontSize: size.caption,
      color: c.faint,
      textAlign: "center",
    },

    pendingRow: { opacity: 0.7 },
    pendingFaded: { opacity: 0.7 },
    pendingFooter: { flexDirection: "row", alignItems: "center", gap: space.sm, marginTop: space.xs },
    pendingFooterLabel: { flexShrink: 1, marginTop: 0 },
    sendNow: { justifyContent: "center" },
    sendNowPressed: { opacity: 0.5 },
    sendNowText: { ...font.sansMedium, fontSize: size.label, color: c.workingText },
    pendingFailed: { opacity: 1, backgroundColor: c.errorWash },
    pendingStatus: {
      ...font.sans,
      fontSize: size.label,
      color: c.muted,
      marginTop: space.xs,
    },

    thinking: { paddingTop: space.sm },
    composerShell: { backgroundColor: c.paper },
    composer: { paddingHorizontal: space.lg, paddingTop: space.sm },
    // Input and send share one container, so the send button reads as part of
    // the field instead of sitting next to it. The text has the full width
    // and the controls a row of their own under it, as in Claude's and
    // ChatGPT's apps: beside the text, the model's name would take the room
    // a sentence needs.
    field: {
      backgroundColor: c.surface,
      borderRadius: 20,
      ...edged(c, 3),
      paddingLeft: 6,
      paddingRight: 6,
      paddingTop: 4,
      paddingBottom: 6,
    },
    fieldFocused: {},
    fieldDisabled: { opacity: 0.55 },
    // Inset so the text starts where the + under it does.
    input: {
      minHeight: 38,
      maxHeight: 120,
      paddingHorizontal: 10,
      paddingTop: space.sm,
      paddingBottom: space.xs,
      ...font.sans,
      fontSize: size.body,
      color: c.text,
    },
    // Thumbnails square off the pill: a row of 64pt pictures inside a fully
    // rounded container loses its corners to the radius.
    fieldWithImages: {
      borderRadius: radius.lg,
      paddingTop: space.sm,
      paddingLeft: space.sm,
    },
    toolbar: { flexDirection: "row", alignItems: "center", gap: space.xs, minWidth: 0 },
    modelSlot: {
      flex: 1,
      minWidth: 0,
      flexDirection: "row",
      alignItems: "center",
      justifyContent: "flex-end",
    },
    modelSlotFilled: { minWidth: 76 },
    modelButton: {
      flexDirection: "row",
      alignItems: "center",
      gap: 4,
      height: 32,
      maxWidth: "100%",
      minWidth: 0,
      flexShrink: 1,
      paddingHorizontal: 7,
      borderRadius: radius.pill,
    },
    modelButtonPressed: { backgroundColor: c.fill },
    modelIcon: { flexShrink: 0 },
    modelChevron: { flexShrink: 0 },
    modelText: { flexShrink: 1, minWidth: 0, ...font.sansMedium, fontSize: scaled(13), color: c.muted },
    contextText: { flexShrink: 0, ...font.sans, fontSize: scaled(12), color: c.faint, fontVariant: ["tabular-nums"] },
    // A wrapper so the long press has something to land on: the gesture cannot
    // be attached to the TextInput itself without swallowing taps that should
    // place the caret.
    inputWrap: {},
    attachError: {
      ...font.sans,
      fontSize: size.label,
      color: c.errorText,
      paddingHorizontal: space.md,
      paddingBottom: space.xs,
    },
    // Square and unfilled against the send button's filled circle: one is the
    // action, the other is a way of adding to it.
    attach: {
      width: 34,
      height: 34,
      borderRadius: radius.md,
      alignItems: "center",
      justifyContent: "center",
      flexShrink: 0,
    },
    // The site's orange, the one colour that asks for a tap.
    send: {
      width: 36,
      height: 36,
      borderRadius: radius.pill,
      backgroundColor: c.flood,
      alignItems: "center",
      justifyContent: "center",
      flexShrink: 0,
    },
    sendDisabled: { backgroundColor: c.fillStrong },
  });

const makeClassicStyles = (c: Palette) =>
  StyleSheet.create({
    page: { flex: 1, backgroundColor: c.paper },
    keyboardAvoider: { flex: 1 },
    feed: { flex: 1 },
    findBar: {
      flexDirection: "row",
      alignItems: "center",
      gap: space.md,
      paddingHorizontal: space.lg,
      paddingVertical: space.sm,
      borderBottomWidth: StyleSheet.hairlineWidth,
      borderBottomColor: c.line,
      backgroundColor: c.surface,
    },
    findInput: {
      flex: 1,
      ...font.sans,
      fontSize: size.body,
      color: c.text,
      paddingVertical: space.xs,
    },
    findCount: { ...font.mono, fontSize: size.caption, color: c.muted, minWidth: 34, textAlign: "right" },

    // Top-aligned: the controls row makes the body three lines tall, and
    // centred buttons ended up beside the folder instead of the title.
    header: {
      flexDirection: "row",
      alignItems: "flex-start",
      gap: space.xs,
      paddingHorizontal: space.md,
      paddingTop: space.xs,
      paddingBottom: space.sm,
    },
    // No circle and no border: the chevron is unmistakable on its own, and the
    // chrome around it was pushing the title a quarter of the way across the
    // row before it started.
    backButton: {
      width: 30,
      // The logo's height, so the chevron sits level with its middle.
      height: 38,
      alignItems: "center",
      justifyContent: "center",
    },
    iconButton: {
      width: 40,
      height: 40,
      // Centred on the logo, like the back button: a point taller than it,
      // so a point above it.
      marginTop: -1,
      borderRadius: radius.pill,
      alignItems: "center",
      justifyContent: "center",
      backgroundColor: c.surface,
      borderWidth: 1,
      borderColor: c.line,
    },
    // Spans the title and the line under it, as an avatar does beside a
    // name, so it sits level with both rather than with one.
    agentTile: {
      width: 38,
      height: 38,
      marginRight: space.xs,
      borderRadius: radius.md,
      overflow: "hidden",
      alignItems: "center",
      justifyContent: "center",
      backgroundColor: c.fill,
    },
    headerBody: { flex: 1 },
    // Full width rather than indented under the title. It is a banner about
    // the session, not another line of the header's text, and inset it read as
    // a stray tab stop.
    workspaceBar: { paddingHorizontal: space.md, paddingBottom: space.sm },
    workspaceButton: {
      flexDirection: "row",
      alignItems: "center",
      gap: space.sm,
      minHeight: 38,
      paddingHorizontal: space.md,
      borderRadius: radius.md,
      backgroundColor: c.surface,
      borderWidth: 1,
      borderColor: c.line,
    },
    workspaceLabel: {
      flex: 1,
      color: c.text,
      ...font.sansMedium,
      fontSize: size.caption,
    },
    // A count on the overflow control, so a running server is still visible
    // without opening anything: it is a fact about the session, not an action.
    serverDot: {
      position: "absolute",
      top: 0,
      right: 0,
      minWidth: 15,
      height: 15,
      borderRadius: 8,
      paddingHorizontal: 3,
      alignItems: "center",
      justifyContent: "center",
      backgroundColor: c.working,
    },
    serverDotText: {
      ...font.sansMedium,
      fontSize: scaled(9.5),
      lineHeight: scaled(12),
      color: "#FFFFFF",
    },
    // The same badge as the server count, in the colour that asks for a tap:
    // a review is the agent waiting on you.
    reviewBadge: {
      position: "absolute",
      top: 0,
      right: 0,
      minWidth: 15,
      height: 15,
      borderRadius: 8,
      paddingHorizontal: 3,
      alignItems: "center",
      justifyContent: "center",
      backgroundColor: c.needsYou,
    },
    reviewBadgeText: {
      ...font.sansMedium,
      fontSize: scaled(9.5),
      lineHeight: scaled(12),
      color: c.onAccent,
    },
    title: {
      ...font.sansMedium,
      fontSize: scaled(16),
      color: c.text,
    },
    subtitleRow: { flexDirection: "row", alignItems: "center", marginTop: 2 },
    subtitle: {
      ...font.sans,
      fontSize: size.label,
      color: c.muted,
    },
    // The model holds its width and the path gives way. Without the explicit
    // 0 both shrink, and you end up with two half-truncated facts instead of
    // one whole one.
    subtitleModel: { flexShrink: 0 },
    subtitlePath: { flexShrink: 1 },
    parentLink: { flexDirection: "row", alignItems: "center", gap: 5, flexShrink: 1 },
    // Gives way with the path when the row runs out, and inside it the mode
    // name gives way first: the percentage is the part worth keeping whole.
    // Starts under the logo, past the screen edge and the back button, so
    // the logo, the title and the chips read as one block.
    // A fact, not a control: outlined rather than filled, and quieter.
    switchPressed: { opacity: 0.6 },
    // On its way: the value being switched to, in the working colour.
    switchPending: { color: c.workingText },
    switchConfirm: { flexDirection: "column", alignItems: "stretch", gap: space.sm },
    renameInput: {
      ...font.sans,
      fontSize: size.body,
      color: c.text,
      minHeight: 40,
      paddingHorizontal: space.md,
      paddingVertical: 8,
      borderRadius: radius.md,
      backgroundColor: c.surface,
    },
    renameError: { ...font.sans, fontSize: size.caption, lineHeight: scaled(18), color: c.errorText },
    renameOwn: { flexShrink: 1, minHeight: 36, justifyContent: "center", paddingHorizontal: space.sm, marginRight: "auto" },
    renameOwnLabel: { ...font.sansMedium, fontSize: size.caption, color: c.muted },
    switchConfirmTop: { flexDirection: "row", alignItems: "center", gap: 10 },
    switchConfirmButtons: { flexDirection: "row", justifyContent: "flex-end", gap: space.sm },
    switchButton: {
      minHeight: 36,
      minWidth: 84,
      paddingHorizontal: space.lg,
      borderRadius: radius.pill,
      alignItems: "center",
      justifyContent: "center",
    },
    switchButtonPrimary: { backgroundColor: c.inverse },
    switchButtonSecondary: { backgroundColor: c.surface, borderWidth: 1, borderColor: c.fillStrong },
    switchButtonDisabled: { opacity: 0.4 },
    switchButtonLabel: { ...font.sansBold, fontSize: size.caption, color: c.text },
    switchButtonLabelPrimary: { color: c.onInverse },
    // No box around it. This was a 28pt touch target from when the dot was a
    // control in the top row; on a line of text it centred a six point dot in
    // twenty-eight, which pushed it clear of the title's left edge. It is a
    // fact now, not a control, so it occupies exactly itself and starts where
    // the title starts.
    stateDot: { marginRight: 6 },
    stateLine: { flexDirection: "row", alignItems: "center", gap: 5, flexShrink: 0 },
    stateDotSmall: { width: 6, height: 6, borderRadius: 3 },
    folderBadge: { width: 16, height: 16, marginRight: 6, alignItems: "center", justifyContent: "center" },

    note: {
      flexDirection: "row",
      alignItems: "center",
      gap: 10,
      marginHorizontal: space.lg,
      marginBottom: space.sm,
      paddingHorizontal: space.md,
      paddingVertical: 10,
      borderRadius: radius.lg,
      backgroundColor: c.fill,
    },
    noteIcon: {
      width: 24,
      height: 24,
      borderRadius: 8,
      alignItems: "center",
      justifyContent: "center",
      backgroundColor: c.surface,
    },
    noteText: {
      flex: 1,
      ...font.sans,
      fontSize: size.caption,
      lineHeight: scaled(18),
      color: c.textSecondary,
    },
    connectionNote: { backgroundColor: c.errorWash },
    interruptFailed: { backgroundColor: c.errorWash },

    // Inverted, so paddingTop is the gap under the newest row. Without it the
    // last message sits behind the composer and gets clipped.
    list: {
      alignSelf: "center",
      width: "100%",
      maxWidth: layout.contentMax,
      padding: space.lg,
      paddingTop: space.md,
      gap: 18,
    },
    spinner: { marginVertical: space.lg },
    startOfSession: {
      ...font.sans,
      fontSize: size.caption,
      color: c.faint,
      textAlign: "center",
      marginBottom: space.lg,
    },
    emptyFeed: {
      ...font.sans,
      fontSize: size.body,
      color: c.faint,
      textAlign: "center",
      marginTop: space.xxl,
    },

    // The user's own words get a bubble; the agent's sit on the page. That is
    // enough to tell them apart without turning a transcript into a chat app.
    userRow: {
      alignSelf: "flex-end",
      maxWidth: "84%",
      backgroundColor: c.fill,
      borderRadius: 18,
      paddingHorizontal: 15,
      paddingVertical: 10,
    },
    userText: {
      ...font.sans,
      fontSize: size.reading,
      color: c.text,
      lineHeight: scaled(23),
    },
    summaryHeader: { flexDirection: "row", alignItems: "center", gap: 7, paddingVertical: 4 },
    summaryLabel: { ...font.sans, fontSize: size.caption, color: c.muted },
    summaryText: {
      ...font.sans,
      fontSize: size.caption,
      lineHeight: scaled(19),
      color: c.muted,
      marginTop: 6,
    },
    // The message in the list while its lifted copy is showing.
    heldSource: { opacity: 0 },
    pendingPressed: { opacity: 0.85 },

    assistantRow: { gap: space.xs },
    sidechain: {
      alignSelf: "flex-start",
      ...font.sansBold,
      fontSize: scaled(11),
      color: c.muted,
      backgroundColor: c.fill,
      borderRadius: radius.pill,
      overflow: "hidden",
      paddingHorizontal: space.sm,
      paddingVertical: 2,
    },

    systemText: {
      ...font.sans,
      fontSize: size.caption,
      color: c.faint,
      textAlign: "center",
    },

    pendingRow: { opacity: 0.7 },
    pendingFaded: { opacity: 0.7 },
    pendingFooter: { flexDirection: "row", alignItems: "center", gap: space.sm, marginTop: space.xs },
    pendingFooterLabel: { flexShrink: 1, marginTop: 0 },
    sendNow: { justifyContent: "center" },
    sendNowPressed: { opacity: 0.5 },
    sendNowText: { ...font.sansMedium, fontSize: size.label, color: c.workingText },
    pendingFailed: { opacity: 1, backgroundColor: c.errorWash },
    pendingStatus: {
      ...font.sans,
      fontSize: size.label,
      color: c.muted,
      marginTop: space.xs,
    },

    thinking: { paddingTop: space.sm },
    composerShell: { backgroundColor: c.paper },
    composer: { paddingHorizontal: space.lg, paddingTop: space.sm },
    // Input and send share one container, so the send button reads as part of
    // the field instead of sitting next to it. The text has the full width
    // and the controls a row of their own under it, as in Claude's and
    // ChatGPT's apps: beside the text, the model's name would take the room
    // a sentence needs.
    field: {
      backgroundColor: c.surface,
      borderRadius: 20,
      borderWidth: 1,
      borderColor: c.line,
      paddingLeft: 6,
      paddingRight: 6,
      paddingTop: 4,
      paddingBottom: 6,
    },
    fieldFocused: { borderColor: c.fillStrong },
    fieldDisabled: { opacity: 0.55 },
    // Inset so the text starts where the + under it does.
    input: {
      minHeight: 38,
      maxHeight: 120,
      paddingHorizontal: 10,
      paddingTop: space.sm,
      paddingBottom: space.xs,
      ...font.sans,
      fontSize: size.body,
      color: c.text,
    },
    // Thumbnails square off the pill: a row of 64pt pictures inside a fully
    // rounded container loses its corners to the radius.
    fieldWithImages: {
      borderRadius: radius.lg,
      paddingTop: space.sm,
      paddingLeft: space.sm,
    },
    toolbar: { flexDirection: "row", alignItems: "center", gap: space.xs, minWidth: 0 },
    modelSlot: {
      flex: 1,
      minWidth: 0,
      flexDirection: "row",
      alignItems: "center",
      justifyContent: "flex-end",
    },
    modelSlotFilled: { minWidth: 76 },
    modelButton: {
      flexDirection: "row",
      alignItems: "center",
      gap: 4,
      height: 32,
      maxWidth: "100%",
      minWidth: 0,
      flexShrink: 1,
      paddingHorizontal: 7,
      borderRadius: radius.pill,
    },
    modelButtonPressed: { backgroundColor: c.fill },
    modelIcon: { flexShrink: 0 },
    modelChevron: { flexShrink: 0 },
    modelText: { flexShrink: 1, minWidth: 0, ...font.sansMedium, fontSize: scaled(13), color: c.muted },
    contextText: { flexShrink: 0, ...font.sans, fontSize: scaled(12), color: c.faint, fontVariant: ["tabular-nums"] },
    // A wrapper so the long press has something to land on: the gesture cannot
    // be attached to the TextInput itself without swallowing taps that should
    // place the caret.
    inputWrap: {},
    attachError: {
      ...font.sans,
      fontSize: size.label,
      color: c.errorText,
      paddingHorizontal: space.md,
      paddingBottom: space.xs,
    },
    // Square and unfilled against the send button's filled circle: one is the
    // action, the other is a way of adding to it.
    attach: {
      width: 34,
      height: 34,
      borderRadius: radius.md,
      alignItems: "center",
      justifyContent: "center",
      flexShrink: 0,
    },
    send: {
      width: 36,
      height: 36,
      borderRadius: radius.pill,
      backgroundColor: c.working,
      alignItems: "center",
      justifyContent: "center",
      flexShrink: 0,
    },
    sendDisabled: { backgroundColor: c.fillStrong },
  });

// Today's styles for the Classic theme, the website's look's above them
// (see lib/theme: a palette's look). Keys only the new look has keep its
// values, for what only the new look shows.
type Styles = ReturnType<typeof makeSiteStyles> & ReturnType<typeof makeClassicStyles> & ReturnType<typeof makeRedesignStyles>;
/** The 2026-12 redesign's header, over both looks: a glass back button,
 *  the task and its project, and glass buttons for its documents, Review
 *  and its menu. */
const makeRedesignStyles = (c: Palette) =>
  StyleSheet.create({
    page: { flex: 1, backgroundColor: c.page },
    // Over the header's shade, and as wide as the notes under it.
    changesBarRow: { paddingHorizontal: 16, paddingTop: 2, paddingBottom: space.xs, zIndex: 3 },
    changesBar: {
      flexDirection: "row",
      alignItems: "center",
      gap: 8,
      height: 40,
      paddingHorizontal: 14,
      borderRadius: 14,
      backgroundColor: c.card,
      borderWidth: 1,
      borderColor: c.cardEdge,
    },
    changesBarText: { flex: 1, ...font.sansMedium, fontSize: scaled(13.5), color: c.text },
    changesBarAction: { ...font.sansBold, fontSize: scaled(13.5), color: c.text },
    header: {
      flexDirection: "row",
      alignItems: "center",
      gap: 10,
      paddingHorizontal: 14,
      paddingTop: 6,
      paddingBottom: 8,
    },
    headerBody: { flex: 1, minWidth: 0, gap: 2 },
    title: { ...font.sansBold, fontSize: scaled(15.5), lineHeight: scaled(19.5), letterSpacing: -0.2, color: c.text },
    subtitleRow: { flexDirection: "row", alignItems: "center" },
    subtitle: { ...font.sans, fontSize: scaled(12.5), color: c.quiet },
    glassBadge: {
      position: "absolute",
      top: -3,
      right: -3,
      minWidth: 18,
      height: 18,
      paddingHorizontal: 4,
      borderRadius: 9,
      backgroundColor: c.primary,
      alignItems: "center",
      justifyContent: "center",
    },
    glassBadgeAsk: { backgroundColor: c.needsYou },
    glassBadgeServer: { backgroundColor: c.ok },
    glassBadgeText: { ...font.sansBold, fontSize: scaled(10), color: c.onPrimary },
    dock: { gap: 10, paddingTop: 4 },
    dockTop: { flexDirection: "row", alignItems: "center", gap: 8 },
    dockWho: { ...font.sans, fontSize: scaled(12.5), color: c.quiet, flex: 1 },
    dockClose: { width: 30, height: 30, borderRadius: 15, backgroundColor: c.tile, alignItems: "center", justifyContent: "center" },
    dockSkip: { height: 30, paddingHorizontal: 12, borderRadius: 15, borderWidth: 1, borderColor: c.outline, justifyContent: "center" },
    dockSkipText: { ...font.sansMedium, fontSize: scaled(13), color: c.text },
    dockAway: { flexDirection: "row", alignItems: "center", gap: 10, minHeight: 40, paddingHorizontal: 4 },
    dockAwayDot: { width: 8, height: 8, borderRadius: 4, backgroundColor: c.needsYou },
    dockAwayText: { ...font.sansBold, fontSize: scaled(14.5), color: c.text, flex: 1 },
    dockAwayShow: { ...font.sansMedium, fontSize: scaled(13.5), color: c.subtle },
    switchNoteWrap: { paddingHorizontal: 14, paddingTop: 10, paddingBottom: 2, gap: 6 },
    switchNote: {
      flexDirection: "row",
      alignItems: "center",
      gap: 8,
      paddingHorizontal: 10,
      paddingVertical: 7,
      borderRadius: 10,
      backgroundColor: c.toolCard,
      borderWidth: StyleSheet.hairlineWidth,
      borderColor: c.toolCardEdge,
    },
    switchNoteMarks: { flexDirection: "row", alignItems: "center", gap: 4 },
    switchNoteWords: { flex: 1, gap: 1 },
    switchNoteText: { ...font.sansMedium, fontSize: scaled(12.5), color: c.text },
    switchNoteQuiet: { ...font.sans, fontSize: scaled(12), color: c.subtle },
    switchNoteStatus: { ...font.sans, fontSize: scaled(12), color: c.subtle, paddingHorizontal: 2 },
    switchNoteError: { ...font.sans, fontSize: scaled(12), color: c.errorText, paddingHorizontal: 2 },
    quoteComposerWrap: {
      flexDirection: "row",
      paddingHorizontal: 14,
      paddingTop: 10,
      paddingBottom: 2,
    },
    bubbleQuoteWrap: { gap: 8, alignItems: "flex-start" },
    quoteChip: {
      flexDirection: "row",
      alignItems: "center",
      gap: 7,
      paddingHorizontal: 10,
      paddingVertical: 5,
      borderRadius: 9,
      backgroundColor: c.needsYouWash,
      borderWidth: 1,
      borderColor: c.needsYouEdge,
      maxWidth: "100%",
    },
    quoteChipDot: { width: 6, height: 6, borderRadius: 3, backgroundColor: c.needsYou },
    quoteChipText: { ...font.monoMedium, fontSize: scaled(12), color: c.needsYouText, flexShrink: 1 },
  });

const makeStyles = (c: Palette): Styles =>
  ({
    ...(c.look === "site" ? makeSiteStyles(c) : { ...makeSiteStyles(c), ...makeClassicStyles(c) }),
    ...makeRedesignStyles(c),
  }) as Styles;

/** A question the docked card answers in place: one question, no previews.
 *  A form or choices with previews keep the full card. */
function dockable(question: Question): boolean {
  return !(question.steps && question.steps.length > 1) &&
    !question.options.some((option) => option.preview);
}
