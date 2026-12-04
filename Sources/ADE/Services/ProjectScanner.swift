import Foundation

/// Reads Claude Code transcripts (JSONL) to build the session summaries shown in the sidebar.
enum Transcript {
    /// The last assistant text message, or nil.
    static func lastAssistantText(at path: String) -> String? {
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        let window: UInt64 = 512 * 1024
        try? handle.seek(toOffset: size > window ? size - window : 0)
        guard let data = try? handle.readToEnd() else { return nil }
        let lines = data.split(separator: UInt8(ascii: "\n"))
        for line in lines.reversed() {
            guard let obj = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                  obj["type"] as? String == "assistant",
                  let message = obj["message"] as? [String: Any],
                  let content = message["content"] as? [[String: Any]] else { continue }
            let text = content.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }
                .joined(separator: "\n")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { return text }
        }
        return nil
    }

    /// First meaningful line, stripped of markdown, for a one-line summary.
    static func oneLine(_ text: String, limit: Int = 140) -> String {
        let line = text.split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty } ?? ""
        var cleaned = line.replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "`", with: "")
        while let first = cleaned.first, "#-*> ".contains(first) { cleaned.removeFirst() }
        return cleaned.count > limit ? String(cleaned.prefix(limit)) + "…" : cleaned
    }

    /// "Fix the quit confirmation when pressing cmd q" -> "Fix the quit confirmation…"
    static func titleFromPrompt(_ prompt: String) -> String {
        let words = prompt.split(whereSeparator: { $0.isWhitespace }).prefix(6)
        var title = words.joined(separator: " ")
        if title.count > 42 { title = String(title.prefix(42)) + "…" }
        return title.isEmpty ? "Claude" : title.prefix(1).uppercased() + title.dropFirst()
    }
}

/// A directory candidate for the project search panel / to-do agent picker.
struct DirectoryCandidate: Identifiable, Hashable {
    var path: String
    var name: String
    var parentLabel: String
    var modified: Date
    var isGit: Bool
    var id: String { path }
}

enum ProjectScanner {
    private static let skip: Set<String> = ["node_modules", "Library", "Applications", "Pictures", "Music",
                                            "Movies", "build", "dist", "target", "venv", ".venv", "__pycache__"]

    /// Directories up to `depth` levels inside the given roots, most recently modified first.
    static func scan(roots: [String], depth: Int = 2) -> [DirectoryCandidate] {
        let fm = FileManager.default
        var results: [DirectoryCandidate] = []
        var seen = Set<String>()

        func visit(_ dir: String, level: Int) {
            guard level <= depth,
                  let children = try? fm.contentsOfDirectory(atPath: dir) else { return }
            for child in children where !child.hasPrefix(".") && !skip.contains(child) {
                let path = "\(dir)/\(child)"
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue,
                      !child.hasSuffix(".app"), !child.hasSuffix(".xcodeproj"), seen.insert(path).inserted else { continue }
                let attrs = try? fm.attributesOfItem(atPath: path)
                let isGit = fm.fileExists(atPath: "\(path)/.git")
                results.append(DirectoryCandidate(path: path, name: child,
                                                  parentLabel: dir.lastPathComponent,
                                                  modified: attrs?[.modificationDate] as? Date ?? .distantPast,
                                                  isGit: isGit))
                // Don't descend into repositories — their subfolders are rarely projects.
                if !isGit { visit(path, level: level + 1) }
            }
        }
        for root in roots { visit(root.expandingTilde, level: 1) }
        return results.sorted { $0.modified > $1.modified }
    }

    /// Fuzzy-ish match: every query character appears in order; contiguous matches rank higher.
    static func score(_ candidate: String, query: String) -> Int? {
        let q = query.lowercased().filter { !$0.isWhitespace }
        if q.isEmpty { return 0 }
        let c = candidate.lowercased()
        if c == q { return 1000 }
        if c.hasPrefix(q) { return 800 - c.count }
        if c.contains(q) { return 600 - c.count }
        var idx = c.startIndex
        for ch in q {
            guard let found = c[idx...].firstIndex(of: ch) else { return nil }
            idx = c.index(after: found)
        }
        return 200 - c.count
    }

    /// Is this a LaTeX / Marp / Typst project (one that compiles to a PDF)?
    static func isDocumentProject(_ root: String) -> Bool {
        var found = false
        walk(root, maxDepth: 3) { path in
            let ext = (path as NSString).pathExtension.lowercased()
            if ext == "tex" || ext == "typ" { found = true; return false }
            if ext == "md", let head = try? String(contentsOfFile: path, encoding: .utf8).prefix(400),
               head.contains("marp: true") { found = true; return false }
            return true
        }
        return found
    }

    /// The most recently modified PDF in the project, if any.
    static func newestPDF(in root: String) -> String? {
        newestFile(in: root, extensions: ["pdf"])
    }

    static func viewableFiles(in root: String, limit: Int = 300) -> [String] {
        var files: [(String, Date)] = []
        walk(root, maxDepth: 5) { path in
            let ext = (path as NSString).pathExtension.lowercased()
            if ["pdf", "png", "jpg", "jpeg", "gif", "tiff", "heic", "webp", "svg"].contains(ext) {
                let date = (try? FileManager.default.attributesOfItem(atPath: path)[.modificationDate] as? Date) ?? .distantPast
                files.append((path, date))
            }
            return files.count < limit
        }
        return files.sorted { $0.1 > $1.1 }.map(\.0)
    }

    private static func newestFile(in root: String, extensions: Set<String>) -> String? {
        var best: (String, Date)?
        walk(root, maxDepth: 5) { path in
            guard extensions.contains((path as NSString).pathExtension.lowercased()) else { return true }
            let date = (try? FileManager.default.attributesOfItem(atPath: path)[.modificationDate] as? Date) ?? .distantPast
            if best == nil || date > best!.1 { best = (path, date) }
            return true
        }
        return best?.0
    }

    /// Walks files (not directories) breadth-first; `visit` returns false to stop.
    private static func walk(_ root: String, maxDepth: Int, visit: (String) -> Bool) {
        let fm = FileManager.default
        var queue: [(String, Int)] = [(root, 0)]
        var visited = 0
        while !queue.isEmpty {
            let (dir, depth) = queue.removeFirst()
            guard let children = try? fm.contentsOfDirectory(atPath: dir) else { continue }
            for child in children.sorted() where !child.hasPrefix(".") && !skip.contains(child) {
                let path = "\(dir)/\(child)"
                visited += 1
                if visited > 20_000 { return }
                var isDir: ObjCBool = false
                fm.fileExists(atPath: path, isDirectory: &isDir)
                if isDir.boolValue {
                    if depth < maxDepth { queue.append((path, depth + 1)) }
                } else if !visit(path) {
                    return
                }
            }
        }
    }
}
