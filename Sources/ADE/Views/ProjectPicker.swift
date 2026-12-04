import AppKit
import SwiftUI

/// One row in a project picker.
enum PickerEntry: Identifiable, Hashable {
    case workspace(Workspace)
    case directory(DirectoryCandidate)
    case path(String)
    case newProject(String)

    var id: String {
        switch self {
        case .workspace(let w): return "ws:" + w.id.uuidString
        case .directory(let d): return "dir:" + d.path
        case .path(let p): return "path:" + p
        case .newProject(let n): return "new:" + n
        }
    }
}

/// Builds the entries for a query: open projects / worktrees first, then directories on disk.
enum PickerModel {
    static func entries(store: AppStore, query: String, allowNewProject: Bool, limit: Int = 9) -> [PickerEntry] {
        let q = query.trimmingCharacters(in: .whitespaces)
        var scored: [(PickerEntry, Int, Date)] = []

        if q.hasPrefix("/") || q.hasPrefix("~") {
            let p = q.expandingTilde
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: p, isDirectory: &isDir), isDir.boolValue {
                return [.path(p)]
            }
        }

        let openPaths = Set(store.workspaces.map(\.path))
        for ws in store.orderedWorkspaces where !ws.creating {
            let name = store.displayName(of: ws)
            guard let s = ProjectScanner.score(name, query: q) else { continue }
            let last = store.sessions(in: ws.id).map(\.statusSince).max()
                ?? store.project(ws.projectId)?.lastOpened ?? .distantPast
            scored.append((.workspace(ws), s + 2000, last))
        }
        for c in store.directoryCandidates where !openPaths.contains(c.path) {
            guard let s = ProjectScanner.score(c.name, query: q) else { continue }
            scored.append((.directory(c), s + (c.isGit ? 50 : 0), c.modified))
        }
        var result: [PickerEntry]
        if q.isEmpty {
            // Open projects by recency, then folders by recency.
            result = scored.sorted { a, b in
                if (a.1 >= 2000) != (b.1 >= 2000) { return a.1 >= 2000 }
                return a.2 > b.2
            }.map(\.0)
        } else {
            result = scored.sorted { a, b in a.1 == b.1 ? a.2 > b.2 : a.1 > b.1 }.map(\.0)
        }
        result = Array(result.prefix(limit))
        if allowNewProject, !q.isEmpty, !q.hasPrefix("/"), !q.hasPrefix("~"),
           !store.directoryCandidates.contains(where: { $0.name.lowercased() == q.lowercased() }),
           !store.projects.contains(where: { $0.name.lowercased() == q.lowercased() }) {
            result.append(.newProject(q))
        }
        return result
    }
}

/// Search field + keyboard-navigable list of projects.
struct ProjectPickerList: View {
    @EnvironmentObject var store: AppStore
    @Binding var query: String
    var placeholder: String
    var allowNewProject: Bool
    var showsSearchIcon = true
    var limit = 9
    /// (entry, alternate) — alternate is true when ⌥ is held.
    var onChoose: (PickerEntry, Bool) -> Void
    var onCancel: () -> Void

    @State private var selection = 0
    @FocusState private var focused: Bool

    private var entries: [PickerEntry] {
        PickerModel.entries(store: store, query: query, allowNewProject: allowNewProject, limit: limit)
    }

    var body: some View {
        let items = entries
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                if showsSearchIcon {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                }
                TextField(placeholder, text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: showsSearchIcon ? 17 : 13))
                    .focused($focused)
                    .onSubmit { choose(items, alternate: NSEvent.modifierFlags.contains(.option)) }
                    .onExitCommand { onCancel() }
                    .onChange(of: query) { selection = 0 }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, showsSearchIcon ? 12 : 8)

            VStack(spacing: 1) {
                ForEach(Array(items.enumerated()), id: \.element.id) { idx, entry in
                    row(entry, selected: idx == selection)
                        .onTapGesture { selection = idx; choose(items, alternate: NSEvent.modifierFlags.contains(.option)) }
                        .onHover { if $0 { selection = idx } }
                }
                if items.isEmpty {
                    Text(store.directoryCandidates.isEmpty ? "Scanning folders…" : "No matches")
                        .font(.system(size: 12)).foregroundStyle(.tertiary)
                        .padding(.horizontal, 14).padding(.vertical, 8)
                }
            }
            .padding(.horizontal, 6)
        }
        .arrowKeys(up: { move(-1, count: currentCount) }, down: { move(1, count: currentCount) })
        .onAppear {
            focused = true
            if store.directoryCandidates.isEmpty { store.refreshDirectoryCandidates() }
        }
    }

    /// Read at key-press time (the monitor closure outlives a single render).
    private var currentCount: Int { entries.count }

    private func move(_ delta: Int, count: Int) {
        guard count > 0 else { return }
        selection = (selection + delta + count) % count
    }

    private func choose(_ items: [PickerEntry], alternate: Bool) {
        guard !items.isEmpty else { return }
        onChoose(items[min(selection, items.count - 1)], alternate)
    }

    @ViewBuilder
    private func row(_ entry: PickerEntry, selected: Bool) -> some View {
        HStack(spacing: 8) {
            switch entry {
            case .workspace(let ws):
                Circle().fill(store.color(for: ws.projectId)).frame(width: 6, height: 6)
                highlighted(store.displayName(of: ws))
                Text("open").font(.system(size: 11)).foregroundStyle(.tertiary)
                Spacer()
                Text(lastActivity(ws).shortAgo).font(.system(size: 11)).foregroundStyle(.tertiary)
            case .directory(let d):
                Color.clear.frame(width: 6, height: 6)
                highlighted(d.name)
                Text(d.parentLabel).font(.system(size: 11)).foregroundStyle(.tertiary)
                if d.isGit {
                    Image(systemName: "arrow.triangle.branch").font(.system(size: 9)).foregroundStyle(.tertiary)
                }
                Spacer()
                Text(d.modified.shortAgo).font(.system(size: 11)).foregroundStyle(.tertiary)
            case .path(let p):
                Image(systemName: "folder").font(.system(size: 11)).foregroundStyle(.secondary)
                Text(p.abbreviatingHome).font(.system(size: 13, weight: .medium))
                Spacer()
            case .newProject(let name):
                Image(systemName: "plus.circle").font(.system(size: 11)).foregroundStyle(Theme.violet)
                Text("New project “\(name.slugified)”").font(.system(size: 13, weight: .medium))
                Text("in \((store.settings.workspaceRoots.first ?? "~").abbreviatingHome)")
                    .font(.system(size: 11)).foregroundStyle(.tertiary)
                Spacer()
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 28)
        .background(RoundedRectangle(cornerRadius: 6).fill(selected ? Color.white.opacity(0.09) : .clear))
        .contentShape(Rectangle())
    }

    private func lastActivity(_ ws: Workspace) -> Date {
        store.sessions(in: ws.id).map(\.statusSince).max() ?? store.project(ws.projectId)?.lastOpened ?? Date()
    }

    /// Bolds the matched part of the name.
    private func highlighted(_ name: String) -> some View {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        var attr = AttributedString(name)
        attr.font = .system(size: 13, weight: .medium)
        attr.foregroundColor = .primary.opacity(q.isEmpty ? 0.92 : 0.7)
        if !q.isEmpty, let range = name.lowercased().range(of: q),
           let lower = AttributedString.Index(range.lowerBound, within: attr),
           let upper = AttributedString.Index(range.upperBound, within: attr) {
            attr[lower..<upper].foregroundColor = .primary
            attr[lower..<upper].font = .system(size: 13, weight: .bold)
        }
        return Text(attr).lineLimit(1)
    }
}

// MARK: - Open project window

struct ProjectSearchPanel: View {
    @EnvironmentObject var store: AppStore
    @State private var query = ""

    var body: some View {
        FloatingPanel(width: 640) {
            VStack(spacing: 0) {
                ProjectPickerList(query: $query, placeholder: "Search projects and folders…",
                                  allowNewProject: true, limit: 10,
                                  onChoose: { entry, alternate in open(entry, shell: alternate) },
                                  onCancel: { store.overlay = nil })
                    .padding(.bottom, 6)
                HStack(spacing: 14) {
                    Button { browse() } label: {
                        Label("Open folder…", systemImage: "folder").font(.system(size: 12, weight: .medium))
                            .lineLimit(1).fixedSize()
                    }
                    .buttonStyle(HoverButtonStyle(padding: 4))
                    Text((store.settings.workspaceRoots.first ?? "~").abbreviatingHome)
                        .font(.system(size: 11)).foregroundStyle(.tertiary).lineLimit(1)
                    Spacer()
                    KeyHint(keys: "↑↓", label: "Move")
                    KeyHint(keys: "↩", label: "Open")
                    KeyHint(keys: "⌥↩", label: "Shell")
                    KeyHint(keys: "⌘O", label: "Browse")
                    KeyHint(keys: "esc", label: "Cancel")
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .overlay(alignment: .top) { Theme.hairline.frame(height: 1) }
            }
        }
        .onAppear { store.refreshDirectoryCandidates() }
    }

    private func open(_ entry: PickerEntry, shell: Bool) {
        let kind: SessionKind = shell ? .shell : .claude
        switch entry {
        case .workspace(let ws):
            if shell { store.newSession(in: ws.id, kind: .shell) }
            else if let s = store.sessions(in: ws.id).first(where: { $0.id == ws.activeSessionId }) ?? store.sessions(in: ws.id).first {
                store.select(s.id)
            } else { store.newSession(in: ws.id) }
        case .directory(let d): store.openProject(path: d.path, kind: kind)
        case .path(let p): store.openProject(path: p, kind: kind)
        case .newProject(let name):
            if let ws = store.createProjectFolder(named: name) { store.newSession(in: ws.id, kind: kind) }
        }
        store.overlay = nil
    }

    private func browse() {
        store.overlay = nil
        Dialogs.browseForProject(store: store)
    }
}

extension Dialogs {
    static func browseForProject(store: AppStore) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Open Project"
        panel.directoryURL = URL(fileURLWithPath: (store.settings.workspaceRoots.first ?? "~").expandingTilde)
        if panel.runModal() == .OK, let url = panel.url {
            store.openProject(path: url.path)
        }
    }
}

// MARK: - New worktree

struct NewWorktreePanel: View {
    @EnvironmentObject var store: AppStore
    let projectId: UUID
    @State private var name = ""
    @State private var prompt = ""
    @FocusState private var focus: Field?
    enum Field { case name, prompt }

    var body: some View {
        FloatingPanel(width: 520) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.triangle.branch").foregroundStyle(store.color(for: projectId))
                    Text("New worktree in \(store.project(projectId)?.name ?? "")")
                        .font(.system(size: 13, weight: .semibold))
                }
                TextField("Name (e.g. quit-confirm)", text: $name)
                    .textFieldStyle(.plain)
                    .font(.system(size: 15))
                    .focused($focus, equals: .name)
                    .onSubmit { focus = .prompt }
                TextField("What should Claude do? (optional)", text: $prompt, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .lineLimit(2...6)
                    .focused($focus, equals: .prompt)
                    .onSubmit { create() }
                Text(name.isEmpty ? " " : "Branch worktree-\(name.slugified) · .claude/worktrees/\(name.slugified)")
                    .font(.system(size: 11)).foregroundStyle(.tertiary)
                HStack {
                    Spacer()
                    Button("Cancel") { store.overlay = nil }.keyboardShortcut(.cancelAction)
                    Button("Create") { create() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(name.slugified.isEmpty && prompt.isEmpty)
                }
            }
            .padding(18)
        }
        .onAppear { focus = .name }
    }

    private func create() {
        let n = name.slugified.isEmpty ? Transcript.titleFromPrompt(prompt) : name
        guard !n.slugified.isEmpty else { return }
        store.overlay = nil
        store.createWorktree(projectId: projectId, name: n, prompt: prompt.isEmpty ? nil : prompt, focus: true)
    }
}
