import SwiftUI

// MARK: - Plan usage

enum UsageStyle {
    static func color(_ pct: Double) -> Color {
        pct >= 90 ? Theme.red : pct >= 70 ? Theme.orange : Theme.blue
    }

    /// "in 2h 13m" / "in 12m" / "Tue 9:00 AM"
    static func resetLabel(_ date: Date) -> String {
        let t = date.timeIntervalSinceNow
        if t <= 0 { return "now" }
        if t < 3600 { return "in \(Int(t / 60) + 1)m" }
        if t < 86400 { return "in \(Int(t / 3600))h \(Int(t.truncatingRemainder(dividingBy: 3600) / 60))m" }
        return date.formatted(.dateTime.weekday(.abbreviated).hour().minute())
    }
}

struct UsageBar: View {
    var percent: Double
    var height: CGFloat = 6
    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.08))
                Capsule().fill(UsageStyle.color(percent))
                    .frame(width: max(height, geo.size.width * min(1, max(0, percent / 100))))
                    .opacity(percent > 0 ? 1 : 0)
            }
        }
        .frame(height: height)
    }
}

/// Compact gauge in the top bar; hovering shows the usage card.
struct UsageGauge: View {
    @EnvironmentObject var store: AppStore
    @State private var hoverTask: DispatchWorkItem?

    var body: some View {
        let usage = store.planUsage?.current
        HStack(spacing: 6) {
            Image(systemName: "gauge.with.dots.needle.33percent").font(.system(size: 10))
            if let five = usage?.fiveHour {
                Text("\(Int(five.usedPercent.rounded()))%").fontWeight(.medium)
                UsageBar(percent: five.usedPercent, height: 4).frame(width: 34)
            }
            if let week = usage?.sevenDay {
                Text("wk \(Int(week.usedPercent.rounded()))%")
                    .foregroundStyle(week.usedPercent >= 70 ? UsageStyle.color(week.usedPercent) : .secondary)
            }
            if usage?.fiveHour == nil && usage?.sevenDay == nil {
                Text("Usage")
            }
        }
        .font(.system(size: 11.5))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 6).padding(.vertical, 3)
        .background(RoundedRectangle(cornerRadius: 6).fill(store.usageCardVisible ? Color.white.opacity(0.07) : .clear))
        .contentShape(Rectangle())
        .onHover { hovering in
            hoverTask?.cancel()
            if hovering {
                let task = DispatchWorkItem { store.usageCardVisible = true }
                hoverTask = task
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: task)
            } else {
                store.usageCardVisible = false
            }
        }
        .onTapGesture { store.select(nil) }
    }
}

/// Plan usage (5-hour + weekly), plus the current session's context and cost.
struct UsageCard: View {
    @EnvironmentObject var store: AppStore
    @EnvironmentObject var activity: ActivityService
    var showsSession = true

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { _ in
            VStack(alignment: .leading, spacing: 14) {
                let usage = store.planUsage?.current
                if usage?.fiveHour == nil && usage?.sevenDay == nil {
                    Text("Plan usage shows up after Claude's first reply in an ADE session (Pro and Max plans). It comes from Claude Code's status-line data.")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let w = usage?.fiveHour {
                    window("Current session", subtitle: "5-hour window", w)
                }
                if let w = usage?.sevenDay {
                    window("This week", subtitle: "7-day window", w)
                }
                if showsSession, let s = store.selectedSession, s.kind == .claude,
                   s.contextPercent != nil || s.costUSD != nil {
                    Divider().opacity(0.4)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(s.title).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                        if let c = s.contextPercent {
                            HStack {
                                Text("Context").font(.system(size: 11.5)).foregroundStyle(.secondary)
                                UsageBar(percent: c, height: 5)
                                Text("\(Int(c.rounded()))%").font(.system(size: 11.5)).monospacedDigit()
                            }
                        }
                        if let cost = s.costUSD {
                            Text(String(format: "$%.2f API-equivalent this session", cost))
                                .font(.system(size: 11)).foregroundStyle(.tertiary)
                        }
                    }
                }
                if let today = activity.summary?.days[Calendar.current.startOfDay(for: Date())], today.messages > 0 {
                    Text("Today: \(today.messages.formatted()) messages · \(today.toolCalls.formatted()) tool calls")
                        .font(.system(size: 11)).foregroundStyle(.tertiary)
                }
                if let updated = store.planUsage?.updatedAt, usage?.fiveHour != nil || usage?.sevenDay != nil {
                    Text("Updated \(updated.shortAgo)").font(.system(size: 10.5)).foregroundStyle(.tertiary)
                }
            }
        }
    }

    private func window(_ title: String, subtitle: String, _ w: UsageWindow) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.system(size: 12.5, weight: .semibold))
                Text(subtitle).font(.system(size: 11)).foregroundStyle(.tertiary)
                Spacer()
                Text("\(Int(w.usedPercent.rounded()))% used")
                    .font(.system(size: 12, weight: .medium)).monospacedDigit()
                    .foregroundStyle(UsageStyle.color(w.usedPercent))
            }
            UsageBar(percent: w.usedPercent, height: 7)
            Text("Resets \(UsageStyle.resetLabel(w.resetsAt))")
                .font(.system(size: 11)).foregroundStyle(.secondary)
        }
    }
}

/// The floating card under the top bar while the gauge is hovered (not a popover, so it
/// never takes keyboard focus from the terminal).
struct UsageHoverCard: View {
    var body: some View {
        UsageCard()
            .padding(16)
            .frame(width: 320)
            .background(
                ZStack {
                    VisualEffectView(material: .hudWindow, blending: .withinWindow)
                    Theme.panel.opacity(0.8)
                }
            )
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Color.white.opacity(0.09)))
            .shadow(color: .black.opacity(0.4), radius: 24, y: 10)
    }
}

// MARK: - Contribution grids (Claude /stats activity, GitHub contributions)

/// A GitHub-style year grid: 7 rows (Sun–Sat) × up to 53 week columns ending this week.
/// Cells scale to fill the available width.
struct ContributionGrid: View {
    /// Level 0–4 for a day (0 = none).
    var level: (Date) -> Int
    var tooltip: (Date) -> String
    /// Five colours, from "none" to the highest level.
    var palette: [Color]

    private let gap: CGFloat = 3
    private let labelWidth: CGFloat = 28
    @State private var width: CGFloat = 760

    private var weeks: Int { max(10, min(53, Int((width - labelWidth - 6 + gap) / (8 + gap)))) }
    private var cell: CGFloat { min(16, max(8, (width - labelWidth - 6 + gap) / CGFloat(weeks) - gap)) }

    var body: some View {
        let columns = buildColumns()
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 6) {
                VStack(alignment: .trailing, spacing: gap) {
                    Color.clear.frame(height: 12)
                    ForEach(0..<7, id: \.self) { i in
                        Text(i == 1 ? "Mon" : i == 3 ? "Wed" : i == 5 ? "Fri" : "")
                            .font(.system(size: 9)).foregroundStyle(.tertiary)
                            .frame(height: cell)
                    }
                }
                .frame(width: labelWidth, alignment: .trailing)
                HStack(alignment: .top, spacing: gap) {
                    ForEach(Array(columns.enumerated()), id: \.offset) { idx, column in
                        VStack(spacing: gap) {
                            Text(monthLabel(index: idx, all: columns))
                                .font(.system(size: 9)).foregroundStyle(.tertiary)
                                .fixedSize()
                                .frame(width: cell, height: 12, alignment: .leading)
                            ForEach(column, id: \.self) { day in cellView(day) }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(GeometryReader { geo in
                Color.clear
                    .onAppear { width = geo.size.width }
                    .onChange(of: geo.size.width) { _, w in width = w }
            })
            HStack(spacing: 4) {
                Spacer()
                Text("Less").font(.system(size: 9.5)).foregroundStyle(.tertiary)
                ForEach(0..<5, id: \.self) { l in
                    RoundedRectangle(cornerRadius: 2.5).fill(palette[l]).frame(width: cell, height: cell)
                }
                Text("More").font(.system(size: 9.5)).foregroundStyle(.tertiary)
            }
        }
    }

    @ViewBuilder
    private func cellView(_ day: Date) -> some View {
        let today = Calendar.current.startOfDay(for: Date())
        if day > today {
            Color.clear.frame(width: cell, height: cell)
        } else {
            RoundedRectangle(cornerRadius: 2.5)
                .fill(palette[max(0, min(4, level(day)))])
                .overlay(RoundedRectangle(cornerRadius: 2.5)
                    .stroke(day == today ? Color.white.opacity(0.5) : .clear, lineWidth: 1))
                .frame(width: cell, height: cell)
                .help(tooltip(day))
        }
    }

    private func buildColumns() -> [[Date]] {
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        let weekday = cal.component(.weekday, from: today) // 1 = Sunday
        let thisSunday = cal.date(byAdding: .day, value: -(weekday - 1), to: today)!
        let start = cal.date(byAdding: .weekOfYear, value: -(weeks - 1), to: thisSunday)!
        return (0..<weeks).map { w in (0..<7).map { d in cal.date(byAdding: .day, value: w * 7 + d, to: start)! } }
    }

    private func monthLabel(index: Int, all: [[Date]]) -> String {
        // No label in the first column or too close to the right edge to fit.
        guard index > 0, index <= all.count - 3, let first = all[index].first else { return "" }
        let cal = Calendar.current
        let changed = cal.component(.month, from: first) != cal.component(.month, from: all[index - 1][0])
        return changed ? first.formatted(.dateTime.month(.abbreviated)) : ""
    }

    static func dayLabel(_ day: Date) -> String {
        day.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day().year())
    }
}

/// Claude Code activity (messages per day), in Claude orange.
struct ActivityHeatmap: View {
    let summary: ActivitySummary
    static let claudeOrange = Color(red: 0.85, green: 0.47, blue: 0.34)
    static let palette: [Color] = [Color.white.opacity(0.06), claudeOrange.opacity(0.3), claudeOrange.opacity(0.5),
                                   claudeOrange.opacity(0.75), claudeOrange]

    var body: some View {
        let t = thresholds()
        ContributionGrid(level: { day in level(summary.days[day]?.messages ?? 0, t) },
                         tooltip: tooltip, palette: Self.palette)
    }

    private func tooltip(_ day: Date) -> String {
        let a = summary.days[day] ?? DayActivity()
        let date = ContributionGrid.dayLabel(day)
        if a.messages == 0 { return "\(date): no Claude activity" }
        var s = "\(date): \(a.messages.formatted()) messages · \(a.sessions) session\(a.sessions == 1 ? "" : "s") · \(a.toolCalls.formatted()) tool calls"
        if a.tokens > 0 { s += " · \(StatsFormat.tokens(a.tokens)) tokens" }
        return s
    }

    /// Quartiles over active days, so the colours adapt to how much Claude is used.
    private func thresholds() -> [Int] {
        let counts = summary.days.values.map(\.messages).filter { $0 > 0 }.sorted()
        guard !counts.isEmpty else { return [1, 2, 3] }
        func q(_ p: Double) -> Int { counts[min(counts.count - 1, Int(Double(counts.count) * p))] }
        return [q(0.25), q(0.5), q(0.75)]
    }

    private func level(_ messages: Int, _ t: [Int]) -> Int {
        if messages == 0 { return 0 }
        if messages <= t[0] { return 1 }
        if messages <= t[1] { return 2 }
        if messages <= t[2] { return 3 }
        return 4
    }
}

/// GitHub contributions, using GitHub's own quartile levels and dark-mode greens.
struct GitHubHeatmap: View {
    let calendar: GitHubCalendar
    static let palette: [Color] = [
        Color.white.opacity(0.06),
        Color(red: 0x0e / 255, green: 0x44 / 255, blue: 0x29 / 255),
        Color(red: 0x00 / 255, green: 0x6d / 255, blue: 0x32 / 255),
        Color(red: 0x26 / 255, green: 0xa6 / 255, blue: 0x41 / 255),
        Color(red: 0x39 / 255, green: 0xd3 / 255, blue: 0x53 / 255),
    ]

    var body: some View {
        ContributionGrid(level: { calendar.days[$0]?.level ?? 0 }, tooltip: { day in
            let n = calendar.days[day]?.count ?? 0
            return "\(ContributionGrid.dayLabel(day)): \(n == 0 ? "No" : n.formatted()) contribution\(n == 1 ? "" : "s")"
        }, palette: Self.palette)
    }
}

enum StatsFormat {
    static func tokens(_ n: Int) -> String {
        switch n {
        case 1_000_000_000...: return String(format: "%.1fB", Double(n) / 1e9)
        case 1_000_000...: return String(format: "%.1fM", Double(n) / 1e6)
        case 1_000...: return String(format: "%.1fK", Double(n) / 1e3)
        default: return "\(n)"
        }
    }

    /// "claude-opus-5-5" -> "Opus 5.5"
    static func modelName(_ id: String) -> String {
        let parts = id.replacingOccurrences(of: "claude-", with: "").split(separator: "-")
        guard let family = parts.first else { return id }
        let version = parts.dropFirst().prefix { $0.allSatisfy(\.isNumber) && $0.count <= 2 }.joined(separator: ".")
        return family.prefix(1).uppercased() + family.dropFirst() + (version.isEmpty ? "" : " \(version)")
    }
}

/// Home-screen activity section: Claude heatmap, GitHub contributions, then summary tiles.
struct ActivitySection: View {
    @EnvironmentObject var activity: ActivityService
    @EnvironmentObject var github: GitHubService
    /// Stats tiles are collapsed by default; remembered per user.
    @AppStorage("ade.home.showClaudeStats") private var showStats = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let s = activity.summary, !s.days.isEmpty {
                claudeLabel(s)
                if showStats {
                    stats(s)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }
                ActivityHeatmap(summary: s)
            } else if activity.loading {
                Text("Loading activity…").font(.system(size: 12)).foregroundStyle(.tertiary)
            } else {
                Text("No Claude Code activity found yet (~/.claude/stats-cache.json).")
                    .font(.system(size: 12)).foregroundStyle(.tertiary)
            }

            githubChart
                .padding(.top, 6)
        }
        .onAppear {
            activity.refresh()
            github.refresh()
        }
    }

    /// "Claude Code  19,060 messages since Apr 2026 · 13-day streak        Stats ▸"
    private func claudeLabel(_ s: ActivitySummary) -> some View {
        HStack(spacing: 6) {
            Text("Claude Code").font(.system(size: 12, weight: .semibold))
            Text(claudeDetail(s)).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
            Spacer()
            Button {
                withAnimation(.easeOut(duration: 0.18)) { showStats.toggle() }
            } label: {
                HStack(spacing: 4) {
                    Text("Stats").font(.system(size: 11, weight: .medium))
                    Image(systemName: "chevron.right")
                        .font(.system(size: 8.5, weight: .bold))
                        .rotationEffect(.degrees(showStats ? 90 : 0))
                }
            }
            .buttonStyle(HoverButtonStyle(padding: 4))
            .foregroundStyle(.secondary)
            .help(showStats ? "Hide Claude Code stats" : "Show Claude Code stats")
        }
    }

    private func claudeDetail(_ s: ActivitySummary) -> String {
        var text = "\(s.totalMessages.formatted()) messages since \(s.firstSessionDate?.formatted(.dateTime.month(.abbreviated).year()) ?? "you started")"
        if s.currentStreak > 1 { text += " · \(s.currentStreak)-day streak" }
        return text
    }

    private func chartLabel(_ title: String, detail: String, url: URL? = nil) -> some View {
        HStack(spacing: 6) {
            Text(title).font(.system(size: 12, weight: .semibold))
            Text(detail).font(.system(size: 11)).foregroundStyle(.secondary)
            Spacer()
            if let url {
                Link(destination: url) {
                    Image(systemName: "arrow.up.right.square").font(.system(size: 11))
                }
                .foregroundStyle(.secondary)
                .help("Open on GitHub")
            }
        }
    }

    @ViewBuilder private var githubChart: some View {
        if let cal = github.calendar {
            chartLabel("GitHub", detail: "@\(cal.login) · \(cal.total.formatted()) contributions in the last year",
                       url: URL(string: "https://github.com/\(cal.login)"))
            GitHubHeatmap(calendar: cal)
        } else if let error = github.error {
            chartLabel("GitHub", detail: "")
            Text(error).font(.system(size: 12)).foregroundStyle(.tertiary)
        } else {
            chartLabel("GitHub", detail: "loading contributions…")
        }
    }

    @ViewBuilder private func stats(_ s: ActivitySummary) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 104), spacing: 8)], alignment: .leading, spacing: 8) {
            tile("Sessions", s.totalSessions.formatted())
            tile("Messages", s.totalMessages.formatted())
            tile("Active days", "\(s.activeDays)")
            tile("Current streak", "\(s.currentStreak) day\(s.currentStreak == 1 ? "" : "s")")
            tile("Longest streak", "\(s.longestStreak) day\(s.longestStreak == 1 ? "" : "s")")
            if let best = s.mostActiveDay {
                tile("Most active day", best.date.formatted(.dateTime.month(.abbreviated).day()))
            }
            if let model = s.favoriteModel {
                tile("Favorite model", StatsFormat.modelName(model))
            }
            if s.totalTokens > 0 {
                tile("Tokens", StatsFormat.tokens(s.totalTokens))
            }
        }
        if let first = s.firstSessionDate {
            Text("Claude stats since \(first.formatted(.dateTime.month(.wide).day().year())) · from Claude Code's /stats data")
                .font(.system(size: 10.5)).foregroundStyle(.tertiary)
        }
    }

    private func tile(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(.system(size: 13.5, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.7)
            Text(label).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 9).padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.045)))
    }
}
