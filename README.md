<div align="center">

<img src="docs/hero.png" alt="Agentman mobile session monitor" width="720">

# agentman

**Monitor and control local coding agents from your phone.**

[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
[![Go 1.26.6](https://img.shields.io/badge/go-1.26.6-00ADD8.svg)](https://go.dev)
[![Expo SDK 57](https://img.shields.io/badge/Expo-SDK%2057-000020.svg)](https://expo.dev)

</div>

Agentman connects Claude Code, Codex, and OpenCode sessions on a computer to an
Expo mobile app. It provides live session state, transcript history, message
delivery, interactive question forms, and local notifications.

## Features

- Discover active Claude Code, Codex, and OpenCode sessions.
- Stream the active session and page older messages from local transcripts.
- Send instructions through tmux or an agent's native API.
- Answer single-select, multi-select, custom-text, preview, and review forms.
- Receive local notifications when an agent completes a turn or needs input.
- Browse a session's files, preview images, and inspect working tree diffs and commit history from the app.
- Pair a phone without creating an account.
- Self-host a stateless relay with no transcript database.

## Quick start

### 1. Install the CLI

On macOS or Linux:

```bash
curl -fsSL https://agentman-nu.vercel.app/install | sh
```

The script uses Homebrew when you have it, and otherwise downloads the release
for your machine, checks it against the release's checksums and installs `am`
without sudo. To use Homebrew directly, on macOS or Linux:

```bash
brew install lenajeremy/agentman/agentman-cli
```

Name the tap in full: Homebrew 7 refuses a bare `brew install agentman-cli`
from a tap you have not trusted (`brew trust lenajeremy/agentman`). The tap's
`agentman` cask is Agentman for Mac, the app; `agentman-cli` is `am` alone,
for a Mac without the app or a Linux machine.

Or build it from source:

```bash
git clone https://github.com/lenajeremy/agentman.git
cd agentman
go build -o bin/am ./cmd/am
```

Source builds require Go 1.26.6. Install `tmux` to send messages to Claude Code
or Codex and to answer their terminal prompts:

```bash
brew install tmux
```

The full walkthrough is at https://agentman-nu.vercel.app/start.

### 2. Configure hooks and start the daemon

```bash
am install-hooks
am serve
```

`am serve` connects to the public relay by default. Keep it running while using
the mobile app.

### 3. Run the mobile app

The app uses Expo SDK 57 and Node.js 24.

```bash
cd mobile
npm ci --legacy-peer-deps
npx expo start
```

Open the project in Expo Go. Changes to the JavaScript bundle are delivered by
Metro during development.

### 4. Pair the phone

With the daemon running, open another terminal:

```bash
am pair
```

Scan the QR code in the app or enter the displayed code. Pairing codes are
single-use and expire after 60 seconds.

### 5. Start an agent

Use the wrappers when the session must accept messages or answers from the app:

```bash
am claude
am codex
am opencode
am kiro
am antigravity
```

The underlying CLI must already be installed and authenticated.

## Architecture

```mermaid
flowchart LR
    subgraph host["Developer machine"]
        direction TB
        Claude["Claude Code"]
        Codex["Codex"]
        OpenCode["OpenCode"]
        Adapters["Source adapters"]
        Daemon["Agentman daemon"]
        Files["Local transcripts"]

        Claude --> Adapters
        Codex --> Adapters
        OpenCode --> Adapters
        Files --> Adapters
        Adapters --> Daemon
    end

    Relay["Stateless WebSocket relay<br/>no transcript database"]
    App["Expo mobile app"]

    Daemon <-->|"WSS"| Relay
    Relay <-->|"WSS"| App
```

The daemon is the system's source of truth. It discovers sessions, reads local
transcripts, follows live output, normalizes agent-specific data, and executes
messages and answers. The relay authenticates peers and forwards frames. The
mobile app requests history, subscribes to live updates, and renders the shared
protocol.

### Question flow

```mermaid
sequenceDiagram
    participant Agent as Agent CLI
    participant Adapter as Source adapter
    participant Daemon as Daemon
    participant Relay as Relay
    participant App as Mobile app

    Agent->>Adapter: Terminal prompt or API question
    Adapter->>Daemon: Normalized Question
    Daemon->>Relay: Session update
    Relay->>App: Session update
    App-->>App: Render form and schedule local alert
    App->>Relay: Answer request
    Relay->>Daemon: Answer request
    Daemon->>Adapter: Select, type, or call API
    Adapter->>Agent: Submitted answer
```

### Components

| Component | Location | Responsibility |
|---|---|---|
| CLI and daemon | [`cmd/am`](cmd/am), [`internal/daemon`](internal/daemon) | Discovery, history, live updates, hooks, pairing, and request handling |
| Agent adapters | [`internal/source`](internal/source) | Translate each agent's files, terminal UI, or API into the shared protocol |
| Terminal integration | [`internal/tmux`](internal/tmux), [`internal/question`](internal/question) | Capture prompts and safely drive interactive terminal forms |
| Relay | [`cmd/relay`](cmd/relay), [`internal/relay`](internal/relay) | Authenticate and route live frames without persistent transcript storage |
| Protocol | [`internal/protocol`](internal/protocol) | Shared session, message, question, and frame contracts |
| Notifications | [`internal/push`](internal/push) | Reach a phone whose app is closed, by posting to Expo without the relay |
| Speech | [`internal/speech`](internal/speech) | Read finished turns aloud, stripping what does not survive being spoken |
| Mobile app | [`mobile`](mobile) | Pairing, session list, transcript UI, controls, and notifications |

### Architecture decisions

| Decision | Consequence |
|---|---|
| Transcripts remain on the developer machine. | History is read on demand; the app has no history when the daemon is offline. |
| The relay has no transcript database. | Restarts discard connections and pending pairings, but not user history. |
| The daemon normalizes every agent behind a source adapter. | Agent-specific formats do not leak into the relay or mobile UI. |
| Only the visible session is followed live. | Idle sessions do not continuously stream transcript data. |
| Terminal parsing is conservative. | Ambiguous terminal text is ignored instead of being exposed as a false question. |
| The daemon posts push notifications straight to Expo. | Alerts reach a phone whose app is closed without the relay seeing them, but the daemon needs outbound internet and Expo is a third party in that path. |
| Local notifications are the fallback when no device has registered a token. | They are scheduled by the app itself, so they only appear while it is open with a live connection — not a substitute for push, a weaker thing. |
| Transport uses TLS without end-to-end payload authentication or encryption. | A relay operator can inspect, alter, or inject live control traffic; self-host when that trust boundary is unacceptable. |

## Agent adapters

| Agent | Discovery and history | Message delivery | Questions |
|---|---|---|---|
| Claude Code | Session registry and transcript JSONL | tmux while active; hook queue between turns | tmux prompt parser and terminal control |
| Codex | Rollout JSONL plus tmux discovery before the first rollout exists; current question, search, image, and collaboration events appear in history | tmux | Managed tmux sessions reveal queued follow-up questions and answer listed or custom choices; older numbered menus remain supported |
| OpenCode | Native HTTP API across the watched local port range | `prompt_async` API | Native question and permission APIs |
| Cursor | Agent transcript JSONL under `~/.cursor/projects`, enriched from the IDE's `state.vscdb` composer index (exact timestamps, subtitle, blocking flag) | Read-only for now | Blocking flag surfaces as waiting input (view-only; resolve in the IDE) |
| Kiro CLI | Session files under `~/.kiro/sessions/cli`; the session lock names the owning process, which matches its tmux pane by ancestry | tmux for `am kiro`; other sessions read-only | Tool approvals, including Kiro's second-level trust options, answered from the pane |
| Antigravity CLI | Trajectory transcript under `~/.gemini/antigravity-cli/brain`; running conversations found by what each `agy` process holds open (from the kernel on macOS, lsof elsewhere) | tmux for `am antigravity`; other sessions read-only | Command permissions and first-run folder trust, answered from the pane |
| Cursor Agent CLI | Local chat store for terminal chats; Agentman transcript for phone-created ACP chats | ACP with live reply chunks for phone-created chats; tmux for `am cursor`; other terminal chats read-only | ACP permissions, questions, plans, and cancellation for phone-created chats; terminal prompts for `am cursor` |

Cursor IDE discovery excludes CLI-owned transcripts, which Cursor also writes
into the project directory. It shows IDE transcripts written in the last 30 minutes. Cursor does
not expose a per-session process or open-session registry here, so an idle open
session can disappear from Agentman after that window and a closed one can
linger briefly. IDE chats cannot be sent messages or interrupted from Agentman;
use the Cursor IDE for those actions. Cursor Agent CLI chats have separate
history from IDE chats and do not sync into the IDE. Start a CLI chat with
`agent login` once, then `am cursor` to make its terminal reachable from the
phone; a chat started with
`agent` directly remains read-only. The exact chat database held open by a
managed CLI process — read from the kernel on macOS, and from `lsof`, when
available, elsewhere — identifies its chat, even when several sessions
share one directory. Without that signal Agentman only links a pane
to a chat when the directory and update time identify one unambiguously.
CLI chat history requires the `sqlite3`
command on `PATH`. Without it, IDE transcripts still appear, but their
optional metadata enrichment and CLI chat history are unavailable.

Cursor sessions started from the phone use Cursor's ACP interface. They stream
partial replies, keep their history under Agentman's private local state, and
can be resumed after the daemon restarts. Agentman handles ACP permissions,
questions, plan approvals, and interrupts on the phone. These sessions run as
background Cursor processes; `am cursor` remains the way to open Cursor's
interactive terminal UI. Existing terminal chats keep their tmux-based control
and may show a completed reply only when Cursor writes its local chat store.

Claude Code and Codex should be started with `am claude` or `am codex` when
two-way control is required. Their CLIs do not expose a general input API, so
the wrapper creates a managed tmux session. `am opencode` instead starts the
OpenCode HTTP server on loopback in the daemon's watched port range.

The phone's **+** button can also start a session while the Mac daemon is
online. Choose Claude Code, Codex, Cursor CLI, or OpenCode, browse to a folder
beneath the Mac user's home directory, and edit the first message. The daemon
starts Claude Code and Codex in detached managed tmux sessions. It starts
Cursor through ACP and OpenCode through a local headless API server. The first
message is sent to the selected agent, not generated by Agentman. Hidden
folders, symlinks, and paths outside the home directory are unavailable in
the picker. Cursor IDE chats cannot be created through this path. Codex's
current transcript matching supports one managed Codex session per directory;
the daemon refuses a second rather than risking messages going to the wrong
conversation.

Question data is normalized into one protocol shape. Depending on the agent and
prompt, it can include option descriptions, checkbox state, custom text,
multiline previews, and the final answer-review summary. Multi-question Claude
forms are driven using their actual tab and focus model rather than assuming
that every screen has an inline submit option.

### Completion detection

- Claude Code uses its `Stop` hook.
- Codex uses its `agent-turn-complete` notification callback.
- OpenCode and missed callbacks fall back to a busy-to-idle transition.
- Pending questions suppress completion alerts so one blocked prompt does not
  also appear as a completed turn.

`am install-hooks` updates `~/.claude/settings.json`,
`~/.codex/config.toml` and, when the Antigravity CLI is installed,
`~/.gemini/config/hooks.json`. Writes are atomic, private, and limited to
Agentman's entries. Existing user-owned Codex notification commands are
preserved.

Preview changes before writing configuration:

```bash
am install-hooks -dry-run
```

Remove only Agentman's entries with:

```bash
am uninstall-hooks
```

## CLI reference

```text
am list                     List running sessions
am watch [session-id]       Follow all sessions or one session
am history <session-id>     Print recent messages
am send <session-id> <text> Send a message
am serve                    Run the daemon and relay client
am web                      Open Agentman in your browser, signed in (fetches the
                            web app once per version, about 9 MB)
am open [folder] / am .     Open a folder in Agentman for Mac's editor
am pair                     Create a mobile pairing code
am expose <port>            Share a local port as a public preview link
am servers                  List the web servers your agents have started
am claude [args...]         Start Claude Code in managed tmux
am codex [args...]          Start Codex in managed tmux
am opencode [args...]       Start OpenCode with its local API
am kiro [args...]           Start Kiro CLI (`kiro-cli chat`) in managed tmux
am antigravity [args...]    Start Antigravity CLI (`agy`) in managed tmux; also `am agy`
am install-hooks            Install completion hooks
am uninstall-hooks          Remove Agentman hooks
am doctor                   Validate the local setup
am version                  Print the CLI version
```

History cursors are opaque and can be used to request an older page:

```bash
am history claude:abc123 -limit 20
am history claude:abc123 -limit 20 -before 319250377
```

### Spoken turns

The daemon can read a finished turn aloud on the machine it runs on. Off unless
asked for: audio that starts on its own is a bad surprise, particularly in an
office. Enable it in `~/.agentman/config.json`:

```json
{
  "speech": {
    "enabled": true,
    "token": "<your token>",
    "voice": "alloy",
    "speed": 1.15
  }
}
```

Only `enabled` and `token` are required. `endpoint` points at a self-hosted
speech server, and `instructions` directs the delivery rather than the words.

Markdown, code fences, URLs, and file paths are stripped before anything is
spoken, since none of them survive being read out, and sentences left as
grammatical rubble once their references are gone are dropped rather than read.

### Relay selection

The relay is resolved in this order:

1. `-relay <url>`
2. `AGENTMAN_RELAY`
3. `https://agentman-relay.thesunset.live`

Use `-relay none` to run the daemon without a phone connection.

### OpenCode configuration

`am opencode` binds OpenCode to loopback and selects a free watched port. For a
separately managed OpenCode server, configure:

| Variable | Purpose |
|---|---|
| `AGENTMAN_OPENCODE_URL` | Explicit OpenCode server URL |
| `OPENCODE_SERVER_USERNAME` | HTTP basic-auth username |
| `OPENCODE_SERVER_PASSWORD` | HTTP basic-auth password |

When `OPENCODE_SERVER_PASSWORD` is set, `AGENTMAN_OPENCODE_URL` is required.
Agentman will not broadcast a Basic-auth credential while scanning the watched
port range.

## Mobile development

```bash
cd mobile
npm ci --legacy-peer-deps
npx expo start
```

For a connected iPhone release build:

```bash
APPLE_TEAM_ID=<team-id> npm run device
```

The default build removes the Apple push entitlement so a free Apple developer
team can sign it. Such a build still alerts, but only through local
notifications fired while the WebSocket is alive — nothing arrives once iOS
suspends the app.

Set `APPLE_PUSH=1` with a paid team to keep the entitlement. The app then hands
the daemon an Expo push token, and the daemon posts alerts directly to Expo
when a turn completes or an agent becomes blocked on a question. The relay is
not involved, so a self-hosted relay needs no push configuration.

Push requires a real build. Expo Go carries no push entitlement, so it falls
back to local notifications, and a token minted by one build does not work for
another: Apple binds it to that build's push environment, and sending a
development token to production is refused as `BadDeviceToken`. After changing
build type, delete `~/.agentman/push.json` and reopen the app so it registers
again.

Android push uses the Agentman Firebase project (`agentman-eda7c`). The
registered Android app is `dev.agentman.mobile`; its non-secret
`mobile/google-services.json` is referenced by `expo.android.googleServicesFile`.
The matching FCM V1 service-account key is assigned to this Android app in the
Agentman Expo project's EAS credentials. Keep that private key out of Git.
Build a fresh Android app after changing notification credentials, then open it
on a device with Google Play services and grant notification permission so it
can register a new Expo push token with the paired Mac. Expo Go can show local
alerts while connected but cannot validate the standalone app's background push.

Push payloads carry a session name and a reason, never transcript content,
because they pass through Expo and Apple. To include a short excerpt, set
`push.includePreview` in `~/.agentman/config.json`:

```json
{ "push": { "includePreview": true } }
```

### EAS builds

```bash
cd mobile
npx eas-cli@latest build --platform ios --profile production
npx eas-cli@latest submit --platform ios --profile production
```

The first build prompts for Apple credentials and stores them with EAS. The
`production` profile builds for the store, so the result is installable only
through TestFlight; `preview` produces an internal-distribution build that
installs directly from a link and carries the same push entitlement.

An App Store Connect app record has to exist before a submission has anywhere
to land, and its bundle identifier is fixed the moment it is created. Deleting
the record does not release that identifier — Apple keeps it claimed, and a new
record cannot reuse it. The same is true on Google Play. If a record is wrong,
work with it rather than deleting it.

## Self-hosting the relay

The public relay can observe and alter live frame payloads, including control
requests. Deploy a private relay when that trust boundary is not acceptable.
Remote relay URLs must use HTTPS/WSS; plaintext HTTP/WS is accepted only for a
loopback development relay.

### Docker

```bash
docker build -t agentman-relay .
docker run -p 8080:8080 \
  -e AGENTMAN_RELAY_SECRET="$(openssl rand -hex 32)" \
  agentman-relay
```

### Pier

```bash
pier deploy --project agentman-relay --create
pier env set AGENTMAN_RELAY_SECRET="$(openssl rand -hex 32)" AGENTMAN_TRUST_PROXY=1 PIER_HEALTH_PATH=/health
pier deploy --prod
```

| Variable | Required | Description |
|---|---|---|
| `AGENTMAN_RELAY_SECRET` | Yes | Stable signing secret, at least 16 characters |
| `PORT` | No | HTTP port; defaults to `8080` |
| `AGENTMAN_TRUST_PROXY` | No | Trust `X-Forwarded-For` only behind a proxy that overwrites it |
| `PIER_HEALTH_PATH` | No | Set to `/health` on Pier so health checks verify `GET /health` |
| `AGENTMAN_STATS_TOKEN` | No | Enables authenticated `GET /stats` (JSON or `?format=prometheus`) |
| `AGENTMAN_PREVIEW_ORIGIN` | No | Enables `am expose` links, e.g. `https://agentman.online` |

Changing `AGENTMAN_RELAY_SECRET` invalidates existing device tokens. Set
`AGENTMAN_TRUST_PROXY=1` behind Pier's embedded Caddy proxy; do not enable it
on a directly exposed relay where clients can supply forwarding headers.

### Preview links

`am expose 3000` gives `localhost:3000` a link like
`https://<random-id>.agentman.online` for as long as the command runs. Anyone
with the link can open it, so the id is 130 random bits. To offer this on your
own relay:

- Use a registrable domain of its own, never a subdomain of the relay's or your
  site's. A phishing report against one link then blocks only previews, and
  links cannot share cookies with anything else.
- Point a wildcard record (`*.your-preview-domain`) at the relay and give it a
  wildcard certificate.
- Set `AGENTMAN_PREVIEW_ORIGIN=https://your-preview-domain`.

The relay keeps live tunnels in memory, so run a single instance.

## Security model

- Relay and clients authenticate every endpoint with bearer credentials or a
  single-use pairing secret.
- Typed pairing codes are rate-limited, single-use, and expire after 60
  seconds. The QR path uses an independent high-entropy token.
- Device credentials are signed and verified without a device database. They
  expire after one year and cannot be revoked individually before expiry.
- Hook calls use a token stored in a private file rather than command-line
  arguments.
- Native app credentials use Expo SecureStore. Web builds use browser storage.
- WebSocket payloads are protected by TLS in transit but are not end-to-end
  authenticated or encrypted from daemon to app. A compromised relay can
  inspect traffic and issue agent-control requests.
- Wire protocol v2 rejects incompatible clients before forwarding their
  requests, preventing a partially compatible app from answering stale forms.
- The relay does not persist transcripts, messages, or notification payloads.
- Paired devices can request read-only files and diffs beneath a live session's
  working directory. The daemon refuses symlinks at every path segment, and hides
  the names that carry credentials — `.env*`, `.ssh`, `.aws`, `.docker`, `.npmrc`,
  private keys, anything containing "secret" or "credential" — along with `.git`
  itself. Other dot folders are shown, and the count of what was withheld travels
  with each listing. Commit history is read from Git's object store under the
  same name rules, limited to the session's directory, so it can show content
  that a later commit removed. File contents pass through the relay, which can
  inspect live traffic.

## Development

Run the same checks used by CI:

```bash
gofmt -l ./cmd ./internal
go vet ./...
go mod tidy
git diff --exit-code -- go.mod go.sum
go test -race ./...
go build ./cmd/am ./cmd/relay

cd mobile
npm ci --legacy-peer-deps
node scripts/check-npm-audit.mjs
npx expo install --check
npx tsc --noEmit
npm test
```

Terminal parser tests use captured real prompts in
[`internal/question/testdata`](internal/question/testdata). Optional live tests
are guarded by environment variables documented beside the tests.

The primary extension point is [`source.Source`](internal/source/source.go).
Add an adapter under `internal/source`, register it in the CLI, and keep
agent-specific behavior inside that adapter.

## Release

Push a semantic version tag to run GoReleaser:

```bash
git tag v0.6.0
git push origin v0.6.0
```

The release workflow tests and cross-compiles the CLI, publishes GitHub
artifacts, and updates the Homebrew tap's `agentman-cli` cask. It requires a
`HOMEBREW_TAP_TOKEN` repository secret with write access to the tap.

Agentman for Mac is released from a Mac with `scripts/release-mac.sh`: it
builds, notarizes and signs the DMG, adds it to the appcast the app updates
itself from, and writes the app's Homebrew cask. See
[docs/development.md](docs/development.md#release) for both releases and the
Homebrew names.

## License

[MIT](LICENSE)
