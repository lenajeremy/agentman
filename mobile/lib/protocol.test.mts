import assert from "node:assert/strict";
import test from "node:test";

import {
  PROTOCOL_VERSION,
  decodeControl,
  decodeDaemonEvent,
  decodeEnvelope,
  sideChatsOf,
} from "./protocol.ts";

test("accepts a valid daemon event envelope", () => {
  const raw = JSON.stringify({
    v: PROTOCOL_VERSION,
    id: "frame-1",
    replyTo: "request-1",
    to: "app",
    payload: {
      type: "sessions",
      sessions: [{
        id: "opencode:ses_1",
        kind: "opencode",
        nativeId: "ses_1",
        name: "agentman",
        cwd: "/work/agentman",
        state: "busy",
        inject: "api",
        startedAt: 1,
        lastActivityAt: 2,
      }],
    },
  });
  const envelope = decodeEnvelope(raw);
  assert.ok(envelope);
  assert.ok(decodeDaemonEvent(envelope.payload));
});

test("accepts a read-only Cursor session and tools with unknown outcomes", () => {
  const session = {
    id: "cursor:session-1", kind: "cursor", nativeId: "session-1",
    name: "Investigate build", cwd: "/work/app", state: "waiting_input",
    inject: "none", startedAt: 1, lastActivityAt: 2,
  };
  const update = decodeDaemonEvent({ type: "session_update", session });
  assert.ok(update);
  assert.equal(update.type, "session_update");
  assert.equal(update.session.inject, "none");

  const messages = decodeDaemonEvent({
    type: "messages", sessionId: session.id,
    messages: [{
      id: "o42:tool1", sessionId: session.id, role: "tool", ts: 2,
      tool: { name: "Shell", summary: "pwd" },
    }],
  });
  assert.ok(messages);
  assert.equal(messages.type, "messages");
  assert.equal(messages.messages[0].tool?.status, undefined);
});

test("accepts bounded workspace views and rejects unsafe image payloads", () => {
  assert.ok(decodeDaemonEvent({ type: "workspace", workspace: {
    kind: "directory", sessionId: "codex:one", entries: [{ name: "app", directory: true }],
  } }));
  assert.ok(decodeDaemonEvent({ type: "workspace", workspace: {
    kind: "file", sessionId: "codex:one", path: "icon.png", mime: "image/png", image: "aGVsbG8=",
  } }));
  assert.equal(decodeDaemonEvent({ type: "workspace", workspace: {
    kind: "file", sessionId: "codex:one", mime: "text/html", image: "PHNjcmlwdD4=",
  } }), null);
  assert.equal(decodeDaemonEvent({ type: "workspace", workspace: {
    kind: "changes", sessionId: "codex:one", changes: [{ path: "a", status: 4 }],
  } }), null);
  const branchChanges = decodeDaemonEvent({ type: "workspace", workspace: {
    kind: "changes", sessionId: "codex:one", branch: "feat/x", baseBranch: "main",
    changes: [{ path: "a.ts", status: "A", added: 10 }],
  } });
  assert.equal(branchChanges?.type, "workspace");
  assert.equal(branchChanges?.workspace?.baseBranch, "main");
  assert.equal(decodeDaemonEvent({ type: "workspace", workspace: {
    kind: "changes", sessionId: "codex:one", baseBranch: 42,
  } }), null);
  assert.equal(decodeDaemonEvent({ type: "workspace", workspace: {
    kind: "changes", sessionId: "codex:one", baseBranch: "x".repeat(513),
  } }), null);
});

// A picture the user sent Agentman belongs to no agent, so its reply comes
// with an empty session. Dropping it left a blank box where the image goes.
test("accepts Agentman's own pictures, which belong to no agent", () => {
  for (const sessionId of ["", "agentman"]) {
    const event = decodeDaemonEvent({ type: "workspace", workspace: {
      kind: "file", sessionId, path: "m-1793013198615-cff158-0.jpg", image: "/9j/4AAQ", mime: "image/jpeg",
    } });
    assert.equal(event?.workspace?.image, "/9j/4AAQ", JSON.stringify(sessionId));
  }
});

test("accepts commit history and holds its hashes to the daemon's shape", () => {
  const hash = "50812ec".padEnd(40, "0");
  const commit = { hash, subject: "Show links", author: "Jeremiah", authoredAt: 1_790_856_000_000 };
  assert.ok(decodeDaemonEvent({ type: "workspace", workspace: {
    kind: "commits", sessionId: "codex:one", branch: "main", truncated: true,
    commits: [commit, { ...commit, hash: "a".repeat(64), merge: true, files: 3, added: 250_000, removed: 2 }],
  } }));
  // A repository with nothing committed yet answers with no commits at all.
  assert.ok(decodeDaemonEvent({ type: "workspace", workspace: { kind: "commits", sessionId: "codex:one" } }));
  assert.ok(decodeDaemonEvent({ type: "workspace", workspace: {
    kind: "commit", sessionId: "codex:one", commit: { ...commit, body: "Why." },
    changes: [{ path: "lib/markdown.ts", status: "A", added: 400 }], hidden: 1,
  } }));
  for (const bad of ["HEAD", hash.slice(0, 7), hash.toUpperCase(), `${hash}^`, `--output=${hash}`]) {
    assert.equal(decodeDaemonEvent({ type: "workspace", workspace: {
      kind: "commits", sessionId: "codex:one", commits: [{ ...commit, hash: bad }],
    } }), null, bad);
  }
  assert.equal(decodeDaemonEvent({ type: "workspace", workspace: {
    kind: "commit", sessionId: "codex:one", commit: { ...commit, authoredAt: "yesterday" },
  } }), null);
});

test("accepts branches and sends back only plain branch refs", () => {
  const branch = { name: "main", ref: "refs/heads/main", current: true, updatedAt: 1 };
  assert.ok(decodeDaemonEvent({ type: "workspace", workspace: {
    kind: "branches", sessionId: "codex:one",
    branches: [branch, { name: "origin/feat/x", ref: "refs/remotes/origin/feat/x", remote: true, updatedAt: 2 }],
  } }));
  for (const ref of ["main", "refs/tags/v1", "refs/heads/main^", "refs/heads/a..b", "refs/heads/x@{1}",
    "refs/heads/a b", "--all", "refs/heads/m\u0000"]) {
    assert.equal(decodeDaemonEvent({ type: "workspace", workspace: {
      kind: "branches", sessionId: "codex:one", branches: [{ ...branch, ref }],
    } }), null, ref);
  }
});

test("accepts launch replies and bounds directory listings", () => {
  assert.ok(decodeDaemonEvent({ type: "directories", path: "Desktop",
    directories: ["agentman", "project"] }));
  assert.ok(decodeDaemonEvent({ type: "directories", path: "Desktop/empty" }));
  assert.ok(decodeDaemonEvent({ type: "session_started", sessionId: "claude:abc" }));
  assert.equal(decodeDaemonEvent({ type: "session_started", sessionId: "" }), null);
  assert.equal(decodeDaemonEvent({ type: "directories", directories: [4] }), null);
  assert.equal(decodeDaemonEvent({ type: "directories",
    directories: Array.from({ length: 201 }, (_, index) => `dir-${index}`) }), null);
});

test("rejects malformed websocket envelopes and payloads", () => {
  assert.equal(decodeEnvelope("not json"), null);
  assert.equal(decodeEnvelope(JSON.stringify({
    v: PROTOCOL_VERSION + 1, id: "x", to: "app", payload: {},
  })), null);
  assert.equal(decodeEnvelope(JSON.stringify({
    v: PROTOCOL_VERSION, id: "x", to: "app", payload: null,
  })), null);

  assert.equal(decodeControl(null), null);
  assert.equal(decodeControl({ type: "hello", daemonOnline: "yes" }), null);
  assert.equal(decodeDaemonEvent({ type: "sessions", sessions: "not an array" }), null);
  assert.equal(decodeDaemonEvent({
    type: "messages",
    sessionId: "s",
    messages: [{ id: "m", sessionId: "s", role: "root", ts: 1 }],
  }), null);

  const oldVersionError = decodeEnvelope(JSON.stringify({
    v: PROTOCOL_VERSION - 1,
    id: "upgrade-error",
    replyTo: "list-1",
    to: "relay",
    payload: { type: "error", message: "unsupported protocol version" },
  }));
  assert.ok(oldVersionError, "version negotiation error must remain readable");
  assert.equal(oldVersionError.v, PROTOCOL_VERSION - 1);
});

test("rejects nested fields that could crash rendering", () => {
  assert.equal(decodeDaemonEvent({
    type: "page",
    page: {
      sessionId: "s",
      messages: [{ id: "m", sessionId: "s", role: "assistant", ts: 1, text: { unsafe: true } }],
      hasMore: false,
    },
  }), null);
  assert.equal(decodeDaemonEvent({
    type: "session_update",
    session: {
      id: "s", kind: "claude", nativeId: "n", name: "name", cwd: "/tmp",
      state: "idle", inject: "tmux", startedAt: 1, lastActivityAt: 2,
      question: { prompt: "approve?", options: [{ key: 1, label: "yes" }] },
    },
  }), null);

  const questionSession = {
    id: "s", kind: "claude", nativeId: "n", name: "name", cwd: "/tmp",
    state: "waiting_input", inject: "tmux", startedAt: 1, lastActivityAt: 2,
    question: {
      id: "question-1", prompt: "Which targets?", multiple: true,
      options: [{
        key: "1", label: "API", description: "HTTP service",
        preview: "curl http://localhost", checked: true,
      }],
    },
  };
  assert.ok(decodeDaemonEvent({ type: "session_update", session: questionSession }));
  assert.equal(decodeDaemonEvent({
    type: "session_update",
    session: {
      ...questionSession,
      question: { ...questionSession.question, id: "x".repeat(257) },
    },
  }), null);
  assert.equal(decodeDaemonEvent({
    type: "session_update",
    session: {
      ...questionSession,
      question: { ...questionSession.question, options: [{ key: "1", label: "API", checked: "yes" }] },
    },
  }), null);
  assert.equal(decodeDaemonEvent({
    type: "session_update",
    session: {
      ...questionSession,
      question: {
        ...questionSession.question,
        options: [{ key: "1", label: "API", description: { unsafe: true } }],
      },
    },
  }), null);
  assert.equal(decodeDaemonEvent({
    type: "session_update",
    session: {
      ...questionSession,
      question: {
        ...questionSession.question,
        options: [{ key: "1", label: "API", preview: { unsafe: true } }],
      },
    },
  }), null);
});

const baseSession = {
  id: "claude:s", kind: "claude", nativeId: "s", name: "app", cwd: "/work/app",
  state: "busy", inject: "tmux", startedAt: 1, lastActivityAt: 2,
};

test("accepts sessions with servers and rejects unsafe preview links", () => {
  const withServers = {
    ...baseSession,
    servers: [
      { port: 5173, command: "node", title: "Vite App" },
      { port: 3000, link: "https://abc.agentman.online" },
    ],
  };
  assert.ok(decodeDaemonEvent({ type: "session_update", session: withServers }));

  for (const link of ["javascript:alert(1)", "agentman://pair?token=x", "https://a b"]) {
    assert.equal(decodeDaemonEvent({
      type: "session_update",
      session: { ...baseSession, servers: [{ port: 3000, link }] },
    }), null, link);
  }
  assert.equal(decodeDaemonEvent({
    type: "session_update",
    session: { ...baseSession, servers: [{ port: 70000 }] },
  }), null);
});

test("decodes server_opened only with a port and an http(s) link", () => {
  assert.ok(decodeDaemonEvent({
    type: "server_opened", sessionId: "claude:s", port: 5173, link: "https://x.agentman.online",
  }));
  assert.equal(decodeDaemonEvent({
    type: "server_opened", sessionId: "claude:s", port: 5173, link: "javascript:alert(1)",
  }), null);
  assert.equal(decodeDaemonEvent({ type: "server_opened", sessionId: "claude:s", port: 5173 }), null);
});

test("an agent this app does not know yet still loads", () => {
  // A newer daemon adding Gemini must not blank the whole session list.
  assert.ok(decodeDaemonEvent({
    type: "sessions", sessions: [baseSession, { ...baseSession, id: "gemini:g", kind: "gemini" }],
  }));
});

test("an older Mac's empty session lists are read as empty, not dropped", () => {
  // Daemons before the fix left an empty list out entirely. Dropping that
  // frame kept every ended session on the board.
  const board = decodeDaemonEvent({ type: "sessions" });
  assert.ok(board);
  assert.equal(board.type, "sessions");
  assert.deepEqual(board.sessions, []);

  const folder = decodeDaemonEvent({ type: "directory_sessions", path: "/work/empty" });
  assert.ok(folder);
  assert.equal(folder.type, "directory_sessions");
  assert.deepEqual(folder.sessions, []);
});

test("a question whose options were withdrawn keeps the rest of the board", () => {
  // An older Mac sends options:null for a question it can only show, not let
  // the phone answer. Rejecting it took the whole session list with it.
  const sessions = [
    {
      id: "opencode:ses_1", kind: "opencode", nativeId: "ses_1", name: "n", cwd: "/tmp",
      state: "waiting_input", inject: "api", startedAt: 1, lastActivityAt: 2,
      question: {
        id: "question-q1-0", prompt: "Pick one",
        detail: "Answer it in the terminal.", options: null,
      },
    },
    {
      id: "claude:abc", kind: "claude", nativeId: "abc", name: "other", cwd: "/tmp",
      state: "idle", inject: "tmux", startedAt: 1, lastActivityAt: 2,
    },
  ];
  const board = decodeDaemonEvent({ type: "sessions", sessions });
  assert.ok(board);
  assert.equal(board.type, "sessions");
  assert.equal(board.sessions.length, 2);
  assert.deepEqual(board.sessions[0].question?.options, []);
});

test("accepts a session's mode, context and artifact counts, and bounds them", () => {
  const status = { ...baseSession, mode: "plan", contextPercent: 42, artifacts: 3, artifactsToReview: 1 };
  const update = decodeDaemonEvent({ type: "session_update", session: status });
  assert.ok(update);
  assert.equal(update.session?.mode, "plan");
  assert.equal(update.session?.contextPercent, 42);

  for (const bad of [
    { mode: 7 },
    { mode: "x".repeat(257) },
    { contextPercent: 101 },
    { contextPercent: -1 },
    { contextPercent: 4.5 },
    { contextPercent: "42" },
    { artifacts: -1 },
    { artifacts: 1.5 },
    { artifactsToReview: "1" },
  ]) {
    assert.equal(decodeDaemonEvent({ type: "session_update", session: { ...baseSession, ...bad } }), null,
      JSON.stringify(bad));
  }
});

const plan = {
  name: "implementation_plan.md", kind: "plan", title: "Implementation plan",
  summary: "Three steps", updatedAt: 1_790_000_000_000, size: 2048, mime: "text/markdown", review: true,
};

test("decodes an artifact list, including an empty or missing one", () => {
  const listed = decodeDaemonEvent({ type: "artifacts", sessionId: "antigravity:c1", artifacts: [plan] });
  assert.ok(listed);
  assert.equal(listed.artifacts?.[0].name, "implementation_plan.md");
  assert.ok(decodeDaemonEvent({ type: "artifacts", sessionId: "antigravity:c1", artifacts: [] }));
  assert.ok(decodeDaemonEvent({ type: "artifacts", sessionId: "antigravity:c1" }));
  // An agent this app has never heard of may invent a kind; it still lists.
  assert.ok(decodeDaemonEvent({
    type: "artifacts", sessionId: "antigravity:c1", artifacts: [{ ...plan, kind: "recording" }],
  }));
  assert.equal(decodeDaemonEvent({ type: "artifacts", artifacts: [plan] }), null);
  assert.equal(decodeDaemonEvent({ type: "artifacts", sessionId: "antigravity:c1", artifacts: plan }), null);
});

test("refuses an artifact whose name could leave its folder", () => {
  for (const name of [
    "../secrets.md", "plans/implementation_plan.md", "/etc/passwd", "..", "a..b.md",
    "plan\\..\\x.md", "", "x".repeat(256), "plan\u0000.md", "plan\n.md",
  ]) {
    assert.equal(decodeDaemonEvent({
      type: "artifacts", sessionId: "antigravity:c1", artifacts: [{ ...plan, name }],
    }), null, JSON.stringify(name));
  }
});

test("refuses malformed artifact fields and oversized lists", () => {
  for (const bad of [
    { kind: "" }, { kind: 3 }, { kind: "k".repeat(65) },
    { title: "t".repeat(2049) }, { summary: { text: "x" } },
    { updatedAt: "yesterday" }, { updatedAt: -1 }, { size: -1 }, { size: Infinity },
    { mime: "m".repeat(129) }, { review: "yes" },
  ]) {
    assert.equal(decodeDaemonEvent({
      type: "artifacts", sessionId: "antigravity:c1", artifacts: [{ ...plan, ...bad }],
    }), null, JSON.stringify(bad));
  }
  assert.equal(decodeDaemonEvent({
    type: "artifacts", sessionId: "antigravity:c1",
    artifacts: Array.from({ length: 501 }, (_, index) => ({ ...plan, name: `plan-${index}.md` })),
  }), null);
});

test("accepts an artifact read answered as a workspace view", () => {
  assert.ok(decodeDaemonEvent({ type: "workspace", workspace: {
    kind: "artifact", sessionId: "antigravity:c1", path: "implementation_plan.md",
    mime: "text/markdown", text: "# Plan",
  } }));
  assert.ok(decodeDaemonEvent({ type: "workspace", workspace: {
    kind: "artifact", sessionId: "antigravity:c1", path: "screenshot.png", mime: "image/png", image: "aGVsbG8=",
  } }));
  assert.equal(decodeDaemonEvent({ type: "workspace", workspace: {
    kind: "artifact", sessionId: "antigravity:c1", mime: "text/html", image: "PHNjcmlwdD4=",
  } }), null);
});

test("an option may say it takes a note, and nothing else in that field", () => {
  const ask = {
    ...baseSession,
    state: "waiting_input",
    question: {
      id: "q", prompt: "Run rm -rf build?",
      options: [{ key: "y", label: "Yes" }, { key: "n", label: "No", withText: true }],
    },
  };
  const update = decodeDaemonEvent({ type: "session_update", session: ask });
  assert.ok(update);
  assert.equal(update.session?.question?.options[1].withText, true);
  assert.equal(update.session?.question?.options[0].withText, undefined);

  for (const withText of ["yes", 1, null, {}]) {
    assert.equal(decodeDaemonEvent({
      type: "session_update",
      session: { ...ask, question: { ...ask.question, options: [{ key: "n", label: "No", withText }] } },
    }), null, JSON.stringify(withText));
  }
});

test("a session says what it may switch to", () => {
  const offers = {
    ...baseSession, mode: "default", modes: ["default", "accept-edits", "plan"],
    model: "opus", models: ["opus", "sonnet"], modelScope: "default",
  };
  const update = decodeDaemonEvent({ type: "session_update", session: offers });
  assert.ok(update);
  assert.deepEqual(update.session?.modes, ["default", "accept-edits", "plan"]);
  assert.equal(update.session?.modelScope, "default");
  assert.ok(decodeDaemonEvent({ type: "session_update", session: { ...offers, modelScope: "session" } }));
});

test("switch lists are bounded and every name in them could be sent back", () => {
  for (const bad of [
    { modes: "plan" },
    { modes: [""] },
    { modes: [" plan"] },
    { modes: ["plan\n"] },
    { modes: ["a\u001b[2J"] },
    { modes: ["m".repeat(65)] },
    { modes: Array.from({ length: 17 }, (_, index) => `mode-${index}`) },
    { models: [7] },
    { models: ["m".repeat(129)] },
    { models: Array.from({ length: 65 }, (_, index) => `model-${index}`) },
    { modelScope: "global" },
    { modelScope: "" },
  ]) {
    assert.equal(decodeDaemonEvent({ type: "session_update", session: { ...baseSession, ...bad } }), null,
      JSON.stringify(bad));
  }
  assert.ok(decodeDaemonEvent({
    type: "session_update",
    session: { ...baseSession, modes: Array.from({ length: 16 }, (_, index) => `mode-${index}`),
      models: Array.from({ length: 64 }, (_, index) => "m".repeat(120) + index) },
  }));
});

test("one session the app cannot read is left out, not the whole board", () => {
  const idle = {
    id: "claude:3eed3aaf", kind: "claude", nativeId: "3eed3aaf", name: "google-prep-os",
    cwd: "/Users/mac/Documents/google-prep-os", state: "idle", inject: "tmux",
    startedAt: 1791100000000, lastActivityAt: 1791190000000,
  };
  // An Antigravity pane on its first-run trust prompt, from an older Mac that
  // sent it without a native id.
  const broken = {
    id: "antigravity:tmux-agentman-antigravity-1", kind: "antigravity", nativeId: "", name: "models",
    cwd: "/Users/mac/superwhisper/models", state: "waiting_input", inject: "tmux",
    startedAt: 1791228982000, lastActivityAt: 1791228982000,
  };
  const event = decodeDaemonEvent({ type: "sessions", sessions: [broken, idle] });
  assert.ok(event, "the whole list was rejected over one session");
  assert.deepEqual(event.sessions?.map((session) => session.id), ["claude:3eed3aaf"]);
  const folder = decodeDaemonEvent({ type: "directory_sessions", path: "/Users/mac", sessions: [broken, idle] });
  assert.deepEqual(folder?.sessions?.map((session) => session.id), ["claude:3eed3aaf"]);
  // Something that is not a list at all is still refused.
  assert.equal(decodeDaemonEvent({ type: "sessions", sessions: "nope" }), null);
});

test("accepts a session's queued messages and refuses a malformed list", () => {
  const queued = { ...baseSession, queued: ["also update the README", "and the changelog"] };
  const decoded = decodeDaemonEvent({ type: "session_update", session: queued });
  assert.ok(decoded);
  assert.deepEqual((decoded as { session: { queued: string[] } }).session.queued, queued.queued);
  // From a daemon that predates queues, nothing changes.
  assert.ok(decodeDaemonEvent({ type: "session_update", session: baseSession }));
  for (const bad of [[""], [42], "not a list", Array.from({ length: 51 }, () => "x")]) {
    assert.equal(decodeDaemonEvent({ type: "session_update", session: { ...baseSession, queued: bad } }), null,
      JSON.stringify(bad).slice(0, 40));
  }
});

test("accepts the rows of waiting messages and whether Send now works", () => {
  const session = { ...baseSession, kind: "opencode", queued: ["later"], queuedMessageIds: ["msg_u2:prt_3"], canSendQueued: false };
  assert.ok(decodeDaemonEvent({ type: "session_update", session }));
  for (const bad of [{ queuedMessageIds: [3] }, { queuedMessageIds: [""] }, { canSendQueued: "yes" }]) {
    assert.equal(decodeDaemonEvent({ type: "session_update", session: { ...baseSession, ...bad } }), null,
      JSON.stringify(bad));
  }
});

test("accepts the conversation a session took over, for /clear to follow", () => {
  const session = { ...baseSession, previous: "claude:11111111-1111-4111-8111-111111111111" };
  assert.equal(decodeDaemonEvent({ type: "session_update", session })?.session?.previous, session.previous);
  for (const bad of [{ previous: "" }, { previous: 7 }]) {
    assert.equal(decodeDaemonEvent({ type: "session_update", session: { ...baseSession, ...bad } }), null,
      JSON.stringify(bad));
  }
});

test("decodes a session's commands and a panel's text", () => {
  const event = decodeDaemonEvent({ type: "commands", sessionId: "claude:s", commands: [
    { name: "compact", argumentHint: "[instructions]", source: "builtin" },
    { name: "usage", source: "builtin", panel: true },
    { name: "bad name" },
    { name: "" },
  ] });
  assert.deepEqual(event?.commands?.map((command) => command.name), ["compact", "usage"]);
  assert.deepEqual(decodeDaemonEvent({ type: "commands", sessionId: "claude:s" })?.commands, []);
  assert.equal(decodeDaemonEvent({ type: "command_panel", panel: { command: "/usage", text: "68% used" } })?.panel?.text, "68% used");
  assert.equal(decodeDaemonEvent({ type: "command_panel", panel: { command: "", text: "x" } }), null);
});

test("the Board's checks, teams, shipping and tonight's work decode, and a bad entry is left out", () => {
  const checks = decodeDaemonEvent({
    type: "manager_verification",
    verifications: [{ sessionId: "claude:a", state: "passed", summary: "Tests pass", updatedAt: 1 }, { state: "passed" }],
  });
  assert.equal(checks?.verifications?.length, 1);
  assert.equal(checks?.verifications?.[0].summary, "Tests pass");

  const teams = decodeDaemonEvent({
    type: "manager_missions",
    missions: [{ id: "m1", goal: "Ship search", state: "running", createdAt: 1, tasks: [
      { id: "t1", title: "Index", agent: "claude", state: "done", sessionId: "claude:a" },
      { id: 7, title: "broken" },
    ] }],
  });
  assert.equal(teams?.missions?.[0].tasks.length, 1);

  const ship = decodeDaemonEvent({ type: "manager_ship", ship: { id: "s1", state: "running", items: [{ sessionId: "claude:a", name: "a", state: "working" }] } });
  assert.equal(ship?.ship?.items[0].state, "working");

  const queue = decodeDaemonEvent({ type: "manager_queue" });
  assert.deepEqual(queue?.queue, []);
});

test("a form's steps arrive with its question, and steps the app can't read are dropped, not the question", () => {
  const session = {
    id: "s", kind: "claude", nativeId: "n", name: "name", cwd: "/tmp",
    state: "waiting_input", inject: "tmux", startedAt: 1, lastActivityAt: 2,
    question: {
      id: "q", prompt: "Which size?", options: [{ key: "1", label: "Small" }],
      steps: [{ title: "Colour", answered: true }, { title: "Size" }], step: 2, reviewStep: true, closable: true,
    },
  };
  const event = decodeDaemonEvent({ type: "session_update", session });
  assert.ok(event && event.type === "session_update");
  const question = event.session.question!;
  assert.deepEqual(question.steps, [{ title: "Colour", answered: true }, { title: "Size" }]);
  assert.equal(question.step, 2);
  assert.equal(question.reviewStep, true);
  assert.equal(question.closable, true);

  const odd = decodeDaemonEvent({
    type: "session_update",
    session: { ...session, question: { ...session.question, steps: [{ title: 7 }], step: "two", closable: "yes" } },
  });
  assert.ok(odd && odd.type === "session_update");
  assert.equal(odd.session.question?.prompt, "Which size?");
  assert.equal(odd.session.question?.steps, undefined);
  assert.equal(odd.session.question?.step, undefined);
  assert.equal(odd.session.question?.closable, undefined);
});

test("worktrees carry the launch path and older daemons can omit it", () => {
  const launchable = { name: "mobile", branch: "mobile", launchPath: "Agentman/Worktrees/repo/mobile" };
  const listed = { type: "worktrees", worktrees: [launchable, { name: "repo" }] };
  assert.deepEqual(decodeDaemonEvent(listed), listed);
  assert.deepEqual(decodeDaemonEvent({ type: "worktree", worktree: launchable })?.worktree, launchable);
  assert.equal(decodeDaemonEvent({ type: "worktrees", worktrees: [{ name: "repo", launchPath: 0 }] }), null);
});

test("a computer removing this phone is a control the app reads", () => {
  const control = decodeControl({ type: "device_removed", message: "this device was removed" });
  assert.equal(control?.type, "device_removed");
  assert.equal(decodeControl({ type: "device_removed", message: 42 }), null);
});

test("an error is said without the part of the Mac that refused", () => {
  assert.equal(decodeDaemonEvent({ type: "error", error: "daemon: claude is not installed on this Mac" })?.error,
    "claude is not installed on this Mac");
  assert.equal(decodeDaemonEvent({ type: "error", error: "source: kiro: no history" })?.error, "kiro: no history");
  assert.equal(decodeDaemonEvent({ type: "error", error: "unsupported request: git_status" })?.error,
    "unsupported request: git_status", "the rest is left as the Mac said it");
});

test("the Mac's project prefs are read, with anything malformed left out", () => {
  const event = decodeDaemonEvent({
    type: "prefs",
    prefs: {
      projects: {
        "/Users/me/code/agentman": { name: "  Agentman app ", picture: "6c7e4e4d4e9a33cf.png", hidden: true },
        "/Users/me/code/site": { name: 42, picture: "../../etc/passwd" },
        "/Users/me/code/x": "not a pref",
      },
      pinned: ["claude:x", 7],
      seeded: true,
    },
  });
  assert.deepEqual(event?.prefs, {
    projects: {
      "/Users/me/code/agentman": { name: "Agentman app", picture: "6c7e4e4d4e9a33cf.png", hidden: true },
      "/Users/me/code/site": {},
    },
    pinned: ["claude:x"],
    archived: {},
    unarchived: {},
    seen: {},
    spaces: [],
    space: "",
    notifyAllSpaces: false,
  });
  assert.equal(decodeDaemonEvent({ type: "prefs" }), null);
  // An older Mac's empty prefs are no prefs set.
  assert.deepEqual(decodeDaemonEvent({ type: "prefs", prefs: {} })?.prefs,
    { projects: {}, pinned: [], archived: {}, unarchived: {}, seen: {}, spaces: [], space: "", notifyAllSpaces: false });
  // Archives, bring-backs and looks are times; anything else is left out.
  assert.deepEqual(
    decodeDaemonEvent({ type: "prefs", prefs: { archived: { "claude:a": 5, "claude:b": "soon" }, unarchived: { "claude:c": 9 }, seen: { "claude:d": 7, "claude:e": null } } })?.prefs,
    { projects: {}, pinned: [], archived: { "claude:a": 5 }, unarchived: { "claude:c": 9 }, seen: { "claude:d": 7 }, spaces: [], space: "", notifyAllSpaces: false },
  );
});

test("a project's picture is only taken whole and of a known type", () => {
  const picture = { project: "/Users/me/code/agentman", picture: "a1.png", data: "iVBORw0KGgo=", type: "png" };
  assert.deepEqual(decodeDaemonEvent({ type: "project_picture", projectPicture: picture })?.projectPicture, picture);
  assert.equal(decodeDaemonEvent({ type: "project_picture", projectPicture: { ...picture, type: "svg" } }), null);
  assert.equal(decodeDaemonEvent({ type: "project_picture", projectPicture: { ...picture, data: "" } }), null);
});

test("a thread's side chats, running and ended, newest first", () => {
  const session = (id: string, lastActivityAt: number, more = {}) => ({
    id, kind: "claude", name: id, cwd: "/p", state: "idle", lastActivityAt, relation: "side", parentSessionId: "parent", ...more,
  }) as unknown as Parameters<typeof sideChatsOf>[1][number];
  const live = [session("a", 5), session("other", 9, { parentSessionId: "elsewhere" }), session("fork", 8, { relation: "fork" })];
  const past = [session("a", 1), session("b", 7)];
  assert.deepEqual(sideChatsOf("parent", live, past).map((side) => [side.id, side.lastActivityAt]), [["b", 7], ["a", 5]]);
  assert.deepEqual(sideChatsOf("nobody", live, past), []);
});
