import AsyncStorage from "@react-native-async-storage/async-storage";
import * as Notifications from "expo-notifications";
import React, {
  createContext,
  useCallback,
  useContext,
  useEffect,
  useMemo,
  useRef,
  useState,
} from "react";
import { Alert, AppState, Platform } from "react-native";

import {
  Client,
  ConnectionState,
  Credentials,
} from "./client";
import { quietIn } from "./spaces";
import { projectFolder } from "./today";
import {
  applyAgentActionResult,
  applyPendingSendResult,
  reconcileCursorSendEchoes,
  settleQueuedEchoes,
  holdsMessages,
  clearQueuedForSessionTransitions,
  clearQueuedForTurn,
  questionIdentity,
  reconcileAgentActions,
  upsertAgentAction,
  type PendingAgentAction,
} from "./action-state";
import {
  CATCH_UP_PAGE,
  needsAnotherPage,
  newestTimestamp,
  type CatchUpState,
  threadsToCatchUp,
} from "./catchup";
import {
  canDismiss,
  dismiss as recordDismissal,
  isHidden,
  loadDismissals,
  prune,
  saveDismissals,
  type Dismissals,
} from "./dismissed";
import { historyError, isHistoryRequest, type HistoryRequest } from "./commits";
import { draftNamespace } from "./draft-policy";
import { resumeOnce } from "./resume";
import { folderContains } from "./folders";
import { ALERT_SOUND_FINISHED, ALERT_SOUND_NEEDS_YOU } from "./alert-sounds";
import { obtainPushToken } from "./push";
import {
  DEFAULT_NOTIFY_PREFS,
  NOTIFY_PREFS_KEY,
  NotifyPrefs,
  agentSpeaks,
  parseNotifyPrefs,
  shouldAlertOnPhone,
} from "./notification-prefs";
import {
  PUSH_ACCEPT_MS,
  initialPushRegistration,
  pushRegistrationAccepted,
  pushRegistrationRejected,
  pushRegistrationSent,
} from "./push-registration";
import { clearDraft } from "./drafts";
import { newFrameId } from "./id";
import { failPending } from "./pending-requests";
import {
  Worktree,
  Artifact,
  DaemonEvent,
  DaemonInfo,
  Folder,
  Usage,
  Limits,
  SearchResults,
  Message,
  MentionRef,
  Tool,
  Page,
  Prefs,
  PrefsChange,
  ProjectPicture,
  QuestionAnswer,
  Request as DaemonRequest,
  decodePrefs,
  isHiddenFromLists,
  sideChatsOf,
  SendStatus,
  Session,
  WorkspaceResult,
} from "./protocol";
import { picturesStayedBehind } from "./agents";
import { splitSentContext } from "./sent-context";
import {
  reconcileQuestionAlerts,
  sessionNeedsAnswer,
  updateQuestionAlerts,
} from "./question-alerts";
import {
  MAX_RETAINED_MESSAGES,
  mergeRetainedMessages,
  newlyReachable,
  sessionsToForget,
} from "./retention";

/** A message the user sent that has not been confirmed yet. */
export interface PendingSend {
  clientId: string;
  sessionId: string;
  text: string;
  status: "sending" | SendStatus;
  error?: string;
  /** Account scope whose persisted composer this send will settle. */
  draftScope?: string;
  /** How many images rode with this message, for the row that shows it. */
  imageCount?: number;
  /** Cursor may acknowledge tmux input before recording a transcript row. */
  retainUntilTranscript?: boolean;
  knownUserMessageIds?: string[];
}

interface PageState {
  cursor?: string;
  hasMore: boolean;
  loading: boolean;
  /** The phone stopped at its bounded cache window; older rows remain on Mac. */
  retentionLimited?: boolean;
}

export interface Store {
  ready: boolean;
  pushActive: boolean;
  credentials: Credentials | null;
  connection: ConnectionState;
  /** Whether what this phone and the Mac say to each other is sealed, so
   *  the relay can't read it: images sent are sealed too. */
  sealed: boolean;
  /** Whether the Mac itself is reachable, which is distinct from the relay. */
  daemonOnline: boolean;
  /** Which agentman the Mac runs and what is newer, from its last session
   *  list. Null until one arrives, and from a Mac too old to say. */
  daemonInfo: DaemonInfo | null;
  lastSeenAt: number | null;
  sessions: Session[];
  /** What the status board shows: sessions minus the ones swiped away, which
   *  stay hidden until they are triggered again. Deliberately separate from
   *  `sessions` — a hidden session must still be openable by id, or a
   *  notification for one would lead to a screen that cannot load. */
  liveSessions: Session[];
  visibleSessions: Session[];
  messages: Record<string, Message[]>;
  pageState: Record<string, PageState>;
  pending: PendingSend[];
  actions: PendingAgentAction[];

  signIn(creds: Credentials, name?: string): Promise<void>;
  signOut(): Promise<void>;
  /** Which alerts this phone wants. */
  notifyPrefs: NotifyPrefs;
  /** Saves the choice and tells the Mac, which is what sends the pushes. */
  setNotifyPrefs(prefs: NotifyPrefs): void;
  refresh(): void;
  /** Hands the Mac this phone's push token, once notifications have just
   *  been allowed: until then there was none to give. */
  refreshPush(): void;
  openSession(sessionId: string): void;
  closeSession(sessionId: string): void;
  loadOlder(sessionId: string): void;
  sendMessage(sessionId: string, text: string, uploadIds?: string[], references?: MentionRef[]): string;
  interruptSession(sessionId: string): void;
  /** Tell the agent to read the messages it is holding now, rather than when
   *  its current step ends (Ctrl-X Ctrl-S in Claude Code). */
  sendQueuedNow(sessionId: string): void;
  answerQuestion(sessionId: string, answer: QuestionAnswer): void;
  dismissPending(clientId: string): void;
  /** Hide an idle session until it does something again. */
  dismissSession(sessionId: string): void;
  /** Undo that. */
  restoreSession(sessionId: string): void;
  /** Bring back everything hidden. Without a way out, hiding a row would be a
   *  one-way door: a session stays invisible until the agent happens to act,
   *  which for a finished session may be never. */
  restoreAllSessions(): void;
  /** Share one of a session's servers and resolve with its preview link. */
  openServer(sessionId: string, port: number): Promise<string>;
  /** Stop sharing it. The link stops working immediately. */
  closeServer(sessionId: string, port: number): void;
  /** End the process listening on a port. Nothing here can start it again. */
  stopServer(sessionId: string, port: number): Promise<void>;
  /** Agentman's plain line for what a finished run of tool calls did and
   *  why. Rejects when there is none, such as on a Mac without a key. */
  titleTools(sessionId: string, said: string, steps: Tool[]): Promise<string>;
  workspace(
    sessionId: string,
    type: "list_files" | "read_file" | "list_changes" | "file_diff" | "read_seen_file" |
      "read_file_chunk" | "read_seen_file_chunk" | HistoryRequest,
    path?: string,
    /** Where a chunk request starts reading, or how many commits to skip. */
    offset?: number,
    /** The commit a commit_files or commit_diff request is about, the
     *  branch list_commits reads, and the diff scope for list_changes/file_diff. */
    history?: { commit?: string; ref?: string; scope?: "uncommitted" | "branch"; ignoreWhitespace?: boolean },
  ): Promise<WorkspaceResult>;
  worktrees(path: string, newName?: string): Promise<Worktree[]>;
  /** Browse one directory: its child folders, and how many agents each has
   *  under it. Counts are absent from a Mac too old to send them. */
  listDirectories(path: string): Promise<{ names: string[]; folders: Folder[] }>;
  /** Make one folder under the Mac user's home and resolve with the parent's
   *  refreshed listing, so the new folder is simply there to tap. */
  createDirectory(path: string): Promise<{ names: string[]; folders: Folder[] }>;
  /** Every directory an agent has ever run in, most recent first. The only
   *  route to one the browser skips: a dot-directory, or anything outside the
   *  Mac user's home. */
  listFolders(): Promise<Folder[]>;
  /** What the agents on the Mac spent over the last days days (0: all of
   *  it), as the daemon sums it from their own records. */
  usage(days: number): Promise<Usage>;
  /** What is left of each agent's plan on the Mac. The Mac keeps its answer
   *  for a couple of minutes; force reads the limits again. */
  limits(force?: boolean): Promise<Limits>;
  /** Finds words in what was said in every conversation on the Mac, the
   *  best message of each; with a session, every match there, in order. */
  search(query: string, sessionId?: string): Promise<SearchResults>;
  /** Keeps a conversation a search found, though it is neither running
   *  nor listed, so it can be opened. */
  rememberSession(session: Session): void;
  /** A thread's side chats, newest first: the running ones, and those
   *  findSideChats has found since. */
  sideChats(sessionId: string): Session[];
  /** Looks for a thread's side chats whose agents have ended. */
  findSideChats(session: Session): void;
  /** The folder the list is narrowed to, or null for everything. */
  folderFilter: string | null;
  /** Where that folder is on the Mac, once the Mac has said. */
  folderRoot: string | null;
  /** Narrow the list to one folder and its subtree, or clear it with null.
   *  A folder's list includes sessions that have already ended, which no
   *  amount of waiting on discovery would ever show. */
  setFolderFilter(path: string | null): void;
  /** True while a newly chosen folder is being read. */
  folderLoading: boolean;
  /**
   * A session by id, whether it is running or was found in a folder.
   *
   * Screens used to look only in `sessions`, which is discovery's list of
   * what is running. A session opened from a folder's history is by
   * definition not in it — so the screen found nothing, the resume never
   * fired, and the composer stayed locked on a session it had been built to
   * reopen. The live reading still wins when both exist.
   */
  findSession(id: string): Session | undefined;
  /** The one state the list is narrowed to, or null for all of them. */
  stateFilter: Session["state"] | null;
  setStateFilter(state: Session["state"] | null): void;
  /** Reopen a session in a tmux pane so it can be typed into, and resolve
   *  with the id to watch. Safe on a session that is already running: the
   *  Mac does nothing and hands back the same id. */
  resumeSession(sessionId: string): Promise<string>;
  /** Close the pane a session runs in. The transcript survives, so it stays
   *  in its folder's history and can be resumed again. */
  endSession(sessionId: string): Promise<void>;
  /** Move a session to the other side of its handoff: into a terminal pane
   *  on the Mac, or from Agentman's pane back into Agentman. The same
   *  conversation carries on there; resolves with the id it goes by now.
   *  Rejects with the Mac's reason, mid-turn for one. */
  handoffSession(sessionId: string): Promise<string>;
  /** Carry a thread on with another agent: the Mac starts it with the
   *  conversation so far and `text` as the next message, and the thread is
   *  that agent's session from then on. Resolves with the new session's id;
   *  rejects with the Mac's reason. */
  switchAgent(sessionId: string, kind: string, text: string, uploadIds?: string[], references?: MentionRef[]): Promise<string>;
  /** Ask something beside a thread without adding to it: a new agent with
   *  the thread's context takes the question. Resolves with the side chat's
   *  id. */
  startSideChat(sessionId: string, question: string, uploadIds?: string[], references?: MentionRef[]): Promise<string>;
  /** Copy a thread into a new one to try another way, the original left as
   *  it is. Resolves with the copy's id. */
  forkSession(sessionId: string): Promise<string>;
  /** The threads on screen, [] for none: Agentman stays quiet about them,
   *  as it does for what the Mac shows. */
  setViewing(sessionIds: string[]): void;
  /** Hear from this agent itself, or not, on every device, even while
   *  Agentman speaks for the agents. Returns the problem, if any. */
  setAgentAlerts(sessionId: string, on: boolean): Promise<string | null>;
  /** Give a session a name of your own, everywhere it shows; an empty name
   *  gives back the agent's. Resolves with why not, or null once renamed. */
  renameSession(sessionId: string, name: string): Promise<string | null>;
  startSession(
    kind: "claude" | "codex" | "cursor-cli" | "opencode" | "kiro" | "antigravity" | "muse",
    path: string,
    text: string,
  ): Promise<string>;
  /** The documents a session's agent wrote for you: plans, task lists,
   *  walkthroughs, screenshots. Empty for an agent that writes none. */
  listArtifacts(sessionId: string): Promise<Artifact[]>;
  /** One artifact's contents: text, or an image preview, under the same
   *  limits as a workspace file. */
  readArtifact(sessionId: string, name: string): Promise<WorkspaceResult>;
  /** Approve an artifact the agent asked you to review, or ask for changes.
   *  Resolves once the Mac has handed the answer to the agent. */
  reviewArtifact(sessionId: string, name: string, approve: boolean, comment?: string): Promise<void>;
  /** Switch a session's mode or model to one it offers. Resolves once the
   *  Mac has seen the agent take the switch; rejects with the reason it did
   *  not. */
  switchSession(sessionId: string, kind: "mode" | "model", value: string): Promise<void>;
  /** Go to another question of the form a session shows (step from 1),
   *  without answering the one on screen. Resolves once the Mac has pressed
   *  the keys; the next session list shows where it went. */
  moveQuestion(sessionId: string, step: number): Promise<void>;
  /** Close the question a session shows without answering it; the agent
   *  then waits for a message. */
  closeQuestion(sessionId: string): Promise<void>;
  /** Ask the Mac something and resolve with its answer, or reject with why
   *  it could not: offline, an error, or no answer in time. */
  ask(request: DaemonRequest, timeoutMs?: number): Promise<DaemonEvent>;
  /** What the user set for their projects (their own names, pictures), as
   *  the Mac keeps them for all their apps; the last known while it is
   *  away. Null until the Mac has said. */
  prefs: Prefs | null;
  /** The Mac is too old to keep them. */
  prefsOutdated: boolean;
  /** Change a project's name or picture, for every app; resolves with the
   *  prefs as they now are. */
  changePrefs(change: PrefsChange): Promise<Prefs>;
  /** A project's picture, from the Mac. */
  projectPicture(project: string): Promise<ProjectPicture>;
  /** Hear every event from the Mac, for state kept outside the store, such
   *  as the conversation with Agentman. Returns the way to stop. */
  listen(listener: (event: DaemonEvent) => void): () => void;
}

/** Where the project prefs are kept on the phone, per Mac. */
const PROJECT_PREFS_KEY = "agentman.projectPrefs.v1.";

/** How long a tap on a server waits for the Mac to open its link. The daemon
 *  gives up at 20 seconds; this leaves room for the round trip. */
const OPEN_SERVER_TIMEOUT_MS = 25_000;

interface ServerRequest {
  resolve(link: string): void;
  reject(error: Error): void;
  timer: ReturnType<typeof setTimeout>;
}

interface WorkspaceRequest {
  resolve(result: WorkspaceResult): void;
  reject(error: Error): void;
  timer: ReturnType<typeof setTimeout>;
}

interface TitleRequest {
  resolve(title: string): void;
  reject(error: Error): void;
  timer: ReturnType<typeof setTimeout>;
}

interface LaunchRequest {
  resolve(event: DaemonEvent): void;
  reject(error: Error): void;
  timer: ReturnType<typeof setTimeout>;
}

/** A question put to the Mac through ask(), waiting for its answer. */
interface AskRequest {
  resolve(event: DaemonEvent): void;
  reject(error: Error): void;
  timer: ReturnType<typeof setTimeout>;
}

export const StoreContext = createContext<Store | null>(null);

export function useStore(): Store {
  const store = useContext(StoreContext);
  if (!store) throw new Error("useStore must be used inside <StoreProvider>");
  return store;
}

/** Clear drafts only for sends proven to have left pending state successfully. */
function clearSettledDrafts(before: PendingSend[], after: PendingSend[]): void {
  const remaining = new Set(after.map((item) => item.clientId));
  for (const item of before) {
    if (item.status !== "queued" || remaining.has(item.clientId) || !item.draftScope) {
      continue;
    }
    void clearDraft(item.draftScope, item.sessionId);
  }
}

function notifyQuestion(session: Session, prefs: NotifyPrefs, agentmanOn: boolean, pushActive: boolean, deviceId: string) {
  if (Platform.OS === "web") return;
  // While Agentman is on, its card is what tells you, unless you asked to
  // hear from this agent too.
  if (!agentSpeaks(prefs, { agentmanOn, asked: session.alerts === true })) return;
  // Once the Mac has a push token it sends these itself, and it can reach a
  // suspended app that this cannot. Scheduling here too would double every
  // alert. And nothing while the app is open.
  if (
    !shouldAlertOnPhone("needsYou", prefs, {
      appActive: AppState.currentState === "active",
      pushActive,
    })
  ) {
    return;
  }
  void Notifications.scheduleNotificationAsync({
    content: {
      title: `${session.name || session.kind} needs your answer`,
      body: session.question?.prompt || "The agent is waiting for your input.",
      sound: ALERT_SOUND_NEEDS_YOU,
      data: { deviceId, sessionId: session.id, kind: "question" },
    },
    trigger: null,
  }).catch(() => {});
}

export function StoreProvider({ children, credentials, signIn, signOut, keep }: {
  children: React.ReactNode;
  credentials: Credentials | null;
  signIn: Store["signIn"];
  signOut: Store["signOut"];
  /** Keeps credentials their connection changed (lib/fleet.tsx). */
  keep?: (credentials: Credentials) => void;
}) {
  // The newest credentials for this pairing: the connection changes them
  // (keys made, the Mac's learned), and a connection made again must start
  // from those, or the phone would offer the Mac a key it doesn't know.
  const kept = useRef<Credentials | null>(null);
  const keepRef = useRef(keep);
  keepRef.current = keep;
  const scope = credentials ? draftNamespace(credentials) : "unpaired";
  const [ready, setReady] = useState(false);
  const [connection, setConnection] = useState<ConnectionState>("connecting");
  const [sealed, setSealed] = useState(false);
  const [daemonOnline, setDaemonOnline] = useState(false);
  const [daemonInfo, setDaemonInfo] = useState<DaemonInfo | null>(null);
  // Whether Agentman is on, for alerts raised outside a render.
  const agentmanOnRef = useRef(false);
  const [lastSeenAt, setLastSeenAt] = useState<number | null>(null);
  const [sessions, setSessions] = useState<Session[]>([]);
  const [messages, setMessages] = useState<Record<string, Message[]>>({});
  const [pageState, setPageState] = useState<Store["pageState"]>({});
  const [pending, setPending] = useState<PendingSend[]>([]);
  const [actions, setActions] = useState<PendingAgentAction[]>([]);
  const [dismissals, setDismissals] = useState<Dismissals>({});
  const sessionsRef = useRef<Session[]>([]);
  const messagesRef = useRef<Record<string, Message[]>>({});

  const clientRef = useRef<Client | null>(null);
  /** Maps a fetch_messages frame id to the session that asked, so a page can be
   *  filed correctly when several sessions are paging at once. */
  const pageRequests = useRef(new Map<string, string>());
  /** Fetches that are filling the gap left by navigating away, kept apart from
   *  scroll-back requests. Both ask for a page, but a catch-up page comes from
   *  the newest end of the feed, so letting it set the scroll cursor would make
   *  "load older" jump over everything in between. */
  const catchUpRequests = useRef(new Map<string, CatchUpState>());
  /** Navigation can beat secure credential loading on a notification cold start.
   *  Keep intent outside the socket so attach() can fulfill it later. */
  const desiredSubscriptions = useRef(new Set<string>());
  const pendingInitialLoads = useRef(new Set<string>());
  const pendingCatchUps = useRef(new Map<string, CatchUpState>());
  /** Sessions whose current blocked period has already produced an alert. */
  const announcedQuestions = useRef(new Set<string>());
  /** open_server requests waiting for their link, by frame id. */
  const serverRequests = useRef(new Map<string, ServerRequest>());
  const workspaceRequests = useRef(new Map<string, WorkspaceRequest>());
  const titleRequests = useRef(new Map<string, TitleRequest>());
  const launchRequests = useRef(new Map<string, LaunchRequest>());
  const askRequests = useRef(new Map<string, AskRequest>());
  const listeners = useRef(new Set<(event: DaemonEvent) => void>());

  const settleAskRequest = useCallback((replyTo: string, event?: DaemonEvent, problem?: string) => {
    const request = askRequests.current.get(replyTo);
    if (!request) return false;
    askRequests.current.delete(replyTo);
    clearTimeout(request.timer);
    if (event && event.type !== "error") request.resolve(event);
    else request.reject(new Error(event?.error || problem || "The Mac did not answer."));
    return true;
  }, []);

  const clearAskRequests = useCallback(() => {
    for (const [id, request] of askRequests.current) {
      clearTimeout(request.timer);
      askRequests.current.delete(id);
      request.reject(new Error("The Mac connection changed."));
    }
  }, []);

  const settleLaunchRequest = useCallback((replyTo: string, event?: DaemonEvent) => {
    const request = launchRequests.current.get(replyTo);
    if (!request) return false;
    launchRequests.current.delete(replyTo);
    clearTimeout(request.timer);
    clientRef.current?.cancelRead(replyTo);
    if (event?.type === "error") request.reject(new Error(event.error || "The Mac could not start this agent."));
    else if (event) request.resolve(event);
    else request.reject(new Error("Your Mac didn't respond. Check the Today tab before trying again."));
    return true;
  }, []);

  // A side chat, a fork or a switch to another agent: the Mac starts an
  // agent with the thread's context, which can take a while with a cold
  // start, and answers with the new session's id.
  const relatedSession = useCallback((request: DaemonRequest) => {
    return new Promise<string>((resolve, reject) => {
      const id = clientRef.current?.send({ ...request, clientId: newFrameId() });
      if (!id) {
        reject(new Error("Not connected to your Mac right now."));
        return;
      }
      const timer = setTimeout(() => settleLaunchRequest(id), 60_000);
      launchRequests.current.set(id, {
        resolve: (event) => {
          if (!event.sessionId) return reject(new Error("The Mac started an agent but returned no session ID."));
          resolve(event.sessionId);
          const behind = picturesStayedBehind(request.uploadIds?.length ?? 0, event);
          if (behind) Alert.alert("Pictures not sent", behind);
        }, reject, timer,
      });
    });
  }, [settleLaunchRequest]);

  // The Mac is asked once per session while a resume is starting, however
  // many screens or taps ask: see resumeOnce.
  const resumeSessionOnce = useMemo(() => resumeOnce((sessionId) =>
    new Promise<string>((resolve, reject) => {
      const id = clientRef.current?.send({ type: "resume_session", sessionId });
      if (!id) {
        reject(new Error("Not connected to your Mac right now."));
        return;
      }
      const timer = setTimeout(() => settleLaunchRequest(id), 30_000);
      launchRequests.current.set(id, {
        resolve: (event) => resolve(event.sessionId ?? sessionId), reject, timer,
      });
    })), [settleLaunchRequest]);

  const clearLaunchRequests = useCallback(() => {
    for (const [id, request] of launchRequests.current) {
      clearTimeout(request.timer);
      clientRef.current?.cancelRead(id);
      request.reject(new Error("The Mac connection changed."));
    }
    launchRequests.current.clear();
  }, []);

  const settleWorkspaceRequest = useCallback((replyTo: string, result?: WorkspaceResult, error?: string) => {
    const request = workspaceRequests.current.get(replyTo);
    if (!request) return false;
    workspaceRequests.current.delete(replyTo);
    clearTimeout(request.timer);
    clientRef.current?.cancelRead(replyTo);
    if (result) request.resolve(result);
    else request.reject(new Error(error || "Could not read this workspace."));
    return true;
  }, []);

  const settleTitleRequest = useCallback((replyTo: string, title?: string, error?: string) => {
    const request = titleRequests.current.get(replyTo);
    if (!request) return false;
    titleRequests.current.delete(replyTo);
    clearTimeout(request.timer);
    if (title) request.resolve(title);
    else request.reject(new Error(error || "No title"));
    return true;
  }, []);

  const clearWorkspaceRequests = useCallback(() => {
    for (const [id, request] of workspaceRequests.current) {
      clearTimeout(request.timer);
      request.reject(new Error("The workspace connection changed."));
      clientRef.current?.cancelRead(id);
    }
    workspaceRequests.current.clear();
  }, []);

  const settleServerRequest = useCallback((replyTo: string, link?: string, error?: string) => {
    const request = serverRequests.current.get(replyTo);
    if (!request) return false;
    serverRequests.current.delete(replyTo);
    clearTimeout(request.timer);
    if (link) request.resolve(link);
    else request.reject(new Error(error || "The Mac could not share this server."));
    return true;
  }, []);

  const mergeSessionMessages = useCallback((sessionId: string, incoming: Message[]) => {
    const retained = mergeRetainedMessages(
      messagesRef.current[sessionId] ?? [],
      incoming,
    );
    messagesRef.current = {
      ...messagesRef.current,
      [sessionId]: retained.messages,
    };
    setMessages(messagesRef.current);
    setPending((current) => reconcileCursorSendEchoes(current, sessionId, retained.messages));
    return retained;
  }, []);

  // Whether the Mac is sending alerts by push decides whether the app
  // schedules its own. See lib/push-registration.ts.
  const pushToken = useRef<string | null>(null);
  const [pushActive, setPushActive] = useState(false);
  const pushRegistration = useRef(initialPushRegistration);
  const pushTimer = useRef<ReturnType<typeof setTimeout> | null>(null);

  // Which alerts this phone wants. The Mac sends the pushes, so the choice
  // travels with the token every time it is registered.
  const [notifyPrefs, setNotifyPrefsState] = useState<NotifyPrefs>(DEFAULT_NOTIFY_PREFS);
  const notifyPrefsRef = useRef<NotifyPrefs>(DEFAULT_NOTIFY_PREFS);
  useEffect(() => {
    void AsyncStorage.getItem(NOTIFY_PREFS_KEY + "." + scope)
      .then((raw) => {
        const prefs = parseNotifyPrefs(raw);
        notifyPrefsRef.current = prefs;
        setNotifyPrefsState(prefs);
      })
      .catch(() => {});
  }, [scope]);

  // What the user set for their projects, as the Mac keeps them for every
  // app. Kept on the phone too, so a project keeps its own name while the
  // Mac is away.
  const [prefs, setPrefs] = useState<Prefs | null>(null);
  const [prefsOutdated, setPrefsOutdated] = useState(false);
  // For alerts this phone shows itself: agents outside the space the user
  // is in keep quiet, as the Mac keeps them quiet in its pushes.
  const prefsRef = useRef<Prefs | null>(null);
  prefsRef.current = prefs;
  const scopeRef = useRef(scope);
  scopeRef.current = scope;
  useEffect(() => {
    setPrefs(null);
    setPrefsOutdated(false);
    let live = true;
    void AsyncStorage.getItem(PROJECT_PREFS_KEY + scope)
      .then((raw) => {
        const kept = raw ? decodePrefs(JSON.parse(raw)) : null;
        // What the Mac said since wins over what was kept.
        if (live && kept) setPrefs((current) => current ?? kept);
      })
      .catch(() => {});
    return () => {
      live = false;
    };
  }, [scope]);
  const keepPrefs = useCallback((next: Prefs) => {
    setPrefs(next);
    setPrefsOutdated(false);
    void AsyncStorage.setItem(PROJECT_PREFS_KEY + scopeRef.current, JSON.stringify(next)).catch(() => {});
  }, []);

  const registerPushToken = useCallback((client: Client) => {
    if (!pushToken.current) return;
    const id = client.registerPush(pushToken.current, notifyPrefsRef.current);
    pushRegistration.current = pushRegistrationSent(pushRegistration.current, id);
    setPushActive(pushRegistration.current.active);
    if (!id) return;
    if (pushTimer.current) clearTimeout(pushTimer.current);
    pushTimer.current = setTimeout(() => {
      pushRegistration.current = pushRegistrationAccepted(pushRegistration.current, id);
      setPushActive(pushRegistration.current.active);
    }, PUSH_ACCEPT_MS);
  }, []);

  /** Asks Expo for this phone's address and gives it to the Mac. Nothing is
   *  asked of the person: without permission there is no address. */
  const fetchingPushFor = useRef<Client | null>(null);
  const fetchPushToken = useCallback((client: Client) => {
    if (fetchingPushFor.current === client) return;
    fetchingPushFor.current = client;
    void obtainPushToken()
      .then((token) => {
        if (!token || clientRef.current !== client) return;
        pushToken.current = token;
        registerPushToken(client);
      })
      .catch(() => {})
      .finally(() => {
        if (fetchingPushFor.current === client) fetchingPushFor.current = null;
      });
  }, [registerPushToken]);

  const rejectPushRegistration = useCallback((replyTo: string) => {
    pushRegistration.current = pushRegistrationRejected(pushRegistration.current, replyTo);
    setPushActive(pushRegistration.current.active);
  }, []);

  // A session someone has open just became reachable — most often one they
  // reopened, which keeps its id. Subscribe again, so an older Mac that refused
  // the first subscription starts its tail, and fetch the newest page, which
  // covers whatever the agent wrote before the tail began.
  const followReachable = useCallback((ids: readonly string[]) => {
    for (const sessionId of ids) {
      clientRef.current?.subscribe(sessionId);
      const known = messagesRef.current[sessionId] ?? [];
      const id = clientRef.current?.send({
        type: "fetch_messages",
        sessionId,
        limit: known.length === 0 ? 40 : CATCH_UP_PAGE,
      });
      if (!id) continue;
      if (known.length === 0) pageRequests.current.set(id, sessionId);
      else catchUpRequests.current.set(id, { sessionId, sinceTs: newestTimestamp(known), depth: 0 });
    }
  }, []);

  // The phone back after time away: the app in the background, the
  // connection or the Mac gone. Each thread still open fetches what it
  // missed, as reopening it does. Held in a ref for the client's handlers.
  const catchUpOpenThreads = useCallback(() => {
    followReachable(
      threadsToCatchUp(desiredSubscriptions.current, messagesRef.current, catchUpRequests.current.values()),
    );
  }, [followReachable]);
  const catchUpOpenThreadsRef = useRef(catchUpOpenThreads);
  catchUpOpenThreadsRef.current = catchUpOpenThreads;

  const handleEvent = useCallback((event: DaemonEvent, replyTo?: string) => {
    for (const listener of listeners.current) listener(event);
    // In answer to this phone or another app's change: either way, the
    // prefs as they now are.
    if (event.type === "prefs" && event.prefs) keepPrefs(event.prefs);
    if (replyTo && settleAskRequest(replyTo, event)) return;
    switch (event.type) {
      case "sessions": {
        const list = event.sessions ?? [];
        setDaemonInfo(event.daemon ?? null);
        agentmanOnRef.current = event.daemon?.agentman === true;
        const previous = sessionsRef.current;
        const liveIds = new Set(list.map((session) => session.id));
        const removedIds = sessionsToForget(
          Object.keys(messagesRef.current), liveIds, desiredSubscriptions.current,
        );
        const keep = (id: string) => liveIds.has(id) || desiredSubscriptions.current.has(id);
        if (removedIds.length > 0) {
          const nextMessages = { ...messagesRef.current };
          for (const id of removedIds) {
            delete nextMessages[id];
            desiredSubscriptions.current.delete(id);
            pendingInitialLoads.current.delete(id);
            pendingCatchUps.current.delete(id);
            clientRef.current?.forgetSession(id);
          }
          for (const [requestId, sessionId] of pageRequests.current) {
            if (!keep(sessionId)) pageRequests.current.delete(requestId);
          }
          for (const [requestId, state] of catchUpRequests.current) {
            if (!keep(state.sessionId)) catchUpRequests.current.delete(requestId);
          }
          messagesRef.current = nextMessages;
          setMessages(nextMessages);
          setPageState((current) => {
            const nextPages = { ...current };
            for (const id of removedIds) delete nextPages[id];
            return nextPages;
          });
        }
        const alerts = reconcileQuestionAlerts(announcedQuestions.current, list);
        announcedQuestions.current = alerts.announced;
        for (const session of alerts.newlyPending) {
          if (quietIn(prefsRef.current, projectFolder(session))) continue;
          notifyQuestion(session, notifyPrefsRef.current, agentmanOnRef.current, pushRegistration.current.active, scope);
        }
        setPending((current) => {
          const next = settleQueuedEchoes(
            clearQueuedForSessionTransitions(current, previous, list),
            list,
          );
          clearSettledDrafts(current, next);
          return next;
        });
        setActions((current) => reconcileAgentActions(current, list));
        sessionsRef.current = list;
        setSessions(list);
        followReachable(newlyReachable(previous, list, desiredSubscriptions.current));
        // A full list from a connected daemon is the only safe moment to prune:
        // doing it from a session_update would judge every other dismissal
        // against a list of one, and drop them all.
        setDismissals((current) => {
          const next = prune(list, current);
          if (Object.keys(next).length !== Object.keys(current).length) {
            void saveDismissals(next, scope);
          }
          return next;
        });
        break;
      }

      case "session_update": {
        const updated = event.session;
        if (!updated) break;
        const alert = updateQuestionAlerts(announcedQuestions.current, updated);
        announcedQuestions.current = alert.announced;
        if (alert.newlyPending && !quietIn(prefsRef.current, projectFolder(alert.newlyPending))) {
          notifyQuestion(alert.newlyPending, notifyPrefsRef.current, agentmanOnRef.current, pushRegistration.current.active, scope);
        }
        const previous = sessionsRef.current;
        const currentIndex = previous.findIndex((session) => session.id === updated.id);
        const next = currentIndex < 0
          ? [...previous, updated]
          : previous.map((session, index) =>
              index === currentIndex ? updated : session,
            );
        setPending((current) => {
          const nextPending = settleQueuedEchoes(
            clearQueuedForSessionTransitions(current, previous, next),
            next,
          );
          clearSettledDrafts(current, nextPending);
          return nextPending;
        });
        setActions((current) => reconcileAgentActions(current, next));
        sessionsRef.current = next;
        followReachable(newlyReachable(previous, [updated], desiredSubscriptions.current));
        setSessions((current) => {
          const index = current.findIndex((s) => s.id === updated.id);
          if (index === -1) return [...current, updated];
          const next = [...current];
          next[index] = updated;
          return next;
        });
        break;
      }

      case "session_gone": {
        if (event.sessionId) announcedQuestions.current.delete(event.sessionId);
        const previous = sessionsRef.current;
        const next = previous.filter((session) => session.id !== event.sessionId);
        setPending((current) =>
          current.filter((item) => item.sessionId !== event.sessionId),
        );
        setActions((current) => reconcileAgentActions(current, next));
        if (event.sessionId) {
          const nextMessages = { ...messagesRef.current };
          delete nextMessages[event.sessionId];
          messagesRef.current = nextMessages;
          setMessages(nextMessages);
          setPageState((current) => {
            const nextPages = { ...current };
            delete nextPages[event.sessionId!];
            return nextPages;
          });
          for (const [requestId, sessionId] of pageRequests.current) {
            if (sessionId === event.sessionId) pageRequests.current.delete(requestId);
          }
          for (const [requestId, state] of catchUpRequests.current) {
            if (state.sessionId === event.sessionId) catchUpRequests.current.delete(requestId);
          }
          pendingInitialLoads.current.delete(event.sessionId);
          pendingCatchUps.current.delete(event.sessionId);
          desiredSubscriptions.current.delete(event.sessionId);
          clientRef.current?.forgetSession(event.sessionId);
        }
        sessionsRef.current = next;
        setSessions((current) => current.filter((s) => s.id !== event.sessionId));
        break;
      }

      case "messages": {
        const sessionId = event.sessionId;
        if (!sessionId || !event.messages) break;
        if (
          !desiredSubscriptions.current.has(sessionId) &&
          !sessionsRef.current.some((session) => session.id === sessionId)
        ) break;
        const retained = mergeSessionMessages(sessionId, event.messages);
        if (retained.limited || retained.messages.length >= MAX_RETAINED_MESSAGES) {
          setPageState((current) => {
            const state = current[sessionId];
            if (!retained.limited && !state?.hasMore) return current;
            return {
              ...current,
              [sessionId]: {
                ...state,
                hasMore: false,
                loading: false,
                retentionLimited: true,
              },
            };
          });
        }
        break;
      }

      case "page": {
        const page = event.page as Page | undefined;
        if (!page) break;

        // A catch-up page: merge it, and keep walking back until it overlaps
        // what we already had. Anything else would leave a silent hole.
        const catching = replyTo ? catchUpRequests.current.get(replyTo) : undefined;
        const requestedSession = replyTo
          ? pageRequests.current.get(replyTo)
          : undefined;
        // A removed session can still have a page goroutine completing on the
        // daemon. Its correlation was deleted during cleanup; do not recreate
        // the transcript cache from that late response.
        if (replyTo && !catching && !requestedSession) break;
        if (catching) {
          catchUpRequests.current.delete(replyTo!);
          const sessionId = page.sessionId || catching.sessionId;
          const retained = mergeSessionMessages(sessionId, page.messages);
          if (
            retained.limited ||
            (retained.messages.length >= MAX_RETAINED_MESSAGES && page.hasMore)
          ) {
            setPageState((current) => ({
              ...current,
              [sessionId]: {
                ...current[sessionId],
                hasMore: false,
                loading: false,
                retentionLimited: true,
              },
            }));
          }

          if (needsAnotherPage(page.messages, page.hasMore, catching)) {
            const id = clientRef.current?.send({
              type: "fetch_messages",
              sessionId,
              before: page.nextCursor,
              limit: CATCH_UP_PAGE,
            });
            if (id) {
              catchUpRequests.current.set(id, { ...catching, depth: catching.depth + 1 });
            }
          }
          break;
        }

        const sessionId = page.sessionId || requestedSession;
        if (!sessionId) break;
        if (replyTo) pageRequests.current.delete(replyTo);

        const retained = mergeSessionMessages(sessionId, page.messages);
        const retentionLimited = retained.limited ||
          (retained.messages.length >= MAX_RETAINED_MESSAGES && page.hasMore);
        setPageState((current) => ({
          ...current,
          [sessionId]: {
            cursor: page.nextCursor,
            hasMore: retentionLimited ? false : page.hasMore,
            loading: false,
            retentionLimited: current[sessionId]?.retentionLimited || retentionLimited,
          },
        }));
        break;
      }

      case "turn_complete": {
        setPending((pendingSends) => {
          const next = clearQueuedForTurn(pendingSends, event.sessionId);
          clearSettledDrafts(pendingSends, next);
          return next;
        });
        const current = sessionsRef.current.find((session) => session.id === event.sessionId);
        if (current && sessionNeedsAnswer(current)) break;
        // The whole point of the product: tell the user their agent finished.
        // Guarded because neither module exists on web, where an unhandled
        // rejection here takes the whole screen down.
        if (
          Platform.OS !== "web" &&
          !(current && quietIn(prefsRef.current, projectFolder(current))) &&
          shouldAlertOnPhone("finished", notifyPrefsRef.current, {
            appActive: AppState.currentState === "active",
            pushActive: pushRegistration.current.active,
          }) &&
          agentSpeaks(notifyPrefsRef.current, { agentmanOn: agentmanOnRef.current, asked: current?.alerts === true })
        ) {
          void Notifications.scheduleNotificationAsync({
            content: {
              title: `${event.sessionName ?? "Agent"} finished`,
              body: event.preview || "Tap to see what it did.",
              sound: ALERT_SOUND_FINISHED,
              data: { deviceId: scope, sessionId: event.sessionId },
            },
            trigger: null,
          }).catch(() => {});
        }
        break;
      }

      case "server_opened": {
        if (replyTo && event.link) settleServerRequest(replyTo, event.link);
        break;
      }

      case "server_stopped": {
        // The reply carries no link; an empty one settles the same pending
        // map the open path uses.
        if (replyTo) settleServerRequest(replyTo, "");
        break;
      }

      case "tools_title":
        if (replyTo) settleTitleRequest(replyTo, event.preview);
        break;
      case "workspace": {
        if (replyTo && event.workspace) settleWorkspaceRequest(replyTo, event.workspace);
        break;
      }

      case "worktrees":
      case "worktree":
      case "directories":
      case "folders":
      case "directory_sessions":
      case "session_ended":
      case "session_started":
      case "artifacts":
      case "usage":
      case "limits": {
        if (replyTo) settleLaunchRequest(replyTo, event);
        break;
      }

      case "send_result": {
        // A review is answered like a send, but it is not a message in the
        // composer: it settles the request that asked for it, and nothing else.
        if (replyTo && settleLaunchRequest(replyTo, event)) break;
        if (!event.clientId) break;
        setPending((current) => {
          const sent = current.find((item) => item.clientId === event.clientId);
          if (event.status === "delivered") {
            if (sent?.draftScope) void clearDraft(sent.draftScope, sent.sessionId);
          }
          const next = applyPendingSendResult(current, event);
          // The Mac may already have listed it as queued, or the transcript
          // already have it, before this acknowledgement arrived.
          return event.status === "delivered" && sent?.retainUntilTranscript
            ? settleQueuedEchoes(
                reconcileCursorSendEchoes(
                  next,
                  sent.sessionId,
                  messagesRef.current[sent.sessionId] ?? [],
                ),
                sessionsRef.current,
              )
            : next;
        });
        setActions((current) => applyAgentActionResult(current, event));
        break;
      }

	  case "error": {
		if (replyTo) rejectPushRegistration(replyTo);
		if (replyTo && settleLaunchRequest(replyTo, event)) break;
		if (replyTo && settleWorkspaceRequest(replyTo, undefined, event.error)) break;
		if (replyTo && settleTitleRequest(replyTo, undefined, event.error)) break;
		if (replyTo && settleServerRequest(replyTo, undefined, serverErrorMessage(event.error))) break;
		// A failed history request must release its loading state. Otherwise a
		// transient adapter error leaves the spinner and pagination disabled for
		// the rest of the app process.
		const sessionId = replyTo ? pageRequests.current.get(replyTo) : undefined;
		if (replyTo) {
		  pageRequests.current.delete(replyTo);
		  catchUpRequests.current.delete(replyTo);
		}
		if (sessionId) {
		  setPageState((current) => ({
			...current,
			// A transport/adapter error does not prove that the transcript has
			// reached its beginning. Keep pagination retryable and avoid showing
			// the misleading “Start of session” footer.
			[sessionId]: { ...current[sessionId], hasMore: true, loading: false },
		  }));
		}
		break;
	  }
    }
  }, [mergeSessionMessages, settleServerRequest, settleWorkspaceRequest, settleLaunchRequest, settleAskRequest, followReachable, rejectPushRegistration, keepPrefs]);

  // The prefs, asked for each time the Mac is back: another app may have
  // changed them meanwhile. A Mac too old to keep them says so.
  const askPrefs = useCallback(() => {
    const id = clientRef.current?.send({ type: "prefs" });
    if (!id) return;
    const timer = setTimeout(() => settleAskRequest(id), 20_000);
    askRequests.current.set(id, {
      resolve: () => {},
      reject: (error) => {
        if (/unsupported request/i.test(error.message)) setPrefsOutdated(true);
      },
      timer,
    });
  }, [settleAskRequest]);
  const askPrefsRef = useRef(askPrefs);
  askPrefsRef.current = askPrefs;

  const attach = useCallback(
    (creds: Credentials) => {
      clearWorkspaceRequests();
      clearLaunchRequests();
      clearAskRequests();
      clientRef.current?.close();
      const latest = kept.current && kept.current.token === creds.token && kept.current.relayUrl === creds.relayUrl
        ? kept.current : creds;
      const client = new Client(latest, {
        onCredentials: (next) => {
          kept.current = next;
          keepRef.current?.(next);
        },
        onEvent: handleEvent,
        onControl: (control, replyTo) => {
          if (control.type === "daemon_offline" && control.lastSeenAt) {
            setLastSeenAt(control.lastSeenAt);
          }
          if (replyTo && (control.type === "daemon_offline" || control.type === "error")) {
            rejectPushRegistration(replyTo);
          }
          if (replyTo && (control.type === "daemon_offline" || control.type === "error")) {
            settleServerRequest(
              replyTo,
              undefined,
              control.type === "daemon_offline"
                ? "Your Mac is offline, so it cannot share this server."
                : control.message,
            );
          }
          if (replyTo && (control.type === "daemon_offline" || control.type === "error")) {
            settleAskRequest(replyTo, undefined, control.type === "daemon_offline"
              ? "Your Mac is offline."
              : control.message || "The relay rejected this request.");
          }
          if (replyTo && control.type === "error") {
            settleWorkspaceRequest(replyTo, undefined, control.message);
            settleLaunchRequest(replyTo, { type: "error", error: control.message || "The relay rejected this request." });
          }
          // An offline Mac is transient, so the Client retains idempotent reads
          // for replay. A relay error is permanent for that exact request and
          // must retire both its replay entry and UI correlation.
          if (replyTo && (control.type === "daemon_offline" || control.type === "error")) {
            const sessionId = pageRequests.current.get(replyTo) ??
              catchUpRequests.current.get(replyTo)?.sessionId;
            if (control.type === "error") {
              pageRequests.current.delete(replyTo);
              catchUpRequests.current.delete(replyTo);
            }
            if (sessionId) {
              setPageState((current) => ({
                ...current,
                [sessionId]: {
                  ...current[sessionId],
                  hasMore: control.type === "error"
                    ? false
                    : (current[sessionId]?.hasMore ?? true),
                  loading: false,
                },
              }));
            }
          }
          if (
            control.type === "daemon_online" ||
            (control.type === "hello" && control.daemonOnline === true)
          ) {
            const waiting = new Set(pageRequests.current.values());
            if (waiting.size > 0) {
              setPageState((current) => {
                const next = { ...current };
                for (const sessionId of waiting) {
                  next[sessionId] = {
                    ...next[sessionId],
                    hasMore: next[sessionId]?.hasMore ?? true,
                    loading: true,
                  };
                }
                return next;
              });
            }
          }
        },
        onConnectionChange: (state, online) => {
          setConnection(state);
          setDaemonOnline(online);
          setSealed(client.sealed);
          // Nothing waiting on the Mac can be answered while it is away, so
          // it is told now rather than when its timer runs out.
          if (!online) {
            const message = "Your Mac went offline. Try again once it reconnects.";
            const cancel = (id: string) => clientRef.current?.cancelRead(id);
            failPending(launchRequests.current, message, cancel);
            failPending(workspaceRequests.current, message, cancel);
            failPending(serverRequests.current, message, cancel);
          }
          // A Mac that was offline never saw the token, and one that restarted
          // may have lost it, so it is offered again each time the Mac is back.
          // Without one, because it could not be had before, it is asked for.
          if (online && clientRef.current) {
            if (pushToken.current) registerPushToken(clientRef.current);
            else fetchPushToken(clientRef.current);
          }
          if (online) askPrefsRef.current();
          // What the open threads missed while the Mac or the connection was
          // away.
          if (online) catchUpOpenThreadsRef.current();
        },
      });
      clientRef.current = client;

      // Hand the Mac a push token so it can reach this phone once iOS suspends
      // the app. Best-effort: on a simulator, without permission, or in Expo Go
      // there is no token, and the app falls back to local notifications. It
      // is sent again whenever the Mac comes online, below.
      fetchPushToken(client);

      for (const sessionId of desiredSubscriptions.current) client.subscribe(sessionId);
      for (const sessionId of pendingInitialLoads.current) {
        const id = client.send({ type: "fetch_messages", sessionId, limit: 40 });
        if (id) pageRequests.current.set(id, sessionId);
        else {
          setPageState((current) => ({
            ...current,
            [sessionId]: { hasMore: true, loading: false },
          }));
        }
      }
      pendingInitialLoads.current.clear();
      for (const [sessionId, state] of pendingCatchUps.current) {
        const id = client.send({
          type: "fetch_messages",
          sessionId,
          limit: CATCH_UP_PAGE,
        });
        if (id) catchUpRequests.current.set(id, state);
      }
      pendingCatchUps.current.clear();
      client.connect();
    },
    [handleEvent, clearWorkspaceRequests, clearLaunchRequests, settleLaunchRequest, registerPushToken, fetchPushToken, rejectPushRegistration],
  );

  useEffect(() => {
    if (credentials) attach(credentials);
    else setConnection("unpaired");
    setReady(true);
    return () => {
      clearWorkspaceRequests();
      clearLaunchRequests();
      clearAskRequests();
      clientRef.current?.close();
      clientRef.current = null;
      if (pushTimer.current) clearTimeout(pushTimer.current);
    };
  }, [attach, credentials, clearWorkspaceRequests, clearLaunchRequests]);

  // Restore what the user hid before the app was last closed.
  useEffect(() => {
    void loadDismissals(scope).then(setDismissals);
  }, [scope]);

  // The thread on screen, told to Agentman as the Mac tells it what it
  // shows, so it puts up no card and pushes nothing about the agent the
  // user is looking at. Agentman forgets after two minutes unless told
  // again, so it is said again every minute while a thread is open, and
  // nothing is said to be on screen while the app is in the background.
  const viewerId = useRef(`phone-${newFrameId()}`).current;
  const viewingRef = useRef<string[]>([]);
  const viewingTimer = useRef<ReturnType<typeof setInterval> | null>(null);
  const tellViewing = useCallback(() => {
    const shown = AppState.currentState === "active" ? viewingRef.current : [];
    clientRef.current?.send({ type: "manager_viewing", clientId: viewerId, viewing: shown });
  }, [viewerId]);
  const setViewing = useCallback((sessionIds: string[]) => {
    const before = viewingRef.current;
    viewingRef.current = sessionIds;
    if (viewingTimer.current) clearInterval(viewingTimer.current);
    viewingTimer.current = sessionIds.length > 0 ? setInterval(tellViewing, 60_000) : null;
    if (before.join() !== sessionIds.join()) tellViewing();
  }, [tellViewing]);
  useEffect(() => () => {
    if (viewingTimer.current) clearInterval(viewingTimer.current);
  }, []);
  // A reconnect is a new Mac, or one that may have forgotten.
  useEffect(() => {
    if (daemonOnline && viewingRef.current.length > 0) tellViewing();
  }, [daemonOnline, tellViewing]);

  // A phone spends most of its life asleep. Reconnect the moment it wakes,
  // rather than waiting out a backoff the user is watching.
  useEffect(() => {
    const subscription = AppState.addEventListener("change", (next) => {
      // Off screen in the background, back on when it returns.
      if (viewingRef.current.length > 0 && (next === "active" || next === "background")) tellViewing();
      if (next !== "active") return;
      clientRef.current?.poke();
      // Notifications may have just been turned on in Settings.
      if (clientRef.current && !pushToken.current) fetchPushToken(clientRef.current);
      // A socket iOS kept open while the app slept can look connected and
      // have missed everything: the open threads fetch it.
      catchUpOpenThreadsRef.current();
    });
    return () => subscription.remove();
  }, [fetchPushToken, tellViewing]);

  // The folder filter reads from a different place than the status board.
  // Discovery streams what is running; a folder's list is fetched, because a
  // session stops being discoverable the moment its process exits and no
  // amount of waiting would ever stream it.
  const [folderFilter, setFolderFilterPath] = useState<string | null>(null);
  // Where the Mac says the chosen folder is. Browsing names a folder relative
  // to the Mac's home, and live sessions carry absolute paths; see
  // folderContains.
  const [folderRoot, setFolderRoot] = useState<string | null>(null);
  const [folderSessions, setFolderSessions] = useState<Session[]>([]);
  const [foundSessions, setFoundSessions] = useState<Session[]>([]);
  const [folderLoading, setFolderLoading] = useState(false);
  // Only the newest folder request may fill the list: picking folder A then B
  // used to show A's sessions under B's name when A's reply came last.
  const folderRequest = useRef<string | null>(null);
  const folderFilterRef = useRef<string | null>(null);
  const [stateFilter, setStateFilter] = useState<Session["state"] | null>(null);

  const loadFolderSessions = useCallback((path: string) => {
    const id = clientRef.current?.send({ type: "directory_sessions", path });
    if (!id) return;
    folderRequest.current = id;
    setFolderLoading(true);
    const timer = setTimeout(() => settleLaunchRequest(id), 30_000);
    launchRequests.current.set(id, {
      resolve: (event) => {
        if (folderRequest.current !== id) return;
        setFolderSessions(event.sessions ?? []);
        // A Mac that predates this echoes the path it was sent.
        if (event.type === "directory_sessions" && event.path?.startsWith("/")) {
          setFolderRoot(event.path);
        }
        setFolderLoading(false);
      },
      reject: () => {
        if (folderRequest.current === id) setFolderLoading(false);
      },
      timer,
    });
  }, [settleLaunchRequest]);

  const setFolderFilter = useCallback((path: string | null) => {
    folderFilterRef.current = path;
    folderRequest.current = null;
    setFolderFilterPath(path);
    setFolderRoot(null);
    setFolderSessions([]);
    if (path) loadFolderSessions(path);
    else setFolderLoading(false);
  }, [loadFolderSessions]);

  // A folder's list is a snapshot, so it is re-read when the Mac comes back
  // rather than left showing what was true before the connection dropped.
  // Only on reconnecting: choosing a folder already asks, and reacting to the
  // choice here too sent every request twice.
  useEffect(() => {
    if (daemonOnline && folderFilterRef.current) loadFolderSessions(folderFilterRef.current);
  }, [daemonOnline, loadFolderSessions]);

  // Side chats are listed by their thread, and a session another agent took
  // over by the session it became.
  const liveSessions = useMemo(
    () => sessions.filter((session) => !isHidden(session, dismissals) && !isHiddenFromLists(session)),
    [sessions, dismissals],
  );
  const visibleSessions = useMemo(() => {
    if (!folderFilter) {
      return liveSessions;
    }
    // Live wins over the snapshot: discovery knows the state, the question
    // and whether the session can still be typed into, none of which a
    // transcript on disk can say.
    const live = new Map(sessions.map((session) => [session.id, session]));
    const merged = folderSessions.map((session) => live.get(session.id) ?? session);
    const seen = new Set(merged.map((session) => session.id));
    for (const session of sessions) {
      if (!seen.has(session.id) && folderContains(folderFilter, folderRoot, session.cwd)) {
        merged.push(session);
      }
    }
    return merged.filter((session) => !isHidden(session, dismissals) && !isHiddenFromLists(session));
  }, [sessions, liveSessions, folderSessions, folderFilter, folderRoot, dismissals]);

  // Moving through a form, or closing its question: sent for the question on
  // screen, and settled on its own reply, as a switch is.
  const questionRequest = (
    sessionId: string,
    questionId: string | undefined,
    type: "move_question" | "close_question",
    step?: number,
  ) =>
    new Promise<void>((resolve, reject) => {
      if (!questionId) {
        reject(new Error("That question is no longer on screen."));
        return;
      }
      const id = clientRef.current?.send({
        type,
        sessionId,
        questionId,
        ...(step !== undefined ? { step } : {}),
        clientId: `${type === "move_question" ? "move" : "close"}-${newFrameId()}`,
      });
      if (!id) {
        reject(new Error("Not connected to your Mac right now."));
        return;
      }
      const timer = setTimeout(() => settleLaunchRequest(id), 30_000);
      launchRequests.current.set(id, {
        resolve: (event) => {
          if (event.type === "send_result" && event.status === "failed") {
            reject(new Error(event.error || "The Mac could not reach that question."));
          } else {
            resolve();
          }
        },
        reject,
        timer,
      });
    });

  const store: Store = useMemo(
    () => ({
      ready,
      credentials,
      sealed,
      connection,
      daemonOnline,
      daemonInfo,
      lastSeenAt,
      sessions,
      liveSessions,
      visibleSessions,
      messages,
      pageState,
      pending,
      actions,

      signIn,
      async signOut() {
        if (pushToken.current && clientRef.current) {
          clientRef.current.registerPush(pushToken.current, { finished: false, needsYou: false, agentman: false, agents: false });
        }
        try {
          await signOut();
        } catch (error) {
          if (clientRef.current) registerPushToken(clientRef.current);
          throw error;
        }
      },
      pushActive,

      notifyPrefs,
      setNotifyPrefs(prefs: NotifyPrefs) {
        notifyPrefsRef.current = prefs;
        setNotifyPrefsState(prefs);
        void AsyncStorage.setItem(NOTIFY_PREFS_KEY + "." + scope, JSON.stringify(prefs)).catch(() => {});
        if (clientRef.current) registerPushToken(clientRef.current);
      },

      refresh() {
        clientRef.current?.poke();
      },

      refreshPush() {
        const client = clientRef.current;
        if (!client) return;
        fetchPushToken(client);
      },

      openSession(sessionId) {
        desiredSubscriptions.current.add(sessionId);
        clientRef.current?.subscribe(sessionId);

        const known = messages[sessionId] ?? [];
        if (known.length === 0) {
          // First visit: load the tail of the conversation.
          setPageState((current) => ({
            ...current,
            [sessionId]: { hasMore: true, loading: true },
          }));
          if (!clientRef.current) {
            pendingInitialLoads.current.add(sessionId);
            return;
          }
          const id = clientRef.current?.send({
            type: "fetch_messages",
            sessionId,
            limit: 40,
          });
		  if (id) {
			pageRequests.current.set(id, sessionId);
		  } else {
			setPageState((current) => ({
			  ...current,
			  [sessionId]: { hasMore: true, loading: false },
			}));
		  }
          return;
        }

        // Coming back. Subscribing only starts the live tail from now, so
        // whatever the agent did while this screen was closed would be missing
        // — and because the screen already has messages, nothing else would
        // ever fetch it. Ask for the newest page and walk back until it
        // overlaps what we have.
        //
        // Bounded on purpose: a long absence stops after a few pages rather
        // than pulling a whole transcript down a phone connection. The rest is
        // still reachable by scrolling up.
        const newest = newestTimestamp(known);
        if (!clientRef.current) {
          pendingCatchUps.current.set(sessionId, {
            sessionId,
            sinceTs: newest,
            depth: 0,
          });
          return;
        }
        const id = clientRef.current?.send({
          type: "fetch_messages",
          sessionId,
          limit: CATCH_UP_PAGE,
        });
        if (id) catchUpRequests.current.set(id, { sessionId, sinceTs: newest, depth: 0 });
      },

      closeSession(sessionId) {
        // Unsubscribing on blur is what keeps idle sessions free: the daemon
        // stops tailing a transcript nobody is looking at.
        desiredSubscriptions.current.delete(sessionId);
        pendingInitialLoads.current.delete(sessionId);
        pendingCatchUps.current.delete(sessionId);
        clientRef.current?.unsubscribe(sessionId);
      },

      loadOlder(sessionId) {
        const state = pageState[sessionId];
        if (!state?.hasMore || state.loading) return;
        // A relay-deferred request retains its correlation for replay. Do not
        // pile duplicate reads onto it while its spinner is intentionally down.
        if ([...pageRequests.current.values()].includes(sessionId)) return;
        setPageState((current) => ({
          ...current,
          [sessionId]: { ...state, loading: true },
        }));
        const id = clientRef.current?.send({
          type: "fetch_messages",
          sessionId,
          before: state.cursor,
          limit: 40,
        });
		if (id) {
		  pageRequests.current.set(id, sessionId);
		} else {
		  setPageState((current) => ({
			...current,
			[sessionId]: { ...state, loading: false },
		  }));
		}
      },

      sendMessage(sessionId, text, uploadIds, references) {
        const clientId = `send-${newFrameId()}`;
        const draftScope = credentials ? draftNamespace(credentials) : undefined;
        // Kept past the Mac's acknowledgement when the agent will not show the
        // message straight away: Cursor's transcript lags its terminal, and
        // the agents in holdsMessages keep one sent while they work for later.
        const retainUntilTranscript = sessionsRef.current.some(
          (session) =>
            session.id === sessionId &&
            (session.kind === "cursor-cli" ||
              (holdsMessages(session.kind) &&
                (session.state === "busy" || session.state === "waiting_input"))),
        );
        const knownUserMessageIds = retainUntilTranscript
          ? (messagesRef.current[sessionId] ?? [])
              .filter((message) => message.role === "user" && splitSentContext(message.text ?? "").text === text)
              .map((message) => message.id)
          : undefined;
        setPending((current) => [
          ...current,
          {
            clientId,
            sessionId,
            text,
            status: "sending",
            draftScope,
            imageCount: uploadIds?.length,
            retainUntilTranscript,
            knownUserMessageIds,
          },
        ]);
        const sent = clientRef.current?.send({
          type: "send_message",
          sessionId,
          text,
          clientId,
          ...(uploadIds && uploadIds.length > 0 ? { uploadIds } : {}),
          ...(references && references.length > 0 ? { references } : {}),
        });
        if (!sent) {
          setPending((current) =>
            current.map((item) =>
              item.clientId === clientId
                ? { ...item, status: "failed", error: "Not connected" }
                : item,
            ),
          );
        }
        return clientId;
      },

      interruptSession(sessionId) {
        const clientId = `interrupt-${newFrameId()}`;
        const action: PendingAgentAction = {
          clientId,
          sessionId,
          kind: "interrupt",
          status: "sending",
        };
        setActions((current) => upsertAgentAction(current, action));
        const sent = clientRef.current?.send({
          type: "interrupt",
          sessionId,
          clientId,
        });
        if (!sent) {
          setActions((current) =>
            applyAgentActionResult(current, {
              clientId,
              status: "failed",
              error: "Your Mac is not connected.",
            }),
          );
        }
      },

      sendQueuedNow(sessionId) {
        const clientId = `send-now-${newFrameId()}`;
        setActions((current) =>
          upsertAgentAction(current, { clientId, sessionId, kind: "send_queued", status: "sending" }),
        );
        const sent = clientRef.current?.send({ type: "send_queued", sessionId, clientId });
        if (!sent) {
          setActions((current) =>
            applyAgentActionResult(current, {
              clientId,
              status: "failed",
              error: "Your Mac is not connected.",
            }),
          );
        }
      },

      answerQuestion(sessionId, answer) {
        const clientId = `answer-${newFrameId()}`;
        const question = sessions.find((session) => session.id === sessionId)?.question;
        const action: PendingAgentAction = {
          clientId,
          sessionId,
          kind: "answer",
          status: "sending",
          questionIdentity: question ? questionIdentity(question) : undefined,
        };
        setActions((current) => upsertAgentAction(current, action));
        const sent = clientRef.current?.send({
          type: "answer_question",
          sessionId,
          ...answer,
          questionId: question?.id,
          clientId,
        });
        if (!sent) {
          setActions((current) =>
            applyAgentActionResult(current, {
              clientId,
              status: "failed",
              error: "Your Mac is not connected.",
            }),
          );
        }
        // The question clears itself on the next discovery sweep, so the row
        // is left alone rather than optimistically hidden — if the keystroke
        // did not land, the user needs to still see the choice.
      },

      dismissPending(clientId) {
        setPending((current) => current.filter((item) => item.clientId !== clientId));
      },

      dismissSession(sessionId) {
        const session = sessions.find((item) => item.id === sessionId);
        // Re-checked here rather than trusted from the UI: between the swipe
        // starting and the finger lifting, the agent may have started working.
        if (!session || !canDismiss(session)) return;
        setDismissals((current) => {
          const next = recordDismissal(session, current);
          void saveDismissals(next, scope);
          return next;
        });
      },

      restoreSession(sessionId) {
        setDismissals((current) => {
          if (!(sessionId in current)) return current;
          const next = { ...current };
          delete next[sessionId];
          void saveDismissals(next, scope);
          return next;
        });
      },

      restoreAllSessions() {
        setDismissals(() => {
          void saveDismissals({}, scope);
          return {};
        });
      },

      openServer(sessionId, port) {
        return new Promise<string>((resolve, reject) => {
          const client = clientRef.current;
          const id = client?.send({ type: "open_server", sessionId, port });
          if (!id) {
            reject(new Error("Not connected to your Mac right now."));
            return;
          }
          const timer = setTimeout(() => {
            settleServerRequest(id, undefined, "Your Mac took too long to share this server.");
          }, OPEN_SERVER_TIMEOUT_MS);
          serverRequests.current.set(id, { resolve, reject, timer });
        });
      },

      closeServer(sessionId, port) {
        clientRef.current?.send({ type: "close_server", sessionId, port });
      },

      stopServer(sessionId, port) {
        return new Promise<void>((resolve, reject) => {
          const client = clientRef.current;
          const id = client?.send({ type: "stop_server", sessionId, port });
          if (!id) {
            reject(new Error("Not connected to your Mac right now."));
            return;
          }
          const timer = setTimeout(() => {
            settleServerRequest(id, undefined, "Your Mac took too long to stop this server.");
          }, OPEN_SERVER_TIMEOUT_MS);
          serverRequests.current.set(id, { resolve: () => resolve(), reject, timer });
        });
      },

      titleTools(sessionId, said, steps) {
        return new Promise<string>((resolve, reject) => {
          const id = clientRef.current?.send({ type: "tools_title", sessionId, text: said, steps });
          if (!id) {
            reject(new Error("Not connected to your Mac right now."));
            return;
          }
          const timer = setTimeout(() => settleTitleRequest(id, undefined, "No title in time"), 30_000);
          titleRequests.current.set(id, { resolve, reject, timer });
        });
      },

      workspace(sessionId, type, path = "", offset, history) {
        const request = new Promise<WorkspaceResult>((resolve, reject) => {
          const id = clientRef.current?.send({
            type,
            sessionId,
            path,
            ...(offset ? { offset } : {}),
            ...(history?.commit ? { commit: history.commit } : {}),
            ...(history?.ref ? { ref: history.ref } : {}),
            ...(history?.scope === "branch" ? { scope: "branch" as const } : {}),
            ...(history?.ignoreWhitespace ? { ignoreWhitespace: true } : {}),
          });
          if (!id) {
            reject(new Error("Not connected to your Mac right now."));
            return;
          }
          const timer = setTimeout(() => {
            settleWorkspaceRequest(id, undefined, "The Mac took too long to read this workspace.");
          }, 30_000);
          workspaceRequests.current.set(id, { resolve, reject, timer });
        });
        if (!isHistoryRequest(type)) return request;
        return request.catch((reason: unknown) => {
          throw new Error(historyError(reason instanceof Error ? reason.message : String(reason)));
        });
      },

      worktrees(path, newName) {
        return new Promise<Worktree[]>((resolve, reject) => {
          const id = clientRef.current?.send(newName
            ? { type: "create_worktree", path, text: newName }
            : { type: "list_worktrees", path });
          if (!id) return reject(new Error("Device disconnected."));
          const timer = setTimeout(() => settleLaunchRequest(id), 120_000);
          launchRequests.current.set(id, {
            resolve: event => resolve(event.worktree ? [event.worktree] : event.worktrees ?? []),
            reject, timer,
          });
        });
      },

      listDirectories(path) {
        return new Promise<{ names: string[]; folders: Folder[] }>((resolve, reject) => {
          const id = clientRef.current?.send({ type: "list_directories", path });
          if (!id) {
            reject(new Error("Not connected to your Mac right now."));
            return;
          }
          const timer = setTimeout(() => settleLaunchRequest(id), 30_000);
          launchRequests.current.set(id, {
            resolve: (event) => resolve({
              names: event.directories ?? [],
              // A Mac that predates folder counts simply sends none, and the
              // browser shows the folders without them.
              folders: event.folders ?? [],
            }),
            reject,
            timer,
          });
        });
      },

      createDirectory(path) {
        return new Promise<{ names: string[]; folders: Folder[] }>((resolve, reject) => {
          const id = clientRef.current?.send({ type: "create_directory", path });
          if (!id) {
            reject(new Error("Not connected to your Mac right now."));
            return;
          }
          const timer = setTimeout(() => settleLaunchRequest(id), 30_000);
          launchRequests.current.set(id, {
            resolve: (event) => resolve({
              names: event.directories ?? [],
              folders: event.folders ?? [],
            }),
            reject,
            timer,
          });
        });
      },

      usage(days) {
        return new Promise<Usage>((resolve, reject) => {
          const id = clientRef.current?.send({ type: "usage", days });
          if (!id) {
            reject(new Error("Not connected to your Mac right now."));
            return;
          }
          // The first read of a long range takes the Mac a few seconds.
          const timer = setTimeout(() => settleLaunchRequest(id), 60_000);
          launchRequests.current.set(id, {
            resolve: (event) => event.usage ? resolve(event.usage) : reject(new Error("Couldn't load usage data from your Mac.")),
            reject: (error) => reject(/unsupported request|usage covers/.test(error.message)
              ? new Error("Update agentman on your Mac to see usage here.")
              : error),
            timer,
          });
        });
      },

      limits(force) {
        return new Promise<Limits>((resolve, reject) => {
          const id = clientRef.current?.send(force ? { type: "limits", force: true } : { type: "limits" });
          if (!id) {
            reject(new Error("Not connected to your Mac right now."));
            return;
          }
          // Asking Claude Code takes the Mac a second or two.
          const timer = setTimeout(() => settleLaunchRequest(id), 60_000);
          launchRequests.current.set(id, {
            resolve: (event) => event.limits ? resolve(event.limits) : reject(new Error("Couldn't load plan limits from your Mac.")),
            reject: (error) => reject(/unsupported request/.test(error.message)
              ? new Error("Update agentman on your Mac to see plan limits here.")
              : error),
            timer,
          });
        });
      },

      search(query, sessionId) {
        return new Promise<SearchResults>((resolve, reject) => {
          const id = clientRef.current?.send({ type: "search", text: query.slice(0, 200), sessionId });
          if (!id) {
            reject(new Error("Not connected to your Mac right now."));
            return;
          }
          const timer = setTimeout(() => settleAskRequest(id), 20_000);
          askRequests.current.set(id, {
            resolve: (event) => event.search ? resolve(event.search) : reject(new Error("Search failed. Your Mac didn't respond.")),
            reject: (error) => reject(/unsupported request/.test(error.message)
              ? new Error("Update agentman on your Mac to search here.")
              : error),
            timer,
          });
        });
      },

      rememberSession(session) {
        setFoundSessions((current) => [session, ...current.filter((other) => other.id !== session.id)].slice(0, 50));
      },

      sideChats(sessionId) {
        return sideChatsOf(sessionId, sessions, foundSessions);
      },

      findSideChats(session) {
        // One whose agent has ended is only in its folder's history.
        const id = clientRef.current?.send({ type: "directory_sessions", path: session.cwd });
        if (!id) return;
        const timer = setTimeout(() => settleLaunchRequest(id), 30_000);
        launchRequests.current.set(id, {
          resolve: (event) => {
            const past = sideChatsOf(session.id, event.sessions ?? []);
            if (past.length === 0) return;
            const ids = new Set(past.map((side) => side.id));
            setFoundSessions((current) => [...past, ...current.filter((other) => !ids.has(other.id))].slice(0, 50));
          },
          reject: () => {},
          timer,
        });
      },

      listFolders() {
        return new Promise<Folder[]>((resolve, reject) => {
          const id = clientRef.current?.send({ type: "list_folders" });
          if (!id) {
            reject(new Error("Not connected to your Mac right now."));
            return;
          }
          const timer = setTimeout(() => settleLaunchRequest(id), 30_000);
          launchRequests.current.set(id, {
            resolve: (event) => resolve(event.folders ?? []), reject, timer,
          });
        });
      },

      folderFilter,
      folderRoot,
      folderLoading,
      setFolderFilter,
      findSession(id) {
        return (
          sessions.find((session) => session.id === id) ??
          folderSessions.find((session) => session.id === id) ??
          foundSessions.find((session) => session.id === id)
        );
      },
      stateFilter,
      setStateFilter,

      resumeSession(sessionId) {
        return resumeSessionOnce(sessionId);
      },

      endSession(sessionId) {
        return new Promise<void>((resolve, reject) => {
          const id = clientRef.current?.send({ type: "end_session", sessionId });
          if (!id) {
            reject(new Error("Not connected to your Mac right now."));
            return;
          }
          const timer = setTimeout(() => settleLaunchRequest(id), 30_000);
          launchRequests.current.set(id, {
            resolve: () => resolve(), reject, timer,
          });
        });
      },

      handoffSession(sessionId) {
        return new Promise<string>((resolve, reject) => {
          const id = clientRef.current?.send({ type: "handoff_session", sessionId });
          if (!id) {
            reject(new Error("Not connected to your Mac right now."));
            return;
          }
          // A move waits for one side to let go of the chat before the other
          // opens: a few seconds, rarely more.
          const timer = setTimeout(() => settleLaunchRequest(id), 45_000);
          launchRequests.current.set(id, {
            resolve: (event) => resolve(event.sessionId ?? sessionId), reject, timer,
          });
        });
      },

      setViewing,

      switchAgent(sessionId, kind, text, uploadIds, references) {
        return relatedSession({
          type: "switch_agent", sessionId, kind, text,
          ...(uploadIds && uploadIds.length > 0 ? { uploadIds } : {}),
          ...(references && references.length > 0 ? { references } : {}),
        });
      },

      startSideChat(sessionId, question, uploadIds, references) {
        return relatedSession({
          type: "start_side_chat", sessionId, text: question,
          ...(uploadIds && uploadIds.length > 0 ? { uploadIds } : {}),
          ...(references && references.length > 0 ? { references } : {}),
        });
      },

      forkSession(sessionId) {
        return relatedSession({ type: "fork_session", sessionId, text: "" });
      },

      setAgentAlerts(sessionId, on) {
        // The answer is the session as changed, which every app also hears.
        return new Promise<string | null>((resolve) => {
          const id = clientRef.current?.send({ type: "set_agent_alerts", sessionId, alerts: on });
          if (!id) {
            resolve("Not connected to your Mac right now.");
            return;
          }
          const timer = setTimeout(() => settleAskRequest(id), 20_000);
          askRequests.current.set(id, {
            resolve: (reply) => resolve(reply.type === "error" ? reply.error || "Couldn't change that." : null),
            reject: (error) => resolve(error.message),
            timer,
          });
        });
      },

      renameSession(sessionId, name) {
        // The answer is the session renamed, which every app also hears.
        return new Promise<string | null>((resolve) => {
          const id = clientRef.current?.send({ type: "rename_session", sessionId, text: name.trim() });
          if (!id) {
            resolve("Not connected to your Mac right now.");
            return;
          }
          const timer = setTimeout(() => settleAskRequest(id), 20_000);
          askRequests.current.set(id, {
            resolve: (reply) => resolve(reply.type === "error" ? reply.error || "Couldn't rename it." : null),
            reject: (error) => resolve(error.message),
            timer,
          });
        });
      },

      startSession(kind, path, text) {
        return new Promise<string>((resolve, reject) => {
          const id = clientRef.current?.send({
            type: "start_session", kind, path, text, clientId: newFrameId(),
          });
          if (!id) {
            reject(new Error("Not connected to your Mac right now."));
            return;
          }
          const timer = setTimeout(() => settleLaunchRequest(id), 30_000);
          launchRequests.current.set(id, {
            resolve: (event) => {
              if (event.sessionId) resolve(event.sessionId);
              else reject(new Error("The Mac started an agent but returned no session ID."));
            }, reject, timer,
          });
        });
      },

      listArtifacts(sessionId) {
        return new Promise<Artifact[]>((resolve, reject) => {
          const id = clientRef.current?.send({ type: "list_artifacts", sessionId });
          if (!id) {
            reject(new Error("Not connected to your Mac right now."));
            return;
          }
          const timer = setTimeout(() => settleLaunchRequest(id), 30_000);
          launchRequests.current.set(id, {
            // A missing list is an empty one; see decodeDaemonEvent.
            resolve: (event) => resolve(event.artifacts ?? []), reject, timer,
          });
        });
      },

      readArtifact(sessionId, name) {
        return new Promise<WorkspaceResult>((resolve, reject) => {
          const id = clientRef.current?.send({ type: "read_artifact", sessionId, path: name });
          if (!id) {
            reject(new Error("Not connected to your Mac right now."));
            return;
          }
          const timer = setTimeout(() => {
            settleWorkspaceRequest(id, undefined, "The Mac took too long to read this artifact.");
          }, 30_000);
          workspaceRequests.current.set(id, { resolve, reject, timer });
        });
      },

      reviewArtifact(sessionId, name, approve, comment) {
        return new Promise<void>((resolve, reject) => {
          const text = comment?.trim();
          const id = clientRef.current?.send({
            type: "review_artifact",
            sessionId,
            path: name,
            approve,
            ...(text ? { text } : {}),
            clientId: `review-${newFrameId()}`,
          });
          if (!id) {
            reject(new Error("Not connected to your Mac right now."));
            return;
          }
          const timer = setTimeout(() => settleLaunchRequest(id), 30_000);
          launchRequests.current.set(id, {
            resolve: (event) => {
              if (event.type === "send_result" && event.status === "failed") {
                reject(new Error(event.error || "The Mac could not deliver your review."));
              } else {
                resolve();
              }
            },
            reject,
            timer,
          });
        });
      },

      switchSession(sessionId, kind, value) {
        return new Promise<void>((resolve, reject) => {
          const id = clientRef.current?.send({
            type: kind === "mode" ? "set_mode" : "set_model",
            sessionId,
            text: value,
            clientId: `switch-${newFrameId()}`,
          });
          if (!id) {
            reject(new Error("Not connected to your Mac right now."));
            return;
          }
          // Answered like a send, so it settles on its own reply frame; see
          // the send_result case above.
          const timer = setTimeout(() => settleLaunchRequest(id), 30_000);
          launchRequests.current.set(id, {
            resolve: (event) => {
              if (event.type === "send_result" && event.status === "failed") {
                reject(new Error(event.error || `The Mac could not switch the ${kind}.`));
              } else {
                resolve();
              }
            },
            reject,
            timer,
          });
        });
      },

      moveQuestion(sessionId, step) {
        const questionId = sessions.find((session) => session.id === sessionId)?.question?.id;
        return questionRequest(sessionId, questionId, "move_question", step);
      },

      closeQuestion(sessionId) {
        const questionId = sessions.find((session) => session.id === sessionId)?.question?.id;
        return questionRequest(sessionId, questionId, "close_question");
      },

      ask(request, timeoutMs = 20_000) {
        return new Promise<DaemonEvent>((resolve, reject) => {
          const id = clientRef.current?.send(request);
          if (!id) {
            reject(new Error("Not connected to your Mac right now."));
            return;
          }
          const timer = setTimeout(() => settleAskRequest(id), timeoutMs);
          askRequests.current.set(id, { resolve, reject, timer });
        });
      },

      listen(listener) {
        listeners.current.add(listener);
        return () => {
          listeners.current.delete(listener);
        };
      },

      prefs,
      prefsOutdated,

      changePrefs(change) {
        return new Promise<Prefs>((resolve, reject) => {
          const id = clientRef.current?.send({ type: "change_prefs", change });
          if (!id) {
            reject(new Error("Not connected to your Mac right now."));
            return;
          }
          const timer = setTimeout(() => settleAskRequest(id), 30_000);
          askRequests.current.set(id, {
            resolve: (event) => event.prefs ? resolve(event.prefs) : reject(new Error("Couldn't confirm project changes from your Mac.")),
            reject: (error) => {
              if (/unsupported request/i.test(error.message)) {
                setPrefsOutdated(true);
                reject(new Error("Update Agentman on your Mac to change projects from here."));
              } else {
                reject(error);
              }
            },
            timer,
          });
        });
      },

      projectPicture(project) {
        return new Promise<ProjectPicture>((resolve, reject) => {
          const id = clientRef.current?.send({ type: "project_picture", change: { project } });
          if (!id) {
            reject(new Error("Not connected to your Mac right now."));
            return;
          }
          const timer = setTimeout(() => settleAskRequest(id), 30_000);
          askRequests.current.set(id, {
            resolve: (event) => event.projectPicture ? resolve(event.projectPicture) : reject(new Error("Couldn't load the image from your Mac.")),
            reject,
            timer,
          });
        });
      },
    }),
    [signIn, signOut, pushActive, scope, ready, credentials, sealed, connection, daemonOnline, daemonInfo, lastSeenAt, sessions, liveSessions, visibleSessions, messages, pageState, pending, actions, dismissals, folderFilter, folderRoot, folderLoading, setFolderFilter, folderSessions, foundSessions, stateFilter, notifyPrefs, attach, settleServerRequest, settleWorkspaceRequest, settleLaunchRequest, relatedSession, setViewing, resumeSessionOnce, registerPushToken, clearLaunchRequests, clearWorkspaceRequests, settleAskRequest, prefs, prefsOutdated],
  );

  return <StoreContext.Provider value={store}>{children}</StoreContext.Provider>;
}

/** Turns a daemon refusal into something worth reading on a phone. */
function serverErrorMessage(error?: string): string {
  if (!error) return "The Mac could not share this server.";
  // A daemon older than this feature rejects the request type outright.
  if (error.includes("unsupported request")) {
    return "Update agentman on your Mac to open servers from your phone.";
  }
  return error.replace(/^(daemon|servers): /, "");
}
