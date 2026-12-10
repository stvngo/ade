import AppKit
import PDFKit
import SwiftUI

/// PDFView that reports clicks on ADE highlights, mouse-ups (end of a selection) and Return.
final class CommentPDFView: PDFView {
    var onAnnotationClick: ((PDFAnnotation, PDFPage) -> Bool)?
    /// ⌘-click: jump to source.
    var onCommandClick: ((PDFPage, CGPoint) -> Void)?
    var onSelectionFinished: (() -> Void)?
    var onReturn: (() -> Bool)?

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if event.modifierFlags.contains(.command), let page = page(for: p, nearest: false), let handler = onCommandClick {
            handler(page, convert(p, to: page))
            return
        }
        if let page = page(for: p, nearest: false) {
            let pp = convert(p, to: page)
            if let hit = page.annotations.last(where: { ($0.userName ?? "").hasPrefix("ade:") && $0.bounds.contains(pp) }),
               onAnnotationClick?(hit, page) == true {
                return
            }
        }
        super.mouseDown(with: event)
    }

    override func mouseUp(with event: NSEvent) {
        super.mouseUp(with: event)
        onSelectionFinished?()
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 36 || event.keyCode == 76, onReturn?() == true { return }
        super.keyDown(with: event)
    }
}

/// Shared between the SwiftUI toolbar and the AppKit controller.
final class PDFReviewModel: ObservableObject {
    weak var controller: PDFReviewController?
    @Published var currentThread = 0
    @Published var showResolved = false
    @Published var loadError: String?
}

/// AppKit container hosting the PDF view, the "Note" chip and the comment popovers.
final class PDFReviewController: NSView, NSPopoverDelegate {
    let pdfView = CommentPDFView()
    let path: String
    let workspaceId: UUID
    weak var store: AppStore?
    weak var model: PDFReviewModel?

    private var chip: NSHostingView<AnyView>?
    private var popover: NSPopover?
    private var lastModified: Date?
    private var timer: Timer?
    private var annotationSignature = 0

    init(path: String, workspaceId: UUID, store: AppStore, model: PDFReviewModel) {
        self.path = path
        self.workspaceId = workspaceId
        self.store = store
        self.model = model
        super.init(frame: .zero)

        pdfView.autoScales = true
        pdfView.displayMode = .singlePageContinuous
        pdfView.displaysPageBreaks = true
        pdfView.backgroundColor = NSColor(white: 0.16, alpha: 1)
        pdfView.pageShadowsEnabled = true
        pdfView.frame = bounds
        pdfView.autoresizingMask = [.width, .height]
        addSubview(pdfView)

        pdfView.onSelectionFinished = { [weak self] in self?.selectionFinished() }
        pdfView.onReturn = { [weak self] in
            guard let self, self.hasSelection else { return false }
            self.openComposer(); return true
        }
        pdfView.onCommandClick = { [weak self] page, point in self?.peekSource(page: page, point: point) }
        pdfView.onAnnotationClick = { [weak self] annotation, page in
            guard let self, let id = annotation.userName?.replacingOccurrences(of: "ade:", with: "") else { return false }
            self.showThread(id, anchor: annotation.bounds, page: page)
            return true
        }
        NotificationCenter.default.addObserver(self, selector: #selector(selectionChanged),
                                               name: .PDFViewSelectionChanged, object: pdfView)
        load(initial: true)
        // Hide the Note chip when the document scrolls.
        if let clip = pdfView.documentView?.enclosingScrollView?.contentView {
            clip.postsBoundsChangedNotifications = true
            NotificationCenter.default.addObserver(self, selector: #selector(hideChip),
                                                   name: NSView.boundsDidChangeNotification, object: clip)
        }
        timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in self?.checkForChanges() }
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit {
        timer?.invalidate()
        NotificationCenter.default.removeObserver(self)
    }

    override func removeFromSuperview() {
        timer?.invalidate()
        popover?.close()
        super.removeFromSuperview()
    }

    // MARK: Loading / live reload

    private func modificationDate() -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
    }

    private func load(initial: Bool) {
        guard let doc = PDFDocument(url: URL(fileURLWithPath: path)) else {
            if initial { model?.loadError = "Couldn't open \(path.lastPathComponent)" }
            return  // mid-write; try again on the next tick
        }
        model?.loadError = nil
        lastModified = modificationDate()

        // Keep the reading position and zoom across rebuilds.
        var restore: (Int, NSPoint)?
        if !initial, let dest = pdfView.currentDestination, let page = dest.page, let old = pdfView.document {
            restore = (old.index(for: page), dest.point)
        }
        let autoScales = pdfView.autoScales
        let scale = pdfView.scaleFactor

        pdfView.document = doc
        if !initial {
            pdfView.autoScales = autoScales
            if !autoScales { pdfView.scaleFactor = scale }
            if let (idx, point) = restore, let page = doc.page(at: min(idx, doc.pageCount - 1)) {
                pdfView.go(to: PDFDestination(page: page, at: point))
            }
            reanchorThreads(in: doc)
        }
        annotationSignature = 0
        syncAnnotations()
    }

    private func checkForChanges() {
        guard let date = modificationDate(), date != lastModified else { return }
        // Wait until the writer (latexmk, marp…) has finished.
        if Date().timeIntervalSince(date) < 0.4 { return }
        load(initial: false)
    }

    func reload() { load(initial: false) }

    /// After a rebuild, find each thread's quoted text again so highlights follow the content.
    private func reanchorThreads(in doc: PDFDocument) {
        guard let store else { return }
        for t in store.threads(for: path) where !t.resolved {
            let needle = String(t.quote.split(separator: "\n").first ?? "").trimmingCharacters(in: .whitespaces)
            guard needle.count >= 4 else { continue }
            let probe = String(needle.prefix(80))
            let matches = doc.findString(probe, withOptions: [.caseInsensitive])
            guard let best = matches.min(by: { a, b in
                let pa = a.pages.first.map { doc.index(for: $0) } ?? 0
                let pb = b.pages.first.map { doc.index(for: $0) } ?? 0
                return abs(pa - t.pageIndex) < abs(pb - t.pageIndex)
            }), let page = best.pages.first else { continue }
            // Extend to the full quote length when the whole quote is still present.
            var selection = best
            if t.quote.count > probe.count,
               let full = doc.findString(String(t.quote.prefix(300)), withOptions: [.caseInsensitive]).first(where: { $0.pages.first == page }) {
                selection = full
            }
            let rects = selection.selectionsByLine().map { $0.bounds(for: page) }
            store.reanchorThread(t.id, pageIndex: doc.index(for: page), rects: rects)
        }
    }

    // MARK: Highlights

    /// Re-creates ADE highlight annotations when the thread list for this file changes.
    func syncAnnotations() {
        guard let store, let doc = pdfView.document else { return }
        let showResolved = model?.showResolved ?? false
        let visible = store.threads(for: path).filter { !$0.resolved || showResolved }
        var hasher = Hasher()
        hasher.combine(ObjectIdentifier(doc))
        for t in visible {
            hasher.combine(t.id); hasher.combine(t.rects.count); hasher.combine(t.resolved)
            hasher.combine(t.awaitingReply); hasher.combine(t.pageIndex)
            t.rects.forEach { hasher.combine($0.minX); hasher.combine($0.minY) }
        }
        let signature = hasher.finalize()
        guard signature != annotationSignature else { return }
        annotationSignature = signature

        for i in 0..<doc.pageCount {
            guard let page = doc.page(at: i) else { continue }
            for a in page.annotations where (a.userName ?? "").hasPrefix("ade:") { page.removeAnnotation(a) }
        }
        for t in visible {
            guard let page = doc.page(at: min(t.pageIndex, doc.pageCount - 1)) else { continue }
            let color: NSColor = t.resolved ? NSColor.systemGray.withAlphaComponent(0.25)
                : t.awaitingReply ? NSColor(red: 0.62, green: 0.55, blue: 0.98, alpha: 0.35)
                : NSColor(red: 1.0, green: 0.83, blue: 0.25, alpha: 0.38)
            for rect in t.rects {
                let a = PDFAnnotation(bounds: rect.insetBy(dx: -1, dy: -1), forType: .highlight, withProperties: nil)
                a.color = color
                a.userName = "ade:\(t.id)"
                page.addAnnotation(a)
            }
        }
    }

    // MARK: Selection → Note chip → composer

    private var hasSelection: Bool {
        guard let s = pdfView.currentSelection?.string else { return false }
        return !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    @objc private func selectionChanged() {
        if !hasSelection { hideChip() }
    }

    private func selectionFinished() {
        guard hasSelection, let sel = pdfView.currentSelection, let page = sel.pages.last else { hideChip(); return }
        let rect = pdfView.convert(sel.bounds(for: page), from: page)
        showChip(below: rect)
    }

    private func showChip(below rect: NSRect) {
        hideChip()
        let chipView = NSHostingView(rootView: AnyView(NoteChip { [weak self] in self?.openComposer() }))
        let size = chipView.fittingSize
        let y = pdfView.isFlipped ? rect.maxY + 6 : rect.minY - size.height - 6
        var origin = NSPoint(x: rect.minX, y: y)
        origin.x = min(max(8, origin.x), pdfView.bounds.width - size.width - 8)
        origin.y = min(max(8, origin.y), pdfView.bounds.height - size.height - 8)
        chipView.frame = NSRect(origin: origin, size: size)
        pdfView.addSubview(chipView)
        chip = chipView
    }

    @objc private func hideChip() {
        chip?.removeFromSuperview()
        chip = nil
    }

    func openComposer() {
        guard let store, let sel = pdfView.currentSelection, let firstPage = sel.pages.first,
              let doc = pdfView.document else { return }
        hideChip()
        let quote = sel.string ?? ""
        let lines = sel.selectionsByLine()
        let rects = lines.compactMap { line -> CGRect? in
            guard line.pages.first == firstPage else { return nil }
            return line.bounds(for: firstPage)
        }
        let bounds = sel.bounds(for: firstPage)
        let anchor = pdfView.convert(bounds, from: firstPage)
        let pageIndex = doc.index(for: firstPage)
        let pageHeight = firstPage.bounds(for: .mediaBox).height
        let point = CGPoint(x: bounds.minX + 2, y: bounds.midY)

        let composer = CommentComposer(quote: quote, onSubmit: { [weak self] text in
            guard let self else { return }
            self.popover?.close()
            store.addPDFThread(path: self.path, wsId: self.workspaceId, pageIndex: pageIndex,
                               rects: rects.isEmpty ? [bounds] : rects, quote: quote, comment: text,
                               synctexPoint: point, pageHeight: pageHeight)
            self.pdfView.clearSelection()
            self.syncAnnotations()
        }, onCancel: { [weak self] in self?.popover?.close() })
        present(AnyView(composer.environmentObject(store)), at: anchor)
    }

    // MARK: Jump to source (⌘-click)

    /// Finds the source line for a point in the PDF (SyncTeX, else by searching the sources for the
    /// clicked line's text) and shows it in a popover.
    private func peekSource(page: PDFPage, point: CGPoint) {
        guard let store, let doc = pdfView.document else { return }
        let pageIndex = doc.index(for: page)
        let pageHeight = page.bounds(for: .mediaBox).height
        let lineSelection = page.selectionForLine(at: point)
        let lineText = lineSelection?.string ?? ""
        let root = store.buildRoot(for: path, wsId: workspaceId) ?? (path as NSString).deletingLastPathComponent
        let pdf = path
        let anchor = pdfView.convert(lineSelection.map { $0.bounds(for: page) } ?? CGRect(origin: point, size: CGSize(width: 1, height: 1)), from: page)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let location = SyncTeX.sourceLocation(pdf: pdf, pageIndex: pageIndex, point: point, pageHeight: pageHeight, root: root)
                ?? SourceSearch.locate(quote: lineText, root: root)
            DispatchQueue.main.async {
                guard let self else { return }
                guard let location, let colon = location.lastIndex(of: ":"), let line = Int(location[location.index(after: colon)...]) else {
                    self.present(AnyView(Text("Couldn't find this spot in the sources.").font(.system(size: 12)).padding(14)), at: anchor)
                    return
                }
                let rel = String(location[..<colon])
                let file = rel.hasPrefix("/") ? rel : "\(root)/\(rel)"
                let wsId = self.workspaceId
                let peek = SourceSnippet(file: file, line: line, onOpen: { [weak self] in
                    self?.popover?.close()
                    store.openSource(file, line: line, wsId: wsId)
                }, onComment: { [weak self] in
                    guard let self else { return }
                    self.popover?.close()
                    if let lineSelection { self.pdfView.setCurrentSelection(lineSelection, animate: false) }
                    self.openComposer()
                })
                .padding(14)
                .frame(width: 560)
                self.present(AnyView(peek.environmentObject(store)), at: anchor)
            }
        }
    }

    // MARK: Threads

    func showThread(_ id: String, anchor pageRect: CGRect? = nil, page: PDFPage? = nil) {
        guard let store, let t = store.thread(id), let doc = pdfView.document,
              let p = page ?? doc.page(at: min(t.pageIndex, doc.pageCount - 1)) else { return }
        let rect = pageRect ?? t.rects.reduce(t.rects.first ?? .zero) { $0.union($1) }
        let card = ThreadCard(threadId: id, onClose: { [weak self] in self?.popover?.close() })
        present(AnyView(card.environmentObject(store)), at: pdfView.convert(rect, from: p))
    }

    /// Scrolls to a thread and opens it.
    func goToThread(_ id: String) {
        guard let store, let t = store.thread(id), let doc = pdfView.document,
              let page = doc.page(at: min(t.pageIndex, doc.pageCount - 1)) else { return }
        let rect = t.rects.reduce(t.rects.first ?? .zero) { $0.union($1) }
        pdfView.go(to: rect.insetBy(dx: 0, dy: -120), on: page)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in self?.showThread(id) }
    }

    private func present(_ view: AnyView, at rect: NSRect) {
        popover?.close()
        let pop = NSPopover()
        pop.behavior = .transient
        pop.animates = true
        pop.delegate = self
        pop.contentViewController = NSHostingController(rootView: view.preferredColorScheme(.dark))
        let visible = rect.intersection(pdfView.bounds).isNull ? NSRect(x: pdfView.bounds.midX, y: pdfView.bounds.midY, width: 1, height: 1) : rect.intersection(pdfView.bounds)
        pop.show(relativeTo: visible, of: pdfView, preferredEdge: pdfView.isFlipped ? .maxY : .minY)
        popover = pop
    }

    func popoverDidClose(_ notification: Notification) {
        popover = nil
    }
}

// MARK: - SwiftUI pieces

/// The small "Note ↩" button that appears under a selection.
struct NoteChip: View {
    var action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: "text.bubble").font(.system(size: 10))
                Text("Note").font(.system(size: 11, weight: .semibold))
                Text("↩").font(.system(size: 10)).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 9).padding(.vertical, 5)
            .background(Capsule().fill(Color(white: 0.18).opacity(0.95)))
            .overlay(Capsule().stroke(Color.white.opacity(0.12)))
            .foregroundStyle(.white)
            .shadow(color: .black.opacity(0.3), radius: 6, y: 2)
        }
        .buttonStyle(.plain)
        .environment(\.colorScheme, .dark)
    }
}

struct CommentComposer: View {
    let quote: String
    var onSubmit: (String) -> Void
    var onCancel: () -> Void
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Text("You").font(.system(size: 12, weight: .semibold))
                Text("now").font(.system(size: 11)).foregroundStyle(.secondary)
                Spacer()
            }
            Text("“\(quote.replacingOccurrences(of: "\n", with: " "))”")
                .font(.system(size: 11)).italic().foregroundStyle(.secondary).lineLimit(2)
            TextField("Comment for Claude…", text: $text, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .lineLimit(1...8)
                .focused($focused)
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 7).fill(Color.white.opacity(0.06)))
                .onSubmit(submit)
                .onExitCommand(perform: onCancel)
            HStack {
                Text("↩ send to Claude  ·  esc cancel").font(.system(size: 10.5)).foregroundStyle(.tertiary)
                Spacer()
                Button("Send", action: submit)
                    .controlSize(.small)
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(14)
        .frame(width: 340)
        .onAppear { DispatchQueue.main.async { focused = true } }
    }

    private func submit() {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        onSubmit(t)
    }
}

/// A comment thread: messages, typing indicator while Claude works, reply / resolve / delete.
struct ThreadCard: View {
    @EnvironmentObject var store: AppStore
    let threadId: String
    var onClose: () -> Void
    @State private var reply = ""

    var body: some View {
        if let t = store.thread(threadId) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "text.bubble").font(.system(size: 11)).foregroundStyle(.secondary)
                    Text("\(t.messages.count) comment\(t.messages.count == 1 ? "" : "s")")
                        .font(.system(size: 12, weight: .semibold))
                    Spacer()
                    Button { store.deleteThread(threadId); onClose() } label: {
                        Image(systemName: "trash").foregroundStyle(Theme.red)
                    }
                    .buttonStyle(HoverButtonStyle(padding: 4))
                    .help("Delete thread")
                    Button { store.setThreadResolved(threadId, !t.resolved); if !t.resolved { onClose() } } label: {
                        Label(t.resolved ? "Reopen" : "Resolve", systemImage: "checkmark")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(Theme.green)
                    }
                    .buttonStyle(HoverButtonStyle(padding: 4))
                }
                if let src = t.sourceLocation {
                    Text(src).font(.system(size: 10.5, design: .monospaced)).foregroundStyle(.tertiary)
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(Array(t.messages.enumerated()), id: \.element.id) { idx, m in
                            message(m, first: idx == 0, thread: t)
                        }
                        if t.awaitingReply {
                            TypingDots().padding(.leading, 4)
                        }
                    }
                }
                .frame(maxHeight: 280)
                HStack(spacing: 6) {
                    Image(systemName: "arrowshape.turn.up.left").font(.system(size: 10)).foregroundStyle(.secondary)
                    TextField("Reply", text: $reply, axis: .vertical)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12.5))
                        .lineLimit(1...5)
                        .onSubmit {
                            store.replyToThread(threadId, text: reply)
                            reply = ""
                        }
                }
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 7).fill(Color.white.opacity(0.05)))
            }
            .padding(14)
            .frame(width: 360)
        } else {
            Text("Thread deleted").padding()
        }
    }

    private func message(_ m: ThreadMessage, first: Bool, thread: PDFThread) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                Text(m.author == .user ? "You" : "Claude").font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(m.author == .claude ? Theme.violet : .primary)
                TimelineView(.periodic(from: .now, by: 10)) { _ in
                    Text(m.date.shortAgo).font(.system(size: 10.5)).foregroundStyle(.secondary)
                }
                if first, m.author == .user, let s = store.session(thread.sessionId) {
                    Text("· Sent to \(s.title)").font(.system(size: 10.5)).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Text(m.text)
                .font(.system(size: 12.5))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 9).padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: 8)
                    .fill(m.author == .claude ? Theme.violet.opacity(0.14) : Color.white.opacity(0.06)))
        }
    }
}

/// "• • •" animated indicator shown while Claude works on a thread.
struct TypingDots: View {
    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.35)) { ctx in
            let phase = Int(ctx.date.timeIntervalSinceReferenceDate / 0.35) % 3
            HStack(spacing: 4) {
                ForEach(0..<3) { i in
                    Circle().fill(Theme.violet).frame(width: 5, height: 5).opacity(i == phase ? 1 : 0.35)
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(Capsule().fill(Theme.violet.opacity(0.18)))
        }
    }
}

// MARK: - SwiftUI wrapper

struct PDFReviewRepresentable: NSViewRepresentable {
    @EnvironmentObject var store: AppStore
    let path: String
    let workspaceId: UUID
    @ObservedObject var model: PDFReviewModel

    func makeNSView(context: Context) -> PDFReviewController {
        let c = PDFReviewController(path: path, workspaceId: workspaceId, store: store, model: model)
        model.controller = c
        return c
    }

    func updateNSView(_ c: PDFReviewController, context: Context) {
        // Runs whenever the store changes: keep highlights in sync with threads.
        _ = store.threads.count
        _ = model.showResolved
        DispatchQueue.main.async { c.syncAnnotations() }
    }
}

/// PDF pane = PDF view + floating thread toolbar.
struct PDFReviewPane: View {
    @EnvironmentObject var store: AppStore
    let path: String
    let workspaceId: UUID
    @StateObject private var model = PDFReviewModel()

    var body: some View {
        let threads = store.threads(for: path).filter { !$0.resolved || model.showResolved }
        ZStack(alignment: .topTrailing) {
            PDFReviewRepresentable(path: path, workspaceId: workspaceId, model: model)
            if let err = model.loadError {
                Text(err).foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            VStack {
                // Side by side when there's room; otherwise the build bar sits above the comment
                // toolbar. Both keep their natural width so their text never wraps into a column.
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: 8) {
                        BuildBar(pdf: path, workspaceId: workspaceId).fixedSize()
                        Spacer(minLength: 0)
                        toolbar(threads).fixedSize()
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        BuildBar(pdf: path, workspaceId: workspaceId).fixedSize()
                        toolbar(threads).fixedSize()
                    }
                }
                Spacer()
                BuildIssuesPanel(pdf: path, workspaceId: workspaceId)
            }
            .padding(10)
        }
    }

    private func toolbar(_ threads: [PDFThread]) -> some View {
        HStack(spacing: 2) {
            if !threads.isEmpty {
                Button { step(-1, threads) } label: { Image(systemName: "chevron.left") }
                Text("\(min(model.currentThread, threads.count - 1) + 1) of \(threads.count)")
                    .font(.system(size: 11, weight: .medium)).monospacedDigit()
                    .padding(.horizontal, 2)
                    .onTapGesture { step(0, threads) }
                Button { step(1, threads) } label: { Image(systemName: "chevron.right") }
                Divider().frame(height: 14).padding(.horizontal, 3)
            } else {
                Image(systemName: "info.circle")
                    .font(.system(size: 11)).foregroundStyle(.secondary).padding(.horizontal, 4)
                    .help("Select text to comment for Claude · ⌘-click to jump to the source")
            }
            Button { model.showResolved.toggle() } label: {
                Image(systemName: model.showResolved ? "checkmark.circle.fill" : "checkmark.circle")
            }
            .help(model.showResolved ? "Hide resolved threads" : "Show resolved threads")
            Button { store.clearResolvedThreads(path: path) } label: { Image(systemName: "trash") }
                .help("Delete resolved threads")
            Button { model.controller?.reload() } label: { Image(systemName: "arrow.clockwise") }
                .help("Reload (also automatic when the file changes)")
            Button { model.controller?.pdfView.autoScales = true } label: { Image(systemName: "arrow.left.and.right") }
                .help("Fit width")
        }
        .buttonStyle(HoverButtonStyle(padding: 4))
        .font(.system(size: 11))
        .foregroundStyle(.white.opacity(0.85))
        .padding(.horizontal, 6).padding(.vertical, 3)
        .background(Capsule().fill(Color(white: 0.12).opacity(0.85)))
        .overlay(Capsule().stroke(Color.white.opacity(0.08)))
    }

    private func step(_ delta: Int, _ threads: [PDFThread]) {
        guard !threads.isEmpty else { return }
        model.currentThread = (min(model.currentThread, threads.count - 1) + delta + threads.count) % threads.count
        model.controller?.goToThread(threads[model.currentThread].id)
    }
}
