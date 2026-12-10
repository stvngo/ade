import Foundation

/// Document builds: the PDF viewer's Build button, auto-build, `ade build` and "Fix with Claude".
extension AppStore {
    /// The workspace directory a PDF belongs to (its build runs relative to it).
    func buildRoot(for pdf: String, wsId: UUID? = nil) -> String? {
        if let ws = workspace(wsId), pdf.hasPrefix(ws.path + "/") { return ws.path }
        // Longest matching workspace path (worktrees live inside their project).
        let match = workspaces.filter { pdf.hasPrefix($0.path + "/") }.max { $0.path.count < $1.path.count }
        return match?.path ?? workspace(wsId)?.path ?? (pdf as NSString).deletingLastPathComponent
    }

    func buildPDF(_ pdf: String, wsId: UUID) {
        guard let root = buildRoot(for: pdf, wsId: wsId) else { return }
        // Build what's on screen: save edits in ADE's editor first.
        NotificationCenter.default.post(name: .adeSaveEditors, object: nil)
        builds.build(pdf: pdf, root: root)
    }

    func setAutoBuild(_ on: Bool, pdf: String, wsId: UUID) {
        guard let root = buildRoot(for: pdf, wsId: wsId) else { return }
        builds.setAutoBuild(on, pdf: pdf, root: root)
    }

    /// Restarts auto-build watchers for open PDFs after launch.
    func restoreBuildWatchers() {
        for ws in workspaces {
            for pdf in ws.openFiles where builds.config(pdf).autoBuild {
                builds.updateWatcher(pdf: pdf, root: buildRoot(for: pdf, wsId: ws.id) ?? ws.path)
            }
        }
    }

    /// `ade build [pdf]`: an explicit path, the PDF shown in the session's viewer, any open PDF,
    /// or the newest PDF in the workspace.
    func pdfToBuild(argument: String?, wsId: UUID?) -> String? {
        if let arg = argument, !arg.isEmpty { return FileKind(path: arg) == .pdf ? arg : nil }
        guard let ws = workspace(wsId) else { return nil }
        if let selected = ws.selectedFile, FileKind(path: selected) == .pdf { return selected }
        if let open = ws.openFiles.first(where: { FileKind(path: $0) == .pdf }) { return open }
        return ProjectScanner.newestPDF(in: ws.path)
    }

    /// Sends a failed build's errors to the workspace's Claude session.
    func sendBuildErrorsToClaude(pdf: String, wsId: UUID) {
        guard let result = builds.status(pdf).result, let target = targetSession(for: wsId),
              let root = buildRoot(for: pdf, wsId: wsId) else { return }
        let rel = pdf.hasPrefix(root + "/") ? String(pdf.dropFirst(root.count + 1)) : pdf
        var message = "The build of \(rel) failed in ADE"
        if let plan = builds.plan(pdf: pdf, root: root) { message += " (`\(plan.command)` in \(plan.directory.hasPrefix(root) ? "./" + plan.directory.dropFirst(root.count).trimmingCharacters(in: CharacterSet(charactersIn: "/")) : plan.directory))" }
        message += ":\n\n" + Self.issueLines(result.errors, root: root, limit: 12)
        message += "\n\nFix these, then run `ade build \(rel)` to rebuild and confirm it compiles."
        sendToClaude(target.id, message)
    }

    static func buildReport(pdf: String, result: BuildResult) -> String {
        let name = pdf.lastPathComponent
        if result.success {
            var s = "Built \(name) in \(String(format: "%.1f", result.duration))s."
            if !result.warnings.isEmpty {
                s += " \(result.warnings.count) warning\(result.warnings.count == 1 ? "" : "s"):\n" + issueLines(result.warnings, root: nil, limit: 8)
            }
            return s
        }
        var s = "Build of \(name) FAILED with \(result.errors.count) error\(result.errors.count == 1 ? "" : "s"):\n" + issueLines(result.errors, root: nil, limit: 15)
        let tail = result.output.split(separator: "\n").suffix(15).joined(separator: "\n")
        if !tail.isEmpty { s += "\n\nLast lines of output:\n" + tail }
        return s
    }

    static func issueLines(_ issues: [BuildIssue], root: String?, limit: Int) -> String {
        var lines = issues.prefix(limit).map { issue -> String in
            var loc = issue.file ?? ""
            if let root, loc.hasPrefix(root + "/") { loc = String(loc.dropFirst(root.count + 1)) }
            if let line = issue.line { loc += ":\(line)" }
            return "- " + (loc.isEmpty ? "" : "\(loc): ") + issue.message.replacingOccurrences(of: "\n", with: " ")
        }
        if issues.count > limit { lines.append("- … and \(issues.count - limit) more") }
        return lines.joined(separator: "\n")
    }
}
