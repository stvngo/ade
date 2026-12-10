import Combine
import EventKit
import Foundation

/// Two-way sync between ADE's to-dos and one Apple Reminders list (default: "ADE"),
/// so to-dos show up on your phone and reminders added there show up in ADE.
///
/// * Local → Reminders: every change to `store.todos` is diffed against the last snapshot and
///   pushed (create / update / complete / delete).
/// * Reminders → local: on EventKit change notifications and every 2 minutes, reminders in the
///   list are merged in. A reminder wins only if it was modified after the to-do was last synced.
final class RemindersSync: ObservableObject {
    @Published private(set) var authorized = false
    @Published private(set) var denied = false
    @Published private(set) var lists: [ReminderList] = []
    @Published private(set) var lastSync: Date?
    @Published private(set) var lastError: String?

    struct ReminderList: Identifiable, Hashable {
        var id: String
        var title: String
    }

    private let ek = EKEventStore()
    private weak var store: AppStore?
    private var snapshot: [UUID: TodoItem] = [:]
    private var applyingRemote = false
    private var creating = Set<UUID>()
    /// Reminders ADE just created but hasn't recorded on their to-do yet (merges skip them).
    private var unlinkedReminderIds = Set<String>()
    private var cancellables = Set<AnyCancellable>()
    private var timer: Timer?

    private var enabled: Bool { (store?.settings.syncReminders ?? false) && authorized }

    func start(store: AppStore) {
        guard self.store == nil else { return }
        self.store = store
        snapshot = Dictionary(store.todos.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        refreshAuthorization()

        store.$todos
            .dropFirst()
            .sink { [weak self] todos in self?.localChanged(todos) }
            .store(in: &cancellables)
        store.$settings
            .map(\.syncReminders)
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] on in if on { self?.enable() } }
            .store(in: &cancellables)
        NotificationCenter.default.publisher(for: .EKEventStoreChanged, object: ek)
            .debounce(for: .seconds(0.7), scheduler: RunLoop.main)
            .sink { [weak self] _ in self?.pull() }
            .store(in: &cancellables)
        timer = Timer.scheduledTimer(withTimeInterval: 120, repeats: true) { [weak self] _ in self?.pull() }

        if enabled {
            loadLists()
            pushUnlinked()
            pull()
        }
    }

    private func refreshAuthorization() {
        let status = EKEventStore.authorizationStatus(for: .reminder)
        authorized = status == .fullAccess
        denied = status == .denied || status == .restricted
    }

    /// Asks for Reminders access (first time) and does a full sync.
    func enable() {
        guard Bundle.main.object(forInfoDictionaryKey: "NSRemindersFullAccessUsageDescription") != nil else {
            lastError = "Reminders sync needs the bundled ADE.app (./scripts/bundle.sh)."
            return
        }
        if authorized { afterAuthorization(); return }
        ek.requestFullAccessToReminders { [weak self] granted, _ in
            DispatchQueue.main.async {
                guard let self else { return }
                self.authorized = granted
                self.denied = !granted
                if granted {
                    self.afterAuthorization()
                } else {
                    self.lastError = "Reminders access was denied. Enable ADE in System Settings › Privacy & Security › Reminders."
                }
            }
        }
    }

    private func afterAuthorization() {
        lastError = nil
        loadLists()
        _ = targetList()
        pushUnlinked()
        pull()
    }

    func loadLists() {
        guard authorized else { return }
        lists = ek.calendars(for: .reminder)
            .map { ReminderList(id: $0.calendarIdentifier, title: $0.title) }
            .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }

    /// Switching lists: to-dos are copied into the new list (the old list is left as is).
    func switchList(to id: String) {
        guard let store, store.settings.remindersListId != id else { return }
        store.settings.remindersListId = id
        applyingRemote = true
        for i in store.todos.indices { store.todos[i].reminderId = nil; store.todos[i].syncedAt = nil }
        applyingRemote = false
        pushUnlinked()
        pull()
    }

    /// The synced list: the chosen one, else an existing "ADE" list, else a new "ADE" list.
    private func targetList() -> EKCalendar? {
        guard let store, authorized else { return nil }
        if let id = store.settings.remindersListId, let cal = ek.calendar(withIdentifier: id) { return cal }
        if let existing = ek.calendars(for: .reminder).first(where: { $0.title == "ADE" }) {
            store.settings.remindersListId = existing.calendarIdentifier
            return existing
        }
        let cal = EKCalendar(for: .reminder, eventStore: ek)
        cal.title = "ADE"
        cal.source = ek.defaultCalendarForNewReminders()?.source
            ?? ek.sources.first { $0.sourceType == .calDAV }
            ?? ek.sources.first { $0.sourceType == .local }
        do {
            try ek.saveCalendar(cal, commit: true)
            store.settings.remindersListId = cal.calendarIdentifier
            loadLists()
            return cal
        } catch {
            lastError = "Couldn't create the “ADE” list (\(error.localizedDescription)); using your default list."
            let fallback = ek.defaultCalendarForNewReminders()
            store.settings.remindersListId = fallback?.calendarIdentifier
            return fallback
        }
    }

    // MARK: - Local → Reminders

    private func localChanged(_ todos: [TodoItem]) {
        defer { snapshot = Dictionary(todos.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a }) }
        guard !applyingRemote, enabled, let list = targetList() else { return }
        var links: [UUID: String] = [:]

        for t in todos {
            let old = snapshot[t.id]
            if let rid = t.reminderId {
                guard let old, old.text != t.text || old.done != t.done || old.dueDate != t.dueDate,
                      let reminder = ek.calendarItem(withIdentifier: rid) as? EKReminder else { continue }
                apply(t, to: reminder)
                if save(reminder) { links[t.id] = rid }
            } else if !t.done, !creating.contains(t.id) {
                let reminder = EKReminder(eventStore: ek)
                reminder.calendar = list
                apply(t, to: reminder)
                if save(reminder) {
                    creating.insert(t.id)
                    unlinkedReminderIds.insert(reminder.calendarItemIdentifier)
                    links[t.id] = reminder.calendarItemIdentifier
                }
            }
        }
        let current = Set(todos.map(\.id))
        for (id, old) in snapshot where !current.contains(id) {
            if let rid = old.reminderId, let reminder = ek.calendarItem(withIdentifier: rid) as? EKReminder {
                do { try ek.remove(reminder, commit: true) } catch { lastError = error.localizedDescription }
            }
        }
        if !links.isEmpty { link(links) }
    }

    /// Creates reminders for open to-dos that aren't linked yet (first sync, list switch).
    private func pushUnlinked() {
        guard enabled, let store, let list = targetList() else { return }
        var links: [UUID: String] = [:]
        for t in store.todos where t.reminderId == nil && !t.done && !creating.contains(t.id) {
            let reminder = EKReminder(eventStore: ek)
            reminder.calendar = list
            apply(t, to: reminder)
            if save(reminder) {
                creating.insert(t.id)
                unlinkedReminderIds.insert(reminder.calendarItemIdentifier)
                links[t.id] = reminder.calendarItemIdentifier
            }
        }
        if !links.isEmpty { link(links) }
    }

    /// Records reminder ids on to-dos (outside the publisher callback that triggered the push).
    private func link(_ links: [UUID: String]) {
        DispatchQueue.main.async { [weak self] in
            guard let self, let store = self.store else { return }
            var todos = store.todos
            let now = Date()
            for i in todos.indices {
                guard let rid = links[todos[i].id] else { continue }
                todos[i].reminderId = rid
                todos[i].syncedAt = now
            }
            self.applyingRemote = true
            store.todos = todos
            self.applyingRemote = false
            for id in links.keys { self.creating.remove(id) }
            self.unlinkedReminderIds.subtract(links.values)
            self.lastSync = now
        }
    }

    private func apply(_ t: TodoItem, to reminder: EKReminder) {
        reminder.title = t.text
        reminder.isCompleted = t.done
        if let due = t.dueDate {
            reminder.dueDateComponents = Calendar.current.dateComponents([.year, .month, .day], from: due)
        } else {
            reminder.dueDateComponents = nil
        }
    }

    private func save(_ reminder: EKReminder) -> Bool {
        do {
            try ek.save(reminder, commit: true)
            return true
        } catch {
            lastError = "Couldn't save to Reminders: \(error.localizedDescription)"
            return false
        }
    }

    // MARK: - Reminders → local

    private struct Remote {
        var id: String
        var title: String
        var done: Bool
        var due: Date?
        var modified: Date
    }

    func pull() {
        guard enabled, let list = targetList() else { return }
        let predicate = ek.predicateForReminders(in: [list])
        ek.fetchReminders(matching: predicate) { [weak self] reminders in
            let remote = (reminders ?? []).map { r in
                Remote(id: r.calendarItemIdentifier, title: r.title ?? "", done: r.isCompleted,
                       due: r.dueDateComponents.flatMap { Calendar.current.date(from: $0) }.map { Calendar.current.startOfDay(for: $0) },
                       modified: r.lastModifiedDate ?? r.creationDate ?? .distantPast)
            }
            DispatchQueue.main.async { self?.merge(remote) }
        }
    }

    private func merge(_ remote: [Remote]) {
        guard let store, enabled else { return }
        var todos = store.todos
        var index: [String: Int] = [:]
        for (i, t) in todos.enumerated() { if let rid = t.reminderId { index[rid] = i } }
        var seen = Set<String>()
        var changed = false

        for r in remote where !unlinkedReminderIds.contains(r.id) {
            seen.insert(r.id)
            if let i = index[r.id] {
                guard r.modified > (todos[i].syncedAt ?? .distantPast).addingTimeInterval(1) else { continue }
                if !r.title.isEmpty, todos[i].text != r.title { todos[i].text = r.title }
                if todos[i].done != r.done { todos[i].done = r.done; todos[i].doneAt = r.done ? Date() : nil }
                if todos[i].dueDate != r.due { todos[i].dueDate = r.due }
                todos[i].syncedAt = r.modified
                changed = true
            } else if !r.done, !r.title.isEmpty {
                todos.append(TodoItem(text: r.title, groupId: TodoGroup.todayId, dueDate: r.due,
                                      reminderId: r.id, syncedAt: r.modified))
                changed = true
            }
        }
        // Linked to-dos whose reminder left the list: deleted on the phone → delete here;
        // moved to another list → unlink.
        for i in todos.indices.reversed() {
            guard let rid = todos[i].reminderId, !seen.contains(rid), !creating.contains(todos[i].id) else { continue }
            if ek.calendarItem(withIdentifier: rid) == nil { todos.remove(at: i) } else { todos[i].reminderId = nil }
            changed = true
        }
        if changed {
            applyingRemote = true
            store.todos = todos
            applyingRemote = false
        }
        lastSync = Date()
    }
}
