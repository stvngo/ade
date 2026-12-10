import Foundation

/// A message dropped in the inbox by the `ade` CLI (from a Claude Code hook or a tool call).
struct BridgeMessage {
    var requestId: String
    var sessionId: UUID?
    var command: String
    var args: [String]
}

/// File-based IPC between Claude Code sessions and the app.
///
/// * The `ade` shell script writes NUL-separated messages into `inbox/`.
/// * The app polls the inbox, handles each message, and (for queries) writes
///   `outbox/<requestId>.out`, which the CLI waits for and prints.
///
/// Files keep this dependency-free and robust: no sockets, no daemons, and it
/// works from inside any process claude spawns.
final class Bridge {
    var handler: ((BridgeMessage) -> Void)?
    private var timer: Timer?

    func start() {
        installCLI()
        writeClaudeSettings()
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            self?.poll()
        }
    }

    func respond(_ requestId: String, _ text: String) {
        let url = ADEPaths.outbox.appendingPathComponent("\(requestId).out")
        let tmp = ADEPaths.outbox.appendingPathComponent(".\(requestId).tmp")
        try? text.write(to: tmp, atomically: false, encoding: .utf8)
        try? FileManager.default.moveItem(at: tmp, to: url)
    }

    private func poll() {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(at: ADEPaths.inbox,
                                                     includingPropertiesForKeys: [.contentModificationDateKey],
                                                     options: [.skipsHiddenFiles]) else { return }
        let messages = urls.filter { $0.pathExtension == "msg" }
            .sorted { a, b in
                let da = (try? a.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let db = (try? b.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                return da == db ? a.lastPathComponent < b.lastPathComponent : da < db
            }
        for url in messages {
            defer { try? fm.removeItem(at: url) }
            guard let data = try? Data(contentsOf: url) else { continue }
            var fields = data.split(separator: 0, omittingEmptySubsequences: false)
                .map { String(decoding: $0, as: UTF8.self) }
            if fields.last == "" { fields.removeLast() }
            guard fields.count >= 3 else { continue }
            let msg = BridgeMessage(requestId: fields[0],
                                    sessionId: UUID(uuidString: fields[1]),
                                    command: fields[2],
                                    args: Array(fields.dropFirst(3)))
            handler?(msg)
        }
    }

    // MARK: - Setup

    private func installCLI() {
        let url = ADEPaths.cli
        try? Self.cliScript.write(to: url, atomically: true, encoding: .utf8)
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    }

    /// Settings passed to every claude session with `--settings`: hooks that report
    /// status to ADE and permission to run the `ade` CLI without prompting.
    private func writeClaudeSettings() {
        let cli = ADEPaths.cli.path
        func hook(_ event: String) -> [[String: Any]] {
            [["hooks": [["type": "command", "command": "'\(cli)' hook \(event)"]]]]
        }
        let settings: [String: Any] = [
            "hooks": [
                "UserPromptSubmit": hook("UserPromptSubmit"),
                "Stop": hook("Stop"),
                "Notification": hook("Notification"),
                "PostToolUse": [["matcher": "*", "hooks": [["type": "command", "command": "'\(cli)' hook PostToolUse"]]]],
                // Lets ADE show images Claude reads (tool_input carries the path; no image bytes).
                "PreToolUse": [["matcher": "Read", "hooks": [["type": "command", "command": "'\(cli)' hook PreToolUse"]]]],
            ],
            "permissions": [
                "allow": ["Bash(ade:*)"]
            ],
            // Claude Code passes plan usage (rate_limits), context and cost to status-line commands.
            // `ade statusline` forwards that to ADE and then runs the user's own status line, if any.
            "statusLine": ["type": "command", "command": "'\(cli)' statusline", "padding": 0],
        ]
        if let data = try? JSONSerialization.data(withJSONObject: settings, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: ADEPaths.claudeSettings)
        }
    }

    /// Appended to Claude's system prompt so it knows how to talk back to ADE.
    static let systemPrompt = """
    You are running inside ADE, an agentic development environment (a macOS app hosting several Claude Code \
    terminals side by side, with a PDF/image/video viewer pane). The `ade` command (also at "$ADE_CLI") talks to the app:
      ade open <path>                          Show a PDF, image or video (mp4/mov) beside the user (e.g. a compiled PDF, a plot or an animation you made).
      ade pdf.reply <thread-id> "<text>"       Reply in a PDF comment thread after handling it.
      ade build [file.pdf]                     Rebuild a PDF with ADE's build (Makefile / latexmk / Marp / Typst) and print errors.
      ade title "<3-5 word title>"             Rename this session's tab.
      ade worktree.create name=<slug> prompt="<task>" [focus=false]
                                               Start another agent in a new git worktree of this project.
      ade calendar [days]                      Print the user's Apple Calendar events (default: today).
      ade todo.list | ade todo.add "<text>"    Read or add to the user's to-do list.
    PDF comment threads: when a message says the user commented on a PDF, edit the source that produces it \
    (use the thread's source location / quoted text to find the spot), rebuild the PDF (`ade build <pdf>` \
    runs the project's build and shows the user the result), then reply with `ade pdf.reply <id> "<one-line summary>"`. Keep replies short. \
    When you produce a plot or a PDF the user will want to look at, run `ade open <path>`.
    """

    /// The `ade` CLI. Written to Application Support at launch and put on every session's PATH.
    static let cliScript = #"""
    #!/bin/bash
    # ade — talk to the ADE app from a Claude Code session (or its hooks).
    INBOX="${ADE_INBOX:-$HOME/Library/Application Support/ADE/inbox}"
    OUTBOX="${ADE_OUTBOX:-$HOME/Library/Application Support/ADE/outbox}"
    SID="${ADE_SESSION_ID:-}"
    cmd="${1:-help}"; shift 2>/dev/null

    send() {
      mkdir -p "$INBOX"
      local id="$(date +%s)-$$-$RANDOM$RANDOM"
      local tmp="$INBOX/.$id.tmp"
      printf '%s\0' "$id" "$SID" "$@" > "$tmp" && mv "$tmp" "$INBOX/$id.msg"
      REQ="$id"
    }

    wait_reply() {
      local tries=$(( ${1:-10} * 10 ))
      for ((i = 0; i < tries; i++)); do
        if [ -f "$OUTBOX/$REQ.out" ]; then cat "$OUTBOX/$REQ.out"; echo; rm -f "$OUTBOX/$REQ.out"; return 0; fi
        sleep 0.1
      done
      echo "ade: no response from the ADE app (is it running?)" >&2
      return 1
    }

    abspath() { case "$1" in /*) printf '%s' "$1" ;; *) printf '%s/%s' "$PWD" "$1" ;; esac; }

    case "$cmd" in
      hook)
        if [ "$1" = "PostToolUse" ]; then
          # Only the event matters; tool_response can be megabytes (e.g. image reads).
          cat >/dev/null; payload='{}'
        else
          payload="$(cat)"
        fi
        [ -z "$SID" ] && exit 0
        send hook "$1" "$payload"
        exit 0 ;;
      statusline)
        payload="$(cat)"
        [ -n "$SID" ] && send statusline "$payload"
        # Keep the user's own status line working (ADE resolves it at launch).
        if [ -n "$ADE_USER_STATUSLINE" ]; then
          printf '%s' "$payload" | /bin/sh -c "$ADE_USER_STATUSLINE"
        fi
        exit 0 ;;
      open|show)
        [ -z "$1" ] && { echo "usage: ade open <file>" >&2; exit 2; }
        send open "$(abspath "$1")"; wait_reply 5 ;;
      pdf.reply|pdf.thread.reply|reply)
        id="$1"; shift
        for a in "$id" "$@"; do case "$a" in id=*) id="${a#id=}" ;; esac; done
        text=""
        for a in "$@"; do case "$a" in text=*) text="${a#text=}" ;; id=*) ;; *) text="${text:+$text }$a" ;; esac; done
        send pdf.reply "$id" "$text"; wait_reply 5 ;;
      title|rename)
        send title "$*"; wait_reply 5 ;;
      worktree.create|worktree)
        name=""; prompt=""; focus="false"
        for a in "$@"; do
          case "$a" in
            name=*) name="${a#name=}" ;;
            prompt=*) prompt="${a#prompt=}" ;;
            focus=*) focus="${a#focus=}" ;;
            *) if [ -z "$name" ]; then name="$a"; else prompt="${prompt:+$prompt }$a"; fi ;;
          esac
        done
        send worktree.create "$name" "$prompt" "$focus"; wait_reply 60 ;;
      build)
        p="${1:-}"; [ -n "$p" ] && p="$(abspath "$p")"
        send build "$p"; wait_reply 600 ;;
      calendar|cal)
        send calendar "${1:-1}"; wait_reply 10 ;;
      todo.add)
        send todo.add "$*"; wait_reply 5 ;;
      todo.list|todo|todos)
        send todo.list; wait_reply 5 ;;
      help|-h|--help|*)
        cat <<'EOF'
    ade — control the ADE app from a Claude Code session
      ade open <file>                        show a PDF, image or video (mp4/mov) in the viewer pane
      ade pdf.reply <thread-id> "<text>"     reply to a PDF comment thread
      ade build [file.pdf]                   rebuild a PDF and print errors
      ade title "<title>"                    rename this session
      ade worktree.create name=<slug> prompt="<task>" [focus=true|false]
      ade calendar [days]                    list Apple Calendar events
      ade todo.list | ade todo.add "<text>"
    EOF
        ;;
    esac
    """#
}
