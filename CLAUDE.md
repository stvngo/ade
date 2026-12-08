# ADE — notes for agents working on this repo

- Native macOS app, Swift Package (`swift build`), SwiftUI + AppKit. Swift 5 language mode, macOS 14+.
- Build the runnable app with `./scripts/bundle.sh` (`--run` to launch). EventKit, notifications and
  the `ade://` URL scheme only work from the bundled `build/ADE.app`.
- `AppStore` (Models/) is the single source of truth and is persisted to
  `~/Library/Application Support/ADE/state.json`. Synthesized `Codable` does NOT use default values
  for missing keys, so new persisted fields must be optional or decoded with `decodeIfPresent`
  (see `Settings.init(from:)`); otherwise existing users' state.json fails to load.
- Terminals are owned by `TerminalManager`, not SwiftUI. `TerminalHost` only re-parents the NSView.
  Never recreate a terminal just to show it.
- Subprocesses: always use `ShellEnvironment.run`/`runCapturing`. Don't read pipes to EOF, because
  terminal children inherit fds (see the commit that fixed the git hang).
- Claude ↔ app IPC is file-based (`Bridge.swift`): the `ade` bash script writes NUL-separated
  messages to `inbox/`, and replies go to `outbox/<id>.out`. New CLI verbs go in `Bridge.cliScript`,
  `AppStore.handleBridge` / `handleExtendedCommand`, the system prompt and the README.
- Don't mutate `@Published` state synchronously inside `updateNSView`; dispatch to main.
- Verify UI changes by building the bundle and screenshotting the window
  (`screencapture -l <windowid>`). `ade://todos` / `ade://search` open the overlays.
