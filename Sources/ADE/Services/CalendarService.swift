import AppKit
import EventKit
import SwiftUI

struct CalendarEvent: Identifiable, Hashable {
    var id: String
    var title: String
    var start: Date
    var end: Date
    var isAllDay: Bool
    var location: String?
    var calendarName: String
    var color: NSColor

    var isSoon: Bool {
        let t = start.timeIntervalSinceNow
        return t > -60 && t < 15 * 60
    }

    var isNow: Bool { start <= Date() && end > Date() }

    /// "today", "in 12m", "now", "3:00 PM", "tomorrow"
    var relativeLabel: String {
        if isAllDay { return Calendar.current.isDateInToday(start) ? "today" : CalendarService.dayFormatter.string(from: start) }
        if isNow { return "now" }
        let t = start.timeIntervalSinceNow
        if t > 0 && t < 3600 { return "in \(Int(t / 60) + 1)m" }
        if Calendar.current.isDateInToday(start) { return CalendarService.timeFormatter.string(from: start) }
        if Calendar.current.isDateInTomorrow(start) { return "tomorrow" }
        return CalendarService.dayFormatter.string(from: start)
    }

    var timeRange: String {
        if isAllDay { return "All day" }
        return "\(CalendarService.timeFormatter.string(from: start)) – \(CalendarService.timeFormatter.string(from: end))"
    }

    var detail: String {
        var s = "\(title)\n\(timeRange)"
        if let location, !location.isEmpty { s += "\n\(location)" }
        return s + "\n\(calendarName)"
    }
}

/// Read-only access to Apple Calendar via EventKit.
final class CalendarService: ObservableObject {
    @Published private(set) var authorized = false
    @Published private(set) var denied = false
    @Published private(set) var today: [CalendarEvent] = []
    @Published private(set) var upcoming: [CalendarEvent] = []

    private let store = EKEventStore()
    private var timer: Timer?

    static let timeFormatter: DateFormatter = {
        let f = DateFormatter(); f.timeStyle = .short; f.dateStyle = .none; return f
    }()
    static let dayFormatter: DateFormatter = {
        let f = DateFormatter(); f.setLocalizedDateFormatFromTemplate("EEE MMM d"); return f
    }()

    /// The next (or current) timed event today, else the first all-day event.
    var nextEvent: CalendarEvent? {
        let timed = today.filter { !$0.isAllDay && $0.end > Date() }
        return timed.first ?? today.first { $0.isAllDay }
    }

    init() {
        refreshAuthorization()
        NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: store, queue: .main) { [weak self] _ in
            self?.reload()
        }
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in self?.reload() }
    }

    private func refreshAuthorization() {
        let status = EKEventStore.authorizationStatus(for: .event)
        authorized = status == .fullAccess
        denied = status == .denied || status == .restricted
        if authorized { reload() }
    }

    func requestAccess() {
        // EventKit needs the Info.plist usage string, which only exists in the bundled .app.
        guard Bundle.main.object(forInfoDictionaryKey: "NSCalendarsFullAccessUsageDescription") != nil else {
            denied = true
            return
        }
        store.requestFullAccessToEvents { [weak self] granted, _ in
            DispatchQueue.main.async {
                self?.authorized = granted
                self?.denied = !granted
                if granted { self?.reload() }
            }
        }
    }

    func reload() {
        guard authorized else { return }
        let cal = Calendar.current
        let startOfDay = cal.startOfDay(for: Date())
        today = events(from: startOfDay, to: cal.date(byAdding: .day, value: 1, to: startOfDay)!)
        upcoming = events(from: Date(), to: cal.date(byAdding: .day, value: 7, to: startOfDay)!)
    }

    func events(from start: Date, to end: Date) -> [CalendarEvent] {
        guard authorized else { return [] }
        let predicate = store.predicateForEvents(withStart: start, end: end, calendars: nil)
        return store.events(matching: predicate)
            .sorted { a, b in
                if a.isAllDay != b.isAllDay { return a.isAllDay }
                return a.startDate < b.startDate
            }
            .map { e in
                CalendarEvent(id: e.eventIdentifier ?? UUID().uuidString,
                              title: e.title ?? "(No title)",
                              start: e.startDate, end: e.endDate, isAllDay: e.isAllDay,
                              location: e.location, calendarName: e.calendar.title,
                              color: e.calendar.color ?? .systemBlue)
            }
    }

    /// Plain-text agenda for `ade calendar [days]`.
    func agendaText(days: Int) -> String {
        guard authorized else {
            return "ADE doesn't have calendar access. Ask the user to click “Connect Calendar” on ADE's Home screen."
        }
        let cal = Calendar.current
        let start = cal.startOfDay(for: Date())
        let end = cal.date(byAdding: .day, value: max(1, days), to: start)!
        let list = events(from: start, to: end)
        if list.isEmpty { return "No events in the next \(days) day(s)." }
        var lines: [String] = []
        var currentDay: Date?
        for e in list {
            let day = cal.startOfDay(for: e.start)
            if day != currentDay {
                currentDay = day
                let f = DateFormatter(); f.dateStyle = .full
                lines.append("\n" + f.string(from: day))
            }
            var line = "  \(e.timeRange)  \(e.title)"
            if let loc = e.location, !loc.isEmpty { line += "  @ \(loc)" }
            line += "  [\(e.calendarName)]"
            lines.append(line)
        }
        return lines.joined(separator: "\n").trimmingCharacters(in: .newlines)
    }
}
