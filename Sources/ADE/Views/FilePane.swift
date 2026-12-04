import AppKit
import SwiftUI

/// Right-hand viewer: tabs of PDFs / images belonging to the current workspace.
struct FilePane: View {
    @EnvironmentObject var store: AppStore
    let workspace: Workspace

    var body: some View {
        VStack(spacing: 0) {
            tabs
            if let file = workspace.selectedFile ?? workspace.openFiles.first {
                Group {
                    if (file as NSString).pathExtension.lowercased() == "pdf" {
                        PDFReviewPane(path: file, workspaceId: workspace.id)
                    } else {
                        ImageViewer(path: file)
                    }
                }
                .id(file)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .padding([.trailing, .bottom], 8)
            }
        }
    }

    private var tabs: some View {
        HStack(spacing: 2) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 2) {
                    ForEach(workspace.openFiles, id: \.self) { file in
                        FileTab(file: file, selected: file == (workspace.selectedFile ?? workspace.openFiles.first),
                                color: store.color(for: workspace.projectId),
                                onSelect: { store.updateWorkspace(workspace.id) { $0.selectedFile = file } },
                                onClose: { store.closeFile(file, in: workspace.id) })
                    }
                }
            }
            Button { store.overlay = .filePicker } label: {
                Image(systemName: "plus").font(.system(size: 10, weight: .semibold))
            }
            .buttonStyle(HoverButtonStyle(padding: 4))
            .foregroundStyle(.secondary)
            .help("Open a PDF or image (⇧⌘E)")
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
    var onSelect: () -> Void
    var onClose: () -> Void
    @State private var hover = false

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: (file as NSString).pathExtension.lowercased() == "pdf" ? "doc.richtext" : "photo")
                .font(.system(size: 10)).foregroundStyle(.secondary)
            Text(file.lastPathComponent)
                .font(.system(size: 12, weight: selected ? .medium : .regular))
                .foregroundStyle(selected ? .primary : .secondary)
                .lineLimit(1)
            Button(action: onClose) {
                Image(systemName: "xmark").font(.system(size: 8, weight: .bold))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .opacity(hover || selected ? 1 : 0)
        }
        .padding(.horizontal, 8)
        .frame(height: 28)
        .overlay(alignment: .bottom) {
            if selected { Capsule().fill(color).frame(height: 2).padding(.horizontal, 6) }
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
struct ImageViewer: View {
    let path: String
    @State private var image: NSImage?
    @State private var modified: Date?
    @State private var zoom: CGFloat = 1
    @State private var fit = true
    private let tick = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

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
                            .frame(minWidth: geo.size.width, minHeight: geo.size.height)
                    }
                    .gesture(MagnifyGesture().onChanged { v in
                        if fit { zoom = size.width / max(image.size.width, 1); fit = false }
                        zoom = min(8, max(0.1, zoom * v.magnification))
                    })
                    toolbar(image)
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
            let scale = min((container.width - 24) / s.width, (container.height - 24) / s.height, 1)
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
        }
        .buttonStyle(HoverButtonStyle(padding: 4))
        .font(.system(size: 11))
        .foregroundStyle(.white.opacity(0.85))
        .padding(.horizontal, 6).padding(.vertical, 3)
        .background(Capsule().fill(Color(white: 0.12).opacity(0.85)))
        .padding(10)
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
                    TextField("Open a PDF or image in \(store.selectedWorkspace.map { store.displayName(of: $0) } ?? "")…", text: $query)
                        .textFieldStyle(.plain)
                        .font(.system(size: 16))
                        .focused($focused)
                        .onSubmit { open(items) }
                        .onExitCommand { store.overlay = nil }
                        .onKeyPress(.downArrow) { selection = min(selection + 1, max(items.count - 1, 0)); return .handled }
                        .onKeyPress(.upArrow) { selection = max(selection - 1, 0); return .handled }
                        .onChange(of: query) { selection = 0 }
                }
                .padding(12)
                VStack(spacing: 1) {
                    ForEach(Array(items.enumerated()), id: \.element) { idx, file in
                        HStack(spacing: 8) {
                            Image(systemName: file.lowercased().hasSuffix(".pdf") ? "doc.richtext" : "photo")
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
                        Text(loading ? "Searching…" : "No PDFs or images found")
                            .font(.system(size: 12)).foregroundStyle(.tertiary).padding(10)
                    }
                }
                .padding(.horizontal, 6).padding(.bottom, 8)
            }
        }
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
