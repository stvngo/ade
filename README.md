# ADE — Agentic Development Environment

A native macOS app for running many **Claude Code** agents side by side: every project and git
worktree gets its own live `claude` terminal, finished agents light up green for review, PDFs and
plots open right next to the conversation, and you can highlight a passage in a PDF, comment on it,
and have the comment land in Claude's prompt.

**Project page with screenshots of every feature: https://stvngo.github.io/ade/**

Written in Swift (SwiftUI + AppKit), using [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm) for
terminals, PDFKit for the viewer and EventKit for Apple Calendar. Slightly translucent window, Apple
system fonts throughout (SF Pro for UI, SF Mono for terminals).

## Features

**Agents & projects**
- Open any directory (⌘P): fuzzy search over open projects, worktrees and folders under your project
  roots, or browse (⌘O), or create a new project folder. `open -a ADE <dir>` works too.
- Each session is a real `claude` CLI (or a login shell, ⇧⌘T) in a PTY with your login-shell
  environment. Sessions keep running in the background while you look at something else.
- Sidebar grouped by project and worktree, colour-coded, with each session's title, last summary,
  status (Starting / Working / Idle / **Finished** / Needs input / Exited) and elapsed time.
  Hover a row for a card with *You asked* / *Did*.
- When a prompt finishes and you're not looking at that session (or ADE isn't frontmost) the row turns
  **green** until you open it. The Dock badge counts sessions to review; ⇧⌘R jumps to the next one.
  macOS notifications fire when ADE is in the background.
- Status comes from Claude Code hooks (UserPromptSubmit, Stop, Notification, PostToolUse) that ADE
  passes to each session with `--settings`. Your own settings are untouched.

**Worktrees**
- New worktree (⇧⌘N, the `+` menu, or from a to-do) runs `git worktree add -b worktree-<name>
  .claude/worktrees/<name>` and starts a fresh agent in it. A spinner shows while it spins up.
  Agents in different worktrees never race each other.
- Top bar shows branch, commits not yet merged into the main branch, ahead/behind and changed files.
- Remove a worktree from its context menu (offers `--force` if it has uncommitted changes).

**PDF, image & video viewer**
- PDFs, images (PNG, JPG, GIF, SVG…) and videos (MP4, MOV, M4V, with a native player) open in a pane
  beside the terminal and **reload live** when rebuilt or re-rendered, keeping your place.
- **Draw on images** (✎ Draw in the image toolbar): pen, highlighter, arrow, box and circle in
  eight colours and three widths, with undo/clear. Works on any image in the viewer, whether from
  your repo, a plot Claude made or an image Claude read. **Send to Claude** saves the marked-up copy
  to `.ade/annotations/` (hidden from `git status`) and pastes it into the workspace's Claude
  session with your optional note.
- **Images Claude reads** in chat (its `Read` tool) open in the viewer automatically, marked ✦ on
  the tab (toggle in Settings).
- LaTeX / Marp / Typst projects open their newest PDF automatically.
- Claude can show you things with `ade open plot.png` (it's told about this in its system prompt).
- **Build loop** for LaTeX, Marp and Typst: ▶ Build on the PDF (⌘B) runs the nearest Makefile, otherwise
  `latexmk`/`pdflatex` on the matching `.tex` (or Marp / Typst), and shows ✓ with the time or the error
  count. **Auto** rebuilds whenever source files change. Errors are listed at the bottom of the PDF;
  click one to see the source around that line and open it in ADE's editor, or hit **Fix with Claude**. The command can be overridden per PDF, and Claude can run
  `ade build` to rebuild and get the errors back.
- **⌘-click in a PDF** jumps to that spot in the source (SyncTeX when available, otherwise by matching
  the line's text): a peek of the surrounding code with *Open in ADE* and *Comment…*.
- **Built-in editor** for `.tex`, `.bib`, `.sty`, `.cls`, `.md`, `.typ` and `.txt`: line numbers,
  LaTeX/Markdown highlighting, undo, ⌘F find, ⌘S save, soft wrap, zoom (pinch, ⌘= / ⌘- while editing,
  or the −/+ in its header), and smart quotes/autocorrect off.
  Opening source from a PDF jumps to and flashes the line and shows it **side by side** with the PDF
  (the split button in the viewer tab bar toggles any two tabs; panes keep their sides, clicking a
  visible tab just focuses it). When Claude edits the file the editor
  reloads in place; if you have unsaved edits it asks *Reload from Disk* or *Keep Mine* instead.
  Building saves first, and closing or quitting with unsaved changes asks. `ade open file.tex:42`
  lets Claude show you a line.
- **Comment on a PDF**: select text → *Note ↩* → type → ↩. The passage is highlighted and the
  comment is sent into the workspace's Claude session with the thread id, page, quoted text and source
  location (SyncTeX if available, otherwise found by searching your `.tex` / `.md` sources).
  Claude makes the edit, rebuilds, and answers with `ade pdf.reply <id> "…"`, which shows up in the
  thread. Reply in the thread to follow up; Resolve or Delete when done. Step through threads with
  ‹ 1 of N › in the viewer toolbar.

**To-dos (⌘J)**
- Today ★, your own groups (start the name with an emoji to give it an icon), This evening,
  In progress and Completed.
- **Swipe a to-do left** (or click ✦) to open *Start agent in…*: pick a project and ↩ starts an
  agent on that to-do in a new worktree (⌥↩ uses the main checkout). Type a new name to create a new
  project. The to-do moves to *In progress* with a live status chip.
- **Due dates**: a chip on each to-do (red when overdue), set from the row's 📅 button or the *Due*
  context menu (Today, Tomorrow, Next week, pick a date).
- **Apple Reminders sync** (Settings › Reminders): to-dos sync both ways with a Reminders list
  ("ADE" by default, or any list you pick), including completion and due dates, so they're on your
  phone and reminders added there show up in ADE.

**Usage & activity**
- **Plan usage** in the top-right corner: 5-hour session % with a bar and weekly %. Hover it for the
  details: reset times, the current session's context use and API-equivalent cost. Home shows the
  same card. The numbers come from the `rate_limits` data Claude Code gives status-line commands
  (Pro/Max plans) and appear after Claude's first reply in an ADE session. If you have your own
  status line configured, it keeps working.
- **Activity graph** on Home: the contribution-style heatmap from Claude Code's `/stats`
  (`~/.claude/stats-cache.json`, topped up from recent transcripts), with sessions, messages, active
  days, streaks, most active day, favorite model and tokens. Hover a day for its counts.
- **GitHub contributions** right under it: your last year of contributions from the GitHub GraphQL
  API (`viewer.contributionsCollection.contributionCalendar`), fetched through the `gh` CLI, so
  ADE never stores a token. Requires `gh auth login`. Refreshes every 30 minutes.

**Calendar**
- Next event in the top bar, today's agenda on Home (with **+** to turn an event into a to-do due that
  day, and the to-dos due today or overdue), and `ade calendar [days]` so agents can check
  your schedule (click *Connect Calendar* on Home once).

**Persistence**
- Projects, worktrees, sessions, open files, comment threads, to-dos and settings are saved
  continuously. On relaunch each session resumes its conversation (`claude --resume <id>`) when you
  open it. Quitting while agents are running asks for confirmation.

## Install

Requirements: macOS 14+, Xcode 15+ (Swift 5.9+), and the [`claude` CLI](https://docs.anthropic.com/en/docs/claude-code)
available in your login shell.

```bash
git clone https://github.com/stvngo/ade && cd ade
./scripts/bundle.sh --run        # builds build/ADE.app and launches it
./scripts/bundle.sh --install    # or copy it to /Applications
```

On first use macOS may ask whether ADE can access folders such as Documents (needed to open projects
there, like any terminal app) and, when you connect it, your calendars.

## Keyboard shortcuts

| Keys | Action |
| --- | --- |
| ⌘P | Open project (search) |
| ⌘O | Browse for a folder |
| ⌘J | To-dos |
| ⌘T / ⇧⌘T | New Claude session / new shell in the current project |
| ⇧⌘N | New worktree |
| ⌘1 … ⌘9 | Jump to session N (sidebar order) |
| ⌃⇥ / ⌃⇧⇥, ⇧⌘] / ⇧⌘[ | Next / previous session |
| ⇧⌘R | Next finished session |
| ⇧⌘E | Open a PDF or image in the viewer |
| ⌘B | Build the PDF in the viewer |
| ⌘S | Save the file in ADE's editor |
| ⇧⌘V | Toggle the viewer |
| ⌘\\ | Toggle sidebar |
| ⌘0 | Home |
| ⌘W / ⌥⌘R | Close / restart session |
| ⌘= / ⌘- | Text size (the editor when it's focused, otherwise terminals) |

## The `ade` CLI

Every session has `ade` on its PATH (pre-approved in Claude's permissions), and Claude's system prompt
explains it:

```
ade open <file>[:line]                   show a PDF, image, video or source file (at a line)
ade pdf.reply <thread-id> "<text>"       reply to a PDF comment thread
ade build [file.pdf]                     rebuild a PDF and print errors
ade title "<title>"                      rename this session
ade worktree.create name=<slug> prompt="<task>" [focus=true]
ade calendar [days]                      list Apple Calendar events
ade todo.list | ade todo.add "<text>"
```

## URL scheme

`ade://todos`, `ade://search`, `ade://home`, `ade://open?path=<dir>&prompt=<text>`,
`ade://todo/add?text=<text>`. Handy from Raycast, Alfred or Shortcuts.

## How it works

```
Sources/ADE
├── App/ADEApp.swift            app + window, menus/shortcuts, quit confirmation, URL handling
├── Models/
│   ├── Models.swift            projects, workspaces (root/worktree), sessions, threads, to-dos
│   ├── AppStore.swift          state, persistence, hook → status logic, worktrees
│   ├── AppStore+Threads.swift  PDF comment threads → Claude, SyncTeX / source search
│   ├── AppStore+Todos.swift    to-dos and "start agent for this to-do"
│   └── AppStore+Commands.swift `ade` CLI commands
├── Services/
│   ├── TerminalManager.swift   SwiftTerm terminals that outlive SwiftUI views
│   ├── Bridge.swift            `ade` CLI + inbox/outbox IPC + hooks settings + system prompt
│   ├── ShellEnvironment.swift  login-shell env capture, safe subprocess runner
│   ├── Git.swift, CalendarService.swift, ProjectScanner.swift, Notifier.swift
└── Views/                      sidebar, session pane, viewer + PDF review, to-dos, pickers, home
```

- **Status:** hooks call `ade hook <Event>`, which drops a message in
  `~/Library/Application Support/ADE/inbox`. The app polls it and updates the session.
  On Stop it reads the transcript's last assistant message for the summary.
- **Sending text to Claude** uses bracketed paste followed by Return, so multi-line comments arrive as
  one prompt (and queue if Claude is busy).
- **Usage** is forwarded by a status-line command (`ade statusline`) ADE adds via `--settings`; it
  also runs your own configured status line, so your terminal footer is unchanged.
- **State** lives in `~/Library/Application Support/ADE/state.json`.

## Development

```bash
swift build                      # debug build
swift run                        # runs unbundled (Calendar & notifications need the .app)
swift scripts/make-icon.swift    # regenerate Resources/AppIcon.icns
```
