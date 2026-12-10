import AppKit
import SwiftUI

/// The to-do overlay (⌘J). Swipe a to-do left (or use its ✦ button) to start an agent for it.
struct TodoPanel: View {
    @EnvironmentObject var store: AppStore
    /// The to-do whose "Start agent in…" picker is open.
    @State private var pickerFor: UUID?
    @State private var pickerQuery = ""
    @State private var showCompleted = false
    @State private var newGroup = ""
    @State private var addingGroup = false

    var body: some View {
        FloatingPanel(width: 700) {
            VStack(spacing: 0) {
                // Size to the content; scroll only when it no longer fits the window.
                ViewThatFits(in: .vertical) {
                    sections
                    ScrollView { sections }
                }
                footer
            }
        }
        .onExitCommand { if pickerFor != nil { pickerFor = nil } else { store.overlay = nil } }
    }

    // MARK: Sections

    private var sections: some View {
        VStack(alignment: .leading, spacing: 18) {
            ForEach(store.todoGroups) { group in
                groupSection(group)
            }
            inProgressSection
            completedSection
            newGroupRow
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 24)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func header(_ title: String, emoji: String, count: Int, isToday: Bool = false, group: TodoGroup? = nil) -> some View {
        HStack(spacing: 7) {
            if isToday {
                Image(systemName: "star.fill").font(.system(size: 12)).foregroundStyle(Color.yellow)
            } else if !emoji.isEmpty {
                Text(emoji).font(.system(size: 13))
            }
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(isToday ? .primary : .secondary)
            Text("\(count)").font(.system(size: 11)).foregroundStyle(.tertiary)
            Theme.hairline.frame(height: 1).padding(.leading, 6)
            if let group {
                Button { store.toggleGroupCollapsed(group.id) } label: {
                    Image(systemName: group.collapsed ? "chevron.right" : "chevron.down").font(.system(size: 9, weight: .semibold))
                }
                .buttonStyle(HoverButtonStyle(padding: 3))
                .foregroundStyle(.tertiary)
            }
        }
        .contextMenu {
            if let group, group.id != TodoGroup.todayId, group.id != TodoGroup.eveningId {
                Button("Delete Group (moves to-dos to Today)", role: .destructive) { store.deleteTodoGroup(group.id) }
            }
        }
    }

    private func groupSection(_ group: TodoGroup) -> some View {
        let items = store.todos(in: group.id)
        return VStack(alignment: .leading, spacing: 2) {
            header(group.name, emoji: group.emoji, count: items.count, isToday: group.id == TodoGroup.todayId, group: group)
                .padding(.bottom, 4)
            if !group.collapsed {
                ForEach(items) { item in
                    todoRow(item)
                }
                NewTodoField(groupId: group.id)
            }
        }
    }

    @ViewBuilder private var inProgressSection: some View {
        let items = store.inProgressTodos
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                header("In progress", emoji: "", count: items.count).padding(.bottom, 4)
                ForEach(items) { item in todoRow(item) }
            }
        }
    }

    @ViewBuilder private var completedSection: some View {
        let done = store.completedTodos
        if !done.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Button { showCompleted.toggle() } label: {
                        HStack(spacing: 5) {
                            Image(systemName: showCompleted ? "chevron.down" : "chevron.right").font(.system(size: 9, weight: .semibold))
                            Text("\(done.count) completed").font(.system(size: 12))
                        }
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.tertiary)
                    Spacer()
                    if showCompleted {
                        Button("Clear") { store.clearCompletedTodos() }
                            .buttonStyle(HoverButtonStyle(padding: 3))
                            .font(.system(size: 11)).foregroundStyle(.tertiary)
                    }
                }
                if showCompleted {
                    ForEach(done.prefix(30)) { item in todoRow(item) }
                }
            }
        }
    }

    private var newGroupRow: some View {
        HStack {
            if addingGroup {
                TextField("Group name (start with an emoji to use it as the icon)", text: $newGroup)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .onSubmit { store.addTodoGroup(newGroup); newGroup = ""; addingGroup = false }
                    .onExitCommand { addingGroup = false }
            } else {
                Button { addingGroup = true } label: {
                    Label("New group", systemImage: "plus").font(.system(size: 12))
                }
                .buttonStyle(HoverButtonStyle(padding: 3))
                .foregroundStyle(.tertiary)
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 14) {
            Image(systemName: "hand.draw").font(.system(size: 11)).foregroundStyle(.tertiary)
            Text("Swipe a to-do left to start an agent").font(.system(size: 11)).foregroundStyle(.tertiary)
            Spacer()
            KeyHint(keys: "↩", label: "new worktree")
            KeyHint(keys: "⌥↩", label: "main checkout")
            KeyHint(keys: "⌘J", label: "close")
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 9)
        .overlay(alignment: .top) { Theme.hairline.frame(height: 1) }
    }

    // MARK: Rows

    @ViewBuilder
    private func todoRow(_ item: TodoItem) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            TodoRow(item: item, pickerOpen: pickerFor == item.id) {
                pickerQuery = ""
                withAnimation(.easeOut(duration: 0.15)) { pickerFor = pickerFor == item.id ? nil : item.id }
            }
            if pickerFor == item.id {
                VStack(alignment: .leading, spacing: 0) {
                    ProjectPickerList(query: $pickerQuery, placeholder: "Start agent in…",
                                      allowNewProject: true, showsSearchIcon: false, limit: 8,
                                      onChoose: { entry, alternate in
                                          store.startAgent(forTodo: item.id, in: entry, mainCheckout: alternate)
                                          pickerFor = nil
                                      },
                                      onCancel: { pickerFor = nil })
                    HStack(spacing: 12) {
                        KeyHint(keys: "↩", label: "worktree for this to-do")
                        KeyHint(keys: "⌥↩", label: "in main checkout")
                        KeyHint(keys: "esc", label: "cancel")
                    }
                    .padding(.horizontal, 12).padding(.vertical, 8)
                }
                .padding(.bottom, 4)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color.black.opacity(0.18)))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.hairline))
                .padding(.leading, 26)
                .padding(.vertical, 4)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }
}

/// One to-do: checkbox, editable text, linked agent, swipe-left gesture.
private struct TodoRow: View {
    @EnvironmentObject var store: AppStore
    let item: TodoItem
    let pickerOpen: Bool
    var onStartAgent: () -> Void

    @State private var offset: CGFloat = 0
    @State private var hover = false
    @State private var editing = false
    @State private var draft = ""
    @State private var showDuePicker = false
    @State private var pickedDate = Date()

    private let threshold: CGFloat = 70

    var body: some View {
        ZStack(alignment: .trailing) {
            // Revealed behind the row while swiping.
            HStack(spacing: 6) {
                Image(systemName: "sparkles")
                Text("Start agent").font(.system(size: 12, weight: .semibold))
            }
            .foregroundStyle(Theme.violet)
            .opacity(Double(min(1, -offset / threshold)))
            .padding(.trailing, 12)

            content
                .offset(x: offset)
                .gesture(
                    DragGesture(minimumDistance: 12)
                        .onChanged { v in
                            guard abs(v.translation.width) > abs(v.translation.height) else { return }
                            offset = max(-140, min(0, v.translation.width))
                        }
                        .onEnded { v in
                            let trigger = v.translation.width < -threshold
                            withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { offset = 0 }
                            if trigger { onStartAgent() }
                        }
                )
        }
    }

    private var content: some View {
        HStack(spacing: 10) {
            Button { withAnimation(.easeOut(duration: 0.2)) { store.toggleTodo(item.id) } } label: {
                RoundedRectangle(cornerRadius: 4)
                    .stroke(pickerOpen ? Color.yellow : Color.secondary.opacity(0.6), lineWidth: 1.3)
                    .background(RoundedRectangle(cornerRadius: 4).fill(item.done ? Color.secondary.opacity(0.5) : .clear))
                    .overlay {
                        if item.done { Image(systemName: "checkmark").font(.system(size: 9, weight: .bold)) }
                    }
                    .frame(width: 15, height: 15)
            }
            .buttonStyle(.plain)

            if editing {
                TextField("To-do", text: $draft)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13.5))
                    .onSubmit { store.updateTodo(item.id, text: draft); editing = false }
                    .onExitCommand { editing = false }
            } else {
                Text(item.text)
                    .font(.system(size: 13.5))
                    .strikethrough(item.done)
                    .foregroundStyle(item.done ? .tertiary : .primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .onTapGesture(count: 2) { draft = item.text; editing = true }
            }

            if let s = store.session(item.sessionId) {
                Button { store.select(s.id) } label: {
                    HStack(spacing: 5) {
                        StatusIcon(status: s.status, size: 10)
                        Text(store.workspace(s.workspaceId).map { store.displayName(of: $0) } ?? s.title)
                            .font(.system(size: 11)).lineLimit(1)
                    }
                    .padding(.horizontal, 7).padding(.vertical, 2)
                    .background(Capsule().fill(Theme.statusColor(s.status).opacity(0.15)))
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Jump to the agent")
            }
            if let label = item.dueLabel, !item.done {
                Button { pickedDate = item.dueDate ?? Date(); showDuePicker = true } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "calendar").font(.system(size: 9))
                        Text(label).font(.system(size: 11, weight: .medium))
                    }
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Capsule().fill((item.isOverdue ? Theme.red : Theme.blue).opacity(0.15)))
                    .foregroundStyle(item.isOverdue ? Theme.red : Color.secondary)
                }
                .buttonStyle(.plain)
                .help(item.isOverdue ? "Overdue" : "Due date")
            }
            Spacer(minLength: 4)
            if hover && !item.done && !editing {
                Button { pickedDate = item.dueDate ?? Date(); showDuePicker = true } label: { Image(systemName: "calendar.badge.plus") }
                    .buttonStyle(HoverButtonStyle(padding: 3))
                    .foregroundStyle(.secondary)
                    .help("Set a due date")
                Button(action: onStartAgent) { Image(systemName: "sparkles") }
                    .buttonStyle(HoverButtonStyle(padding: 3))
                    .foregroundStyle(Theme.violet)
                    .help("Start an agent for this to-do")
                Button { store.deleteTodo(item.id) } label: { Image(systemName: "trash") }
                    .buttonStyle(HoverButtonStyle(padding: 3))
                    .foregroundStyle(.tertiary)
                    .help("Delete")
            }
        }
        .font(.system(size: 11))
        .padding(.horizontal, 6)
        .frame(height: 30)
        .background(RoundedRectangle(cornerRadius: 6).fill(hover || pickerOpen ? Color.white.opacity(0.05) : Color.clear))
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .popover(isPresented: $showDuePicker, arrowEdge: .trailing) {
            VStack(alignment: .leading, spacing: 10) {
                DatePicker("Due", selection: $pickedDate, displayedComponents: .date)
                    .datePickerStyle(.graphical)
                    .labelsHidden()
                HStack {
                    if item.dueDate != nil {
                        Button("Remove") { store.setDueDate(item.id, nil); showDuePicker = false }
                    }
                    Spacer()
                    Button("Set") { store.setDueDate(item.id, pickedDate); showDuePicker = false }
                        .keyboardShortcut(.defaultAction)
                }
                .controlSize(.small)
            }
            .padding(12)
        }
        .contextMenu {
            Button("Start Agent…", action: onStartAgent)
            Menu("Due") {
                Button("Today") { store.setDueDate(item.id, Date()) }
                Button("Tomorrow") { store.setDueDate(item.id, Calendar.current.date(byAdding: .day, value: 1, to: Date())) }
                Button("Next Week") {
                    let cal = Calendar.current
                    let nextMonday = cal.nextDate(after: Date(), matching: DateComponents(weekday: 2), matchingPolicy: .nextTime)
                    store.setDueDate(item.id, nextMonday)
                }
                Button("Pick a Date…") { pickedDate = item.dueDate ?? Date(); showDuePicker = true }
                if item.dueDate != nil {
                    Divider()
                    Button("Remove Due Date") { store.setDueDate(item.id, nil) }
                }
            }
            Button("Edit") { draft = item.text; editing = true }
            Menu("Move to") {
                ForEach(store.todoGroups) { g in
                    Button((g.emoji.isEmpty ? "" : g.emoji + " ") + g.name) { store.moveTodo(item.id, to: g.id) }
                }
            }
            Divider()
            Button("Delete", role: .destructive) { store.deleteTodo(item.id) }
        }
    }
}

/// "New to-do" input at the end of a group.
private struct NewTodoField: View {
    @EnvironmentObject var store: AppStore
    let groupId: UUID
    @State private var text = ""

    var body: some View {
        HStack(spacing: 10) {
            Color.clear.frame(width: 15, height: 15)
            TextField("New to-do", text: $text)
                .textFieldStyle(.plain)
                .font(.system(size: 13.5))
                .foregroundStyle(.primary)
                .onSubmit {
                    store.addTodo(text, groupId: groupId)
                    text = ""
                }
        }
        .padding(.horizontal, 6)
        .frame(height: 28)
    }
}
