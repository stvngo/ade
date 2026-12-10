import Combine
import Foundation

/// Build status for one PDF.
struct BuildStatus {
    enum Phase: Equatable { case idle, building, succeeded, failed }
    var phase: Phase = .idle
    var startedAt: Date?
    var result: BuildResult?
}

/// Per-PDF build settings (persisted): an optional custom command and auto-build.
struct BuildConfig: Codable, Hashable {
    var command: String?
    var autoBuild = false
}

/// Runs document builds (one at a time per PDF) and watches sources for auto-builds.
final class BuildManager: ObservableObject {
    @Published private(set) var statuses: [String: BuildStatus] = [:]
    /// Persisted through AppStore.
    @Published var configs: [String: BuildConfig] = [:]

    private var watchers: [String: DirectoryWatcher] = [:]
    private var pending: Set<String> = []
    private var debounce: [String: DispatchWorkItem] = [:]
    private var waiters: [String: [(BuildResult) -> Void]] = [:]

    func status(_ pdf: String) -> BuildStatus { statuses[pdf] ?? BuildStatus() }
    func config(_ pdf: String) -> BuildConfig { configs[pdf] ?? BuildConfig() }

    /// The plan for a PDF: the custom command if set, else auto-detected.
    func plan(pdf: String, root: String) -> BuildPlan? {
        let detected = DocumentBuild.detect(pdf: pdf, root: root)
        if let custom = config(pdf).command?.trimmingCharacters(in: .whitespaces), !custom.isEmpty {
            let dir = detected?.directory ?? root
            return BuildPlan(command: custom, directory: dir, mainSource: detected?.mainSource,
                             watchDirectory: detected?.watchDirectory ?? root, isCustom: true)
        }
        return detected
    }

    /// Starts a build; if one is running for this PDF, queues another run after it.
    func build(pdf: String, root: String, completion: ((BuildResult) -> Void)? = nil) {
        if let completion { waiters[pdf, default: []].append(completion) }
        if status(pdf).phase == .building { pending.insert(pdf); return }
        guard let plan = plan(pdf: pdf, root: root) else {
            let result = BuildResult(success: false, duration: 0, output: "",
                                     issues: [BuildIssue(message: "ADE couldn't find how to build \(pdf.lastPathComponent). Set a build command in the build menu.")])
            statuses[pdf] = BuildStatus(phase: .failed, startedAt: nil, result: result)
            flush(pdf, result)
            return
        }
        statuses[pdf] = BuildStatus(phase: .building, startedAt: Date(), result: statuses[pdf]?.result)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = DocumentBuild.run(plan, pdf: pdf)
            DispatchQueue.main.async {
                guard let self else { return }
                self.statuses[pdf] = BuildStatus(phase: result.success ? .succeeded : .failed, startedAt: nil, result: result)
                if self.pending.remove(pdf) != nil {
                    self.build(pdf: pdf, root: root)
                } else {
                    self.flush(pdf, result)
                }
            }
        }
    }

    private func flush(_ pdf: String, _ result: BuildResult) {
        let callbacks = waiters.removeValue(forKey: pdf) ?? []
        callbacks.forEach { $0(result) }
    }

    func setCommand(_ command: String?, pdf: String) {
        var c = config(pdf)
        c.command = command?.trimmingCharacters(in: .whitespaces).isEmpty == true ? nil : command
        configs[pdf] = c
    }

    func setAutoBuild(_ on: Bool, pdf: String, root: String) {
        var c = config(pdf)
        c.autoBuild = on
        configs[pdf] = c
        updateWatcher(pdf: pdf, root: root)
        if on { build(pdf: pdf, root: root) }
    }

    /// Starts or stops the source watcher for a PDF according to its config.
    func updateWatcher(pdf: String, root: String) {
        guard config(pdf).autoBuild, let plan = plan(pdf: pdf, root: root) else {
            watchers[pdf] = nil
            return
        }
        guard watchers[pdf] == nil else { return }
        watchers[pdf] = DirectoryWatcher(path: plan.watchDirectory) { [weak self] paths in
            let relevant = paths.contains { p in
                let ext = (p as NSString).pathExtension.lowercased()
                return DocumentBuild.sourceExtensions.contains(ext) && p != pdf
                    && !p.contains("/.git/") && !p.contains("/node_modules/")
            }
            guard relevant else { return }
            self?.scheduleAutoBuild(pdf: pdf, root: root)
        }
    }

    private func scheduleAutoBuild(pdf: String, root: String) {
        debounce[pdf]?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.build(pdf: pdf, root: root) }
        debounce[pdf] = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: work)
    }
}
