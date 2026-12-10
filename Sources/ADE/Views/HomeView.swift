import SwiftUI

/// The landing screen: today's agenda, sessions to review, recent projects, shortcuts.
struct HomeView: View {
    @EnvironmentObject var store: AppStore
    @EnvironmentObject var calendar: CalendarService

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                header
                VStack(alignment: .leading, spacing: 10) {
                    sectionTitle("Activity", "square.grid.3x3.fill")
                    ActivitySection()
                }
                HStack(alignment: .top, spacing: 28) {
                    VStack(alignment: .leading, spacing: 28) {
                        reviewSection
                        projectsSection
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    VStack(alignment: .leading, spacing: 28) {
                        usageSection
                        agendaSection
                        shortcutsSection
                    }
                    .frame(width: 300, alignment: .leading)
                }
            }
            .padding(.horizontal, 48)
            .padding(.vertical, 36)
            .frame(maxWidth: 1100, alignment: .leading)
        }
    }

    private var greeting: String {
        let h = Calendar.current.component(.hour, from: Date())
        switch h {
        case 5..<12: return "Good morning"
        case 12..<17: return "Good afternoon"
        default: return "Good evening"
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(greeting).font(.system(size: 28, weight: .semibold))
            Text(Date().formatted(.dateTime.weekday(.wide).month(.wide).day()))
                .font(.system(size: 14)).foregroundStyle(.secondary)
        }
    }

    // MARK: Sections

    private func sectionTitle(_ title: String, _ icon: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon).font(.system(size: 11))
            Text(title.uppercased()).font(.system(size: 11, weight: .semibold)).kerning(0.6)
        }
        .foregroundStyle(.secondary)
    }

    @ViewBuilder private var reviewSection: some View {
        let attention = store.orderedSessions.filter { $0.status != .idle && $0.status != .exited }
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("Agents", "sparkles")
            if attention.isEmpty {
                Text(store.sessions.isEmpty ? "No agents yet. Open a project to start one." : "Nothing running. All agents are idle.")
                    .font(.system(size: 13)).foregroundStyle(.tertiary)
            }
            ForEach(attention) { s in
                Button { store.select(s.id) } label: {
                    HStack(spacing: 10) {
                        StatusIcon(status: s.status, size: 14)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(s.title).font(.system(size: 13, weight: .medium))
                            if let ws = store.workspace(s.workspaceId) {
                                Text(store.displayName(of: ws)).font(.system(size: 11)).foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        Text(s.status.label).font(.system(size: 11, weight: .medium))
                            .foregroundStyle(Theme.statusColor(s.status))
                    }
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.045)))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var projectsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                sectionTitle("Projects", "folder")
                Spacer()
                Button("Open…") { store.overlay = .projectSearch }
                    .buttonStyle(HoverButtonStyle(padding: 4))
                    .font(.system(size: 12)).foregroundStyle(.secondary)
            }
            let projects = store.projects.sorted { $0.lastOpened > $1.lastOpened }
            if projects.isEmpty {
                Button { store.overlay = .projectSearch } label: {
                    HStack {
                        Image(systemName: "plus")
                        Text("Open a project or folder")
                        Spacer()
                        KeyHint(keys: "⌘P")
                    }
                    .font(.system(size: 13))
                    .padding(12)
                    .background(RoundedRectangle(cornerRadius: 8).stroke(Theme.hairline, style: StrokeStyle(lineWidth: 1, dash: [4])))
                }
                .buttonStyle(.plain)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 190), spacing: 10)], spacing: 10) {
                ForEach(projects) { p in
                    Button { store.openProject(path: p.path) } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 6) {
                                Image(systemName: "folder.fill").foregroundStyle(store.color(for: p.id))
                                Text(p.name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                            }
                            Text(p.path.abbreviatingHome).font(.system(size: 11)).foregroundStyle(.tertiary)
                                .lineLimit(1).truncationMode(.head)
                            let count = store.workspaces.filter { $0.projectId == p.id }
                                .flatMap { store.sessions(in: $0.id) }.count
                            Text("\(count) session\(count == 1 ? "" : "s") · \(store.worktrees(of: p.id).count) worktree\(store.worktrees(of: p.id).count == 1 ? "" : "s")")
                                .font(.system(size: 11)).foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                        .background(RoundedRectangle(cornerRadius: 9).fill(Color.white.opacity(0.045)))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var usageSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("Usage", "gauge.with.dots.needle.33percent")
            UsageCard(showsSession: false)
                .padding(14)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.045)))
        }
    }

    private var agendaSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("Today", "calendar")
            if !calendar.authorized {
                VStack(alignment: .leading, spacing: 8) {
                    Text(calendar.denied
                         ? "Calendar access is off. Enable ADE in System Settings › Privacy & Security › Calendars (requires the bundled ADE.app)."
                         : "See today's events here and let agents read your calendar with `ade calendar`.")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if !calendar.denied {
                        Button("Connect Calendar") { calendar.requestAccess() }
                    }
                }
            } else if calendar.today.isEmpty && store.dueTodos.isEmpty {
                Text("No events today.").font(.system(size: 13)).foregroundStyle(.tertiary)
            } else {
                ForEach(calendar.today) { e in eventRow(e) }
            }
            dueTodosList
        }
    }

    private func eventRow(_ e: CalendarEvent) -> some View {
        let added = store.todos.contains { $0.text == e.title && !$0.done }
        return HStack(alignment: .top, spacing: 10) {
            RoundedRectangle(cornerRadius: 1.5).fill(Color(nsColor: e.color)).frame(width: 3, height: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(e.title).font(.system(size: 13, weight: .medium))
                    .foregroundStyle(e.end < Date() ? .secondary : .primary)
                Text(e.timeRange + (e.location.map { $0.isEmpty ? "" : " · \($0)" } ?? ""))
                    .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 4)
            Button {
                if !added { store.addTodo(e.title, dueDate: e.start) }
            } label: {
                Image(systemName: added ? "checkmark.circle" : "plus.circle")
                    .foregroundStyle(added ? Theme.green : .secondary)
            }
            .buttonStyle(HoverButtonStyle(padding: 3))
            .help(added ? "Already on your to-do list" : "Add as a to-do due \(e.relativeLabel)")
        }
        .opacity(e.end < Date() ? 0.55 : 1)
    }

    /// To-dos due today or overdue (overdue in red), with a checkbox and a jump to the agent.
    @ViewBuilder private var dueTodosList: some View {
        let due = store.dueTodos
        if !due.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("DUE").font(.system(size: 10, weight: .semibold)).kerning(0.5).foregroundStyle(.tertiary)
                    .padding(.top, calendar.today.isEmpty ? 0 : 6)
                ForEach(due) { t in
                    HStack(spacing: 9) {
                        Button { withAnimation(.easeOut(duration: 0.2)) { store.toggleTodo(t.id) } } label: {
                            RoundedRectangle(cornerRadius: 3.5)
                                .stroke(t.isOverdue ? Theme.red : Color.secondary.opacity(0.7), lineWidth: 1.3)
                                .frame(width: 13, height: 13)
                        }
                        .buttonStyle(.plain)
                        Text(t.text).font(.system(size: 12.5)).lineLimit(1)
                        Spacer(minLength: 4)
                        if let s = store.session(t.sessionId) {
                            Button { store.select(s.id) } label: { StatusIcon(status: s.status, size: 11) }
                                .buttonStyle(.plain).help("Jump to the agent")
                        }
                        Text(t.isOverdue ? (t.dueLabel ?? "") : "Today")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(t.isOverdue ? Theme.red : Color.secondary)
                    }
                }
            }
        }
    }

    private var shortcutsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle("Shortcuts", "keyboard")
            ForEach(Self.shortcuts, id: \.0) { keys, label in
                HStack {
                    Text(label).font(.system(size: 12)).foregroundStyle(.secondary)
                    Spacer()
                    KeyHint(keys: keys)
                }
            }
        }
    }

    static let shortcuts: [(String, String)] = [
        ("⌘P", "Open project"),
        ("⌘J", "To-dos"),
        ("⌘T", "New Claude session"),
        ("⇧⌘T", "New shell"),
        ("⇧⌘N", "New worktree"),
        ("⌘1…9", "Jump to session"),
        ("⌃⇥ / ⇧⌘]", "Next session"),
        ("⇧⌘R", "Next finished session"),
        ("⇧⌘V", "Toggle viewer"),
        ("⇧⌘E", "Open file in viewer"),
        ("⌘\\", "Toggle sidebar"),
        ("⌘0", "Home"),
    ]
}
