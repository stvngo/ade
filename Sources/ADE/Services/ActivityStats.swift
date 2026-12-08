import Foundation

struct DayActivity: Hashable {
    var messages = 0
    var sessions = 0
    var toolCalls = 0
    var tokens = 0
}

/// Claude Code usage history, the same data `/stats` draws its contribution graph from.
struct ActivitySummary {
    var days: [Date: DayActivity] = [:]          // keyed by local start of day
    var totalSessions = 0
    var totalMessages = 0
    var firstSessionDate: Date?
    var tokensByModel: [(model: String, tokens: Int)] = []
    var lastComputed: Date?

    var activeDays: Int { days.values.filter { $0.messages > 0 }.count }
    var totalTokens: Int { tokensByModel.reduce(0) { $0 + $1.tokens } }
    var favoriteModel: String? { tokensByModel.first?.model }

    var mostActiveDay: (date: Date, messages: Int)? {
        days.max { $0.value.messages < $1.value.messages }.map { ($0.key, $0.value.messages) }
    }

    /// Consecutive active days ending today (or yesterday, if today has no activity yet).
    var currentStreak: Int {
        let cal = Calendar.current
        var day = cal.startOfDay(for: Date())
        if (days[day]?.messages ?? 0) == 0 { day = cal.date(byAdding: .day, value: -1, to: day)! }
        var streak = 0
        while (days[day]?.messages ?? 0) > 0 {
            streak += 1
            day = cal.date(byAdding: .day, value: -1, to: day)!
        }
        return streak
    }

    var longestStreak: Int {
        let cal = Calendar.current
        let active = days.filter { $0.value.messages > 0 }.keys.sorted()
        var best = 0, run = 0
        var previous: Date?
        for d in active {
            if let p = previous, cal.dateComponents([.day], from: p, to: d).day == 1 { run += 1 } else { run = 1 }
            best = max(best, run)
            previous = d
        }
        return best
    }
}

/// Loads `~/.claude/stats-cache.json` (written by Claude Code's `/stats`) and tops it up with
/// transcripts newer than the cache, so the graph is current without running `/stats`.
final class ActivityService: ObservableObject {
    @Published private(set) var summary: ActivitySummary?
    @Published private(set) var loading = false
    private var lastRefresh = Date.distantPast

    private static let claudeDir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude")

    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    /// Refreshes at most every few minutes unless forced.
    func refresh(force: Bool = false) {
        guard !loading, force || Date().timeIntervalSince(lastRefresh) > 180 else { return }
        loading = true
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let result = Self.load()
            DispatchQueue.main.async {
                self?.summary = result
                self?.loading = false
                self?.lastRefresh = Date()
            }
        }
    }

    private static func load() -> ActivitySummary {
        var summary = ActivitySummary()
        var modelTokens: [String: Int] = [:]
        let cal = Calendar.current

        let cacheURL = claudeDir.appendingPathComponent("stats-cache.json")
        if let data = try? Data(contentsOf: cacheURL),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            for entry in json["dailyActivity"] as? [[String: Any]] ?? [] {
                guard let ds = entry["date"] as? String, let date = dayFormatter.date(from: ds) else { continue }
                var day = summary.days[cal.startOfDay(for: date)] ?? DayActivity()
                day.messages += entry["messageCount"] as? Int ?? 0
                day.sessions += entry["sessionCount"] as? Int ?? 0
                day.toolCalls += entry["toolCallCount"] as? Int ?? 0
                summary.days[cal.startOfDay(for: date)] = day
            }
            for entry in json["dailyModelTokens"] as? [[String: Any]] ?? [] {
                guard let ds = entry["date"] as? String, let date = dayFormatter.date(from: ds),
                      let byModel = entry["tokensByModel"] as? [String: Int] else { continue }
                summary.days[cal.startOfDay(for: date), default: DayActivity()].tokens += byModel.values.reduce(0, +)
            }
            for (model, usage) in json["modelUsage"] as? [String: [String: Any]] ?? [:] {
                let t = ["inputTokens", "outputTokens"].compactMap { usage[$0] as? Int }.reduce(0, +)
                modelTokens[model, default: 0] += t
            }
            summary.totalSessions = json["totalSessions"] as? Int ?? 0
            summary.totalMessages = json["totalMessages"] as? Int ?? 0
            if let first = json["firstSessionDate"] as? String {
                summary.firstSessionDate = ISO8601DateFormatter.withFractions.date(from: first)
                    ?? ISO8601DateFormatter().date(from: first)
            }
            if let last = json["lastComputedDate"] as? String { summary.lastComputed = dayFormatter.date(from: last) }
        }

        // Top up with days after the cache's last computed date.
        let cutoff = summary.lastComputed.flatMap { cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: $0)) }
            ?? cal.date(byAdding: .day, value: -30, to: cal.startOfDay(for: Date()))!
        let extra = scanTranscripts(since: cutoff)
        for (date, day) in extra.days {
            summary.days[date] = day
            summary.totalMessages += day.messages
        }
        summary.totalSessions += extra.sessions
        for (model, tokens) in extra.modelTokens { modelTokens[model, default: 0] += tokens }

        summary.tokensByModel = modelTokens.map { ($0.key, $0.value) }.sorted { $0.tokens > $1.tokens }
        return summary
    }

    private static func scanTranscripts(since cutoff: Date) -> (days: [Date: DayActivity], sessions: Int, modelTokens: [String: Int]) {
        let fm = FileManager.default
        let projects = claudeDir.appendingPathComponent("projects")
        var days: [Date: DayActivity] = [:]
        var sessionsByDay: [Date: Set<String>] = [:]
        var allSessions = Set<String>()
        var modelTokens: [String: Int] = [:]
        let iso = ISO8601DateFormatter.withFractions
        let cal = Calendar.current
        let marker = Data("\"timestamp\"".utf8)

        guard let dirs = try? fm.contentsOfDirectory(at: projects, includingPropertiesForKeys: nil) else { return ([:], 0, [:]) }
        for dir in dirs {
            guard let files = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey]) else { continue }
            for file in files where file.pathExtension == "jsonl" {
                let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                guard modified >= cutoff, let data = try? Data(contentsOf: file, options: .mappedIfSafe) else { continue }
                for line in data.split(separator: UInt8(ascii: "\n")) where line.range(of: marker) != nil {
                    guard let obj = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                          let type = obj["type"] as? String, type == "user" || type == "assistant",
                          let ts = obj["timestamp"] as? String, let date = iso.date(from: ts), date >= cutoff else { continue }
                    let day = cal.startOfDay(for: date)
                    var entry = days[day] ?? DayActivity()
                    entry.messages += 1
                    if let sid = obj["sessionId"] as? String {
                        sessionsByDay[day, default: []].insert(sid)
                        allSessions.insert(sid)
                    }
                    if type == "assistant", let message = obj["message"] as? [String: Any] {
                        let content = message["content"] as? [[String: Any]] ?? []
                        entry.toolCalls += content.filter { $0["type"] as? String == "tool_use" }.count
                        if let usage = message["usage"] as? [String: Any] {
                            let t = (usage["input_tokens"] as? Int ?? 0) + (usage["output_tokens"] as? Int ?? 0)
                            entry.tokens += t
                            if let model = message["model"] as? String, !model.hasPrefix("<") { modelTokens[model, default: 0] += t }
                        }
                    }
                    days[day] = entry
                }
            }
        }
        for (day, set) in sessionsByDay { days[day]?.sessions = set.count }
        return (days, allSessions.count, modelTokens)
    }
}

extension ISO8601DateFormatter {
    static let withFractions: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
}
