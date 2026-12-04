import AppKit
import SwiftUI

struct SidebarView: View {
    @EnvironmentObject var store: AppStore

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Color.clear.frame(height: 40) // traffic lights

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 14) {
                    homeRow
                    ForEach(store.projects) { project in
                        ProjectGroup(project: project)
                    }
                    if store.projects.isEmpty {
                        Text("Open a project with ⌘P")
                            .font(.system(size: 12))
                            .foregroundStyle(.tertiary)
                            .padding(.leading, 12)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 12)
            }

            footer
        }
    }

    private var homeRow: some View {
        Button { store.select(nil) } label: {
            HStack(spacing: 7) {
                Image(systemName: "house").font(.system(size: 11))
                Text("Home").font(.system(size: 12, weight: .medium))
                Spacer()
            }
            .foregroundStyle(store.selectedSessionId == nil ? .primary : .secondary)
            .padding(.horizontal, 8).padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 6)
                .fill(store.selectedSessionId == nil ? Color.white.opacity(0.07) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var footer: some View {
        HStack(spacing: 2) {
            Button { store.overlay = .projectSearch } label: {
                Image(systemName: "folder.badge.plus")
            }.help("Open project (⌘P)")
            Button { store.overlay = store.overlay == .todos ? nil : .todos } label: {
                Image(systemName: "checklist")
            }.help("To-dos (⌘J)")
            Spacer()
            let review = store.sessions.filter { $0.status == .finished || $0.status == .needsInput }.count
            if review > 0 {
                Button { store.selectNextNeedingAttention() } label: {
                    HStack(spacing: 4) {
                        Circle().fill(Theme.green).frame(width: 6, height: 6)
                        Text("\(review) to review").font(.system(size: 11))
                    }
                }.help("Jump to the next finished session (⌘⇧R)")
            }
            Button { NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil) } label: {
                Image(systemName: "gearshape")
            }.help("Settings (⌘,)")
        }
        .buttonStyle(HoverButtonStyle(padding: 5))
        .font(.system(size: 12))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .overlay(alignment: .top) { Theme.hairline.frame(height: 1) }
    }
}

// MARK: - Project group

private struct ProjectGroup: View {
    @EnvironmentObject var store: AppStore
    let project: Project

    var body: some View {
        let color = store.color(for: project.id)
        HStack(alignment: .top, spacing: 7) {
            RoundedRectangle(cornerRadius: 1.5)
                .fill(color.opacity(isActiveProject ? 0.9 : 0.35))
                .frame(width: 2.5)
            VStack(alignment: .leading, spacing: 6) {
                if let root = store.rootWorkspace(of: project.id) {
                    WorkspaceSection(workspace: root, color: color)
                }
                ForEach(store.worktrees(of: project.id)) { wt in
                    WorkspaceSection(workspace: wt, color: color)
                        .padding(.top, 4)
                }
            }
        }
    }

    private var isActiveProject: Bool { store.selectedProject?.id == project.id }
}

private struct WorkspaceSection: View {
    @EnvironmentObject var store: AppStore
    let workspace: Workspace
    let color: Color
    @State private var hover = false

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            header
            ForEach(store.sessions(in: workspace.id)) { session in
                SessionRow(session: session)
            }
        }
    }

    private var header: some View {
        HStack(spacing: 6) {
            if workspace.creating {
                Spinner(color: color, size: 11)
            } else {
                Image(systemName: workspace.isWorktree ? "arrow.triangle.branch" : "folder.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(workspace.isWorktree ? Color.secondary : color)
            }
            Text(store.displayName(of: workspace))
                .font(.system(size: 12, weight: .semibold))
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 2)
            if hover && !workspace.creating {
                Menu {
                    menuItems
                } label: {
                    Image(systemName: "plus").font(.system(size: 10, weight: .semibold))
                } primaryAction: {
                    store.newSession(in: workspace.id)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("New Claude session (click) — more options (hold)")
            }
        }
        .foregroundStyle(.primary.opacity(0.9))
        .padding(.horizontal, 4)
        .frame(height: 22)
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .contextMenu { menuItems }
    }

    @ViewBuilder private var menuItems: some View {
        Button("New Claude Session") { store.newSession(in: workspace.id) }
        Button("New Shell") { store.newSession(in: workspace.id, kind: .shell) }
        if !workspace.isWorktree {
            Button("New Worktree…") { store.overlay = .newWorktree(workspace.projectId) }
        }
        Divider()
        Button("Open File in Viewer…") {
            if let first = store.sessions(in: workspace.id).first { store.select(first.id) }
            store.overlay = .filePicker
        }
        Button("Reveal in Finder") { store.revealInFinder(workspace.path) }
        Button("Copy Path") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(workspace.path, forType: .string)
        }
        Divider()
        if workspace.isWorktree {
            Button("Remove Worktree…", role: .destructive) { Dialogs.confirmRemoveWorktree(workspace, store: store) }
        } else {
            Button("Close Project", role: .destructive) { Dialogs.confirmCloseProject(workspace.projectId, store: store) }
        }
    }
}

// MARK: - Session row

struct SessionRow: View {
    @EnvironmentObject var store: AppStore
    let session: Session
    @State private var hover = false
    @State private var rowFrame: CGRect = .zero
    @State private var hoverTask: DispatchWorkItem?
    @State private var renaming = false
    @State private var draftTitle = ""

    private var selected: Bool { store.selectedSessionId == session.id }
    private var review: Bool { session.status == .finished }

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            StatusIcon(status: session.status, size: 13)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 2) {
                if renaming {
                    TextField("Title", text: $draftTitle)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12, weight: .semibold))
                        .onSubmit { store.renameSession(session.id, to: draftTitle); renaming = false }
                        .onExitCommand { renaming = false }
                } else {
                    HStack(spacing: 4) {
                        if session.kind == .shell {
                            Image(systemName: "terminal").font(.system(size: 9)).foregroundStyle(.secondary)
                        }
                        Text(session.title)
                            .font(.system(size: 12, weight: .semibold))
                            .lineLimit(1)
                    }
                }
                if let summary = session.summary {
                    Text("✓ " + Transcript.oneLine(summary, limit: 80))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    HStack(spacing: 6) {
                        Text(session.status.label)
                            .foregroundStyle(Theme.statusColor(session.status))
                        Text(session.statusSince.shortElapsed)
                            .foregroundStyle(.tertiary)
                    }
                    .font(.system(size: 10.5, weight: .medium))
                }
            }
            Spacer(minLength: 0)
            if hover {
                Button { Dialogs.confirmCloseSession(session, store: store) } label: {
                    Image(systemName: "xmark").font(.system(size: 9, weight: .semibold))
                }
                .buttonStyle(HoverButtonStyle(padding: 3))
                .foregroundStyle(.secondary)
                .help("Close session")
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 7)
                .fill(review ? Theme.green.opacity(0.13)
                      : selected ? Color.white.opacity(0.085)
                      : hover ? Color.white.opacity(0.04) : .clear)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7)
                .stroke(review ? Theme.green.opacity(0.45) : .clear, lineWidth: 1)
        )
        .contentShape(Rectangle())
        .onTapGesture { store.hoverCard = nil; store.select(session.id) }
        .background(GeometryReader { geo in
            Color.clear
                .onAppear { rowFrame = geo.frame(in: .named("main")) }
                .onChange(of: geo.frame(in: .named("main"))) { _, f in rowFrame = f }
        })
        .onHover { h in
            hover = h
            hoverTask?.cancel()
            if h {
                // Show the summary card after a short dwell. It's drawn in the main window
                // (not a popover) so it never takes keyboard focus from the terminal.
                let id = session.id
                let task = DispatchWorkItem { store.hoverCard = (id, rowFrame) }
                hoverTask = task
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.7, execute: task)
            } else if store.hoverCard?.id == session.id {
                store.hoverCard = nil
            }
        }
        .contextMenu {
            Button("Rename…") { draftTitle = session.title; renaming = true }
            Button("Restart") { store.restartSession(session.id) }
            if session.status == .finished || session.status == .needsInput {
                Button("Mark as Reviewed") { store.setStatus(session.id, .idle) }
            }
            Divider()
            Button("Close Session", role: .destructive) { Dialogs.confirmCloseSession(session, store: store) }
        }
    }
}

/// The hover card: what you asked, what it did.
struct SessionCard: View {
    @EnvironmentObject var store: AppStore
    let session: Session

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(session.title).font(.system(size: 13, weight: .semibold))
                Spacer()
                Text("\(session.status.label.lowercased()) · \(session.statusSince.shortAgo)")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            if let ws = store.workspace(session.workspaceId) {
                Text(store.displayName(of: ws) + (ws.branch.map { "  ·  \($0)" } ?? ""))
                    .font(.system(size: 11)).foregroundStyle(.tertiary)
            }
            if let prompt = session.lastPrompt {
                row(icon: "text.bubble", label: "You asked", text: prompt)
            }
            if let summary = session.summary {
                row(icon: "checkmark.circle", label: "Did", text: summary)
            }
            if session.lastPrompt == nil && session.summary == nil {
                Text("No activity yet.").font(.system(size: 12)).foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .frame(width: 380)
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

    private func row(icon: String, label: String, text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon).font(.system(size: 11)).foregroundStyle(.secondary).frame(width: 14)
            Text(label).font(.system(size: 11.5)).foregroundStyle(.secondary).frame(width: 64, alignment: .leading)
            Text(String(text.prefix(500)))
                .font(.system(size: 12))
                .lineLimit(7)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - Dialogs

enum Dialogs {
    static func confirmCloseSession(_ session: Session, store: AppStore) {
        if session.kind == .claude && store.terminals.isRunning(session.id) {
            let alert = NSAlert()
            alert.messageText = "Close “\(session.title)”?"
            alert.informativeText = session.status.isBusy
                ? "Claude is still working. Closing ends the process. The conversation can be resumed with `claude --resume \(session.claudeSessionId)`."
                : "This ends the claude process. The conversation can be resumed later with `claude --resume`."
            alert.addButton(withTitle: "Close")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        store.closeSession(session.id)
    }

    static func confirmRemoveWorktree(_ ws: Workspace, store: AppStore) {
        let alert = NSAlert()
        alert.messageText = "Remove worktree “\(ws.worktreeName ?? "")”?"
        alert.informativeText = "Runs `git worktree remove` on \(ws.path.abbreviatingHome) and closes its sessions. The branch \(ws.branch ?? "") is kept."
        alert.addButton(withTitle: "Remove")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        do {
            try store.removeWorktree(ws.id, force: false)
        } catch {
            let force = NSAlert()
            force.messageText = "Git refused to remove the worktree"
            force.informativeText = "\(error.localizedDescription)\n\nForce removal discards uncommitted changes in the worktree."
            force.addButton(withTitle: "Force Remove")
            force.addButton(withTitle: "Cancel")
            force.alertStyle = .critical
            guard force.runModal() == .alertFirstButtonReturn else { return }
            do { try store.removeWorktree(ws.id, force: true) } catch {
                store.errorMessage = error.localizedDescription
            }
        }
    }

    static func confirmCloseProject(_ projectId: UUID, store: AppStore) {
        guard let p = store.project(projectId) else { return }
        let alert = NSAlert()
        alert.messageText = "Close project “\(p.name)”?"
        alert.informativeText = "Ends all of its sessions. Worktrees stay on disk."
        alert.addButton(withTitle: "Close Project")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        store.closeProject(projectId)
    }
}
