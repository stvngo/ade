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
        guard let r = execute(executable, args, cwd: cwd, env: env, timeout: timeout, mergeStderr: false) else { return nil }
        return r.output
    }

    /// Runs a command, returning (exit status, stdout+stderr).
    static func runCapturing(_ executable: String, _ args: [String], cwd: String? = nil,
                             timeout: TimeInterval = 60) -> (Int32, String) {
        guard let r = execute(executable, args, cwd: cwd, env: shared.variables, timeout: timeout, mergeStderr: true) else {
            return (-1, "timed out or failed to launch \(executable.lastPathComponent)")
        }
        return (r.status, r.output)
    }

    /// Process runner that never waits for pipe EOF. Terminal children are spawned with
    /// forkpty and can inherit a pipe's write end, so EOF may never arrive; instead we
    /// collect output while the process runs and drain non-blockingly once it exits.
    private static func execute(_ executable: String, _ args: [String], cwd: String?, env: [String: String]?,
                                timeout: TimeInterval, mergeStderr: Bool) -> (status: Int32, output: String)? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = args
        if let cwd { process.currentDirectoryURL = URL(fileURLWithPath: cwd) }
        if let env { process.environment = env }
        let pipe = Pipe()
        let readFD = pipe.fileHandleForReading.fileDescriptor
        _ = fcntl(readFD, F_SETFD, FD_CLOEXEC)
        _ = fcntl(pipe.fileHandleForWriting.fileDescriptor, F_SETFD, FD_CLOEXEC)
        process.standardOutput = pipe
        process.standardError = mergeStderr ? pipe : FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice

        let lock = NSLock()
        var data = Data()
        pipe.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            lock.lock(); data.append(chunk); lock.unlock()
        }
        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in done.signal() }
        do { try process.run() } catch {
            pipe.fileHandleForReading.readabilityHandler = nil
            return nil
        }
        // Our copy of the write end must be closed so only the child holds it.
        try? pipe.fileHandleForWriting.close()

        let timedOut = done.wait(timeout: .now() + timeout) == .timedOut
        if timedOut { process.terminate() }
        pipe.fileHandleForReading.readabilityHandler = nil

        // Drain whatever is left without blocking.
        let flags = fcntl(readFD, F_GETFL)
        _ = fcntl(readFD, F_SETFL, flags | O_NONBLOCK)
        var buffer = [UInt8](repeating: 0, count: 65536)
        while true {
            let n = read(readFD, &buffer, buffer.count)
            if n <= 0 { break }
            lock.lock(); data.append(contentsOf: buffer[0..<n]); lock.unlock()
        }
        try? pipe.fileHandleForReading.close()
        if timedOut { return nil }
        lock.lock(); defer { lock.unlock() }
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }
}
