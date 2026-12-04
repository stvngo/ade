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

    static var defaultRoots: [String] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let candidates = ["Documents/GitHub", "Developer", "Projects", "Code", "src", "workbench", "Documents"]
            .map { "\(home)/\($0)" }
            .filter { FileManager.default.fileExists(atPath: $0) }
        return candidates.isEmpty ? [home] : candidates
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

    static let defaultGroups: [TodoGroup] = [
        TodoGroup(id: TodoGroup.todayId, name: "Today", emoji: "⭐️"),
        TodoGroup(id: TodoGroup.eveningId, name: "This evening", emoji: "🌙"),
    ]
}

// MARK: - Helpers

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
