import Foundation

/// To-do list, plus starting a Claude agent for a to-do (in a new worktree or a project).
extension AppStore {
    func todos(in groupId: UUID) -> [TodoItem] {
        todos.filter { $0.groupId == groupId && !$0.done && $0.sessionId == nil }
    }

    /// To-dos with an agent working on them.
    var inProgressTodos: [TodoItem] { todos.filter { !$0.done && $0.sessionId != nil } }

    var completedTodos: [TodoItem] {
        todos.filter(\.done).sorted { ($0.doneAt ?? .distantPast) > ($1.doneAt ?? .distantPast) }
    }

    func addTodo(_ text: String, groupId: UUID = TodoGroup.todayId, dueDate: Date? = nil) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        let group = todoGroups.contains { $0.id == groupId } ? groupId : TodoGroup.todayId
        todos.append(TodoItem(text: t, groupId: group, dueDate: dueDate.map { Calendar.current.startOfDay(for: $0) }))
    }

    func setDueDate(_ id: UUID, _ date: Date?) {
        guard let i = todos.firstIndex(where: { $0.id == id }) else { return }
        todos[i].dueDate = date.map { Calendar.current.startOfDay(for: $0) }
    }

    /// Open to-dos due today or earlier, overdue first.
    var dueTodos: [TodoItem] {
        todos.filter(\.isDueTodayOrEarlier).sorted { ($0.dueDate ?? .distantPast) < ($1.dueDate ?? .distantPast) }
    }

    func toggleTodo(_ id: UUID) {
        guard let i = todos.firstIndex(where: { $0.id == id }) else { return }
        todos[i].done.toggle()
        todos[i].doneAt = todos[i].done ? Date() : nil
    }

    func updateTodo(_ id: UUID, text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let i = todos.firstIndex(where: { $0.id == id }) else { return }
        if t.isEmpty { todos.remove(at: i) } else { todos[i].text = t }
    }

    func moveTodo(_ id: UUID, to groupId: UUID) {
        guard let i = todos.firstIndex(where: { $0.id == id }) else { return }
        todos[i].groupId = groupId
        todos[i].sessionId = nil
    }

    func deleteTodo(_ id: UUID) { todos.removeAll { $0.id == id } }

    func clearCompletedTodos() { todos.removeAll(where: \.done) }

    func addTodoGroup(_ raw: String) {
        var name = raw.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        var emoji = ""
        if let first = name.first, first.unicodeScalars.first?.properties.isEmojiPresentation == true {
            emoji = String(first)
            name = name.dropFirst().trimmingCharacters(in: .whitespaces)
        }
        // Keep "This evening" last.
        let group = TodoGroup(name: name.isEmpty ? "Group" : name, emoji: emoji)
        if let evening = todoGroups.firstIndex(where: { $0.id == TodoGroup.eveningId }) {
            todoGroups.insert(group, at: evening)
        } else {
            todoGroups.append(group)
        }
    }

    func renameTodoGroup(_ id: UUID, to name: String) {
        guard let i = todoGroups.firstIndex(where: { $0.id == id }), !name.isEmpty else { return }
        todoGroups[i].name = name
    }

    func deleteTodoGroup(_ id: UUID) {
        guard id != TodoGroup.todayId, id != TodoGroup.eveningId else { return }
        for i in todos.indices where todos[i].groupId == id { todos[i].groupId = TodoGroup.todayId }
        todoGroups.removeAll { $0.id == id }
    }

    func toggleGroupCollapsed(_ id: UUID) {
        guard let i = todoGroups.firstIndex(where: { $0.id == id }) else { return }
        todoGroups[i].collapsed.toggle()
    }

    /// Starts a Claude agent for a to-do. Git projects get a fresh worktree (so parallel agents
    /// never race) unless `mainCheckout` is set; other folders get a session in place.
    func startAgent(forTodo todoId: UUID, in entry: PickerEntry, mainCheckout: Bool) {
        guard let todo = todos.first(where: { $0.id == todoId }) else { return }
        let prompt = todo.text
        var sessionId: UUID?

        func start(in ws: Workspace) {
            if ws.isWorktree || mainCheckout || !Git.isRepository(ws.path) {
                sessionId = newSession(in: ws.id, kind: .claude, prompt: prompt, focus: false)?.id
            } else {
                let name = prompt.split(whereSeparator: { $0.isWhitespace }).prefix(5).joined(separator: " ")
                sessionId = createWorktree(projectId: ws.projectId, name: name, prompt: prompt, focus: false)
            }
        }

        switch entry {
        case .workspace(let ws):
            start(in: ws)
        case .directory(let d):
            if let ws = ensureWorkspace(path: d.path) { start(in: ws) }
        case .path(let p):
            if let ws = ensureWorkspace(path: p) { start(in: ws) }
        case .newProject(let name):
            // A brand-new repo has no commits, so it can't have worktrees yet.
            if let ws = createProjectFolder(named: name) {
                sessionId = newSession(in: ws.id, kind: .claude, prompt: prompt, focus: false)?.id
            }
        }
        if let sessionId, let i = todos.firstIndex(where: { $0.id == todoId }) {
            todos[i].sessionId = sessionId
        }
    }

    /// Plain-text list for `ade todo.list`.
    var todoListText: String {
        var lines: [String] = []
        for g in todoGroups {
            let items = todos(in: g.id)
            guard !items.isEmpty else { continue }
            lines.append("\(g.emoji.isEmpty ? "" : g.emoji + " ")\(g.name)")
            lines += items.map { "  [ ] \($0.text)" + ($0.dueLabel.map { " (due \($0))" } ?? "") }
        }
        let progress = inProgressTodos
        if !progress.isEmpty {
            lines.append("In progress")
            lines += progress.map { t in
                let s = session(t.sessionId)
                return "  [~] \(t.text)" + (s.map { "  (agent: \($0.title), \($0.status.label.lowercased()))" } ?? "")
            }
        }
        return lines.isEmpty ? "The to-do list is empty." : lines.joined(separator: "\n")
    }
}
