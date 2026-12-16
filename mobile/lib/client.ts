import { draftNamespace } from "./draft-policy";
import AsyncStorage from "@react-native-async-storage/async-storage";
import * as SecureStore from "expo-secure-store";
import { Platform } from "react-native";
import {
  Control,
  DaemonEvent,
  Envelope,
  PROTOCOL_VERSION,
  Request,
  decodeControl,
  decodeDaemonEvent,
  decodeEnvelope,
} from "./protocol";
import { deviceInfo } from "./device";
import { encode, newPrivateKey, Session } from "./e2e";
import { nativeAead, nativeRandom } from "./e2e-native";
import { newFrameId } from "./id";
import { installId } from "./install";
import { normalizeCredentials, normalizeRelayUrl, type StoredSealing, pairingProblem } from "./pairing";
import { webSocketProtocols } from "./socket-auth";

const STORAGE_KEY = "agentman.credentials";
const PAIR_TIMEOUT_MS = 15_000;
const CONNECT_TIMEOUT_MS = 15_000;
const ACTION_TIMEOUT_MS = 15_000;
const SECURE_OPTIONS: SecureStore.SecureStoreOptions = {
  keychainAccessible: SecureStore.WHEN_UNLOCKED_THIS_DEVICE_ONLY,
};

export interface Credentials {
  relayUrl: string;
  token: string;
  /** This phone's keys for sealing with the Mac (lib/e2e.ts). */
  e2e?: StoredSealing;
}

/** A new private key, and the Mac's key and secret from its QR code. */
function sealingFor(sealing?: { mac?: string; secret?: string }): StoredSealing {
  const keys: StoredSealing = { key: encode(newPrivateKey(nativeRandom)) };
  if (sealing?.mac && sealing.secret) {
    keys.mac = sealing.mac;
    keys.secret = sealing.secret;
  }
  return keys;
}

export async function loadCredentials(): Promise<Credentials | null> {
	if (Platform.OS === "web") {
		return parseCredentials(await AsyncStorage.getItem(STORAGE_KEY));
	}

	const secured = parseCredentials(await SecureStore.getItemAsync(STORAGE_KEY));
	if (secured) {
		// A previous migration may have crashed after the protected write but
		// before deleting the plaintext copy. Retry that cleanup on every launch.
		await AsyncStorage.removeItem(STORAGE_KEY).catch(() => {});
		return secured;
	}

	// One-time migration from releases that kept the bearer in AsyncStorage.
	// Write the protected copy first; a crash between the operations leaves a
	// duplicate to clean up, never a lost credential.
	const legacyRaw = await AsyncStorage.getItem(STORAGE_KEY);
	const legacy = parseCredentials(legacyRaw);
	if (!legacy) {
		// Remove malformed or policy-rejected legacy bearer data as well; it is
		// no longer usable and should not remain in plaintext storage forever.
		if (legacyRaw) await AsyncStorage.removeItem(STORAGE_KEY).catch(() => {});
		return null;
	}
	await SecureStore.setItemAsync(STORAGE_KEY, JSON.stringify(legacy), SECURE_OPTIONS);
	await AsyncStorage.removeItem(STORAGE_KEY);
	return legacy;
}

export async function clearCredentials(): Promise<void> {
	if (Platform.OS !== "web") {
		await SecureStore.deleteItemAsync(STORAGE_KEY);
	}
	await AsyncStorage.removeItem(STORAGE_KEY);
}

function parseCredentials(raw: string | null): Credentials | null {
	if (!raw) return null;
	try {
		return normalizeCredentials(JSON.parse(raw));
	} catch {
		return null;
	}
}

/** Exchange a scanned pairing token for a device token. The Mac's key and
 *  secret, when the code carried them, let the phone seal from the start. */
export async function pairWithToken(
  relayUrl: string,
  token: string,
  sealing?: { mac?: string; secret?: string },
): Promise<Credentials> {
  const payload = normalizeCredentials({ relayUrl, token });
  if (!payload) throw new Error("This pairing link is invalid. Generate a fresh one with `am pair`.");
  // Same endpoint: the relay tells a scanned token from a typed code by its
  // shape, so the client cannot pick which path it gets.
  return pair(payload.relayUrl, payload.token, sealing);
}

/** Exchange a pairing code for a long-lived device token. */
export async function pair(
  relayUrl: string,
  code: string,
  sealing?: { mac?: string; secret?: string },
): Promise<Credentials> {
  const base = normalizeRelayUrl(relayUrl);
  const controller = new AbortController();
  const timeout = setTimeout(() => controller.abort(), PAIR_TIMEOUT_MS);
  try {
    const response = await fetch(`${base}/pair`, {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      // This install's own id: pairing it again is the same device on the Mac.
      body: JSON.stringify({ code: code.replace(/\s/g, ""), deviceId: await installId(AsyncStorage, newFrameId) }),
      signal: controller.signal,
    });

    if (!response.ok) {
      const body = (await response.json().catch(() => ({}))) as { error?: string };
      throw new Error(pairingProblem(response.status, body.error));
    }
    const body = (await response.json()) as { token?: string };
    const creds = normalizeCredentials({ relayUrl: base, token: body.token, e2e: sealingFor(sealing) });
    if (!creds) throw new Error("The relay did not return a valid token.");

    return creds;
  } catch (error) {
    if (controller.signal.aborted) {
      throw new Error("Pairing timed out. Check the relay address and try again.");
    }
    throw error;
  } finally {
    clearTimeout(timeout);
  }
}

export type ConnectionState =
  | "connecting"
  | "online"
  | "offline"
  | "incompatible"
  /** The computer removed this phone; only pairing again brings it back. */
  | "removed"
  /** The computer can't confirm this phone's key; pairing again does. */
  | "unconfirmed"
  | "unpaired";

export interface ClientHandlers {
  onEvent(event: DaemonEvent, replyTo?: string): void;
  onControl(control: Control, replyTo?: string): void;
  onConnectionChange(state: ConnectionState, daemonOnline: boolean): void;
  /** The credentials have changed and are to be kept: the Mac's key
   *  learned, a secret spent, keys made for a pairing from before them. */
  onCredentials?(creds: Credentials): void;
}

/** How long to wait for the Mac to answer a request for a session. */
const OPEN_TIMEOUT_MS = 15_000;

/**
 * Live connection to the daemon, by way of the relay.
 *
 * Reconnects on its own, because a phone loses its connection constantly —
 * screen lock, cell handover, a lift. None of that is worth an error message,
 * so the UI only ever shows two things: whether the Mac is reachable, and how
 * long it has been gone.
 */
export class Client {
  private ws: WebSocket | null = null;
  private creds: Credentials;
  private handlers: ClientHandlers;
  private closed = false;
  /**
   * The relay refused this build's protocol version. Reconnecting cannot fix
   * that — only a newer app can — so retrying stops and the explanation stays
   * on screen instead of being overwritten by the close that follows it.
   */
  private incompatible = false;
  /** The computer removed this phone: retrying would meet the same refusal. */
  private removed = false;
  /** Re-sent after every reconnect, like subscriptions. */
  private attempt = 0;
  private retryTimer: ReturnType<typeof setTimeout> | null = null;
  private connectTimer: ReturnType<typeof setTimeout> | null = null;
  /** Sessions we want streamed, re-sent after every reconnect. */
  private subscriptions = new Set<string>();
  /**
   * Read requests survive a routine socket handover. A history request sent
   * just before the connection closes is safe to repeat because messages are
   * merged by stable id; losing it would leave the session spinner stuck.
   */
  private replayable = new Map<string, Request>();
  /** Non-idempotent commands cannot be replayed safely. Track them only so a
   * disconnect can turn an endless "sending" state into an honest unknown
   * outcome that asks the user to inspect the session before retrying. */
  private inFlightActions = new Map<string, Request>();
  private actionTimers = new Map<string, ReturnType<typeof setTimeout>>();

  /**
   * Sealing (lib/e2e.ts). Every connection opens a session before anything
   * else is sent, and from then on requests go sealed and only sealed
   * events are believed. A Mac too old to seal is talked to unsealed, as
   * before, but only one this phone has never sealed with: once the Mac's
   * key is known, an answer that it can't seal is not the Mac's.
   */
  private session: Session;
  /** "off": this Mac doesn't seal, and never has with this phone. */
  private sealing: "on" | "off" = "on";
  /** The id of the session request awaiting its answer. */
  private opening: string | null = null;
  private openTimer: ReturnType<typeof setTimeout> | null = null;
  private reopenTimer: ReturnType<typeof setTimeout> | null = null;
  /** The Mac can't confirm this phone: retrying would meet the same refusal. */
  private unconfirmed = false;
  /** The Mac is online, by the relay's word, but no session is open yet. */
  private daemonUp = false;
  private lastReopen = 0;
  /** Frames are opened and sent in order, though sealing takes a moment. */
  private inbox: Promise<void> = Promise.resolve();
  private outbox: Promise<void> = Promise.resolve();

  constructor(creds: Credentials, handlers: ClientHandlers) {
    this.handlers = handlers;
    if (!creds.e2e) {
      // Paired before sealing: keys of its own from now on, kept with the
      // credentials. The Mac takes them on trust, once.
      creds = { ...creds, e2e: sealingFor() };
      this.creds = creds;
      // At once, so a connection made again starts from these keys.
      this.handlers.onCredentials?.(creds);
    }
    this.creds = creds;
    this.session = new Session(nativeAead, nativeRandom, creds.e2e!);
  }

  /** Whether this phone seals with the Mac: images it sends are sealed
   *  too, and a sealed message's must be. */
  get sealed(): boolean {
    return this.sealing === "on";
  }

  /** Whether requests can go now: connected, and sealed if sealing. */
  private canSend(): boolean {
    return this.ws?.readyState === WebSocket.OPEN && (this.sealing === "off" || this.session.ready);
  }

  connect(): void {
	if (this.closed || this.incompatible || this.removed || this.unconfirmed) return;
	if (
	  this.ws?.readyState === WebSocket.CONNECTING ||
	  this.ws?.readyState === WebSocket.OPEN
	) {
	  return;
	}
	if (this.retryTimer) clearTimeout(this.retryTimer);
	this.retryTimer = null;
	this.handlers.onConnectionChange("connecting", false);

	// React Native can authenticate the upgrade with a header, keeping the
	// year-long device token out of proxy access logs. Browsers cannot set
	// websocket headers, so web offers the token as a subprotocol instead of
	// putting it in the URL; the relay selects only the non-secret one.
	let ws: WebSocket;
	try {
	  const endpoint = `${normalizeRelayUrl(this.creds.relayUrl).replace(/^http/, "ws")}/ws/app`;
	  ws = Platform.OS === "web"
	    ? new WebSocket(endpoint, webSocketProtocols(this.creds.token))
	    : new NativeWebSocket(endpoint, null, {
	        headers: { Authorization: `Bearer ${this.creds.token}` },
	      });
	} catch {
	  this.handlers.onConnectionChange("offline", false);
	  this.scheduleRetry();
	  return;
	}
	this.ws = ws;
	this.clearConnectTimer();
	this.connectTimer = setTimeout(() => {
	  if (this.ws !== ws || this.closed || ws.readyState !== WebSocket.CONNECTING) return;
	  // Some mobile network failures never produce onerror/onclose. Detach first
	  // so the eventual close event from this stale socket cannot schedule a
	  // second retry or tear down its replacement.
	  this.ws = null;
	  this.clearConnectTimer();
	  try {
	    ws.close();
	  } catch {
	    // A half-created native socket can reject close; it is already detached.
	  }
	  this.handlers.onConnectionChange("offline", false);
	  this.scheduleRetry();
	}, CONNECT_TIMEOUT_MS);

	ws.onopen = () => {
	  if (this.ws !== ws || this.closed) return;
      this.clearConnectTimer();
      this.attempt = 0;
      this.inbox = Promise.resolve();
      this.outbox = Promise.resolve();
      // Asked again on every connection: a Mac too old to seal last time
      // may have been updated since.
      this.sealing = "on";
      this.openSession();
    };

	ws.onmessage = (event) => {
	  if (this.ws !== ws || this.closed) return;
	  const envelope = decodeEnvelope(String(event.data));
	  if (!envelope) return;
	  if (envelope.to === "relay") {
		const control = decodeControl(envelope.payload);
		if (!control) return;
		if (control.type === "error" && control.message === "unsupported protocol version") {
		  this.incompatible = true;
		  this.handlers.onConnectionChange("incompatible", false);
		}
		if (control.type === "device_removed") {
		  this.removed = true;
		  this.handlers.onConnectionChange("removed", false);
		}
		if (envelope.replyTo && control.type === "error") {
		  // Relay protocol/address errors are permanent for this request. Keeping
		  // them replayable would retry forever and leave a stale correlation id.
		  this.replayable.delete(envelope.replyTo);
		  this.failAction(envelope.replyTo, control.message ?? "The relay rejected this request.");
		} else if (envelope.replyTo && control.type === "daemon_offline") {
		  // Reads are safe to replay when the Mac returns; actions are not.
		  this.failAction(envelope.replyTo, control.message ?? "The daemon is offline.");
		}
        if (control.type === "hello") {
          this.daemonUp = control.daemonOnline ?? false;
          // With the Mac there, online once a session is open, so nothing is
          // sent before it: until then, still connecting.
          if (!this.daemonUp || this.canSend()) this.handlers.onConnectionChange("online", this.daemonUp);
        } else if (control.type === "daemon_online") {
          this.daemonUp = true;
          // A Mac back from away has a new group key, and may have been
          // updated to seal: a new session either way. What waits to be
          // sent goes once it is open, or once the Mac says it can't seal.
          this.sealing = "on";
          this.openSession();
        } else if (control.type === "daemon_offline") {
          this.daemonUp = false;
          this.handlers.onConnectionChange("online", false);
        }
        this.handlers.onControl(control, envelope.replyTo);
        return;
	  }
	  if (envelope.to === "app") {
	    // In order: opening a sealed event takes a moment, and the next one
	    // must not overtake it.
	    this.inbox = this.inbox.then(() => this.receive(ws, envelope)).catch(() => {});
	  }
    };

    ws.onerror = () => {
      // Surfaced through onclose; a socket error on mobile is routine.
    };

	ws.onclose = () => {
	  // An older socket can close after poke() has already installed a fresh
	  // one. It must not null out that replacement or schedule a second retry.
	  if (this.ws !== ws) return;
	  this.clearConnectTimer();
	  this.clearOpenTimer();
	  this.ws = null;
	  this.opening = null;
	  this.daemonUp = false;
      if (this.closed) return;
	  for (const id of Array.from(this.inFlightActions.keys())) {
		this.failAction(id,
		  "Connection closed before the daemon confirmed this action. Check the session before retrying.");
	  }
      // The relay already said why it hung up. Leave that on screen rather than
      // replacing it with "offline" and retrying against the same wall.
      if (this.incompatible || this.removed || this.unconfirmed) return;
      this.handlers.onConnectionChange("offline", false);
      this.scheduleRetry();
    };
  }

  private scheduleRetry(): void {
    if (this.closed || this.incompatible || this.removed || this.unconfirmed) return;
    if (this.retryTimer) clearTimeout(this.retryTimer);
    // Back off, but stay responsive: someone staring at the screen waiting for
    // it to come back should not wait 30s for the next try.
    const delay = Math.min(1000 * 2 ** this.attempt, 15000);
    this.attempt += 1;
    this.retryTimer = setTimeout(() => this.connect(), delay);
  }

  private clearConnectTimer(): void {
    if (!this.connectTimer) return;
    clearTimeout(this.connectTimer);
    this.connectTimer = null;
  }

  private clearOpenTimer(): void {
    if (this.openTimer) clearTimeout(this.openTimer);
    this.openTimer = null;
    if (this.reopenTimer) clearTimeout(this.reopenTimer);
    this.reopenTimer = null;
  }

  /** Asks the Mac for a session; what waits to be sent goes once it opens. */
  private openSession(): void {
    const ws = this.ws;
    if (!ws || ws.readyState !== WebSocket.OPEN || this.sealing === "off") return;
    this.clearOpenTimer();
    const id = newFrameId();
    this.opening = id;
    this.lastReopen = Date.now();
    this.rawWrite(id, { type: "e2e_open", e2e: this.session.ask() } as unknown as Request);
    // A Mac that never answers, the relay having lost the request: ask again.
    this.openTimer = setTimeout(() => {
      if (this.ws === ws && this.opening === id && this.daemonUp) this.openSession();
    }, OPEN_TIMEOUT_MS);
  }

  /** The Mac has moved on to another session: ask again, but not in a
   *  loop. Asked too soon after the last time, it asks when it may. */
  private reopen(): void {
    if (this.sealing === "off" || this.opening || this.reopenTimer) return;
    const wait = this.lastReopen + 2_000 - Date.now();
    if (wait <= 0) {
      this.openSession();
      return;
    }
    const ws = this.ws;
    this.reopenTimer = setTimeout(() => {
      this.reopenTimer = null;
      if (this.ws === ws && !this.closed) this.reopen();
    }, wait);
  }

  /** Requests can go: what streams and what waits is sent. */
  private ready(): void {
    if (this.daemonUp) this.handlers.onConnectionChange("online", true);
    // Re-establish streaming for whatever screen is open: the relay holds no
    // state, so a reconnect starts from nothing on its side.
    this.sendSubscriptions();
    this.resendReplayable();
    // Saying which phone this is, for the Mac's list of devices.
    this.write(newFrameId(), { type: "list_sessions", device: deviceInfo() });
  }

  /** One frame from the Mac. */
  private async receive(ws: WebSocket, envelope: Envelope): Promise<void> {
    if (this.ws !== ws || this.closed) return;
    const replyTo = envelope.replyTo;
    let payload: unknown = envelope.payload;
    if (envelope.sealed) {
      if (this.sealing === "off" || !this.session.ready) return;
      let opened: unknown;
      try {
        opened = await this.session.open(envelope.id, replyTo ?? "", envelope.sealed);
      } catch {
        return; // not the Mac's, or replayed
      }
      if (this.ws !== ws) return;
      if (opened === "elsewhere") {
        this.reopen();
        return;
      }
      payload = opened;
    } else if (this.sealing === "on") {
      // Unsealed, only what opening a session needs is believed.
      await this.unsealedWhileSealing(ws, replyTo, payload);
      return;
    }
    this.deliver(payload, replyTo);
  }

  private async unsealedWhileSealing(ws: WebSocket, replyTo: string | undefined, payload: unknown): Promise<void> {
    const body = payload as { type?: unknown; error?: unknown; e2e?: { mac?: unknown; box?: unknown } } | null;
    if (!body || typeof body !== "object") return;
    if (body.type === "e2e_reopen") {
      this.reopen();
      return;
    }
    if (!this.opening || replyTo !== this.opening) return;
    if (body.type === "e2e_session" && typeof body.e2e?.mac === "string" && typeof body.e2e?.box === "string") {
      let kept;
      try {
        kept = await this.session.accept({ mac: body.e2e.mac, box: body.e2e.box });
      } catch {
        // Not the Mac's answer. Ask again when the timer says.
        return;
      }
      if (this.ws !== ws || this.opening !== replyTo) return;
      this.opening = null;
      this.clearOpenTimer();
      const before = this.creds.e2e;
      if (before?.mac !== kept.mac || before?.secret !== kept.secret) {
        this.creds = { ...this.creds, e2e: kept };
        this.session.remember(kept);
        this.handlers.onCredentials?.(this.creds);
      }
      this.ready();
      return;
    }
    if (body.type === "error") {
      const message = typeof body.error === "string" ? body.error : "";
      this.opening = null;
      this.clearOpenTimer();
      if (/^unsupported request/.test(message) && !this.creds.e2e?.mac) {
        // A Mac from before sealing, and this phone has never sealed with
        // it: as before.
        this.sealing = "off";
        this.ready();
        return;
      }
      if (/^unsupported request/.test(message)) {
        // A Mac this phone has sealed with, now saying it can't: not to be
        // believed, and nothing to send unsealed meanwhile.
        this.incompatible = true;
        this.handlers.onConnectionChange("incompatible", false);
        return;
      }
      this.unconfirmed = true;
      this.handlers.onConnectionChange("unconfirmed", false);
      try {
        ws.close();
      } catch {
        // Already closing.
      }
    }
  }

  /** An event, opened: to whatever waits on it. */
  private deliver(payload: unknown, replyTo?: string): void {
    const daemonEvent = decodeDaemonEvent(payload);
    if (!daemonEvent) return;
    if (replyTo) {
      if (daemonEvent.type === "page" || daemonEvent.type === "workspace" ||
          daemonEvent.type === "directories" || daemonEvent.type === "error") {
        this.replayable.delete(replyTo);
      }
      if (daemonEvent.type === "send_result" || daemonEvent.type === "session_started" ||
          daemonEvent.type === "error") this.finishAction(replyTo);
    }
    this.handlers.onEvent(daemonEvent, replyTo);
  }

  private resendReplayable(): void {
    if (!this.canSend()) return;
    for (const [id, request] of this.replayable) this.write(id, request);
  }

  private sendSubscriptions(): void {
    if (!this.canSend()) return;
    for (const sessionId of this.subscriptions) {
      this.write(newFrameId(), { type: "subscribe", sessionId });
    }
  }

  /** Reconnect immediately, e.g. when the app returns to the foreground. */
  poke(): void {
	if (this.ws?.readyState === WebSocket.OPEN) {
	  if (!this.canSend()) {
	    if (!this.opening) this.openSession();
	    return;
	  }
      this.resendReplayable();
      this.send({ type: "list_sessions" });
	  return;
	}
	if (this.ws?.readyState === WebSocket.CONNECTING) return;
    this.attempt = 0;
    if (this.retryTimer) clearTimeout(this.retryTimer);
	this.retryTimer = null;
    this.connect();
  }

  send(request: Request): string | null {
    const id = newFrameId();
	if (request.type === "fetch_messages" || request.type === "list_files" ||
	    request.type === "read_file" || request.type === "list_changes" ||
	    request.type === "file_diff" || request.type === "list_directories" ||
	    request.type === "list_commits" || request.type === "commit_files" ||
	    request.type === "commit_diff" || request.type === "list_branches") {
	  // Queue while offline and replay after a disconnect. Bound the queue so a
	  // broken caller cannot retain arbitrary request state forever.
	  if (this.replayable.size >= 64) return null;
	  this.replayable.set(id, request);
	  if (this.canSend()) this.write(id, request);
	  return id;
	}
	if (!this.canSend()) return null;
	if (request.clientId && isAction(request)) {
	  this.inFlightActions.set(id, request);
	  this.actionTimers.set(id, setTimeout(() => {
		this.failAction(
		  id,
		  "The daemon did not confirm this action in time. Check the session before retrying.",
		);
	  }, request.type === "start_session" ? 30_000 : ACTION_TIMEOUT_MS));
	}
	if (!this.write(id, request)) {
	  this.finishAction(id);
	  return null;
	}
	return id;
  }

  /**
   * Hands the Mac a push token so it can reach this phone once iOS has
   * suspended the app. Re-sent on every connect: the daemon keeps tokens in a
   * local file, and re-registering is what refreshes their last-seen stamp so
   * an active phone is never aged out.
   */
  /**
   * Hand the Mac a push token. Returns the request's id, or null when the
   * socket is not open. The store decides when to send it and whether the Mac
   * kept it: see lib/push-registration.ts.
   */
  registerPush(
    token: string,
    notify?: { finished: boolean; needsYou: boolean; agentman: boolean; agents: boolean },
  ): string | null {
    const id = newFrameId();
    return this.write(id, {
      type: "register_push", pushToken: token, device: deviceInfo(), ...(notify ? { notify: { ...notify, sourceId: draftNamespace(this.creds) } } : {}),
    }) ? id : null;
  }

  /** Sends a request: sealed, unless this Mac doesn't seal. */
  private write(id: string, request: Request): boolean {
    if (!this.canSend()) return false;
    if (this.sealing === "off") return this.rawWrite(id, request);
    const ws = this.ws!;
    const session = this.session;
    request = withUploadKeys(request);
    // In order: each is numbered as it is sealed, and the Mac refuses one
    // numbered lower than the last.
    this.outbox = this.outbox.then(async () => {
      const sealed = await session.seal(id, request);
      if (this.ws !== ws || ws.readyState !== WebSocket.OPEN) return;
      const envelope: Envelope = { v: PROTOCOL_VERSION, id, to: "daemon", payload: null, sealed };
      ws.send(JSON.stringify(envelope));
    }).catch(() => {});
    return true;
  }

  /** Sends a request as it is: unsealed, so no upload's key goes with it. */
  private rawWrite(id: string, request: Request): boolean {
    const envelope: Envelope = {
      v: PROTOCOL_VERSION,
      id,
      to: "daemon",
      payload: withoutUploadKeys(request),
    };
	if (this.ws?.readyState !== WebSocket.OPEN) return false;
	try {
      this.ws.send(JSON.stringify(envelope));
	  return true;
	} catch {
	  return false;
	}
  }

  private failAction(id: string, message: string): void {
	const request = this.inFlightActions.get(id);
	if (!request) return;
	this.finishAction(id);
	if (request.type === "start_session") {
	  this.handlers.onEvent({ type: "error", error: message }, id);
	  return;
	}
	this.handlers.onEvent({
	  type: "send_result",
	  sessionId: request.sessionId,
	  clientId: request.clientId,
	  status: "failed",
	  error: message,
	}, id);
  }

  private finishAction(id: string): void {
	this.inFlightActions.delete(id);
	const timer = this.actionTimers.get(id);
	if (timer) clearTimeout(timer);
	this.actionTimers.delete(id);
  }

  subscribe(sessionId: string): void {
    this.subscriptions.add(sessionId);
    this.send({ type: "subscribe", sessionId });
  }

  unsubscribe(sessionId: string): void {
    this.subscriptions.delete(sessionId);
    this.send({ type: "unsubscribe", sessionId });
  }

  /** Drop every retained client-side reference after the daemon removes a session. */
  forgetSession(sessionId: string): void {
    this.subscriptions.delete(sessionId);
    for (const [id, request] of this.replayable) {
      if (request.sessionId === sessionId) this.replayable.delete(id);
    }
    this.send({ type: "unsubscribe", sessionId });
  }

  /** Retire a timed-out read so it is not replayed after reconnecting. */
  cancelRead(id: string): void {
    this.replayable.delete(id);
  }

  close(): void {
    this.closed = true;
    if (this.retryTimer) clearTimeout(this.retryTimer);
    this.retryTimer = null;
    this.clearConnectTimer();
    this.clearOpenTimer();
    this.ws?.close();
    this.ws = null;
	this.replayable.clear();
	this.inFlightActions.clear();
	for (const timer of this.actionTimers.values()) clearTimeout(timer);
	this.actionTimers.clear();
  }
}

/** An upload sealed by lib/upload.ts is named id~key until the request
 *  goes: sealed, the key goes beside the id; unsealed, never. */
function withUploadKeys(request: Request): Request {
  const ids = request.uploadIds;
  if (!ids?.some((id) => id.includes("~"))) return request;
  return {
    ...request,
    uploadIds: ids.map((id) => id.split("~")[0]),
    uploadKeys: ids.map((id) => id.split("~")[1] ?? ""),
  };
}

function withoutUploadKeys(request: Request): Request {
  const ids = request.uploadIds;
  if (!ids?.some((id) => id.includes("~"))) return request;
  return { ...request, uploadIds: ids.map((id) => id.split("~")[0]) };
}

function isAction(request: Request): boolean {
  return request.type === "send_message" || request.type === "interrupt" ||
	    request.type === "send_queued" ||
	    request.type === "answer_question" || request.type === "move_question" ||
	    request.type === "close_question" || request.type === "start_session";
}

// React Native supports upgrade headers in the third constructor argument,
// while the DOM-flavoured TypeScript declaration bundled with Expo exposes
// only the browser's two-argument signature.
const NativeWebSocket = WebSocket as unknown as {
	new (
		url: string,
		protocols: string | string[] | null,
		options: { headers: Record<string, string> },
	): WebSocket;
};
