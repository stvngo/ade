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

// MARK: - Activity heatmap (like Claude Code's /stats)

struct ActivityHeatmap: View {
    let summary: ActivitySummary
    private let gap: CGFloat = 3
    private let labelWidth: CGFloat = 28
    /// Measured width; cells scale to fill it (GitHub-style), between 8 and 16 pt.
    @State private var width: CGFloat = 760

    private var weeks: Int { max(10, min(53, Int((width - labelWidth - 6 + gap) / (8 + gap)))) }
    private var cell: CGFloat {
        min(16, max(8, (width - labelWidth - 6 + gap) / CGFloat(weeks) - gap))
    }
    static let claudeOrange = Color(red: 0.85, green: 0.47, blue: 0.34)

    var body: some View {
        let columns = buildColumns()
        let thresholds = levels()
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 6) {
                // Weekday labels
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
                            Text(monthLabel(column, index: idx, all: columns))
                                .font(.system(size: 9)).foregroundStyle(.tertiary)
                                .fixedSize()
                                .frame(width: cell, height: 12, alignment: .leading)
                            ForEach(column, id: \.self) { day in
                                cellView(day, thresholds: thresholds)
                            }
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
                ForEach(0..<5) { level in
                    RoundedRectangle(cornerRadius: 2.5).fill(color(level)).frame(width: cell, height: cell)
                }
                Text("More").font(.system(size: 9.5)).foregroundStyle(.tertiary)
            }
        }
    }

    @ViewBuilder
    private func cellView(_ day: Date, thresholds: [Int]) -> some View {
        let today = Calendar.current.startOfDay(for: Date())
        if day > today {
            Color.clear.frame(width: cell, height: cell)
        } else {
            let a = summary.days[day] ?? DayActivity()
            RoundedRectangle(cornerRadius: 2.5)
                .fill(color(level(a.messages, thresholds)))
                .overlay(RoundedRectangle(cornerRadius: 2.5).stroke(day == today ? Color.white.opacity(0.5) : .clear, lineWidth: 1))
                .frame(width: cell, height: cell)
                .help(tooltip(day, a))
        }
    }

    private func tooltip(_ day: Date, _ a: DayActivity) -> String {
        let date = day.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day().year())
        if a.messages == 0 { return "\(date): no activity" }
        var s = "\(date): \(a.messages.formatted()) messages · \(a.sessions) session\(a.sessions == 1 ? "" : "s") · \(a.toolCalls.formatted()) tool calls"
        if a.tokens > 0 { s += " · \(StatsFormat.tokens(a.tokens)) tokens" }
        return s
    }

    /// Columns of 7 days (Sunday first), oldest first, ending with the current week.
    private func buildColumns() -> [[Date]] {
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        let weekday = cal.component(.weekday, from: today) // 1 = Sunday
        let thisSunday = cal.date(byAdding: .day, value: -(weekday - 1), to: today)!
        let start = cal.date(byAdding: .weekOfYear, value: -(weeks - 1), to: thisSunday)!
        return (0..<weeks).map { w in
            (0..<7).map { d in cal.date(byAdding: .day, value: w * 7 + d, to: start)! }
        }
    }

    private func monthLabel(_ column: [Date], index: Int, all: [[Date]]) -> String {
        guard let first = column.first else { return "" }
        let cal = Calendar.current
        let month = cal.component(.month, from: first)
        // No label in the first column or too close to the right edge to fit.
        if index == 0 || index > all.count - 3 { return "" }
        let prev = cal.component(.month, from: all[index - 1][0])
        return month != prev ? first.formatted(.dateTime.month(.abbreviated)) : ""
    }

    /// Quartile thresholds over active days, so the colours adapt to how much Claude is used.
    private func levels() -> [Int] {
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

    private func color(_ level: Int) -> Color {
        switch level {
        case 0: return Color.white.opacity(0.06)
        case 1: return Self.claudeOrange.opacity(0.3)
        case 2: return Self.claudeOrange.opacity(0.5)
        case 3: return Self.claudeOrange.opacity(0.75)
        default: return Self.claudeOrange
        }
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

/// Home-screen activity section: heatmap + summary tiles.
struct ActivitySection: View {
    @EnvironmentObject var activity: ActivityService

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let s = activity.summary, !s.days.isEmpty {
                ActivityHeatmap(summary: s)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), spacing: 10)], alignment: .leading, spacing: 10) {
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
                    Text("Since \(first.formatted(.dateTime.month(.wide).day().year())) · from Claude Code's /stats data")
                        .font(.system(size: 10.5)).foregroundStyle(.tertiary)
                }
            } else if activity.loading {
                Text("Loading activity…").font(.system(size: 12)).foregroundStyle(.tertiary)
            } else {
                Text("No Claude Code activity found yet (~/.claude/stats-cache.json).")
                    .font(.system(size: 12)).foregroundStyle(.tertiary)
            }
        }
        .onAppear { activity.refresh() }
    }

    private func tile(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(value).font(.system(size: 15, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.7)
            Text(label).font(.system(size: 10.5)).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.045)))
    }
}
