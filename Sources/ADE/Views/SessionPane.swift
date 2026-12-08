import AppKit
import SwiftUI

/// Hosts a session's terminal. The terminal NSView is owned by `TerminalManager`, so
/// swapping sessions just re-parents views; processes keep running in the background.
struct TerminalHost: NSViewRepresentable {
    @EnvironmentObject var store: AppStore
    let sessionId: UUID

    final class Container: NSView {
        override var isFlipped: Bool { true }
    }

    func makeNSView(context: Context) -> Container {
        let c = Container()
        c.wantsLayer = true
        return c
    }

    func updateNSView(_ container: Container, context: Context) {
        guard let s = store.session(sessionId), let ws = store.workspace(s.workspaceId), !ws.creating else { return }
        let term = store.terminals.view(for: s, in: ws)
        if term.superview !== container {
            container.subviews.forEach { $0.removeFromSuperview() }
            term.removeFromSuperview()
            term.frame = container.bounds
            term.autoresizingMask = [.width, .height]
            container.addSubview(term)
            DispatchQueue.main.async {
                if store.overlay == nil { container.window?.makeFirstResponder(term) }
            }
        }
    }
}

struct SessionPane: View {
    @EnvironmentObject var store: AppStore
    let workspace: Workspace
    let session: Session

    var body: some View {
        VStack(spacing: 0) {
            SessionTabStrip(workspace: workspace, selected: session.id)
            ZStack {
                if workspace.creating {
                    VStack(spacing: 12) {
                        Spinner(color: store.color(for: workspace.projectId), size: 26, lineWidth: 2.5)
                        Text("Creating worktree \(workspace.worktreeName ?? "")…")
                            .font(.system(size: 13, weight: .medium))
                        Text("git worktree add -b \(workspace.branch ?? "") .claude/worktrees/\(workspace.worktreeName ?? "")")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.tertiary)
                    }
                } else {
                    TerminalHost(sessionId: session.id)
                        .id(session.id)
                        .padding(.leading, 14)
                        .padding(.top, 6)
                        .padding(.bottom, 4)
                    if session.status == .exited {
                        exitedBanner
                    }
                }
            }
        }
    }

    private var exitedBanner: some View {
        VStack {
            Spacer()
            HStack(spacing: 12) {
                Image(systemName: "stop.circle").foregroundStyle(.secondary)
                Text(session.kind == .claude ? "Claude exited." : "Shell exited.")
                    .font(.system(size: 12, weight: .medium))
                Spacer()
                Button(session.kind == .claude && session.hasConversation ? "Resume conversation" : "Restart") {
                    store.restartSession(session.id)
                }
                .keyboardShortcut(.defaultAction)
                Button("Close") { store.closeSession(session.id) }
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 10).fill(Theme.panel.opacity(0.95)))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.hairline))
            .padding(16)
        }
    }
}

/// Tabs for every session in the current workspace (+ new session menu).
struct SessionTabStrip: View {
    @EnvironmentObject var store: AppStore
    let workspace: Workspace
    let selected: UUID

    var body: some View {
        let color = store.color(for: workspace.projectId)
        HStack(spacing: 2) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 2) {
                    ForEach(store.sessions(in: workspace.id)) { s in
                        tab(s, color: color)
                    }
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            Menu {
                Button("New Claude Session  ⌘T") { store.newSession(in: workspace.id) }
                Button("New Shell  ⇧⌘T") { store.newSession(in: workspace.id, kind: .shell) }
                if !workspace.isWorktree {
                    Button("New Worktree…  ⇧⌘N") { store.overlay = .newWorktree(workspace.projectId) }
                }
            } label: {
                Image(systemName: "plus").font(.system(size: 10, weight: .semibold))
            } primaryAction: {
                store.newSession(in: workspace.id)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .foregroundStyle(.secondary)
            .padding(.horizontal, 6)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .frame(height: 32)
    }

    private func tab(_ s: Session, color: Color) -> some View {
        let isSelected = s.id == selected
        return HStack(spacing: 6) {
            StatusIcon(status: s.status, size: 10)
            Text(s.title)
                .font(.system(size: 12, weight: isSelected ? .medium : .regular))
                .lineLimit(1)
                .foregroundStyle(isSelected ? .primary : .secondary)
        }
        .padding(.horizontal, 8)
        .frame(height: 28)
        .background(
            RoundedRectangle(cornerRadius: 6).fill(s.status == .finished ? Theme.green.opacity(0.14) : .clear)
        )
        .overlay(alignment: .bottom) {
            if isSelected {
                Capsule().fill(color).frame(height: 2).padding(.horizontal, 6)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { store.select(s.id) }
        .contextMenu {
            Button("Restart") { store.restartSession(s.id) }
            Button("Close", role: .destructive) { Dialogs.confirmCloseSession(s, store: store) }
        }
    }
}

/// Project • branch on the left, calendar + pane toggles on the right.
struct TopBar: View {
    @EnvironmentObject var store: AppStore
    @EnvironmentObject var calendar: CalendarService

    var body: some View {
        HStack(spacing: 14) {
            if let ws = store.selectedWorkspace {
                HStack(spacing: 6) {
                    Circle().fill(store.color(for: ws.projectId)).frame(width: 6, height: 6)
                    Text(store.displayName(of: ws)).font(.system(size: 12, weight: .semibold))
                }
                gitInfo(ws)
            } else {
                Text("Home").font(.system(size: 12, weight: .semibold))
            }
            Spacer()
            UsageGauge()
            if let event = calendar.nextEvent {
                Button { store.select(nil) } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "calendar").font(.system(size: 10))
                        Text(event.title).fontWeight(.medium).lineLimit(1)
                        Text(event.relativeLabel).foregroundStyle(.secondary)
                    }
                    .font(.system(size: 11.5))
                    .foregroundStyle(event.isSoon ? Theme.red : .primary.opacity(0.85))
                }
                .buttonStyle(.plain)
                .help(event.detail)
            }
            HStack(spacing: 2) {
                if store.selectedWorkspace != nil {
                    Button { store.toggleFilePane() } label: { Image(systemName: "sidebar.right") }
                        .help("Toggle viewer (⇧⌘V)")
                }
                Button { store.overlay = store.overlay == .todos ? nil : .todos } label: { Image(systemName: "checklist") }
                    .help("To-dos (⌘J)")
            }
            .buttonStyle(HoverButtonStyle(padding: 4))
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
        }
        .padding(.leading, store.sidebarVisible ? 16 : 84)
        .padding(.trailing, 12)
        .frame(height: 38)
    }

    @ViewBuilder
    private func gitInfo(_ ws: Workspace) -> some View {
        if let status = store.gitStatus[ws.id] {
            HStack(spacing: 10) {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.triangle.branch").font(.system(size: 10))
                    Text(status.branch)
                }
                if status.unmerged > 0 {
                    Text("\(status.unmerged) unmerged").foregroundStyle(Theme.violet)
                }
                if status.ahead > 0 { Text("↑\(status.ahead)") }
                if status.behind > 0 { Text("↓\(status.behind)") }
                if status.changes > 0 {
                    HStack(spacing: 3) {
                        Image(systemName: "pencil").font(.system(size: 9))
                        Text("\(status.changes)")
                    }
                    .help("\(status.changes) changed files")
                }
            }
            .font(.system(size: 11.5))
            .foregroundStyle(.secondary)
        }
    }
}
