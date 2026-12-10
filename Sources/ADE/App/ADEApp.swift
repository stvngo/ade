import AppKit
import SwiftUI

@main
struct ADEApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        // The main window is created by AppDelegate (AppKit) so it always exists, even when
        // the app is launched by opening a folder; SwiftUI provides Settings and the menus.
        SwiftUI.Settings {
            SettingsView()
                .environmentObject(AppDelegate.store)
                .environmentObject(AppDelegate.calendar)
                .environmentObject(AppDelegate.activity)
                .environmentObject(AppDelegate.github)
                .environmentObject(AppDelegate.reminders)
        }
        .commands { ADECommands(store: AppDelegate.store) }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    static let store = AppStore()
    static let calendar: CalendarService = {
        let c = CalendarService()
        store.calendar = c
        return c
    }()

    static let activity = ActivityService()
    static let github = GitHubService()
    static let reminders = RemindersSync()
    var store: AppStore { Self.store }
    private var window: NSWindow?

    func applicationWillFinishLaunching(_ notification: Notification) {
        // Needed when launched as a bare executable (swift run) rather than the .app bundle.
        NSApp.setActivationPolicy(.regular)
    }

    func showMainWindow() {
        if let window {
            window.makeKeyAndOrderFront(nil)
            return
        }
        let root = MainView()
            .environmentObject(Self.store)
            .environmentObject(Self.calendar)
            .environmentObject(Self.activity)
            .environmentObject(Self.github)
            .environmentObject(Self.reminders)
            .frame(minWidth: 960, minHeight: 600)
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1440, height: 900),
                         styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                         backing: .buffered, defer: false)
        w.title = "ADE"
        w.titleVisibility = .hidden
        w.titlebarAppearsTransparent = true
        w.isOpaque = false
        w.backgroundColor = .clear
        w.isReleasedWhenClosed = false
        w.tabbingMode = .disallowed
        w.collectionBehavior.insert(.fullScreenPrimary)
        w.contentView = NSHostingView(rootView: root)
        w.delegate = self
        if !w.setFrameUsingName("ADEMainWindow") { w.center() }
        w.setFrameAutosaveName("ADEMainWindow")
        w.makeKeyAndOrderFront(nil)
        window = w
    }

    /// ade://todos · ade://search · ade://home · ade://open?path=/some/dir · ade://todo/add?text=…
    func handleURL(_ url: URL) {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let query = Dictionary(items.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { a, _ in a })
        switch (url.host ?? "") + url.path {
        case "todos": store.overlay = .todos
        case "search": store.overlay = .projectSearch
        case "home": store.overlay = nil; store.select(nil)
        case "open": if let path = query["path"] { store.openProject(path: path, prompt: query["prompt"]) }
        case "todo/add": if let text = query["text"] { store.addTodo(text); store.overlay = .todos }
        default: break
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showMainWindow()
        return true
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        showMainWindow()
        Self.reminders.start(store: Self.store)
        NSApp.activate(ignoringOtherApps: true)
        // When launched by opening a folder, AppKit may order the window out during launch.
        for delay in [0.3, 1.0] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let w = self?.window, !w.isVisible || !w.isOnActiveSpace || w.occlusionState.isEmpty else { return }
                w.makeKeyAndOrderFront(nil)
                NSApp.activate(ignoringOtherApps: true)
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    /// `open -a ADE ~/some/project` or dropping a folder on the Dock icon opens it as a project;
    /// dropping a PDF/image opens it in the viewer.
    func application(_ application: NSApplication, open urls: [URL]) {
        DispatchQueue.main.async { [weak self] in
            guard let store = self?.store else { return }
            self?.showMainWindow()
            for url in urls {
                if url.scheme == "ade" { self?.handleURL(url); continue }
                var isDir: ObjCBool = false
                FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
                if isDir.boolValue {
                    store.openProject(path: url.path)
                } else if let ws = store.selectedWorkspace {
                    store.openFile(url.path, in: ws.id)
                } else {
                    let dir = url.deletingLastPathComponent().path
                    store.openProject(path: dir)
                    if let ws = store.selectedWorkspace { store.openFile(url.path, in: ws.id) }
                }
            }
        }
    }

    /// Confirm before quitting while agents are running; sessions are restored on next launch.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let unsaved = store.editors.dirtyPaths
        if !unsaved.isEmpty {
            let alert = NSAlert()
            alert.messageText = "Save changes to \(unsaved.count == 1 ? "“\(unsaved[0].lastPathComponent)”" : "\(unsaved.count) files")?"
            alert.informativeText = unsaved.map(\.lastPathComponent).joined(separator: ", ")
            alert.addButton(withTitle: "Save")
            alert.addButton(withTitle: "Don't Save")
            alert.addButton(withTitle: "Cancel")
            switch alert.runModal() {
            case .alertFirstButtonReturn: NotificationCenter.default.post(name: .adeSaveEditors, object: nil)
            case .alertSecondButtonReturn: break
            default: return .terminateCancel
            }
        }
        let running = store.terminals.runningCount
        if running > 0 {
            let busy = store.sessions.filter { $0.status.isBusy || $0.status == .needsInput }.count
            let alert = NSAlert()
            alert.messageText = "Quit ADE?"
            alert.informativeText = (busy > 0 ? "\(busy) agent\(busy == 1 ? " is" : "s are") still working. " : "")
                + "\(running) terminal\(running == 1 ? "" : "s") will be closed. Your tabs, worktrees and Claude conversations are saved and resume next time."
            alert.addButton(withTitle: "Quit")
            alert.addButton(withTitle: "Cancel")
            if busy > 0 { alert.alertStyle = .critical }
            guard alert.runModal() == .alertFirstButtonReturn else { return .terminateCancel }
        }
        store.save()
        store.terminals.terminateAll()
        return .terminateNow
    }
}

struct ADECommands: Commands {
    @ObservedObject var store: AppStore

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Claude Session") { newSession(.claude) }
                .keyboardShortcut("t")
            Button("New Shell") { newSession(.shell) }
                .keyboardShortcut("t", modifiers: [.command, .shift])
            Button("New Worktree…") {
                if let p = store.selectedProject { store.overlay = .newWorktree(p.id) }
                else { store.overlay = .projectSearch }
            }
            .keyboardShortcut("n", modifiers: [.command, .shift])
            Divider()
            Button("Open Project…") { toggle(.projectSearch) }
                .keyboardShortcut("p")
            Button("Browse for Folder…") { Dialogs.browseForProject(store: store) }
                .keyboardShortcut("o")
            Button("Open File in Viewer…") { if store.selectedWorkspace != nil { toggle(.filePicker) } }
                .keyboardShortcut("e", modifiers: [.command, .shift])
        }
        CommandGroup(replacing: .saveItem) {
            Button("Save File") { store.editors.saveFocused() }
                .keyboardShortcut("s")
            Button("Close Session") {
                if let s = store.selectedSession { Dialogs.confirmCloseSession(s, store: store) }
            }
            .keyboardShortcut("w")
            Button("Restart Session") {
                if let s = store.selectedSession { store.restartSession(s.id) }
            }
            .keyboardShortcut("r", modifiers: [.command, .option])
        }
        CommandMenu("Go") {
            Button("Home") { store.select(nil) }
                .keyboardShortcut("0")
            Button("To-dos") { toggle(.todos) }
                .keyboardShortcut("j")
            Divider()
            Button("Next Session") { store.selectRelative(1) }
                .keyboardShortcut("]", modifiers: [.command, .shift])
            Button("Previous Session") { store.selectRelative(-1) }
                .keyboardShortcut("[", modifiers: [.command, .shift])
            Button("Next Session ") { store.selectRelative(1) }
                .keyboardShortcut(.tab, modifiers: .control)
            Button("Previous Session ") { store.selectRelative(-1) }
                .keyboardShortcut(.tab, modifiers: [.control, .shift])
            Button("Next Finished Session") { store.selectNextNeedingAttention() }
                .keyboardShortcut("r", modifiers: [.command, .shift])
            Divider()
            ForEach(0..<9, id: \.self) { i in
                Button("Session \(i + 1)") { store.selectIndex(i) }
                    .keyboardShortcut(KeyEquivalent(Character("\(i + 1)")), modifiers: .command)
            }
        }
        CommandMenu("Layout") {
            Button(store.sidebarVisible ? "Hide Sidebar" : "Show Sidebar") {
                withAnimation(.easeOut(duration: 0.15)) { store.sidebarVisible.toggle() }
            }
            .keyboardShortcut("\\")
            Button("Toggle Viewer") { store.toggleFilePane() }
                .keyboardShortcut("v", modifiers: [.command, .shift])
            Divider()
            // Zooms the source editor when it has focus, otherwise the terminals.
            Button("Bigger Text") {
                if store.editors.focused != nil { store.zoomEditor(by: 1) }
                else { store.settings.terminalFontSize = min(28, store.settings.terminalFontSize + 1) }
            }
            .keyboardShortcut("=")
            Button("Smaller Text") {
                if store.editors.focused != nil { store.zoomEditor(by: -1) }
                else { store.settings.terminalFontSize = max(9, store.settings.terminalFontSize - 1) }
            }
            .keyboardShortcut("-")
        }
    }

    private func toggle(_ o: Overlay) {
        store.overlay = store.overlay == o ? nil : o
    }

    private func newSession(_ kind: SessionKind) {
        if let ws = store.selectedWorkspace, !ws.creating { store.newSession(in: ws.id, kind: kind) }
        else { store.overlay = .projectSearch }
    }
}
