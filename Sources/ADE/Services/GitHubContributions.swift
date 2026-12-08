import Foundation

/// The signed-in user's GitHub contribution calendar (last year).
struct GitHubCalendar {
    var login: String
    var total: Int
    /// Keyed by local start of day: (contributions, level 0–4).
    var days: [Date: (count: Int, level: Int)]
}

/// Fetches the contribution calendar with the GitHub GraphQL API
/// (`viewer.contributionsCollection.contributionCalendar`) through the `gh` CLI, so ADE never
/// handles a GitHub token itself: `gh` uses the account from `gh auth login`.
final class GitHubService: ObservableObject {
    @Published private(set) var calendar: GitHubCalendar?
    @Published private(set) var error: String?
    @Published private(set) var loading = false
    private var lastRefresh = Date.distantPast

    private static let query = """
    { viewer { login contributionsCollection { contributionCalendar { totalContributions \
    weeks { contributionDays { date contributionCount contributionLevel } } } } } }
    """

    private static let levels = ["NONE": 0, "FIRST_QUARTILE": 1, "SECOND_QUARTILE": 2,
                                 "THIRD_QUARTILE": 3, "FOURTH_QUARTILE": 4]

    /// Refreshes at most every 30 minutes unless forced.
    func refresh(force: Bool = false) {
        guard !loading, force || Date().timeIntervalSince(lastRefresh) > 1800 else { return }
        loading = true
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let result = Self.fetch()
            DispatchQueue.main.async {
                guard let self else { return }
                switch result {
                case .success(let cal): self.calendar = cal; self.error = nil
                case .failure(let err): self.error = err.message
                }
                self.loading = false
                self.lastRefresh = Date()
            }
        }
    }

    struct FetchError: Error { var message: String }

    private static func fetch() -> Result<GitHubCalendar, FetchError> {
        guard let gh = ShellEnvironment.shared.which("gh") else {
            return .failure(FetchError(message: "Install the GitHub CLI (`brew install gh`) and run `gh auth login` to show your contributions."))
        }
        let (code, output) = ShellEnvironment.runCapturing(gh, ["api", "graphql", "-f", "query=\(query)"], timeout: 30)
        guard code == 0 else {
            let lower = output.lowercased()
            if lower.contains("auth login") || lower.contains("not logged") || lower.contains("401") {
                return .failure(FetchError(message: "Run `gh auth login` to show your GitHub contributions."))
            }
            return .failure(FetchError(message: "Couldn't load GitHub contributions: \(output.trimmingCharacters(in: .whitespacesAndNewlines).prefix(160))"))
        }
        guard let json = try? JSONSerialization.jsonObject(with: Data(output.utf8)) as? [String: Any],
              let viewer = (json["data"] as? [String: Any])?["viewer"] as? [String: Any],
              let collection = viewer["contributionsCollection"] as? [String: Any],
              let cal = collection["contributionCalendar"] as? [String: Any] else {
            return .failure(FetchError(message: "Unexpected response from the GitHub API."))
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd"
        var days: [Date: (Int, Int)] = [:]
        for week in cal["weeks"] as? [[String: Any]] ?? [] {
            for day in week["contributionDays"] as? [[String: Any]] ?? [] {
                guard let ds = day["date"] as? String, let date = formatter.date(from: ds) else { continue }
                days[Calendar.current.startOfDay(for: date)] = (day["contributionCount"] as? Int ?? 0,
                                                                levels[day["contributionLevel"] as? String ?? ""] ?? 0)
            }
        }
        return .success(GitHubCalendar(login: viewer["login"] as? String ?? "",
                                       total: cal["totalContributions"] as? Int ?? 0, days: days))
    }
}
