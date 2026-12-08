import AppKit
import SwiftTerm

/// A terminal view bound to an ADE session.
final class ADETerminalView: LocalProcessTerminalView {
    var sessionId = UUID()
}

/// Owns every terminal (and therefore every claude / shell process). Views are kept alive
/// independently of SwiftUI so sessions keep running in the background when not displayed.
final class TerminalManager: NSObject, LocalProcessTerminalViewDelegate {
    weak var store: AppStore?
    private var views: [UUID: ADETerminalView] = [:]

    static let background = NSColor(red: 0.13, green: 0.145, blue: 0.175, alpha: 1)
    static let foreground = NSColor(red: 0.86, green: 0.88, blue: 0.91, alpha: 1)

    func existingView(_ id: UUID) -> ADETerminalView? { views[id] }

    func isRunning(_ id: UUID) -> Bool { views[id]?.process?.running ?? false }

    var runningCount: Int { views.values.filter { $0.process?.running ?? false }.count }

    /// Returns the terminal for a session, launching its process on first use.
    func view(for session: Session, in workspace: Workspace) -> ADETerminalView {
        if let v = views[session.id] { return v }
        let v = ADETerminalView(frame: NSRect(x: 0, y: 0, width: 900, height: 600))
        v.sessionId = session.id
        v.processDelegate = self
        applyAppearance(v)
        views[session.id] = v
        launch(v, session: session, workspace: workspace)
        return v
    }

    func applyAppearance(_ v: ADETerminalView) {
        let size = CGFloat(store?.settings.terminalFontSize ?? 13)
        v.font = NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
        v.nativeForegroundColor = Self.foreground
        v.nativeBackgroundColor = Self.background
        // Let the window's translucent tint show through the default background.
        v.backgroundOpacity = 0
        v.caretColor = NSColor(red: 0.62, green: 0.55, blue: 0.98, alpha: 1)
        v.optionAsMetaKey = true
    }

    func reapplyAppearance() { views.values.forEach(applyAppearance) }

    private func launch(_ v: ADETerminalView, session: Session, workspace: Workspace) {
        let shellEnv = ShellEnvironment.shared
        shellEnv.load()
        var vars = shellEnv.variables
        vars["TERM"] = "xterm-256color"
        vars["COLORTERM"] = "truecolor"
        vars["TERM_PROGRAM"] = "ADE"
        if vars["LANG"] == nil { vars["LANG"] = "en_US.UTF-8" }
        vars["ADE_SESSION_ID"] = session.id.uuidString
        vars["ADE_INBOX"] = ADEPaths.inbox.path
        vars["ADE_OUTBOX"] = ADEPaths.outbox.path
        vars["ADE_CLI"] = ADEPaths.cli.path
        vars["PATH"] = ADEPaths.bin.path + ":" + (vars["PATH"] ?? "/usr/bin:/bin")
        if let own = Self.userStatusLineCommand(projectPath: workspace.path) { vars["ADE_USER_STATUSLINE"] = own }
        let environment = vars.map { "\($0.key)=\($0.value)" }

        var executable = shellEnv.shell
        var args: [String] = ["-l"]

        if session.kind == .claude {
            if let claude = shellEnv.which("claude") {
                executable = claude
                args = session.hasConversation
                    ? ["--resume", session.claudeSessionId]
                    : ["--session-id", session.claudeSessionId]
                args += ["--settings", ADEPaths.claudeSettings.path,
                         "--append-system-prompt", Bridge.systemPrompt]
                args += Self.splitArguments(store?.settings.claudeExtraArgs ?? "")
                if !session.hasConversation, let prompt = session.initialPrompt, !prompt.isEmpty {
                    args.append(prompt)
                }
            } else {
                args = ["-l", "-c", "echo 'ADE: the `claude` CLI was not found on your PATH.'; echo 'Install it: npm install -g @anthropic-ai/claude-code'; exec \(shellEnv.shell) -l"]
            }
        }
        v.startProcess(executable: executable, args: args, environment: environment,
                       execName: nil, currentDirectory: workspace.path)
        // Don't let later terminals inherit this PTY's primary side.
        if let fd = v.process?.childfd, fd >= 0 { _ = fcntl(fd, F_SETFD, FD_CLOEXEC) }
        store?.sessionProcessStarted(session.id)
    }

    /// Restart (e.g. after the process exited). Resumes the claude conversation if there is one.
    func restart(_ session: Session, in workspace: Workspace) -> ADETerminalView {
        close(session.id)
        return view(for: session, in: workspace)
    }

    func close(_ id: UUID) {
        guard let v = views.removeValue(forKey: id) else { return }
        v.processDelegate = nil
        if v.process?.running == true { v.terminate() }
        v.removeFromSuperview()
    }

    func terminateAll() {
        for id in Array(views.keys) { close(id) }
    }

    /// Types a prompt into a claude session and submits it. Uses bracketed paste so
    /// multi-line text arrives as one message. Waits for claude to finish booting.
    func submit(_ text: String, to id: UUID, attempt: Int = 0) {
        guard let v = views[id] else { return }
        let ready = v.getTerminal().bracketedPasteMode
        if !ready && attempt < 60 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                self?.submit(text, to: id, attempt: attempt + 1)
            }
            return
        }
        if ready {
            v.send(txt: "\u{1b}[200~" + text + "\u{1b}[201~")
        } else {
            v.send(txt: text.replacingOccurrences(of: "\n", with: " "))
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            v.send(txt: "\r")
        }
    }

    func focus(_ id: UUID) {
        guard let v = views[id], let window = v.window else { return }
        window.makeFirstResponder(v)
    }

    // MARK: - LocalProcessTerminalViewDelegate

    func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}

    func setTerminalTitle(source: LocalProcessTerminalView, title: String) {
        guard let v = source as? ADETerminalView else { return }
        store?.terminalTitleChanged(v.sessionId, title: title)
    }

    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}

    func processTerminated(source: TerminalView, exitCode: Int32?) {
        guard let v = source as? ADETerminalView else { return }
        store?.sessionExited(v.sessionId, code: exitCode)
    }

    // MARK: - Helpers

    /// The status-line command the user configured for Claude Code (local > project > user settings),
    /// so ADE's status-line hook can run it and the terminal footer looks the same as outside ADE.
    static func userStatusLineCommand(projectPath: String) -> String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let files = ["\(projectPath)/.claude/settings.local.json", "\(projectPath)/.claude/settings.json",
                     "\(home)/.claude/settings.json"]
        for file in files {
            guard let data = FileManager.default.contents(atPath: file),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let line = json["statusLine"] as? [String: Any],
                  let command = line["command"] as? String, !command.isEmpty,
                  !command.contains("ade' statusline") else { continue }
            return command
        }
        return nil
    }

    /// Minimal shell-like splitting that honours single and double quotes.
    static func splitArguments(_ s: String) -> [String] {
        var args: [String] = []
        var current = ""
        var quote: Character?
        var hasToken = false
        for ch in s {
            if let q = quote {
                if ch == q { quote = nil } else { current.append(ch) }
            } else if ch == "\"" || ch == "'" {
                quote = ch; hasToken = true
            } else if ch.isWhitespace {
                if hasToken || !current.isEmpty { args.append(current); current = ""; hasToken = false }
            } else {
                current.append(ch)
            }
        }
        if hasToken || !current.isEmpty { args.append(current) }
        return args
    }
}
