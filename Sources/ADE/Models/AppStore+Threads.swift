import Foundation
import CoreGraphics

/// PDF comment threads: the user highlights text in a PDF, writes a comment, and the
/// comment is sent straight into a Claude session, which replies with `ade pdf.reply`.
extension AppStore {
    static var viewableExtensions: Set<String> {
        FileKind.pdfExtensions.union(FileKind.imageExtensions).union(FileKind.videoExtensions).union(FileKind.textExtensions)
    }

    func threads(for path: String) -> [PDFThread] {
        threads.filter { $0.filePath == path }.sorted { a, b in
            a.pageIndex != b.pageIndex ? a.pageIndex < b.pageIndex
                : (a.rects.first?.maxY ?? 0) > (b.rects.first?.maxY ?? 0)  // PDF y grows upward
        }
    }

    func thread(_ id: String) -> PDFThread? { threads.first { $0.id == id } }

    func updateThread(_ id: String, _ change: (inout PDFThread) -> Void) {
        guard let i = threads.firstIndex(where: { $0.id == id }) else { return }
        change(&threads[i])
    }

    /// The claude session that receives comments for a workspace: the one on screen if it's
    /// in that workspace, else the workspace's active one, else a new session.
    func targetSession(for wsId: UUID) -> Session? {
        let candidates = sessions(in: wsId).filter { $0.kind == .claude }
        if let sel = selectedSession, sel.workspaceId == wsId, sel.kind == .claude { return sel }
        if let active = candidates.first(where: { $0.id == workspace(wsId)?.activeSessionId }) { return active }
        if let any = candidates.last { return any }
        return newSession(in: wsId, kind: .claude, prompt: nil, focus: false)
    }

    /// Types a message into a claude session (launching / restarting it if needed).
    func sendToClaude(_ sessionId: UUID, _ text: String) {
        guard let s = session(sessionId), let ws = workspace(s.workspaceId) else { return }
        if s.status == .exited || terminals.existingView(sessionId) == nil {
            _ = terminals.restart(s, in: ws)
        }
        terminals.submit(text, to: sessionId)
    }

    @discardableResult
    func addPDFThread(path: String, wsId: UUID, pageIndex: Int, rects: [CGRect], quote: String,
                      comment: String, synctexPoint: CGPoint?, pageHeight: CGFloat) -> PDFThread? {
        guard let target = targetSession(for: wsId) else { return nil }
        var thread = PDFThread(filePath: path, pageIndex: pageIndex, rects: rects,
                               quote: quote.trimmingCharacters(in: .whitespacesAndNewlines))
        thread.messages = [ThreadMessage(author: .user, text: comment)]
        thread.sessionId = target.id
        thread.awaitingReply = true
        threads.append(thread)

        let threadId = thread.id
        let root = workspace(wsId)?.path ?? ""
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            // Map the PDF location back to a source line when SyncTeX data is available.
            let source = synctexPoint.flatMap {
                SyncTeX.sourceLocation(pdf: path, pageIndex: pageIndex, point: $0, pageHeight: pageHeight, root: root)
            } ?? SourceSearch.locate(quote: quote, root: root)
            DispatchQueue.main.async {
                guard let self, let t = self.thread(threadId) else { return }
                if let source { self.updateThread(threadId) { $0.sourceLocation = source } }
                self.sendToClaude(target.id, self.threadPrompt(t, source: source, root: root, comment: comment, followUp: false))
            }
        }
        return thread
    }

    func replyToThread(_ id: String, text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let t = thread(id) else { return }
        updateThread(id) { $0.messages.append(ThreadMessage(author: .user, text: text)); $0.awaitingReply = true; $0.resolved = false }
        let wsId = workspaces.first { t.filePath.hasPrefix($0.path + "/") }?.id ?? selectedWorkspace?.id
        guard let sid = t.sessionId.flatMap({ session($0)?.id }) ?? wsId.flatMap({ targetSession(for: $0)?.id }) else { return }
        let root = workspace(session(sid)?.workspaceId)?.path ?? ""
        sendToClaude(sid, threadPrompt(t, source: t.sourceLocation, root: root, comment: text, followUp: true))
    }

    func claudeRepliedToThread(_ id: String, text: String) -> Bool {
        guard thread(id) != nil else { return false }
        updateThread(id) { $0.messages.append(ThreadMessage(author: .claude, text: text)); $0.awaitingReply = false }
        return true
    }

    func setThreadResolved(_ id: String, _ resolved: Bool) {
        updateThread(id) { $0.resolved = resolved; if resolved { $0.awaitingReply = false } }
    }

    func deleteThread(_ id: String) { threads.removeAll { $0.id == id } }

    func clearResolvedThreads(path: String) { threads.removeAll { $0.filePath == path && $0.resolved } }

    func reanchorThread(_ id: String, pageIndex: Int, rects: [CGRect]) {
        guard let t = thread(id), t.pageIndex != pageIndex || t.rects != rects else { return }
        updateThread(id) { $0.pageIndex = pageIndex; $0.rects = rects }
    }

    private func threadPrompt(_ t: PDFThread, source: String?, root: String, comment: String, followUp: Bool) -> String {
        let rel = t.filePath.hasPrefix(root + "/") ? String(t.filePath.dropFirst(root.count + 1)) : t.filePath.abbreviatingHome
        var quote = t.quote.replacingOccurrences(of: "\n", with: " ")
        if quote.count > 500 { quote = String(quote.prefix(500)) + "…" }
        let location = (source.map { "at \($0) " } ?? "") + "(page \(t.pageIndex + 1))"
        let quoted = comment.split(separator: "\n", omittingEmptySubsequences: false).map { "> \($0)" }.joined(separator: "\n")
        if followUp {
            return """
            The user replied in PDF comment thread \(t.id) on \(rel) \(location), on the text "\(quote)":
            \(quoted)

            Handle it, then reply with: ade pdf.reply \(t.id) "<short summary>"
            """
        }
        return """
        The user commented on \(rel) in ADE's PDF viewer.

        Thread \(t.id) \(location), on the text:
        "\(quote)"

        The user wrote:
        \(quoted)

        Make the change in the source that produces this PDF, rebuild it if there is a build step, then reply with: ade pdf.reply \(t.id) "<short summary>"
        """
    }
}

/// Maps PDF coordinates to TeX source lines with the `synctex` CLI (ships with TeX Live).
enum SyncTeX {
    static func sourceLocation(pdf: String, pageIndex: Int, point: CGPoint, pageHeight: CGFloat, root: String) -> String? {
        let base = (pdf as NSString).deletingPathExtension
        let fm = FileManager.default
        guard fm.fileExists(atPath: base + ".synctex.gz") || fm.fileExists(atPath: base + ".synctex"),
              let tool = ShellEnvironment.shared.which("synctex") else { return nil }
        // synctex measures y from the top of the page.
        let arg = "\(pageIndex + 1):\(Int(point.x)):\(Int(pageHeight - point.y)):\(pdf)"
        let (code, out) = ShellEnvironment.runCapturing(tool, ["edit", "-o", arg], cwd: (pdf as NSString).deletingLastPathComponent)
        guard code == 0 else { return nil }
        var input: String?
        var line: String?
        for l in out.split(separator: "\n") {
            if l.hasPrefix("Input:"), input == nil { input = String(l.dropFirst(6)) }
            if l.hasPrefix("Line:"), line == nil { line = String(l.dropFirst(5)) }
        }
        guard var file = input, let line else { return nil }
        file = URL(fileURLWithPath: file).standardizedFileURL.path
        if file.hasPrefix(root + "/") { file = String(file.dropFirst(root.count + 1)) }
        return "\(file):\(line)"
    }
}

/// Fallback when SyncTeX isn't available: find the quoted PDF text in the project's
/// LaTeX / Markdown (Marp) / Typst sources and return `file:line`.
enum SourceSearch {
    private static let extensions: Set<String> = ["tex", "md", "markdown", "typ", "rmd", "qmd"]

    static func locate(quote: String, root: String) -> String? {
        guard !root.isEmpty else { return nil }
        let words = normalize(quote).split(separator: " ").map(String.init)
        guard words.count >= 2 else { return nil }
        // Try progressively shorter windows from the start, middle and end of the quote,
        // since LaTeX macros (\textbf{…}) can interrupt the text in the source.
        var needles: [String] = []
        for size in [8, 5, 3] where words.count >= size {
            needles.append(words[0..<size].joined(separator: " "))
            let mid = (words.count - size) / 2
            needles.append(words[mid..<(mid + size)].joined(separator: " "))
            needles.append(words[(words.count - size)...].joined(separator: " "))
        }
        if words.count < 3 { needles.append(words.joined(separator: " ")) }

        let files = sourceFiles(root)
        let indexed = files.compactMap { file -> (String, String, [(Int, Int)])? in
            guard let text = try? String(contentsOfFile: file, encoding: .utf8) else { return nil }
            var normalized = ""
            var lineStarts: [(Int, Int)] = []  // (offset in normalized, line number)
            for (i, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
                lineStarts.append((normalized.count, i + 1))
                normalized += normalize(stripComment(String(line))) + " "
            }
            return (file, normalized, lineStarts)
        }
        for needle in needles where needle.count >= 8 {
            for (file, text, lines) in indexed {
                guard let range = text.range(of: needle) else { continue }
                let offset = text.distance(from: text.startIndex, to: range.lowerBound)
                let line = lines.last { $0.0 <= offset }?.1 ?? 1
                let rel = file.hasPrefix(root + "/") ? String(file.dropFirst(root.count + 1)) : file
                return "\(rel):\(line)"
            }
        }
        return nil
    }

    private static func stripComment(_ line: String) -> String {
        // Drop LaTeX comments (unescaped %).
        var prev: Character = " "
        for (i, ch) in line.enumerated() {
            if ch == "%" && prev != "\\" { return String(line.prefix(i)) }
            prev = ch
        }
        return line
    }

    /// Lower-case, ligatures expanded, punctuation and TeX markup reduced to spaces.
    static func normalize(_ s: String) -> String {
        let folded = s.precomposedStringWithCompatibilityMapping.lowercased()
        var out = ""
        var lastSpace = true
        for ch in folded {
            if ch.isLetter || ch.isNumber {
                out.append(ch); lastSpace = false
            } else if !lastSpace {
                out.append(" "); lastSpace = true
            }
        }
        return out.trimmingCharacters(in: .whitespaces)
    }

    private static func sourceFiles(_ root: String) -> [String] {
        var result: [String] = []
        let fm = FileManager.default
        guard let e = fm.enumerator(atPath: root) else { return [] }
        while let rel = e.nextObject() as? String {
            let name = rel.lastPathComponent
            if name.hasPrefix(".") || name == "node_modules" { e.skipDescendants(); continue }
            if extensions.contains((rel as NSString).pathExtension.lowercased()) {
                result.append("\(root)/\(rel)")
                if result.count > 400 { break }
            }
        }
        return result
    }
}
