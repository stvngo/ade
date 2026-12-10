import Foundation

struct GitStatus: Equatable {
    var branch: String
    var ahead = 0
    var behind = 0
    var changes = 0
    /// Commits on this branch not yet in the project's main branch (worktrees only).
    var unmerged = 0
}

enum GitError: LocalizedError {
    case notARepository(String)
    case failed(String)
    var errorDescription: String? {
        switch self {
        case .notARepository(let p): return "\(p.abbreviatingHome) is not a git repository."
        case .failed(let m): return m.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }
}

enum Git {
    static var gitPath: String { ShellEnvironment.shared.which("git") ?? "/usr/bin/git" }

    @discardableResult
    static func run(_ args: [String], in dir: String) -> (ok: Bool, output: String) {
        let (code, out) = ShellEnvironment.runCapturing(gitPath, args, cwd: dir)
        return (code == 0, out.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    static func isRepository(_ path: String) -> Bool {
        run(["rev-parse", "--is-inside-work-tree"], in: path).output == "true"
    }

    static func topLevel(_ path: String) -> String? {
        let r = run(["rev-parse", "--show-toplevel"], in: path)
        return r.ok ? r.output : nil
    }

    static func currentBranch(_ path: String) -> String? {
        let r = run(["rev-parse", "--abbrev-ref", "HEAD"], in: path)
        return r.ok ? r.output : nil
    }

    static func status(_ path: String, baseBranch: String? = nil) -> GitStatus? {
        let r = run(["status", "--porcelain=v2", "--branch"], in: path)
        guard r.ok else { return nil }
        var status = GitStatus(branch: "HEAD")
        for line in r.output.split(separator: "\n") {
            if line.hasPrefix("# branch.head ") {
                status.branch = String(line.dropFirst("# branch.head ".count))
            } else if line.hasPrefix("# branch.ab ") {
                let parts = line.split(separator: " ")
                if parts.count >= 4 {
                    status.ahead = Int(parts[2].dropFirst()) ?? 0
                    status.behind = Int(parts[3].dropFirst()) ?? 0
                }
            } else if !line.hasPrefix("#") {
                status.changes += 1
            }
        }
        if let base = baseBranch, base != status.branch {
            let c = run(["rev-list", "--count", "\(base)..HEAD"], in: path)
            status.unmerged = Int(c.output) ?? 0
        }
        return status
    }

    /// Creates `<repo>/.claude/worktrees/<name>` on a new branch `worktree-<name>`.
    static func addWorktree(repo: String, name: String) throws -> (path: String, branch: String) {
        guard let top = topLevel(repo) else { throw GitError.notARepository(repo) }
        let dir = "\(top)/.claude/worktrees"
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let path = "\(dir)/\(name)"
        let branch = "worktree-\(name)"
        excludeLocally(".claude/worktrees/", in: top)

        // A repo with no commits can't have worktrees — make an initial one.
        if !run(["rev-parse", "--verify", "HEAD"], in: top).ok {
            throw GitError.failed("The repository has no commits yet. Make an initial commit first.")
        }
        var r = run(["worktree", "add", "-b", branch, path], in: top)
        if !r.ok, r.output.contains("already exists") {
            // Branch exists from an earlier worktree: reuse it.
            r = run(["worktree", "add", path, branch], in: top)
        }
        guard r.ok else { throw GitError.failed(r.output) }
        return (path, branch)
    }

    static func removeWorktree(repo: String, path: String, force: Bool) throws {
        var args = ["worktree", "remove"]
        if force { args.append("--force") }
        args.append(path)
        let r = run(args, in: repo)
        guard r.ok else { throw GitError.failed(r.output) }
    }

    /// Keeps a path pattern out of `git status` via .git/info/exclude, without touching tracked files.
    static func excludeLocally(_ pattern: String, in path: String) {
        guard let top = topLevel(path) else { return }
        let gitDir = run(["rev-parse", "--git-common-dir"], in: top).output
        guard !gitDir.isEmpty else { return }
        let base = gitDir.hasPrefix("/") ? gitDir : "\(top)/\(gitDir)"
        let exclude = "\(base)/info/exclude"
        let existing = (try? String(contentsOfFile: exclude, encoding: .utf8)) ?? ""
        guard !existing.split(separator: "\n").contains(Substring(pattern)) else { return }
        try? FileManager.default.createDirectory(atPath: "\(base)/info", withIntermediateDirectories: true)
        let text = existing + (existing.hasSuffix("\n") || existing.isEmpty ? "" : "\n") + pattern + "\n"
        try? text.write(toFile: exclude, atomically: true, encoding: .utf8)
    }

    static func initRepository(_ path: String) {
        run(["init", "-q"], in: path)
    }
}
