import SwiftUI

struct MainView: View {
    @EnvironmentObject var store: AppStore

    var body: some View {
        ZStack {
            background
            HStack(spacing: 0) {
                if store.sidebarVisible {
                    SidebarView()
                        .frame(width: 262)
                        .background(Color.black.opacity(0.12))
                    Theme.hairline.frame(width: 1)
                }
                VStack(spacing: 0) {
                    TopBar()
                    content
                }
            }
            hoverCardLayer
            usageCardLayer
            overlayLayer
        }
        .coordinateSpace(name: "main")
        .ignoresSafeArea()
        .preferredColorScheme(.dark)
        .alert("ADE", isPresented: Binding(get: { store.errorMessage != nil },
                                          set: { if !$0 { store.errorMessage = nil } })) {
            Button("OK") { store.errorMessage = nil }
        } message: {
            Text(store.errorMessage ?? "")
        }
    }

    /// Blur of what's behind the window + a dark tint (opacity configurable in Settings).
    private var background: some View {
        ZStack {
            VisualEffectView(material: .underWindowBackground, blending: .behindWindow)
            Theme.windowTint.opacity(store.settings.windowOpacity)
        }
        .ignoresSafeArea()
    }

    @ViewBuilder private var content: some View {
        if let session = store.selectedSession, let ws = store.workspace(session.workspaceId) {
            if ws.filePaneVisible && !ws.openFiles.isEmpty {
                HSplitView {
                    SessionPane(workspace: ws, session: session)
                        .frame(minWidth: 380, maxWidth: .infinity)
                    FilePane(workspace: ws)
                        .frame(minWidth: 340, maxWidth: .infinity)
                }
            } else {
                SessionPane(workspace: ws, session: session)
            }
        } else {
            HomeView()
        }
    }

    /// Plan-usage card under the top bar while the usage gauge is hovered.
    @ViewBuilder private var usageCardLayer: some View {
        if store.usageCardVisible && store.overlay == nil {
            VStack {
                HStack {
                    Spacer()
                    UsageHoverCard()
                }
                Spacer()
            }
            .padding(.top, 40)
            .padding(.trailing, 12)
            .allowsHitTesting(false)
            .transition(.opacity)
        }
    }

    /// The sidebar's hover card ("You asked" / "Did"), drawn beside the hovered row.
    @ViewBuilder private var hoverCardLayer: some View {
        if let card = store.hoverCard, store.sidebarVisible, store.overlay == nil, let s = store.session(card.id) {
            GeometryReader { geo in
                SessionCard(session: s)
                    .fixedSize()
                    .offset(x: 262 + 8, y: min(max(card.frame.minY - 6, 40), geo.size.height - 260))
            }
            .allowsHitTesting(false)
            .transition(.opacity)
        }
    }

    @ViewBuilder private var overlayLayer: some View {
        if let overlay = store.overlay {
            ZStack(alignment: .top) {
                Color.black.opacity(0.28)
                    .ignoresSafeArea()
                    .onTapGesture { store.overlay = nil }
                Group {
                    switch overlay {
                    case .todos: TodoPanel()
                    case .projectSearch: ProjectSearchPanel()
                    case .filePicker: FilePickerPanel()
                    case .newWorktree(let pid): NewWorktreePanel(projectId: pid)
                    }
                }
                .padding(.top, overlay == .todos ? 50 : 110)
                .padding(.bottom, 30)
            }
            .transition(.opacity)
        }
    }
}
