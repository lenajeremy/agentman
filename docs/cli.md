# CLI reference

The `am` binary is both the local command-line interface and the long-running
daemon used by the mobile app.

## Commands

| Command | Description |
|---|---|
| `am list` | List currently discovered sessions. |
| `am history <session-id>` | Print a page of recent messages. |
| `am watch [session-id]` | Follow all sessions, or one session in detail. |
| `am send <session-id> <text>` | Attempt to send text to a session. |
| `am serve` | Run discovery, the hook receiver, and the optional relay client. |
| `am pair` | Request and display a mobile pairing code. |
| `am claude [args...]` | Start Claude Code in managed tmux. |
| `am codex [args...]` | Start Codex in managed tmux. |
| `am opencode [args...]` | Start OpenCode with a discoverable local HTTP API. |
| `am kiro [args...]` | Start Kiro CLI in managed tmux. Arguments go to `kiro-cli chat`. |
| `am antigravity [args...]` | Start Antigravity CLI (`agy`) in managed tmux. `am agy` is the same command. |
| `am install-hooks` | Install Agentman's Claude Code, Codex and Cursor Agent CLI hooks, and give every installed agent Agentman's tools. With `-kiro`, only Kiro's opt-in agent (see Hooks). |
| `am uninstall-hooks` | Remove only Agentman's hook entries, and Agentman's tools (see Agentman's tools for agents). |
| `am mcp install` / `am mcp uninstall` | Give every installed agent Agentman's tools, or take them out for good. |
| `am lsp status` / `am lsp install <language>` / `am lsp clean` | The language servers the Mac app's editor uses (see Language servers). |
| `am doctor` | Check hooks, daemon health, agent discovery, and transcript parsing. |
| `am version` | Print the installed version. |

`am help`, `am --help`, and `am -h` print command help. `am --version` and
`am -v` are aliases for `am version`.

## Session inspection

### `am list`

```bash
am list
am list -json
```

Discovery can partially succeed. When one adapter fails, Agentman prints or
returns the sessions found by other adapters and reports the discovery error.

### `am history`

```bash
am history claude:abc123
am history claude:abc123 -limit 20
am history claude:abc123 -limit 20 -before 319250377
am history claude:abc123 -json
```

| Flag | Default | Description |
|---|---:|---|
| `-limit <n>` | `30` | Messages per page. Accepted range: 1 to 100. |
| `-before <cursor>` | none | Opaque cursor returned by an earlier page. |
| `-json` | off | Emit the protocol page as JSON. |

Flags may appear before or after the session ID.

### `am watch`

```bash
am watch
am watch opencode:abc123
```

Without an ID, the command reports changes across discovered sessions. With an
ID, it follows that session's messages until interrupted.

## Sending messages

```bash
am send claude:abc123 "Run the tests"
```

Delivery depends on the adapter:

| Session | Delivery behavior |
|---|---|
| Claude Code started with `am claude` | Sent immediately through tmux. |
| Claude Code started directly | The standalone `am send` command cannot preserve its process-local queue. With Agentman's `Stop` hook installed and firing, `am serve` can hold a best-effort queue for messages sent from the app. Otherwise, restart with `am claude`. |
| Codex started with `am codex` | Sent immediately through tmux. |
| Codex started directly | Not deliverable. Restart with `am codex`. |
| OpenCode | Sent through `prompt_async` on the native API. |
| Kiro CLI started with `am kiro` | Sent immediately through tmux. Mid-turn, Kiro treats it as steering for the running turn. |
| Antigravity CLI started with `am antigravity` | Sent immediately through tmux. |
| Kiro CLI or Antigravity CLI started directly | Not deliverable. Restart with the wrapper. |

For terminal sessions, Agentman refuses normal messages while a detected
question is on screen. Answer the question first.

## Daemon and pairing

### `am serve`

```bash
am serve
am serve -relay https://relay.example.com
am serve -relay none
am serve -addr 127.0.0.1:8788
```

| Flag | Description |
|---|---|
| `-relay <url>` | Select a relay. HTTPS/WSS is required unless the relay is on loopback. Use `none` to disable phone connectivity. |
| `-addr <host:port>` | Select the local hook receiver and persist it for installed hooks. Only numeric loopback addresses are accepted. |

Relay selection uses this precedence:

1. `-relay <url>`
2. `AGENTMAN_RELAY`
3. `https://agentman-relay.thesunset.live`

The values `none`, `off`, and `-` disable the relay.

### `am pair`

```bash
am pair
am pair -relay https://relay.example.com
```

`am pair` uses the same relay selection rules as `am serve`. The daemon does
not have to be connected to mint a code, but the app will show the computer as
offline until `am serve` connects with the same local identity.

## Agent wrappers

`am claude` and `am codex` launch the underlying CLI inside a managed tmux
session, then attach your terminal. The working directory and all trailing
arguments are preserved.

`am opencode` does not use tmux. It starts OpenCode on loopback and chooses a
free port from 4096 through 4111. A user-supplied `--port` is preserved; ports
outside that range require `AGENTMAN_OPENCODE_URL` for discovery.

## Hooks

```bash
am install-hooks -dry-run
am install-hooks
am uninstall-hooks -dry-run
am uninstall-hooks
```

Hook installation updates `~/.claude/settings.json`,
`~/.codex/config.toml` and `~/.cursor/hooks.json`. Existing files are backed
up as `.agentman.bak` before they are changed. Writes are private and atomic.

Agentman preserves unrelated Claude and Cursor hooks. If Codex already has a
top-level `notify` command, installation refuses to replace it; Codex
completion integration remains uninstalled until that conflict is resolved.
Cursor accepts comments in `hooks.json`; a file with comments is refused
rather than rewritten without them.

Cursor's hooks (`sessionStart`, `beforeSubmitPrompt`, `stop`, `sessionEnd`)
report busy and idle for every Cursor Agent CLI chat, including ones started
in an ordinary terminal, and let the phone send to such a chat: the message
is handed over by the `stop` hook when the current turn ends. Cursor reads the
file when a chat starts, so chats already open keep their old hooks.

When the Antigravity CLI is installed, installation also adds an `agentman`
entry to `~/.gemini/config/hooks.json`: agy's `Stop` hook for turn completion
and its `PreInvocation` hook for turn start, never `PreToolUse`. Other
entries in that file are left as they are, and events from Antigravity's IDE,
which reads the same file, are ignored.

### Agentman's tools for agents

`am mcp` is an MCP server agents start over stdio. It gives them the user's
shared notes (`search_notes`, `read_note`), the keys Agentman keeps
(`list_keys`, `request_key`, which writes into the project's `.env` or asks
the user first), and `tell_agentman`. Each call reaches `am serve` over its
local socket.

`am install-hooks` and `am mcp install` register it, as a server named
`agentman`, with every agent that is installed:

| Agent | Where |
| --- | --- |
| Claude Code | user scope, through `claude mcp add` |
| Codex | `[mcp_servers.agentman]` in `~/.codex/config.toml` |
| Cursor | `mcpServers` in `~/.cursor/mcp.json` |
| OpenCode | `mcp` in `~/.config/opencode/opencode.json` |
| Kiro | `mcpServers` in `~/.kiro/settings/mcp.json` |
| Antigravity | `mcpServers` in `~/.gemini/config/mcp_config.json` |

Files are backed up and written the way hooks are, a linked config is written
where the link points, and one that isn't plain JSON (an `opencode.jsonc` with
comments, say) is left alone. Once Agentman is set up, `am serve` also gives
the tools to any agent that lacks them, or whose registration names an `am`
that no longer exists, so agents have them out of the box. `am mcp uninstall`
(or `am uninstall-hooks`) takes them out and stops `am serve` from putting
them back; `am mcp install` undoes that. `am doctor` lists each agent's
registration. Agents read MCP servers when a session starts, so sessions
already open get the tools when they are restarted.

### Kiro (opt-in)

```bash
am install-hooks -kiro
am uninstall-hooks -kiro
```

Kiro CLI runs hooks only from an agent's own configuration, and its default
agent, `kiro_default`, is built in. So Kiro's hooks are never part of the
default install. `am install-hooks -kiro` asks the installed Kiro for a copy of
`kiro_default` and writes it, with three hooks added (`agentSpawn`,
`userPromptSubmit`, `stop`), as `~/.kiro/agents/agentman.json`. It needs Kiro
to be logged in, since `kiro-cli agent create` does. `kiro_default` and every
other agent are left as they are.

Once that agent is installed, `am kiro` and Kiro sessions started from the
phone run as it (`--agent agentman`), unless you choose an agent yourself or
reopen a session, which keeps the agent it ran as. Its `stop` hook rings the
phone the moment a turn ends, with the reply as the preview. A file at that
path that Agentman did not write is never replaced or removed.
`am uninstall-hooks` removes the agent along with the other hooks;
`am uninstall-hooks -kiro` removes only it.

## Language servers

The editor in Agentman for Mac gets errors, completions, hover and Go to
Definition from language servers that `am serve` runs. A server starts when a
file of its language opens, is shared by every window with a file in that
project, and stops when no window has used it for ten minutes.

| Language | Server | Where it comes from |
|---|---|---|
| Go | gopls | The Mac's own (PATH, Go's bin folder), else built with `go install`, which needs Go |
| TypeScript, JavaScript | vtsls | Downloaded with npm, on the Mac's Node or one am downloads |
| Python | Pyright | Downloaded with npm, like TypeScript's |
| Rust | rust-analyzer | The Mac's own (rustup), else downloaded from its GitHub release |
| Swift | SourceKit-LSP | Xcode or its command line tools only |
| C, C++, Objective-C | clangd | Xcode or its command line tools only |
| Kraken | `kraken lsp` | The Mac's own compiler (PATH, or Cargo's bin folder) only |

Downloads go to `~/.agentman/lsp`, at versions pinned in each am release, and
are checked against pinned checksums; npm runs no install scripts.

- `am lsp status` shows where each server would come from.
- `am lsp install <language>` gets one ahead of time: `go`, `typescript`,
  `python` or `rust`.
- `am lsp clean` removes what am downloaded; servers download again when
  needed.

In `~/.agentman/config.json`:

```json
{
  "lsp": {
    "noDownloads": false,
    "idleMinutes": 10,
    "maxServers": 6,
    "servers": { "gopls": { "path": "/opt/homebrew/bin/gopls" }, "pyright": { "disabled": true } }
  }
}
```

`noDownloads` keeps am to the servers already on the Mac; `servers` gives one
a program of your own, or turns it off. Restart `am serve` after editing the
file by hand; Settings › Languages in Agentman for Mac changes the same
settings, and what's downloaded, without a restart.

## Diagnostics

Run `am doctor` after installing hooks or when sessions do not appear. It checks
the local hook configuration, daemon health, OpenCode reachability, and whether
currently discovered transcripts can be parsed. It does not perform a formal
Go-to-TypeScript protocol compatibility check.
