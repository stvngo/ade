import Foundation

/// Locations ADE uses on disk.
enum ADEPaths {
    static let support: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let url = base.appendingPathComponent("ADE", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()
    static var stateFile: URL { support.appendingPathComponent("state.json") }
    static var inbox: URL { dir("inbox") }
    static var outbox: URL { dir("outbox") }
    static var bin: URL { dir("bin") }
    static var cli: URL { bin.appendingPathComponent("ade") }
    static var claudeSettings: URL { support.appendingPathComponent("claude-settings.json") }

    private static func dir(_ name: String) -> URL {
        let url = support.appendingPathComponent(name, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}

/// Captures the user's login-shell environment once so that terminals launched
/// from a GUI app see the same PATH (homebrew, ~/.local/bin, nvm, …) as Terminal.app.
final class ShellEnvironment {
    static let shared = ShellEnvironment()

    private(set) var variables: [String: String] = ProcessInfo.processInfo.environment
    private var loaded = false
    private let lock = NSLock()

    var shell: String { variables["SHELL"] ?? "/bin/zsh" }

    /// Loads the environment (blocking, ~0.5s). Safe to call repeatedly.
    func load() {
        lock.lock(); defer { lock.unlock() }
        guard !loaded else { return }
        loaded = true

        var env = ProcessInfo.processInfo.environment
        let shell = env["SHELL"] ?? "/bin/zsh"
        let marker = "__ADE_ENV_BEGIN__"
        if let output = Self.run(shell, ["-l", "-i", "-c", "printf '\(marker)'; env -0"], timeout: 6),
           let range = output.range(of: marker) {
            let body = output[range.upperBound...]
            for entry in body.split(separator: "\0") {
                guard let eq = entry.firstIndex(of: "=") else { continue }
                let key = String(entry[..<eq])
                let value = String(entry[entry.index(after: eq)...])
                if key.isEmpty || key.contains("\n") { continue }
                env[key] = value
            }
        }
        // Make sure common install locations are reachable even if the shell probe failed.
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        var path = (env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin").split(separator: ":").map(String.init)
        for extra in ["\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", "/Library/TeX/texbin"]
        where !path.contains(extra) && FileManager.default.fileExists(atPath: extra) {
            path.append(extra)
        }
        env["PATH"] = path.joined(separator: ":")
        // Variables that shouldn't leak from the probe shell into terminals.
        for key in ["SHLVL", "PWD", "OLDPWD", "_", "TERM_PROGRAM", "TERM_PROGRAM_VERSION", "TERM_SESSION_ID", "ITERM_SESSION_ID", "CLAUDECODE"] {
            env.removeValue(forKey: key)
        }
        variables = env
    }

    /// Finds an executable on the captured PATH.
    func which(_ name: String) -> String? {
        load()
        for dir in (variables["PATH"] ?? "").split(separator: ":") {
            let candidate = "\(dir)/\(name)"
            if FileManager.default.isExecutableFile(atPath: candidate) { return candidate }
        }
        return nil
    }

    /// Runs a command and returns stdout (nil on failure / timeout).
    @discardableResult
    static func run(_ executable: String, _ args: [String], cwd: String? = nil,
                    env: [String: String]? = nil, timeout: TimeInterval = 30) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = args
        if let cwd { process.currentDirectoryURL = URL(fileURLWithPath: cwd) }
        if let env { process.environment = env }
        let out = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch { return nil }

        var data = Data()
        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global().async {
            data = out.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        if group.wait(timeout: .now() + timeout) == .timedOut {
            process.terminate()
            return nil
        }
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }

    /// Runs a command, returning (exit status, stdout+stderr).
    static func runCapturing(_ executable: String, _ args: [String], cwd: String? = nil) -> (Int32, String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = args
        if let cwd { process.currentDirectoryURL = URL(fileURLWithPath: cwd) }
        process.environment = shared.variables
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch { return (-1, error.localizedDescription) }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }
}
