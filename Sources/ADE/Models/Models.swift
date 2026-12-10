import Foundation
import CoreGraphics

// MARK: - Projects & workspaces

/// A directory the user opened in ADE. Every project has one "root" workspace
/// (the directory itself) and zero or more git worktree workspaces.
struct Project: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var path: String
    var colorIndex: Int
    var lastOpened = Date()
}

/// A place where agents run: either the project's root directory or a git worktree.
struct Workspace: Codable, Identifiable, Hashable {
    var id = UUID()
    var projectId: UUID
    /// nil for the project root, the worktree name otherwise.
    var worktreeName: String?
    var path: String
    var branch: String?
    /// Files open in the viewer pane (absolute paths).
    var openFiles: [String] = []
    var selectedFile: String?
    /// A second file shown side by side with the selected one (e.g. the PDF next to its .tex).
    var splitFile: String?
    var filePaneVisible = true
    /// The session shown in the main pane for this workspace.
    var activeSessionId: UUID?
    /// True while `git worktree add` is running (not persisted meaningfully).
    var creating = false

    var isWorktree: Bool { worktreeName != nil }
}

// MARK: - Sessions

enum SessionKind: String, Codable { case claude, shell }

enum SessionStatus: String, Codable {
    case starting      // process / worktree spinning up
    case idle          // waiting for the user
    case working       // claude is processing a prompt
    case finished      // claude finished while the user was elsewhere — needs review
    case needsInput    // claude is waiting for a permission / answer
    case exited        // the process ended

    var label: String {
        switch self {
        case .starting: return "Starting"
        case .idle: return "Idle"
        case .working: return "Working"
        case .finished: return "Finished"
        case .needsInput: return "Needs input"
        case .exited: return "Exited"
        }
    }

    var isBusy: Bool { self == .working || self == .starting }
}

/// One terminal instance (a Claude Code CLI or a plain shell).
struct Session: Codable, Identifiable, Hashable {
    var id = UUID()
    var workspaceId: UUID
    var kind: SessionKind = .claude
    var title: String
    /// When true the title isn't overwritten by the terminal title / first prompt.
    var titleLocked = false
    /// The Claude Code session UUID (`--session-id` / `--resume`).
    var claudeSessionId = UUID().uuidString.lowercased()
    /// Whether the claude conversation has at least one prompt (so `--resume` works).
    var hasConversation = false
    var status: SessionStatus = .starting
    var statusSince = Date()
    var lastPrompt: String?
    var summary: String?
    var createdAt = Date()
    /// A prompt to hand to claude when the process starts.
    var initialPrompt: String?
    /// Context window used, 0–100 (from Claude Code's status-line data).
    var contextPercent: Double?
    /// API-equivalent cost of this session in USD (from Claude Code's status-line data).
    var costUSD: Double?
}

// MARK: - Plan usage

/// One rate-limit window of a Claude plan (Pro / Max / …), as Claude Code reports it.
struct UsageWindow: Codable, Hashable {
    var usedPercent: Double
    var resetsAt: Date
}

/// Latest plan usage seen in any ADE session. Usage is account-wide, so the newest reading wins.
struct PlanUsage: Codable, Hashable {
    var fiveHour: UsageWindow?
    var sevenDay: UsageWindow?
    var updatedAt = Date()

    /// Drops windows whose reset time has passed (their percentage no longer applies).
    var current: PlanUsage {
        var u = self
        if let w = u.fiveHour, w.resetsAt < Date() { u.fiveHour = nil }
        if let w = u.sevenDay, w.resetsAt < Date() { u.sevenDay = nil }
        return u
    }
}

// MARK: - PDF comment threads

enum ThreadAuthor: String, Codable { case user, claude }

struct ThreadMessage: Codable, Identifiable, Hashable {
    var id = UUID()
    var author: ThreadAuthor
    var text: String
    var date = Date()
}

/// A comment thread anchored on a text selection inside a PDF.
struct PDFThread: Codable, Identifiable, Hashable {
    /// Short hex id that's easy for claude to echo back (`ade pdf.reply <id> ...`).
    var id: String = String(UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "").prefix(8))
    var filePath: String
    var pageIndex: Int
    var rects: [CGRect]
    var quote: String
    var messages: [ThreadMessage] = []
    var resolved = false
    var sessionId: UUID?
    var sourceLocation: String?
    var awaitingReply = false
    var createdAt = Date()
}

// MARK: - To-dos

struct TodoGroup: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var emoji: String
    var collapsed = false

    static let todayId = UUID(uuidString: "00000000-0000-0000-0000-00000000000A")!
    static let eveningId = UUID(uuidString: "00000000-0000-0000-0000-00000000000B")!
}

struct TodoItem: Codable, Identifiable, Hashable {
    var id = UUID()
    var text: String
    var groupId: UUID
    var done = false
    var doneAt: Date?
    var createdAt = Date()
    /// Set when an agent was started for this to-do.
    var sessionId: UUID?
    /// Due day (date-only, synced with Apple Reminders).
    var dueDate: Date?
    /// The linked Apple Reminders item, and when it was last synced.
    var reminderId: String?
    var syncedAt: Date?

    /// "Today", "Tomorrow", "Mon", "Dec 12"; overdue items say how late.
    var dueLabel: String? {
        guard let due = dueDate else { return nil }
        let cal = Calendar.current
        if cal.isDateInToday(due) { return "Today" }
        if cal.isDateInTomorrow(due) { return "Tomorrow" }
        if cal.isDateInYesterday(due) { return "Yesterday" }
        let days = cal.dateComponents([.day], from: cal.startOfDay(for: Date()), to: cal.startOfDay(for: due)).day ?? 0
        if days < 0 { return due.formatted(.dateTime.month(.abbreviated).day()) }
        if days < 7 { return due.formatted(.dateTime.weekday(.abbreviated)) }
        return due.formatted(.dateTime.month(.abbreviated).day())
    }

    var isOverdue: Bool {
        guard let due = dueDate, !done else { return false }
        return Calendar.current.startOfDay(for: due) < Calendar.current.startOfDay(for: Date())
    }

    var isDueTodayOrEarlier: Bool {
        guard let due = dueDate, !done else { return false }
        return Calendar.current.startOfDay(for: due) <= Calendar.current.startOfDay(for: Date())
    }
}

// MARK: - Settings

struct Settings: Codable, Hashable {
    /// Directories scanned when searching for projects.
    var workspaceRoots: [String] = Settings.defaultRoots
    /// Extra arguments for every `claude` launch, e.g. `--permission-mode acceptEdits`.
    var claudeExtraArgs: String = ""
    var terminalFontSize: Double = 13
    /// 0.6 ... 1.0 — how opaque the window tint is.
    var windowOpacity: Double = 0.90
    /// Open the newest PDF automatically for LaTeX / Marp projects.
    var autoOpenPDFs = true
    /// Show images Claude reads (its Read tool) in the viewer pane.
    var showImagesClaudeReads = true
    /// Two-way sync of to-dos with an Apple Reminders list.
    var syncReminders = false
    var remindersListId: String?
    /// Font size of ADE's source editor (zoom).
    var editorFontSize: Double = 12.5

    static var defaultRoots: [String] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let candidates = ["Documents/GitHub", "Developer", "Projects", "Code", "src", "workbench", "Documents"]
            .map { "\(home)/\($0)" }
            .filter { FileManager.default.fileExists(atPath: $0) }
        return candidates.isEmpty ? [home] : candidates
    }
}

extension Settings {
    /// Tolerant decoding: synthesized Codable ignores default values, so a settings field added
    /// in a newer version would otherwise make an older state.json fail to load entirely.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        workspaceRoots = try c.decodeIfPresent([String].self, forKey: .workspaceRoots) ?? workspaceRoots
        claudeExtraArgs = try c.decodeIfPresent(String.self, forKey: .claudeExtraArgs) ?? claudeExtraArgs
        terminalFontSize = try c.decodeIfPresent(Double.self, forKey: .terminalFontSize) ?? terminalFontSize
        windowOpacity = try c.decodeIfPresent(Double.self, forKey: .windowOpacity) ?? windowOpacity
        autoOpenPDFs = try c.decodeIfPresent(Bool.self, forKey: .autoOpenPDFs) ?? autoOpenPDFs
        showImagesClaudeReads = try c.decodeIfPresent(Bool.self, forKey: .showImagesClaudeReads) ?? showImagesClaudeReads
        syncReminders = try c.decodeIfPresent(Bool.self, forKey: .syncReminders) ?? syncReminders
        remindersListId = try c.decodeIfPresent(String.self, forKey: .remindersListId)
        editorFontSize = try c.decodeIfPresent(Double.self, forKey: .editorFontSize) ?? editorFontSize
    }
}

// MARK: - Persisted state

struct PersistedState: Codable {
    var projects: [Project] = []
    var workspaces: [Workspace] = []
    var sessions: [Session] = []
    var threads: [PDFThread] = []
    var todoGroups: [TodoGroup] = PersistedState.defaultGroups
    var todos: [TodoItem] = []
    var settings = Settings()
    var selectedSessionId: UUID?
    var sidebarVisible = true
    var planUsage: PlanUsage?
    var buildConfigs: [String: BuildConfig]?

    static let defaultGroups: [TodoGroup] = [
        TodoGroup(id: TodoGroup.todayId, name: "Today", emoji: "⭐️"),
        TodoGroup(id: TodoGroup.eveningId, name: "This evening", emoji: "🌙"),
    ]
}

// MARK: - Helpers

/// What the viewer pane does with a file.
enum FileKind: Equatable {
    case pdf, image, video, text, other

    static let pdfExtensions: Set<String> = ["pdf"]
    static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "gif", "tiff", "tif", "heic", "webp", "bmp", "svg"]
    static let videoExtensions: Set<String> = ["mp4", "mov", "m4v"]
    /// Source files ADE's editor opens (LaTeX, Markdown/Marp, Typst, plain text).
    static let textExtensions: Set<String> = ["tex", "bib", "sty", "cls", "bst", "ltx", "md", "markdown", "typ", "txt"]

    init(path: String) {
        let ext = (path as NSString).pathExtension.lowercased()
        if Self.pdfExtensions.contains(ext) { self = .pdf }
        else if Self.imageExtensions.contains(ext) { self = .image }
        else if Self.videoExtensions.contains(ext) { self = .video }
        else if Self.textExtensions.contains(ext) { self = .text }
        else { self = .other }
    }

    var symbol: String {
        switch self {
        case .pdf: return "doc.richtext"
        case .image: return "photo"
        case .video: return "play.rectangle"
        case .text: return "chevron.left.forwardslash.chevron.right"
        case .other: return "doc"
        }
    }
}

extension String {
    /// `~/foo/bar` style path for display.
    var abbreviatingHome: String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if hasPrefix(home) { return "~" + dropFirst(home.count) }
        return self
    }

    var expandingTilde: String { (self as NSString).expandingTildeInPath }

    var lastPathComponent: String { (self as NSString).lastPathComponent }

    /// "Fix the quit dialog!" -> "fix-the-quit-dialog"
    var slugified: String {
        let lowered = lowercased()
        var out = ""
        var lastDash = false
        for ch in lowered {
            if ch.isLetter || ch.isNumber {
                out.append(ch); lastDash = false
            } else if !lastDash && !out.isEmpty {
                out.append("-"); lastDash = true
            }
        }
        while out.hasSuffix("-") { out.removeLast() }
        return out
    }
}

extension Date {
    /// "now", "12s", "4m", "2h", "3d"
    var shortElapsed: String {
        let s = Int(Date().timeIntervalSince(self))
        if s < 5 { return "now" }
        if s < 60 { return "\(s)s" }
        if s < 3600 { return "\(s / 60)m" }
        if s < 86400 { return "\(s / 3600)h" }
        if s < 86400 * 30 { return "\(s / 86400)d" }
        return "\(s / (86400 * 30))mo"
    }

    var shortAgo: String {
        let e = shortElapsed
        return e == "now" ? "just now" : "\(e) ago"
    }
}
