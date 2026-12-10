import AppKit
import AVKit
import SwiftUI

/// Right-hand viewer: tabs of PDFs / images belonging to the current workspace.
struct FilePane: View {
    @EnvironmentObject var store: AppStore
    let workspace: Workspace
    /// Which side of a split the user last clicked (the side a newly chosen tab replaces).
    @State private var activeRight = false

    private var selected: String? { workspace.selectedFile ?? workspace.openFiles.first }

    /// The second file shown side by side, if any.
    private var split: String? {
        guard let s = workspace.splitFile, s != selected, workspace.openFiles.contains(s) else { return nil }
        return s
    }

    var body: some View {
        VStack(spacing: 0) {
            tabs
            if let file = selected {
                if let other = split {
                    HSplitView {
                        content(file).frame(minWidth: 260, maxWidth: .infinity)
                        content(other).frame(minWidth: 260, maxWidth: .infinity)
                    }
                    .padding([.trailing, .bottom], 8)
                } else {
                    content(file).padding([.trailing, .bottom], 8)
                }
            }
        }
    }

    private func content(_ file: String) -> some View {
        Group {
            switch FileKind(path: file) {
            case .pdf: PDFReviewPane(path: file, workspaceId: workspace.id)
            case .video: VideoViewer(path: file)
            case .text: TextFilePane(path: file, workspaceId: workspace.id)
            default: ImageViewer(path: file, workspaceId: workspace.id)
            }
        }
        .id(file)
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    /// Panes never trade places: clicking a visible tab just focuses its side; another tab
    /// replaces the side that was focused last.
    private func select(_ file: String) {
        if file == selected { activeRight = false; return }
        if file == split { activeRight = true; return }
        store.updateWorkspace(workspace.id) { ws in
            if split != nil && activeRight { ws.splitFile = file } else { ws.selectedFile = file }
        }
    }

    /// Splits with the most useful other tab (a PDF next to source, else the next tab).
    private func toggleSplit() {
        store.updateWorkspace(workspace.id) { ws in
            if split != nil { ws.splitFile = nil; return }
            let others = ws.openFiles.filter { $0 != selected }
            let isText = selected.map { FileKind(path: $0) == .text } ?? false
            ws.splitFile = (isText ? others.first { FileKind(path: $0) == .pdf } : others.first { FileKind(path: $0) == .text })
                ?? others.first
        }
    }

    private func close(_ file: String) {
        if store.dirtyFiles.contains(file) {
            let alert = NSAlert()
            alert.messageText = "Save changes to “\(file.lastPathComponent)”?"
            alert.informativeText = "Your changes will be lost if you don't save them."
            alert.addButton(withTitle: "Save")
            alert.addButton(withTitle: "Don't Save")
            alert.addButton(withTitle: "Cancel")
            switch alert.runModal() {
            case .alertFirstButtonReturn: store.editors.save(file)
            case .alertSecondButtonReturn: break
            default: return
            }
        }
        store.closeFile(file, in: workspace.id)
    }

    private var tabs: some View {
        HStack(spacing: 2) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 2) {
                    ForEach(workspace.openFiles, id: \.self) { file in
                        FileTab(file: file, selected: split == nil ? file == selected : file == (activeRight ? split : selected),
                                color: store.color(for: workspace.projectId),
                                claudeRead: store.filesClaudeRead.contains(file),
                                inSplit: split != nil && (file == split || file == selected),
                                dirty: store.dirtyFiles.contains(file),
                                onSelect: { select(file) },
                                onClose: { close(file) })
                    }
                }
            }
            if workspace.openFiles.count > 1 {
                Button { toggleSplit() } label: {
                    Image(systemName: split == nil ? "rectangle.split.2x1" : "rectangle.split.2x1.fill").font(.system(size: 11))
                }
                .buttonStyle(HoverButtonStyle(padding: 4))
                .foregroundStyle(split == nil ? Color.secondary : Theme.violet)
                .help(split == nil ? "Show two files side by side" : "Close the split")
            }
            Button { store.overlay = .filePicker } label: {
                Image(systemName: "plus").font(.system(size: 10, weight: .semibold))
            }
            .buttonStyle(HoverButtonStyle(padding: 4))
            .foregroundStyle(.secondary)
            .help("Open a PDF, image, video or source file (⇧⌘E)")
            Button { store.toggleFilePane() } label: {
                Image(systemName: "sidebar.right").font(.system(size: 11))
            }
            .buttonStyle(HoverButtonStyle(padding: 4))
            .foregroundStyle(.secondary)
            .help("Hide viewer (⇧⌘V)")
        }
        .padding(.horizontal, 8)
        .frame(height: 32)
    }
}

private struct FileTab: View {
    let file: String
    let selected: Bool
    let color: Color
    var claudeRead = false
    var inSplit = false
    var dirty = false
    var onSelect: () -> Void
    var onClose: () -> Void
    @State private var hover = false

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: FileKind(path: file).symbol)
                .font(.system(size: 10)).foregroundStyle(.secondary)
            if claudeRead {
                Image(systemName: "sparkle").font(.system(size: 8)).foregroundStyle(Theme.violet)
                    .help("Opened because Claude read this image")
            }
            Text(file.lastPathComponent)
                .font(.system(size: 12, weight: selected ? .medium : .regular))
                .foregroundStyle(selected ? .primary : .secondary)
                .lineLimit(1)
            Button(action: onClose) {
                // Unsaved edits show a dot, which turns into ✕ on hover (like most editors).
                if dirty && !hover {
                    Circle().fill(Theme.orange).frame(width: 7, height: 7)
                } else {
                    Image(systemName: "xmark").font(.system(size: 8, weight: .bold))
                }
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .frame(width: 10)
            .opacity(hover || selected || dirty ? 1 : 0)
        }
        .padding(.horizontal, 8)
        .frame(height: 28)
        .overlay(alignment: .bottom) {
            if selected { Capsule().fill(color).frame(height: 2).padding(.horizontal, 6) }
            else if inSplit { Capsule().fill(color.opacity(0.4)).frame(height: 2).padding(.horizontal, 6) }
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: onSelect)
        .onHover { hover = $0 }
        .help(file.abbreviatingHome)
        .contextMenu {
            Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: file)]) }
            Button("Open in Default App") { NSWorkspace.shared.open(URL(fileURLWithPath: file)) }
            Button("Close", action: onClose)
        }
    }
}

/// Zoomable image viewer that reloads when the file changes (e.g. a plot being regenerated).
/// "Draw" lets you mark the image up and send the annotated copy to Claude.
struct ImageViewer: View {
    @EnvironmentObject var store: AppStore
    let path: String
    let workspaceId: UUID
    @State private var image: NSImage?
    @State private var modified: Date?
    @State private var zoom: CGFloat = 1
    @State private var fit = true
    // Annotation
    @State private var drawing = false
    @State private var tool: AnnotationTool = .pen
    @State private var color = AnnotationColor.presets[0]
    @State private var width: CGFloat = AnnotationToolbar.widths[1].0
    @State private var toast: String?
    private let tick = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    private var strokes: [AnnotationStroke] { store.imageAnnotations[path] ?? [] }

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .topTrailing) {
                Color(white: 0.16)
                if let image {
                    let size = displaySize(image.size, in: geo.size)
                    ScrollView([.horizontal, .vertical]) {
                        Image(nsImage: image)
                            .resizable()
                            .interpolation(.high)
                            .frame(width: size.width, height: size.height)
                            .overlay {
                                AnnotationCanvas(strokes: strokes, active: drawing, tool: tool, color: color, width: width) { stroke in
                                    store.imageAnnotations[path, default: []].append(stroke)
                                }
                            }
                            .frame(minWidth: geo.size.width, minHeight: geo.size.height)
                    }
                    .gesture(MagnifyGesture().onChanged { v in
                        if fit { zoom = size.width / max(image.size.width, 1); fit = false }
                        zoom = min(8, max(0.1, zoom * v.magnification))
                    })
                    VStack(alignment: .trailing, spacing: 8) {
                        toolbar(image)
                        if drawing {
                            AnnotationToolbar(tool: $tool, color: $color, width: $width, canUndo: !strokes.isEmpty,
                                              onUndo: { _ = store.imageAnnotations[path]?.popLast() },
                                              onClear: { store.imageAnnotations[path] = [] },
                                              onDone: { drawing = false })
                        }
                    }
                    .padding(10)
                    if drawing || !strokes.isEmpty {
                        VStack {
                            Spacer()
                            if let toast {
                                Text(toast)
                                    .font(.system(size: 12, weight: .medium))
                                    .padding(.horizontal, 12).padding(.vertical, 7)
                                    .background(Capsule().fill(Color(white: 0.12).opacity(0.94)))
                                    .transition(.opacity)
                            }
                            AnnotationSendBar(markCount: strokes.count, sessionTitle: targetTitle) { note in
                                send(image, note: note)
                            }
                        }
                        .padding(12)
                    }
                } else {
                    Text("Can't display \(path.lastPathComponent)").foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .onAppear(perform: load)
        .onReceive(tick) { _ in
            let m = (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
            if m != modified { load() }
        }
        .onExitCommand { drawing = false }
    }

    /// Title of the session the annotated image would go to (the one on screen in this workspace).
    private var targetTitle: String? {
        guard let s = store.selectedSession, s.workspaceId == workspaceId, s.kind == .claude else { return nil }
        return s.title.count > 24 ? String(s.title.prefix(24)) + "…" : s.title
    }

    private func send(_ image: NSImage, note: String) {
        switch store.sendAnnotatedImage(path: path, image: image, wsId: workspaceId, note: note) {
        case .success(let session):
            store.imageAnnotations[path] = []
            drawing = false
            flash("Sent to \(session.title)")
        case .failure(let error):
            flash(error.message)
        }
    }

    private func flash(_ text: String) {
        withAnimation(.easeOut(duration: 0.15)) { toast = text }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
            withAnimation(.easeOut(duration: 0.3)) { if toast == text { toast = nil } }
        }
    }

    private func load() {
        modified = (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
        if let data = try? Data(contentsOf: URL(fileURLWithPath: path)), let img = NSImage(data: data) {
            image = img
        }
    }

    private func displaySize(_ s: CGSize, in container: CGSize) -> CGSize {
        guard s.width > 0, s.height > 0 else { return s }
        if fit {
            // Leave room for the send bar while annotating.
            let reserved: CGFloat = (drawing || !strokes.isEmpty) ? 70 : 24
            let scale = min((container.width - 24) / s.width, (container.height - reserved) / s.height, 1)
            return CGSize(width: s.width * scale, height: s.height * scale)
        }
        return CGSize(width: s.width * zoom, height: s.height * zoom)
    }

    private func toolbar(_ image: NSImage) -> some View {
        HStack(spacing: 2) {
            Text("\(Int(image.size.width))×\(Int(image.size.height))")
                .font(.system(size: 10.5)).foregroundStyle(.secondary).padding(.horizontal, 4)
            Button { fit = false; zoom = max(0.1, zoom / 1.25) } label: { Image(systemName: "minus.magnifyingglass") }
            Button { fit = false; zoom = 1 } label: { Text("1:1").font(.system(size: 10.5, weight: .medium)) }
            Button { fit = false; zoom = min(8, zoom * 1.25) } label: { Image(systemName: "plus.magnifyingglass") }
            Button { fit = true } label: { Image(systemName: "arrow.up.left.and.arrow.down.right") }.help("Fit")
            Divider().frame(height: 14).padding(.horizontal, 3)
            Button { drawing.toggle() } label: {
                HStack(spacing: 4) {
                    Image(systemName: "pencil.tip.crop.circle")
                    Text(drawing ? "Drawing" : "Draw").font(.system(size: 10.5, weight: .semibold))
                    if !strokes.isEmpty && !drawing { Text("\(strokes.count)").font(.system(size: 10)).foregroundStyle(.secondary) }
                }
                .foregroundStyle(drawing ? Theme.violet : .white.opacity(0.85))
            }
            .help("Draw on this image and send it to Claude")
        }
        .buttonStyle(HoverButtonStyle(padding: 4))
        .font(.system(size: 11))
        .foregroundStyle(.white.opacity(0.85))
        .padding(.horizontal, 6).padding(.vertical, 3)
        .background(Capsule().fill(Color(white: 0.12).opacity(0.85)))
    }
}

/// Quick-open for PDFs and images in the current workspace (⇧⌘E).
struct FilePickerPanel: View {
    @EnvironmentObject var store: AppStore
    @State private var query = ""
    @State private var files: [String] = []
    @State private var loading = true
    @State private var selection = 0
    @FocusState private var focused: Bool

    private var root: String { store.selectedWorkspace?.path ?? "" }

    private var filtered: [String] {
        let q = query.trimmingCharacters(in: .whitespaces)
        let rel = files.map { ($0, String($0.dropFirst(root.count + 1))) }
        if q.isEmpty { return Array(rel.prefix(12).map(\.0)) }
        return rel.compactMap { full, r in ProjectScanner.score(r, query: q).map { (full, $0) } }
            .sorted { $0.1 > $1.1 }.prefix(12).map(\.0)
    }

    var body: some View {
        let items = filtered
        FloatingPanel(width: 600) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 10) {
                    Image(systemName: "doc.richtext").foregroundStyle(.secondary)
                    TextField("Open a PDF, image or video in \(store.selectedWorkspace.map { store.displayName(of: $0) } ?? "")…", text: $query)
                        .textFieldStyle(.plain)
                        .font(.system(size: 16))
                        .focused($focused)
                        .onSubmit { open(items) }
                        .onExitCommand { store.overlay = nil }
                        .onChange(of: query) { selection = 0 }
                }
                .padding(12)
                VStack(spacing: 1) {
                    ForEach(Array(items.enumerated()), id: \.element) { idx, file in
                        HStack(spacing: 8) {
                            Image(systemName: FileKind(path: file).symbol)
                                .font(.system(size: 11)).foregroundStyle(.secondary)
                            Text(file.lastPathComponent).font(.system(size: 13, weight: .medium))
                            Text(String((file as NSString).deletingLastPathComponent.dropFirst(root.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/")))
                                .font(.system(size: 11)).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.head)
                            Spacer()
                        }
                        .padding(.horizontal, 10).frame(height: 28)
                        .background(RoundedRectangle(cornerRadius: 6).fill(idx == selection ? Color.white.opacity(0.09) : .clear))
                        .contentShape(Rectangle())
                        .onTapGesture { selection = idx; open(items) }
                        .onHover { if $0 { selection = idx } }
                    }
                    if items.isEmpty {
                        Text(loading ? "Searching…" : "No PDFs, images or videos found")
                            .font(.system(size: 12)).foregroundStyle(.tertiary).padding(10)
                    }
                }
                .padding(.horizontal, 6).padding(.bottom, 8)
            }
        }
        .arrowKeys(up: { selection = max(selection - 1, 0) },
                   down: { selection = min(selection + 1, max(filtered.count - 1, 0)) })
        .onAppear {
            focused = true
            let r = root
            DispatchQueue.global(qos: .userInitiated).async {
                let found = ProjectScanner.viewableFiles(in: r)
                DispatchQueue.main.async { files = found; loading = false }
            }
        }
    }

    private func open(_ items: [String]) {
        guard !items.isEmpty, let ws = store.selectedWorkspace else { return }
        store.openFile(items[min(selection, items.count - 1)], in: ws.id)
        store.overlay = nil
    }
}

/// Native video player (AVKit) for mp4 / mov / m4v. Reloads when the file is re-rendered,
/// keeping the playback position.
struct VideoViewer: NSViewRepresentable {
    let path: String

    final class Coordinator {
        var modified: Date?
        var timer: Timer?
        deinit { timer?.invalidate() }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .floating
        view.showsFullScreenToggleButton = true
        view.allowsPictureInPicturePlayback = true
        view.videoGravity = .resizeAspect
        let url = URL(fileURLWithPath: path)
        view.player = AVPlayer(url: url)
        context.coordinator.modified = Self.modificationDate(path)
        context.coordinator.timer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak view] _ in
            guard let view, let m = Self.modificationDate(path), m != context.coordinator.modified,
                  Date().timeIntervalSince(m) > 0.5 else { return }
            context.coordinator.modified = m
            let position = view.player?.currentTime() ?? .zero
            let wasPlaying = (view.player?.rate ?? 0) > 0
            let item = AVPlayerItem(url: url)
            view.player?.replaceCurrentItem(with: item)
            view.player?.seek(to: position)
            if wasPlaying { view.player?.play() }
        }
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {}

    static func dismantleNSView(_ view: AVPlayerView, coordinator: Coordinator) {
        coordinator.timer?.invalidate()
        view.player?.pause()
        view.player = nil
    }

    private static func modificationDate(_ path: String) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
    }
}
