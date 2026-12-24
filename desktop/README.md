# Agentman for Mac

A native macOS app (SwiftUI) for the agents `am serve` is watching: every
agent on this Mac in one window, grouped by folder, with each one's live
conversation, a box to message it, and its questions to answer in place.
Agentman, the manager that reads every agent for you, arrives in the next
phase.

The app talks to `am serve` over a Unix socket in its config directory,
`~/.agentman/am.sock`, which only you can open. It speaks the same protocol
as the phone, so nothing goes through the relay.

## Build and run

Needs Xcode 26 or later and [XcodeGen](https://github.com/yonaskolb/XcodeGen)
(`brew install xcodegen`). The Xcode project is generated from `project.yml`.
The terminal library also needs Xcode's Metal toolchain, a download of its own:
`xcodebuild -downloadComponent MetalToolchain`.

```sh
cd desktop
xcodegen
xcodebuild -project Agentman.xcodeproj -scheme Agentman -derivedDataPath build build
open build/Build/Products/Debug/Agentman.app
```

Run the tests with `xcodebuild … test` in place of `build`.

The editor's text is [Monaco](https://github.com/microsoft/monaco-editor) in a
web view. Its page is built from `editor-web/` into `Agentman/Resources/EditorWeb`
before each build of the app, which needs [Node.js](https://nodejs.org) the
first time and whenever `editor-web/` changes. `-legacyEditor YES` brings back
the editor's text view from before Monaco.

Mermaid blocks in replies and Markdown previews are drawn by
[Mermaid](https://github.com/mermaid-js/mermaid), built from the same folder
into `mermaid.js`. The app runs it in JavaScriptCore, with no page and no
network, and draws the SVG it gives back (`Design/DiagramEngine.swift`,
`Design/SVGDrawing.swift`).

Errors, completions, hover and Go to Definition come from language servers
that `am serve` runs on this Mac (`internal/lsp`): the page asks the daemon
where they are over the socket (`lsp_endpoint`) and talks to them over a
WebSocket on loopback. Servers start when a file of their language opens and
stop when no window has used them for ten minutes.

The app carries its own `am`, built from this repository at the end of each
build (`scripts/build-am.sh`, which needs [Go](https://go.dev/dl); `GO` names
it if it isn't where the script looks) into `Contents/Helpers/am`, for Apple
silicon and Intel, signed as the app is and stamped with the app's version (a
Debug build's says `-dev`). A released app sets everything up with it on first
launch: `am setup` copies it to `~/.agentman/bin/am`, runs the login service on
that copy, and connects the agents. Debug builds and the tests never do;
`AGENTMAN_SETUP=1` lets a Debug build run it.

Without the app's setup, `am serve` must be running, version 0.18 or later
(the first with the socket).

## Pointing it at another daemon

To use a test daemon instead of yours, give the app its socket:

```sh
am serve -relay none -config-home /tmp/am-test -addr 127.0.0.1:18797 &
open --env AGENTMAN_SOCKET=/tmp/am-test/.agentman/am.sock build/Build/Products/Debug/Agentman.app
```

The `socketPath` user default does the same.

## Updates and releases

Released copies update themselves with Sparkle (`App/AppUpdater.swift`), from
the appcast on the site; Debug builds never do. `scripts/release-mac.sh` makes
a release, and [docs/development.md](../docs/development.md#agentman-for-mac)
says how.

## Links

`agentman://agent/<session id>` opens an agent, and `agentman://home` opens
Agentman.

## Assets

The agent logos and the app icon are generated from the phone app's, so the
two stay identical:

```sh
python3 desktop/scripts/agent-marks.py   # from mobile/components/agentMarks.ts
python3 desktop/scripts/app-icon.py      # from mobile/assets/images/icon.png
```

Google Sans and Google Sans Code are bundled, unmodified, under the SIL Open Font
License (`Agentman/Resources/Fonts/OFL-*.txt`; see `TRADEMARKS-GoogleSans.md` for
how the names may be used).
