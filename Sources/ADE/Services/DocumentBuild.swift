import AppKit
import CoreServices
import Foundation

/// One error or warning from a document build, mapped to a source line when possible.
struct BuildIssue: Identifiable, Hashable {
    var id = UUID()
    var file: String?          // absolute path
    var line: Int?
    var message: String
    var isWarning = false

    var location: String? {
        guard let file else { return nil }
        return file.lastPathComponent + (line.map { ":\($0)" } ?? "")
    }
}

/// How a PDF is (re)built: the command and the directory it runs in.
struct BuildPlan: Hashable {
    var command: String
    var directory: String
    /// The main source file, if known (for errors that don't name a file).
    var mainSource: String?
    /// Directory whose source files trigger auto-builds.
    var watchDirectory: String
    var isCustom = false
}

struct BuildResult {
    var success: Bool
    var duration: TimeInterval
    var output: String
    var issues: [BuildIssue]
    var errors: [BuildIssue] { issues.filter { !$0.isWarning } }
    var warnings: [BuildIssue] { issues.filter(\.isWarning) }
}

enum DocumentBuild {
    /// Source files whose changes trigger an auto-build.
    static let sourceExtensions: Set<String> = ["tex", "bib", "sty", "cls", "bst", "ltx", "md", "typ",
                                                "png", "jpg", "jpeg", "svg", "eps"]

    /// Finds how to build `pdf`: nearest Makefile, else latexmk/pdflatex on the matching .tex,
    /// Marp on a `marp: true` Markdown file, or Typst on a .typ file.
    static func detect(pdf: String, root: String) -> BuildPlan? {
        let fm = FileManager.default
        let pdfDir = (pdf as NSString).deletingLastPathComponent
        let base = ((pdf as NSString).lastPathComponent as NSString).deletingPathExtension

        // Source candidates: next to the PDF, one or two levels up (for _build/, out/ …), the root.
        var dirs: [String] = []
        var d = pdfDir
        for _ in 0..<3 {
            dirs.append(d)
            guard d.hasPrefix(root), d != root else { break }
            d = (d as NSString).deletingLastPathComponent
        }
        if !dirs.contains(root) { dirs.append(root) }

        var mainSource: String?
        var sourceKind: String?
        for dir in dirs {
            for ext in ["tex", "typ", "md"] {
                let candidate = "\(dir)/\(base).\(ext)"
                guard fm.fileExists(atPath: candidate) else { continue }
                if ext == "md", !(((try? String(contentsOfFile: candidate, encoding: .utf8)) ?? "").prefix(600).contains("marp: true")) { continue }
                mainSource = candidate; sourceKind = ext
                break
            }
            if mainSource != nil { break }
        }

        // A project Makefile knows best (e.g. course repos that build several PDFs).
        var m = pdfDir
        while m.hasPrefix(root) {
            for name in ["Makefile", "makefile", "GNUmakefile"] where fm.fileExists(atPath: "\(m)/\(name)") {
                return BuildPlan(command: "make", directory: m, mainSource: mainSource, watchDirectory: m)
            }
            if m == root { break }
            m = (m as NSString).deletingLastPathComponent
        }

        guard let source = mainSource, let kind = sourceKind else { return nil }
        let srcDir = (source as NSString).deletingLastPathComponent
        let file = (source as NSString).lastPathComponent
        let outDir = pdfDir == srcDir ? nil : pdfDir
        let env = ShellEnvironment.shared
        switch kind {
        case "tex":
            if env.which("latexmk") != nil {
                var cmd = "latexmk -pdf -synctex=1 -interaction=nonstopmode -file-line-error"
                if let outDir { cmd += " -outdir=\(shellQuote(outDir))" }
                return BuildPlan(command: "\(cmd) \(shellQuote(file))", directory: srcDir, mainSource: source, watchDirectory: srcDir)
            }
            var cmd = "pdflatex -synctex=1 -interaction=nonstopmode -file-line-error"
            if let outDir { cmd += " -output-directory=\(shellQuote(outDir))" }
            return BuildPlan(command: "\(cmd) \(shellQuote(file))", directory: srcDir, mainSource: source, watchDirectory: srcDir)
        case "typ":
            return BuildPlan(command: "typst compile \(shellQuote(file)) \(shellQuote(pdf))", directory: srcDir,
                             mainSource: source, watchDirectory: srcDir)
        case "md":
            return BuildPlan(command: "npx --yes @marp-team/marp-cli \(shellQuote(file)) --pdf --allow-local-files -o \(shellQuote(pdf))",
                             directory: srcDir, mainSource: source, watchDirectory: srcDir)
        default:
            return nil
        }
    }

    /// Runs a build (blocking; call off the main thread).
    static func run(_ plan: BuildPlan, pdf: String) -> BuildResult {
        let start = Date()
        let (code, output) = ShellEnvironment.runCapturing("/bin/zsh", ["-c", plan.command], cwd: plan.directory, timeout: 600)
        var issues = parseIssues(output, directory: plan.directory, mainSource: plan.mainSource)
        if code != 0 && issues.filter({ !$0.isWarning }).isEmpty {
            // make/latexmk may hide the details; the .log next to the PDF has them.
            let log = ((pdf as NSString).deletingPathExtension) + ".log"
            if let text = try? String(contentsOfFile: log, encoding: .utf8) {
                issues += parseIssues(text, directory: plan.directory, mainSource: plan.mainSource).filter { !$0.isWarning }
            }
        }
        if code != 0 && issues.filter({ !$0.isWarning }).isEmpty {
            let tail = output.split(separator: "\n").map(String.init).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.suffix(6)
            issues.append(BuildIssue(file: nil, line: nil,
                                     message: tail.isEmpty ? "Build failed (exit code \(code))." : tail.joined(separator: "\n")))
        }
        return BuildResult(success: code == 0, duration: Date().timeIntervalSince(start), output: output, issues: dedupe(issues))
    }

    // MARK: - Log parsing

    private static let fileLineError = try! NSRegularExpression(
        pattern: #"^(\S[^:\n]*?\.(?:tex|sty|cls|bib|ltx|dtx|typ|md)):(\d+):(?:\d+:)? ?(.+)$"#, options: [.anchorsMatchLines])
    private static let latexWarning = try! NSRegularExpression(
        pattern: #"(?:LaTeX|Package \w+) Warning: ((?:.|\n(?!\n))+?) on input line (\d+)\."#, options: [])
    private static let typstLocation = try! NSRegularExpression(pattern: #"┌─ (\S+?):(\d+):\d+"#, options: [])

    static func parseIssues(_ text: String, directory: String, mainSource: String?) -> [BuildIssue] {
        var issues: [BuildIssue] = []
        let ns = text as NSString
        func absolute(_ p: String) -> String {
            let path = p.hasPrefix("/") ? p : "\(directory)/\(p)"
            return URL(fileURLWithPath: path).standardizedFileURL.path
        }

        // file:line: message  (-file-line-error)
        for m in fileLineError.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let file = ns.substring(with: m.range(at: 1))
            let line = Int(ns.substring(with: m.range(at: 2)))
            let message = ns.substring(with: m.range(at: 3)).trimmingCharacters(in: .whitespaces)
            issues.append(BuildIssue(file: absolute(file), line: line, message: message))
        }

        // Classic TeX: "! message" … "l.23 context"
        let lines = text.components(separatedBy: "\n")
        for (i, l) in lines.enumerated() where l.hasPrefix("! ") {
            let message = String(l.dropFirst(2)).trimmingCharacters(in: .whitespaces)
            var lineNo: Int?
            for j in (i + 1)..<min(lines.count, i + 14) where lines[j].hasPrefix("l.") {
                lineNo = Int(lines[j].dropFirst(2).prefix { $0.isNumber })
                break
            }
            let already = issues.contains { $0.message.hasPrefix(message.prefix(30)) && ($0.line == lineNo || lineNo == nil) }
            if !already { issues.append(BuildIssue(file: mainSource, line: lineNo, message: message)) }
        }

        // Typst: "error: message" followed by "┌─ file:line:col"
        for (i, l) in lines.enumerated() where l.hasPrefix("error: ") {
            let window = lines[(i + 1)..<min(lines.count, i + 4)].joined(separator: "\n")
            let wns = window as NSString
            var file: String?, lineNo: Int?
            if let m = typstLocation.firstMatch(in: window, range: NSRange(location: 0, length: wns.length)) {
                file = absolute(wns.substring(with: m.range(at: 1)))
                lineNo = Int(wns.substring(with: m.range(at: 2)))
            }
            issues.append(BuildIssue(file: file ?? mainSource, line: lineNo, message: String(l.dropFirst(7))))
        }

        // Warnings (undefined references / citations, etc.)
        for m in latexWarning.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let message = ns.substring(with: m.range(at: 1)).replacingOccurrences(of: "\n", with: " ")
            issues.append(BuildIssue(file: mainSource, line: Int(ns.substring(with: m.range(at: 2))),
                                     message: message, isWarning: true))
        }
        return issues
    }

    private static func dedupe(_ issues: [BuildIssue]) -> [BuildIssue] {
        var seen = Set<String>()
        return issues.filter { seen.insert("\($0.file ?? "")|\($0.line ?? -1)|\($0.message)|\($0.isWarning)").inserted }
    }

    static func shellQuote(_ s: String) -> String {
        if s.allSatisfy({ $0.isLetter || $0.isNumber || "-_./=".contains($0) }) { return s }
        return "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    // MARK: - Source peeking & editors

    /// Lines around `line` (1-based) for a source preview.
    static func snippet(file: String, line: Int, context: Int = 6) -> [(number: Int, text: String)] {
        guard let text = try? String(contentsOfFile: file, encoding: .utf8) else { return [] }
        let lines = text.components(separatedBy: "\n")
        let lo = max(1, line - context), hi = min(lines.count, line + context)
        guard lo <= hi else { return [] }
        return (lo...hi).map { ($0, lines[$0 - 1]) }
    }

    /// Opens a file at a line in the user's editor (VS Code, Cursor, Zed, Sublime), else the default app.
    static func openInEditor(file: String, line: Int?) {
        DispatchQueue.global(qos: .userInitiated).async {
            let env = ShellEnvironment.shared
            let target = line.map { "\(file):\($0)" } ?? file
            for (cli, args) in [("cursor", ["-g", target]), ("code", ["-g", target]), ("zed", [target]), ("subl", [target])] {
                if let path = env.which(cli) {
                    ShellEnvironment.run(path, args, env: env.variables, timeout: 10)
                    return
                }
            }
            DispatchQueue.main.async { NSWorkspace.shared.open(URL(fileURLWithPath: file)) }
        }
    }
}

/// Recursive file watcher (FSEvents) used for auto-builds.
final class DirectoryWatcher {
    private var stream: FSEventStreamRef?
    private let handler: ([String]) -> Void

    init?(path: String, handler: @escaping ([String]) -> Void) {
        self.handler = handler
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                           retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, paths, _, _ in
            guard let info else { return }
            let watcher = Unmanaged<DirectoryWatcher>.fromOpaque(info).takeUnretainedValue()
            let array = unsafeBitCast(paths, to: NSArray.self) as? [String] ?? []
            watcher.handler(Array(array.prefix(count)))
        }
        let flags = UInt32(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagNoDefer)
        guard let s = FSEventStreamCreate(kCFAllocatorDefault, callback, &context, [path] as CFArray,
                                          FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.3, flags) else { return nil }
        stream = s
        FSEventStreamSetDispatchQueue(s, DispatchQueue.main)
        FSEventStreamStart(s)
    }

    deinit {
        guard let s = stream else { return }
        FSEventStreamStop(s)
        FSEventStreamInvalidate(s)
        FSEventStreamRelease(s)
    }
}
