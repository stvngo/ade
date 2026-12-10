import AppKit
import Combine
import SwiftUI

enum Overlay: Equatable {
    case todos
    case projectSearch
    case filePicker
    case newWorktree(UUID)   // project id
}

/// The single source of truth for the app. Everything persisted lives here.
final class AppStore: ObservableObject {
    @Published var projects: [Project] = []
    @Published var workspaces: [Workspace] = []
    @Published var sessions: [Session] = []
    @Published var threads: [PDFThread] = []
    @Published var todoGroups: [TodoGroup] = PersistedState.defaultGroups
    @Published var todos: [TodoItem] = []
    @Published var settings = Settings() {
        didSet {
            if oldValue.terminalFontSize != settings.terminalFontSize { terminals.reapplyAppearance() }
            EditorTheme.fontSize = CGFloat(settings.editorFontSize)
            if oldValue.editorFontSize != settings.editorFontSize {
                NotificationCenter.default.post(name: .adeEditorFontChanged, object: nil)
            }
        }
    }

    /// Editor zoom, in font points (pinch, ⌘= / ⌘- while editing, header buttons).
    func zoomEditor(by points: Double) {
        let range = EditorTheme.fontSizeRange
        settings.editorFontSize = min(Double(range.upperBound), max(Double(range.lowerBound), settings.editorFontSize + points))
    }

    func resetEditorZoom() { settings.editorFontSize = Double(EditorTheme.defaultFontSize) }
    /// nil shows the Home screen.
    @Published var selectedSessionId: UUID?
    /// Latest Claude plan usage (5-hour and weekly windows), from Claude Code's status-line data.
    @Published var planUsage: PlanUsage?
    /// Files opened in the viewer because Claude read them (shown with a sparkle on the tab).
    @Published var filesClaudeRead: Set<String> = []
    /// Files with unsaved edits in ADE's editor.
    @Published var dirtyFiles: Set<String> = []
    /// Latest "show this line" request for an editor tab.
    @Published var editorJump: EditorJump?
    /// Open editors (kept while their tab is open).
    let editors = EditorRegistry()
    /// Marks drawn on images in the viewer, keyed by file path (kept while ADE runs).
    @Published var imageAnnotations: [String: [AnnotationStroke]] = [:]
    /// Whether the usage card is shown under the top bar (hovering the usage gauge).
    @Published var usageCardVisible = false
    @Published var sidebarVisible = true

    // Transient UI state
    @Published var overlay: Overlay?
    @Published var gitStatus: [UUID: GitStatus] = [:]
    @Published var appActive = true
    @Published var errorMessage: String?
    /// Bumped to ask the PDF view to scroll to a thread.
    @Published var focusThreadRequest: (id: String, nonce: UUID)?
    /// Session whose hover card is shown next to the sidebar, and the row's frame.
    @Published var hoverCard: (id: UUID, frame: CGRect)?
    /// Directories found under the workspace roots (for the project pickers).
    @Published var directoryCandidates: [DirectoryCandidate] = []
    private var scanning = false

    func refreshDirectoryCandidates() {
        guard !scanning else { return }
        scanning = true
        let roots = settings.workspaceRoots
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let found = ProjectScanner.scan(roots: roots, depth: 2)
            DispatchQueue.main.async {
                self?.directoryCandidates = found
                self?.scanning = false
            }
        }
    }

    let terminals = TerminalManager()
    let bridge = Bridge()
    /// Document builds (LaTeX / Marp / Typst) for PDFs in the viewer.
    let builds = BuildManager()
    weak var calendar: CalendarService?
    private var cancellables = Set<AnyCancellable>()
    private var gitTimer: Timer?

    static let palette: [Color] = [
        Color(red: 0.55, green: 0.47, blue: 0.98),  // violet
        Color(red: 0.96, green: 0.62, blue: 0.26),  // orange
        Color(red: 0.36, green: 0.72, blue: 0.96),  // sky
        Color(red: 0.40, green: 0.80, blue: 0.55),  // green
        Color(red: 0.95, green: 0.45, blue: 0.55),  // rose
        Color(red: 0.95, green: 0.80, blue: 0.30),  // yellow
        Color(red: 0.45, green: 0.85, blue: 0.85),  // teal
    ]

    init() {
        load()
        terminals.store = self
        bridge.handler = { [weak self] msg in self?.handleBridge(msg) }
        Notifier.shared.setUp(store: self)
        // Build status changes should refresh views that read the store.
        builds.objectWillChange
            .sink { [weak self] in self?.objectWillChange.send() }
            .store(in: &cancellables)
        restoreBuildWatchers()
        bridge.start()

        // Capture the login shell environment off the main thread so the first terminal opens fast.
        DispatchQueue.global(qos: .userInitiated).async { ShellEnvironment.shared.load() }

        // Persist shortly after any change.
        objectWillChange
            .debounce(for: .seconds(1), scheduler: RunLoop.main)
            .sink { [weak self] in self?.save() }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in self?.appDidBecomeActive() }
            .store(in: &cancellables)
        NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)
            .sink { [weak self] _ in self?.appActive = false }
            .store(in: &cancellables)

        gitTimer = Timer.scheduledTimer(withTimeInterval: 4, repeats: true) { [weak self] _ in
            self?.refreshGitStatus()
        }
        refreshGitStatus()
        updateDockBadge()
    }

    // MARK: - Lookup

    func project(_ id: UUID?) -> Project? { projects.first { $0.id == id } }
    func workspace(_ id: UUID?) -> Workspace? { workspaces.first { $0.id == id } }
    func session(_ id: UUID?) -> Session? { sessions.first { $0.id == id } }

    func rootWorkspace(of projectId: UUID) -> Workspace? {
        workspaces.first { $0.projectId == projectId && !$0.isWorktree }
    }

    func worktrees(of projectId: UUID) -> [Workspace] {
        workspaces.filter { $0.projectId == projectId && $0.isWorktree }
    }

    func sessions(in workspaceId: UUID) -> [Session] {
        sessions.filter { $0.workspaceId == workspaceId }.sorted { $0.createdAt < $1.createdAt }
    }

    /// Workspaces in sidebar order.
    var orderedWorkspaces: [Workspace] {
        projects.flatMap { p -> [Workspace] in
            (rootWorkspace(of: p.id).map { [$0] } ?? []) + worktrees(of: p.id)
        }
    }

    /// Sessions in sidebar order (used for ⌘1…⌘9 and next/previous).
    var orderedSessions: [Session] {
        orderedWorkspaces.flatMap { sessions(in: $0.id) }
    }

    var selectedSession: Session? { session(selectedSessionId) }
    var selectedWorkspace: Workspace? { workspace(selectedSession?.workspaceId) }
    var selectedProject: Project? { project(selectedWorkspace?.projectId) }

    func color(for projectId: UUID?) -> Color {
        guard let p = project(projectId) else { return .secondary }
        return Self.palette[p.colorIndex % Self.palette.count]
    }

    func displayName(of ws: Workspace) -> String {
        let name = project(ws.projectId)?.name ?? "?"
        if let wt = ws.worktreeName { return "\(name) › \(wt)" }
        return name
    }

    func updateWorkspace(_ id: UUID, _ change: (inout Workspace) -> Void) {
        guard let i = workspaces.firstIndex(where: { $0.id == id }) else { return }
        change(&workspaces[i])
    }

    func updateSession(_ id: UUID, _ change: (inout Session) -> Void) {
        guard let i = sessions.firstIndex(where: { $0.id == id }) else { return }
        change(&sessions[i])
    }

    // MARK: - Projects

    /// Opens (or focuses) a project directory and makes sure it has a running instance.
    @discardableResult
    func openProject(path rawPath: String, prompt: String? = nil, kind: SessionKind = .claude,
                     focus: Bool = true) -> Session? {
        guard let ws = ensureWorkspace(path: rawPath) else { return nil }
        return openIn(workspace: ws, prompt: prompt, kind: kind, focus: focus)
    }

    /// Registers a directory as a project (without starting anything) and returns its workspace.
    /// A path that is one of our worktrees maps to that worktree's workspace.
    func ensureWorkspace(path rawPath: String) -> Workspace? {
        let path = URL(fileURLWithPath: rawPath.expandingTilde).standardizedFileURL.path
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue else {
            errorMessage = "\(path.abbreviatingHome) is not a directory."
            return nil
        }
        if let ws = workspaces.first(where: { $0.path == path }) { return ws }

        let project: Project
        if let existing = projects.first(where: { $0.path == path }) {
            project = existing
        } else {
            let used = Set(projects.map(\.colorIndex))
            let color = (0..<Self.palette.count).first { !used.contains($0) } ?? projects.count
            project = Project(name: path.lastPathComponent, path: path, colorIndex: color)
            projects.append(project)
        }
        if let i = projects.firstIndex(where: { $0.id == project.id }) { projects[i].lastOpened = Date() }

        let ws: Workspace
        if let root = rootWorkspace(of: project.id) {
            ws = root
        } else {
            ws = Workspace(projectId: project.id, worktreeName: nil, path: path,
                           branch: nil)
            workspaces.append(ws)
            autoOpenDocument(for: ws)
        }
        return ws
    }

    /// Creates a new folder (git-initialised) in the first workspace root and registers it.
    func createProjectFolder(named name: String) -> Workspace? {
        let root = (settings.workspaceRoots.first ?? "~").expandingTilde
        let folder = name.trimmingCharacters(in: .whitespaces).slugified
        guard !folder.isEmpty else { return nil }
        let path = "\(root)/\(folder)"
        do {
            try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        } catch {
            errorMessage = "Couldn't create \(path.abbreviatingHome): \(error.localizedDescription)"
            return nil
        }
        Git.initRepository(path)
        return ensureWorkspace(path: path)
    }

    private func openIn(workspace ws: Workspace, prompt: String?, kind: SessionKind, focus: Bool) -> Session? {
        let existing = sessions(in: ws.id)
        if prompt == nil, kind == .claude, let s = existing.first(where: { $0.id == ws.activeSessionId }) ?? existing.first {
            if focus { select(s.id) }
            return s
        }
        return newSession(in: ws.id, kind: kind, prompt: prompt, focus: focus)
    }

    /// Opens the newest PDF beside the terminal for LaTeX / Marp projects.
    private func autoOpenDocument(for ws: Workspace) {
        guard settings.autoOpenPDFs else { return }
        let path = ws.path
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard ProjectScanner.isDocumentProject(path), let pdf = ProjectScanner.newestPDF(in: path) else { return }
            DispatchQueue.main.async { self?.openFile(pdf, in: ws.id, focus: false) }
        }
    }

    func closeProject(_ projectId: UUID) {
        for ws in workspaces where ws.projectId == projectId {
            for s in sessions(in: ws.id) { terminals.close(s.id) }
        }
        let wsIds = Set(workspaces.filter { $0.projectId == projectId }.map(\.id))
        if let sel = selectedSession, wsIds.contains(sel.workspaceId) { selectedSessionId = nil }
        sessions.removeAll { wsIds.contains($0.workspaceId) }
        workspaces.removeAll { $0.projectId == projectId }
        projects.removeAll { $0.id == projectId }
        updateDockBadge()
    }

    func revealInFinder(_ path: String) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    // MARK: - Sessions

    @discardableResult
    func newSession(in workspaceId: UUID, kind: SessionKind = .claude, prompt: String? = nil,
                    focus: Bool = true) -> Session? {
        guard let ws = workspace(workspaceId) else { return nil }
        let title: String
        if let prompt, !prompt.isEmpty { title = Transcript.titleFromPrompt(prompt) }
        else { title = kind == .claude ? "New session" : "Shell" }
        let session = Session(workspaceId: workspaceId, kind: kind, title: title,
                              status: .starting, initialPrompt: prompt)
        sessions.append(session)
        if focus {
            select(session.id)
        }
        if !ws.creating {
            // Start right away so the instance runs even if it's never looked at.
            _ = terminals.view(for: session, in: ws)
        }
        return session
    }

    func select(_ id: UUID?) {
        selectedSessionId = id
        guard let id, let s = session(id) else { return }
        updateWorkspace(s.workspaceId) { $0.activeSessionId = id }
        if s.status == .finished { setStatus(id, .idle) }
        overlay = nil
        DispatchQueue.main.async { [weak self] in self?.terminals.focus(id) }
        refreshGitStatus()
    }

    func selectRelative(_ delta: Int) {
        let list = orderedSessions
        guard !list.isEmpty else { return }
        guard let current = list.firstIndex(where: { $0.id == selectedSessionId }) else {
            select(delta > 0 ? list.first?.id : list.last?.id); return
        }
        select(list[(current + delta + list.count) % list.count].id)
    }

    func selectIndex(_ index: Int) {
        let list = orderedSessions
        if index < list.count { select(list[index].id) }
    }

    /// Jumps to the next session waiting for review (finished or needs input).
    func selectNextNeedingAttention() {
        let list = orderedSessions
        let start = (list.firstIndex { $0.id == selectedSessionId } ?? -1) + 1
        let rotated = Array(list[min(start, list.count)...]) + Array(list[..<min(start, list.count)])
        if let s = rotated.first(where: { $0.status == .finished || $0.status == .needsInput }) { select(s.id) }
    }

    func closeSession(_ id: UUID) {
        guard let s = session(id) else { return }
        let siblings = orderedSessions
        terminals.close(id)
        sessions.removeAll { $0.id == id }
        for i in todos.indices where todos[i].sessionId == id { todos[i].sessionId = nil }
        if selectedSessionId == id {
            let idx = siblings.firstIndex { $0.id == id } ?? 0
            let inWorkspace = sessions(in: s.workspaceId)
            let remaining = siblings.filter { $0.id != id }
            selectedSessionId = inWorkspace.last?.id ?? (remaining.isEmpty ? nil : remaining[min(idx, remaining.count - 1)].id)
            if let sel = selectedSessionId { select(sel) }
        }
        updateDockBadge()
    }

    func restartSession(_ id: UUID) {
        guard let s = session(id), let ws = workspace(s.workspaceId) else { return }
        setStatus(id, .starting)
        _ = terminals.restart(s, in: ws)
        objectWillChange.send()
    }

    func renameSession(_ id: UUID, to title: String) {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        updateSession(id) { $0.title = t; $0.titleLocked = true }
    }

    func setStatus(_ id: UUID, _ status: SessionStatus) {
        updateSession(id) { s in
            if s.status != status { s.status = status; s.statusSince = Date() }
        }
        updateDockBadge()
    }

    func updateDockBadge() {
        let count = sessions.filter { $0.status == .finished || $0.status == .needsInput }.count
        NSApp?.dockTile.badgeLabel = count > 0 ? "\(count)" : nil
    }

    private func appDidBecomeActive() {
        appActive = true
        if let id = selectedSessionId, session(id)?.status == .finished { setStatus(id, .idle) }
    }

    // MARK: - Terminal callbacks

    func sessionProcessStarted(_ id: UUID) {
        // Deferred: this can be called while SwiftUI is updating a view.
        DispatchQueue.main.async { [weak self] in
            self?.updateSession(id) { s in
                if s.initialPrompt != nil { s.initialPrompt = nil; s.status = .working; s.statusSince = Date() }
                if s.status == .exited { s.status = .starting; s.statusSince = Date() }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            if self?.session(id)?.status == .starting { self?.setStatus(id, .idle) }
        }
    }

    func terminalTitleChanged(_ id: UUID, title raw: String) {
        guard let s = session(id), !s.titleLocked else { return }
        var title = raw.trimmingCharacters(in: .whitespaces)
        // Claude Code prefixes the title with a status glyph (✳, braille spinners…).
        while let first = title.unicodeScalars.first,
              !CharacterSet.alphanumerics.contains(first), !"(\"'[".unicodeScalars.contains(first) {
            title.unicodeScalars.removeFirst()
        }
        title = title.trimmingCharacters(in: .whitespaces)
        let generic = ["claude", "claude code", "zsh", "bash", "fish", ""]
        if s.kind == .claude, generic.contains(title.lowercased()) { return }
        if s.kind == .shell, let ws = workspace(s.workspaceId) { title = title.isEmpty ? ws.path.lastPathComponent : title }
        if title.count > 48 { title = String(title.prefix(48)) + "…" }
        if title != s.title { updateSession(id) { $0.title = title } }
    }

    func sessionExited(_ id: UUID, code: Int32?) {
        setStatus(id, .exited)
    }

    // MARK: - Bridge (hooks + `ade` CLI)

    private func handleBridge(_ msg: BridgeMessage) {
        let sid = msg.sessionId
        switch msg.command {
        case "hook":
            guard let sid, msg.args.count >= 1 else { return }
            handleHook(sid, event: msg.args[0], payload: msg.args.count > 1 ? msg.args[1] : "{}")

        case "open":
            guard var path = msg.args.first else { return }
            // `ade open file.tex:42` opens the editor at a line.
            var line: Int?
            if !FileManager.default.fileExists(atPath: path), let colon = path.lastIndex(of: ":"),
               let n = Int(path[path.index(after: colon)...]) {
                line = n
                path = String(path[..<colon])
            }
            guard FileManager.default.fileExists(atPath: path) else {
                bridge.respond(msg.requestId, "ade: no such file: \(path)"); return
            }
            guard Self.viewableExtensions.contains((path as NSString).pathExtension.lowercased()) else {
                bridge.respond(msg.requestId, "ade: the viewer shows PDFs, images (png, jpg, gif, svg…), videos (mp4, mov, m4v) and source files (tex, md, bib, typ, txt), not \(path.lastPathComponent)"); return
            }
            let wsId = session(sid)?.workspaceId ?? selectedWorkspace?.id
            if let wsId {
                if FileKind(path: path) == .text { openSource(path, line: line, wsId: wsId) }
                else { openFile(path, in: wsId, focus: false) }
            }
            bridge.respond(msg.requestId, "Opened \(path.lastPathComponent)\(line.map { " at line \($0)" } ?? "") beside the user in ADE.")

        case "title":
            guard let sid, let title = msg.args.first, !title.isEmpty else { return }
            renameSession(sid, to: title)
            bridge.respond(msg.requestId, "Renamed session to “\(title)”.")

        case "statusline":
            guard let payload = msg.args.first else { return }
            handleStatusLine(sid, payload: payload)

        case "worktree.create":
            let name = msg.args.first ?? ""
            let prompt = msg.args.count > 1 ? msg.args[1] : ""
            let focus = msg.args.count > 2 && ["true", "1", "yes"].contains(msg.args[2].lowercased())
            guard let ws = workspace(session(sid)?.workspaceId) ?? selectedWorkspace else {
                bridge.respond(msg.requestId, "ade: no project to create a worktree in"); return
            }
            createWorktree(projectId: ws.projectId, name: name.isEmpty ? Transcript.titleFromPrompt(prompt) : name,
                           prompt: prompt.isEmpty ? nil : prompt, focus: focus) { [weak self] result in
                switch result {
                case .success(let (ws, _)):
                    self?.bridge.respond(msg.requestId, "Created worktree \(ws.path) on branch \(ws.branch ?? "?") and started an agent in it.")
                case .failure(let error):
                    self?.bridge.respond(msg.requestId, "ade: worktree creation failed: \(error.localizedDescription)")
                }
            }

        default:
            handleExtendedCommand(msg)
        }
    }

    private func handleHook(_ id: UUID, event: String, payload: String) {
        guard session(id) != nil else { return }
        let json = (try? JSONSerialization.jsonObject(with: Data(payload.utf8))) as? [String: Any] ?? [:]
        switch event {
        case "UserPromptSubmit":
            let prompt = (json["prompt"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            updateSession(id) { s in
                s.hasConversation = true
                if let prompt, !prompt.isEmpty {
                    s.lastPrompt = prompt
                    if !s.titleLocked && (s.title == "New session" || s.title == "Claude") {
                        s.title = Transcript.titleFromPrompt(prompt)
                    }
                }
            }
            setStatus(id, .working)

        case "PostToolUse":
            if session(id)?.status == .needsInput { setStatus(id, .working) }

        case "PreToolUse":
            // Show images Claude reads with its Read tool beside the conversation.
            guard settings.showImagesClaudeReads,
                  (json["tool_name"] as? String) == "Read",
                  let input = json["tool_input"] as? [String: Any],
                  let path = input["file_path"] as? String,
                  FileKind(path: path) == .image,
                  FileManager.default.fileExists(atPath: path),
                  let wsId = session(id)?.workspaceId else { return }
            filesClaudeRead.insert(path)
            openFile(path, in: wsId, focus: false)

        case "Notification":
            if let s = session(id), s.status == .working {
                setStatus(id, .needsInput)
                if !appActive {
                    Notifier.shared.notify(sessionId: id, title: "\(s.title) needs input",
                                           body: json["message"] as? String ?? "Claude is waiting for you")
                }
            }

        case "Stop":
            updateSession(id) { $0.hasConversation = true }
            let viewing = appActive && selectedSessionId == id
            setStatus(id, viewing ? .idle : .finished)
            if let transcript = json["transcript_path"] as? String {
                loadSummary(id, transcript: transcript, attempt: 0, notify: !appActive)
            } else if !appActive, let s = session(id) {
                Notifier.shared.notify(sessionId: id, title: "✓ \(s.title)", body: "Finished — ready for review")
            }

        default:
            break
        }
    }

    private func loadSummary(_ id: UUID, transcript: String, attempt: Int, notify: Bool) {
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let text = Transcript.lastAssistantText(at: transcript)
            DispatchQueue.main.async {
                guard let self else { return }
                if let text {
                    self.updateSession(id) { $0.summary = text }
                }
                if text == nil && attempt < 3 {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                        self.loadSummary(id, transcript: transcript, attempt: attempt + 1, notify: notify)
                    }
                } else if notify, let s = self.session(id) {
                    Notifier.shared.notify(sessionId: id, title: "✓ \(s.title)",
                                           body: text.map { Transcript.oneLine($0, limit: 180) } ?? "Finished — ready for review")
                }
            }
        }
    }

    // MARK: - Status line (plan usage, context, cost)

    /// Claude Code sends status-line JSON after each response; see code.claude.com/docs/en/statusline.
    private func handleStatusLine(_ id: UUID?, payload: String) {
        guard let json = (try? JSONSerialization.jsonObject(with: Data(payload.utf8))) as? [String: Any] else { return }
        func number(_ v: Any?) -> Double? { (v as? NSNumber)?.doubleValue }

        if let limits = json["rate_limits"] as? [String: Any] {
            func window(_ key: String) -> UsageWindow? {
                guard let w = limits[key] as? [String: Any], let pct = number(w["used_percentage"]),
                      let reset = number(w["resets_at"]) else { return nil }
                return UsageWindow(usedPercent: pct, resetsAt: Date(timeIntervalSince1970: reset))
            }
            let usage = PlanUsage(fiveHour: window("five_hour"), sevenDay: window("seven_day"))
            if usage.fiveHour != nil || usage.sevenDay != nil,
               usage.fiveHour != planUsage?.fiveHour || usage.sevenDay != planUsage?.sevenDay
                || Date().timeIntervalSince(planUsage?.updatedAt ?? .distantPast) > 60 {
                planUsage = usage
            }
        }
        guard let id, session(id) != nil else { return }
        let context = number((json["context_window"] as? [String: Any])?["used_percentage"])
        let cost = number((json["cost"] as? [String: Any])?["total_cost_usd"])
        if let s = session(id), (context != nil && s.contextPercent != context) || (cost != nil && s.costUSD != cost) {
            updateSession(id) { s in
                if let context { s.contextPercent = context }
                if let cost { s.costUSD = cost }
            }
        }
    }

    // MARK: - Worktrees

    /// Creates a git worktree for a project and starts a claude session inside it.
    /// The workspace appears immediately with a spinner while git runs.
    @discardableResult
    func createWorktree(projectId: UUID, name: String, prompt: String?, focus: Bool,
                        completion: ((Result<(Workspace, Session), Error>) -> Void)? = nil) -> UUID? {
        guard let root = rootWorkspace(of: projectId) else { return nil }
        var slug = name.slugified
        if slug.isEmpty { slug = "agent" }
        if slug.count > 40 { slug = String(slug.prefix(40)).trimmingCharacters(in: CharacterSet(charactersIn: "-")) }
        let taken = Set(worktrees(of: projectId).compactMap(\.worktreeName))
        var unique = slug
        var n = 2
        let worktreeDir = "\(root.path)/.claude/worktrees"
        while taken.contains(unique) || FileManager.default.fileExists(atPath: "\(worktreeDir)/\(unique)") {
            unique = "\(slug)-\(n)"; n += 1
        }

        let ws = Workspace(projectId: projectId, worktreeName: unique, path: "\(worktreeDir)/\(unique)",
                           branch: "worktree-\(unique)", creating: true)
        workspaces.append(ws)
        let session = Session(workspaceId: ws.id, kind: .claude,
                              title: prompt.map(Transcript.titleFromPrompt) ?? "New session",
                              status: .starting, initialPrompt: prompt)
        sessions.append(session)
        updateWorkspace(ws.id) { $0.activeSessionId = session.id }
        if focus { select(session.id) }

        let repo = root.path
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            do {
                let result = try Git.addWorktree(repo: repo, name: unique)
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.updateWorkspace(ws.id) { $0.path = result.path; $0.branch = result.branch; $0.creating = false }
                    guard let ws = self.workspace(ws.id), let s = self.session(session.id) else { return }
                    _ = self.terminals.view(for: s, in: ws)
                    if self.selectedSessionId == s.id { self.terminals.focus(s.id) }
                    self.autoOpenDocument(for: ws)
                    self.objectWillChange.send()
                    completion?(.success((ws, s)))
                }
            } catch {
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.sessions.removeAll { $0.id == session.id }
                    self.workspaces.removeAll { $0.id == ws.id }
                    if self.selectedSessionId == session.id {
                        self.selectedSessionId = self.sessions(in: root.id).first?.id
                    }
                    self.errorMessage = "Couldn't create worktree: \(error.localizedDescription)"
                    completion?(.failure(error))
                }
            }
        }
        return session.id
    }

    /// Removes a worktree workspace. Throws if git refuses (e.g. uncommitted changes) and `force` is false.
    func removeWorktree(_ wsId: UUID, force: Bool) throws {
        guard let ws = workspace(wsId), ws.isWorktree, let root = rootWorkspace(of: ws.projectId) else { return }
        if FileManager.default.fileExists(atPath: ws.path) {
            try Git.removeWorktree(repo: root.path, path: ws.path, force: force)
        }
        for s in sessions(in: wsId) { terminals.close(s.id) }
        if let sel = selectedSession, sel.workspaceId == wsId {
            selectedSessionId = nil
            if let first = sessions(in: root.id).first { select(first.id) }
        }
        sessions.removeAll { $0.workspaceId == wsId }
        workspaces.removeAll { $0.id == wsId }
        updateDockBadge()
    }

    // MARK: - Files

    func openFile(_ path: String, in wsId: UUID, focus: Bool = true) {
        updateWorkspace(wsId) { ws in
            if !ws.openFiles.contains(path) { ws.openFiles.append(path) }
            ws.selectedFile = path
            ws.filePaneVisible = true
        }
    }

    /// Opens a source file in ADE's editor at a line. If a PDF was showing, it stays open
    /// side by side (source left, PDF right).
    func openSource(_ file: String, line: Int?, wsId: UUID) {
        guard let ws = workspace(wsId) else { return }
        defer { if let line { editorJump = EditorJump(path: file, line: line) } }
        // Already on screen (either side): just jump; never rearrange the panes.
        if ws.selectedFile == file || ws.splitFile == file {
            updateWorkspace(wsId) { $0.filePaneVisible = true }
            return
        }
        updateWorkspace(wsId) { ws in
            if !ws.openFiles.contains(file) { ws.openFiles.append(file) }
            ws.filePaneVisible = true
            let left = ws.selectedFile, right = ws.splitFile
            if let left, FileKind(path: left) == .pdf, right == nil || FileKind(path: right!) != .pdf {
                ws.splitFile = file          // PDF stays on the left, source opens on the right
            } else if let right, FileKind(path: right) == .pdf {
                ws.selectedFile = file       // PDF stays on the right, source opens on the left
            } else {
                ws.selectedFile = file
            }
        }
    }

    func closeFile(_ path: String, in wsId: UUID) {
        if !workspaces.contains(where: { $0.id != wsId && $0.openFiles.contains(path) }) {
            editors.close(path)
            dirtyFiles.remove(path)
        }
        updateWorkspace(wsId) { ws in
            if ws.splitFile == path { ws.splitFile = nil }
            let idx = ws.openFiles.firstIndex(of: path) ?? 0
            ws.openFiles.removeAll { $0 == path }
            if ws.selectedFile == path {
                ws.selectedFile = ws.openFiles.isEmpty ? nil : ws.openFiles[min(idx, ws.openFiles.count - 1)]
            }
        }
    }

    func toggleFilePane() {
        guard let ws = selectedWorkspace else { return }
        if ws.openFiles.isEmpty { overlay = .filePicker; return }
        updateWorkspace(ws.id) { $0.filePaneVisible.toggle() }
    }

    // MARK: - Git status

    /// Serial queue so git probes never pile up or race on the branch cache.
    static let gitQueue = DispatchQueue(label: "ade.git", qos: .utility)

    func refreshGitStatus() {
        guard let ws = selectedWorkspace, !ws.creating else { return }
        let rootPath = ws.isWorktree ? rootWorkspace(of: ws.projectId)?.path : nil
        let path = ws.path
        Self.gitQueue.async { [weak self] in
            let base = rootPath.flatMap { Git.currentBranchCached($0) }
            let status = Git.status(path, baseBranch: base)
            DispatchQueue.main.async {
                if self?.gitStatus[ws.id] != status { self?.gitStatus[ws.id] = status }
            }
        }
    }

    // MARK: - Persistence

    private func load() {
        guard let data = try? Data(contentsOf: ADEPaths.stateFile),
              let state = try? JSONDecoder().decode(PersistedState.self, from: data) else { return }
        projects = state.projects
        workspaces = state.workspaces.filter { !$0.creating || FileManager.default.fileExists(atPath: $0.path) }
        for i in workspaces.indices { workspaces[i].creating = false }
        let wsIds = Set(workspaces.map(\.id))
        sessions = state.sessions.filter { wsIds.contains($0.workspaceId) }
        for i in sessions.indices {
            // Processes don't survive a quit; they're resumed lazily when the session is opened.
            switch sessions[i].status {
            case .finished: break
            default: sessions[i].status = .idle
            }
            sessions[i].initialPrompt = sessions[i].hasConversation ? nil : sessions[i].initialPrompt
        }
        threads = state.threads
        todoGroups = state.todoGroups.isEmpty ? PersistedState.defaultGroups : state.todoGroups
        todos = state.todos
        settings = state.settings
        selectedSessionId = sessions.contains { $0.id == state.selectedSessionId } ? state.selectedSessionId : nil
        sidebarVisible = state.sidebarVisible
        planUsage = state.planUsage
        builds.configs = state.buildConfigs ?? [:]
    }

    func save() {
        let state = PersistedState(projects: projects, workspaces: workspaces, sessions: sessions,
                                   threads: threads, todoGroups: todoGroups, todos: todos,
                                   settings: settings, selectedSessionId: selectedSessionId,
                                   sidebarVisible: sidebarVisible, planUsage: planUsage,
                                   buildConfigs: builds.configs.isEmpty ? nil : builds.configs)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .deferredToDate
        guard let data = try? encoder.encode(state) else { return }
        try? data.write(to: ADEPaths.stateFile, options: .atomic)
    }
}

extension Git {
    private static var branchCache: [String: (String, Date)] = [:]
    /// Branch lookup cached for a few seconds (used for the "unmerged" count).
    static func currentBranchCached(_ path: String) -> String? {
        if let (b, d) = branchCache[path], Date().timeIntervalSince(d) < 10 { return b }
        guard let b = currentBranch(path) else { return nil }
        branchCache[path] = (b, Date())
        return b
    }
}
