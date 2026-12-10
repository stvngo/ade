import AppKit
import SwiftUI

extension Notification.Name {
    /// Save every open editor with unsaved changes (⌘S, before builds, before quitting).
    static let adeSaveEditors = Notification.Name("ADESaveEditors")
    /// The editor font size (zoom) changed.
    static let adeEditorFontChanged = Notification.Name("ADEEditorFontChanged")
}

/// A request to show a line in an editor (from ⌘-click in a PDF or a build error).
struct EditorJump: Equatable {
    var path: String
    var line: Int
    var nonce = UUID()
}

// MARK: - Syntax highlighting

enum EditorTheme {
    static let defaultFontSize: CGFloat = 12.5
    static let fontSizeRange: ClosedRange<CGFloat> = 8...32
    /// Current editor font size (set from Settings; shared by all editors).
    static var fontSize: CGFloat = defaultFontSize

    static var font: NSFont { NSFont.monospacedSystemFont(ofSize: fontSize, weight: .regular) }
    static var italicFont: NSFont {
        NSFont(descriptor: font.fontDescriptor.withSymbolicTraits(.italic), size: fontSize) ?? font
    }
    static var boldFont: NSFont { NSFont.monospacedSystemFont(ofSize: fontSize, weight: .semibold) }
    static var gutterFont: NSFont { NSFont.monospacedDigitSystemFont(ofSize: max(8, fontSize * 0.84), weight: .regular) }
    static var gutterBoldFont: NSFont { NSFont.monospacedDigitSystemFont(ofSize: max(8, fontSize * 0.84), weight: .semibold) }
    static let text = NSColor(red: 0.86, green: 0.88, blue: 0.91, alpha: 1)
    static let command = NSColor(red: 0.62, green: 0.55, blue: 0.98, alpha: 1)
    static let environment = NSColor(red: 0.98, green: 0.66, blue: 0.30, alpha: 1)
    static let math = NSColor(red: 0.55, green: 0.85, blue: 0.62, alpha: 1)
    static let comment = NSColor(white: 0.50, alpha: 1)
    static let brace = NSColor(red: 0.90, green: 0.78, blue: 0.48, alpha: 1)
    static let heading = NSColor(red: 0.45, green: 0.70, blue: 1.0, alpha: 1)
    static let gutter = NSColor(white: 0.45, alpha: 1)
    static let background = NSColor(red: 0.115, green: 0.125, blue: 0.15, alpha: 1)
    static let currentLine = NSColor(white: 1, alpha: 0.045)
}

/// Regex-based highlighting for LaTeX and Markdown, applied to edited paragraphs only.
final class SyntaxHighlighter: NSObject, NSTextStorageDelegate {
    enum Language { case latex, markdown, plain }
    let language: Language

    init(path: String) {
        switch (path as NSString).pathExtension.lowercased() {
        case "tex", "sty", "cls", "bib", "ltx", "dtx", "bst": language = .latex
        case "md", "markdown", "typ": language = .markdown
        default: language = .plain
        }
    }

    private static func re(_ p: String, _ o: NSRegularExpression.Options = []) -> NSRegularExpression {
        try! NSRegularExpression(pattern: p, options: o)
    }

    enum Style { case normal, bold, italic }
    struct Rule { var regex: NSRegularExpression; var color: NSColor?; var style: Style = .normal }

    private static let latexRules: [Rule] = [
        Rule(regex: re(#"[{}\[\]]"#), color: EditorTheme.brace),
        Rule(regex: re(#"\\[A-Za-z@]+\*?|\\."#), color: EditorTheme.command),
        Rule(regex: re(#"\\(?:begin|end)\{[^}\n]*\}"#), color: EditorTheme.environment),
        Rule(regex: re(#"\\(?:section|subsection|subsubsection|chapter|paragraph)\*?\{[^}\n]*\}"#), color: nil, style: .bold),
        Rule(regex: re(#"\$\$[^$]*\$\$|\$[^$\n]*\$|\\\([^\n]*?\\\)|\\\[[^\n]*?\\\]"#), color: EditorTheme.math),
        Rule(regex: re(#"(?<!\\)%.*$"#, [.anchorsMatchLines]), color: EditorTheme.comment, style: .italic),
    ]
    private static let markdownRules: [Rule] = [
        Rule(regex: re(#"^#{1,6} .*$"#, [.anchorsMatchLines]), color: EditorTheme.heading, style: .bold),
        Rule(regex: re(#"\*\*[^*\n]+\*\*"#), color: nil, style: .bold),
        Rule(regex: re(#"`[^`\n]+`"#), color: EditorTheme.environment),
        Rule(regex: re(#"\$[^$\n]*\$"#), color: EditorTheme.math),
        Rule(regex: re(#"^\s*(?:[-*+]|\d+\.) "#, [.anchorsMatchLines]), color: EditorTheme.command),
        Rule(regex: re(#"<!--[\s\S]*?-->"#), color: EditorTheme.comment),
    ]

    static var baseAttributes: [NSAttributedString.Key: Any] {
        [.font: EditorTheme.font, .foregroundColor: EditorTheme.text]
    }

    func highlight(_ storage: NSTextStorage, in range: NSRange) {
        guard range.length > 0 else { return }
        storage.setAttributes(Self.baseAttributes, range: range)
        let rules: [Rule]
        switch language {
        case .latex: rules = Self.latexRules
        case .markdown: rules = Self.markdownRules
        case .plain: return
        }
        let text = storage.string
        let bold = EditorTheme.boldFont, italic = EditorTheme.italicFont
        for rule in rules {
            var attrs: [NSAttributedString.Key: Any] = [:]
            if let c = rule.color { attrs[.foregroundColor] = c }
            if rule.style == .bold { attrs[.font] = bold }
            if rule.style == .italic { attrs[.font] = italic }
            rule.regex.enumerateMatches(in: text, range: range) { match, _, _ in
                if let r = match?.range { storage.addAttributes(attrs, range: r) }
            }
        }
    }

    func textStorage(_ textStorage: NSTextStorage, didProcessEditing editedMask: NSTextStorageEditActions,
                     range editedRange: NSRange, changeInLength delta: Int) {
        guard editedMask.contains(.editedCharacters) else { return }
        let ns = textStorage.string as NSString
        // Re-highlight whole paragraphs around the edit (comments and math are line-scoped).
        let r = ns.paragraphRange(for: NSRange(location: min(editedRange.location, ns.length), length: min(editedRange.length, ns.length - min(editedRange.location, ns.length))))
        highlight(textStorage, in: r)
    }
}

// MARK: - Line numbers

/// Line-number gutter drawn beside the editor's scroll view (not an NSRulerView, whose tiling on
/// macOS 14 lets the clip view slide under the ruler and hide the start of each line).
final class LineNumberGutter: NSView {
    private weak var textView: NSTextView?
    private weak var clipView: NSClipView?
    /// Character offsets where each line starts (rebuilt when the text changes).
    private var lineStarts: [Int] = [0]
    var onWidthChange: ((CGFloat) -> Void)?
    private(set) var width: CGFloat = 42

    override var isFlipped: Bool { true }

    init(textView: NSTextView, clipView: NSClipView) {
        self.textView = textView
        self.clipView = clipView
        super.init(frame: .zero)
        rebuildLineIndex()
    }

    required init?(coder: NSCoder) { fatalError() }

    func rebuildLineIndex() {
        guard let text = textView?.string as NSString? else { return }
        var starts = [0]
        var i = 0
        let n = text.length
        while i < n {
            let r = text.lineRange(for: NSRange(location: i, length: 0))
            i = NSMaxRange(r)
            if i < n || (i == n && n > 0 && text.character(at: n - 1) == 10) { starts.append(i) }
        }
        lineStarts = starts
        let digits = max(3, String(starts.count).count)
        let w = CGFloat(digits) * ceil(EditorTheme.fontSize * 0.84 * 0.62) + 18
        if w != width { width = w; onWidthChange?(w) }
        needsDisplay = true
    }

    /// 0-based line containing a character offset.
    func lineIndex(for location: Int) -> Int {
        var lo = 0, hi = lineStarts.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if lineStarts[mid] <= location { lo = mid } else { hi = mid - 1 }
        }
        return lo
    }

    func characterOffset(ofLine line: Int) -> Int {
        lineStarts[max(0, min(line, lineStarts.count - 1))]
    }

    var lineCount: Int { lineStarts.count }

    override func draw(_ dirtyRect: NSRect) {
        EditorTheme.background.setFill()
        bounds.fill()
        guard let tv = textView, let clip = clipView, let lm = tv.layoutManager, let tc = tv.textContainer else { return }
        let visible = clip.bounds
        let glyphs = lm.glyphRange(forBoundingRect: visible, in: tc)
        let chars = lm.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        let text = tv.string as NSString
        let current = lineIndex(for: tv.selectedRange().location)
        let attrs: [NSAttributedString.Key: Any] = [.font: EditorTheme.gutterFont, .foregroundColor: EditorTheme.gutter]
        let currentAttrs: [NSAttributedString.Key: Any] = [.font: EditorTheme.gutterBoldFont, .foregroundColor: EditorTheme.text]
        var line = lineIndex(for: chars.location)
        while line < lineStarts.count {
            let index = lineStarts[line]
            if index > NSMaxRange(chars) { break }
            let fragment: NSRect
            if index < text.length {
                fragment = lm.lineFragmentRect(forGlyphAt: lm.glyphIndexForCharacter(at: index), effectiveRange: nil)
            } else {
                fragment = lm.extraLineFragmentRect
            }
            // Text-view coordinates → gutter coordinates (both flipped; the gutter doesn't scroll).
            let y = fragment.minY + tv.textContainerInset.height - visible.minY
            let label = "\(line + 1)" as NSString
            let a = line == current ? currentAttrs : attrs
            let size = label.size(withAttributes: a)
            label.draw(at: NSPoint(x: width - size.width - 8, y: y + (fragment.height - size.height) / 2), withAttributes: a)
            line += 1
        }
    }
}

/// Container that lays out the gutter and the scroll view side by side.
final class EditorContainer: NSView {
    override var isFlipped: Bool { true }
}

/// Text view that turns trackpad pinches into font-size zoom.
final class EditorTextView: NSTextView {
    var onZoom: ((CGFloat) -> Void)?
    private var pinch: CGFloat = 0

    override func magnify(with event: NSEvent) {
        guard let onZoom else { return super.magnify(with: event) }
        pinch += event.magnification
        // Step one point per ~8% of pinch, so zooming feels smooth but not jumpy.
        while abs(pinch) >= 0.08 {
            onZoom(pinch > 0 ? 1 : -1)
            pinch -= pinch > 0 ? 0.08 : -0.08
        }
        if event.phase == .ended || event.phase == .cancelled { pinch = 0 }
    }
}

// MARK: - Editor controller

/// Owns the NSTextView for one file: loading, saving, live reload, highlighting and jumps.
final class EditorController: NSObject, NSTextViewDelegate {
    let path: String
    let scrollView: NSScrollView
    let textView: NSTextView
    /// Gutter + scroll view; this is what gets embedded in SwiftUI.
    let container = EditorContainer(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
    private(set) var ruler: LineNumberGutter!
    private let highlighter: SyntaxHighlighter
    private var lastModified: Date?
    private var timer: Timer?
    private var loading = false

    var onDirtyChange: ((Bool) -> Void)?
    var onConflict: ((Bool) -> Void)?
    var onCursor: ((Int, Int) -> Void)?

    private(set) var isDirty = false {
        didSet { if oldValue != isDirty { onDirtyChange?(isDirty) } }
    }
    private(set) var hasConflict = false {
        didSet { if oldValue != hasConflict { onConflict?(hasConflict) } }
    }

    init(path: String) {
        self.path = path
        highlighter = SyntaxHighlighter(path: path)
        scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        textView = EditorTextView(usingTextLayoutManager: false)   // TextKit 1 for the line-number gutter
        textView.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
        super.init()

        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = true
        scrollView.backgroundColor = EditorTheme.background
        scrollView.documentView = textView

        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.textContainerInset = NSSize(width: 6, height: 10)
        textView.backgroundColor = EditorTheme.background
        textView.drawsBackground = true
        textView.insertionPointColor = NSColor(red: 0.62, green: 0.55, blue: 0.98, alpha: 1)
        textView.selectedTextAttributes = [.backgroundColor: NSColor(red: 0.62, green: 0.55, blue: 0.98, alpha: 0.32)]
        textView.font = EditorTheme.font
        textView.typingAttributes = SyntaxHighlighter.baseAttributes
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        // LaTeX-hostile "smart" features off.
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.isAutomaticLinkDetectionEnabled = false
        textView.smartInsertDeleteEnabled = false
        textView.delegate = self
        textView.textStorage?.delegate = highlighter

        ruler = LineNumberGutter(textView: textView, clipView: scrollView.contentView)
        container.addSubview(ruler)
        container.addSubview(scrollView)
        layoutGutter(width: ruler.width)
        ruler.onWidthChange = { [weak self] w in self?.layoutGutter(width: w) }

        NotificationCenter.default.addObserver(self, selector: #selector(saveIfDirty), name: .adeSaveEditors, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(applyFontSize), name: .adeEditorFontChanged, object: nil)
        scrollView.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: scrollView.contentView,
                                               queue: .main) { [weak self] _ in self?.ruler.needsDisplay = true }

        load()
        timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in self?.checkDisk() }
    }

    private func layoutGutter(width: CGFloat) {
        let b = container.bounds
        ruler.frame = NSRect(x: 0, y: 0, width: width, height: b.height)
        ruler.autoresizingMask = [.height]
        scrollView.frame = NSRect(x: width, y: 0, width: max(0, b.width - width), height: b.height)
        scrollView.autoresizingMask = [.width, .height]
    }

    deinit {
        timer?.invalidate()
        NotificationCenter.default.removeObserver(self)
    }

    func stop() { timer?.invalidate() }

    // MARK: File IO

    private func modificationDate() -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
    }

    private func readFile() -> String? {
        guard let data = FileManager.default.contents(atPath: path) else { return nil }
        return String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1)
    }

    /// Loads (or reloads) the file, keeping the selection and scroll position.
    func load() {
        guard let text = readFile(), let storage = textView.textStorage else { return }
        let selection = textView.selectedRange()
        let origin = scrollView.contentView.bounds.origin
        loading = true
        storage.beginEditing()
        storage.replaceCharacters(in: NSRange(location: 0, length: storage.length), with: text)
        highlighter.highlight(storage, in: NSRange(location: 0, length: storage.length))
        storage.endEditing()
        loading = false
        let len = (text as NSString).length
        textView.setSelectedRange(NSRange(location: min(selection.location, len), length: 0))
        scrollView.contentView.scroll(to: origin)
        scrollView.reflectScrolledClipView(scrollView.contentView)
        ruler.rebuildLineIndex()
        lastModified = modificationDate()
        isDirty = false
        hasConflict = false
        textView.undoManager?.removeAllActions()
    }

    /// Told when the file is saved from ADE (auto-build listens).
    var onSave: ((String) -> Void)?

    @discardableResult
    func save() -> Bool {
        do {
            try textView.string.write(toFile: path, atomically: true, encoding: .utf8)
            lastModified = modificationDate()
            isDirty = false
            hasConflict = false
            onSave?(path)
            return true
        } catch {
            NSSound.beep()
            return false
        }
    }

    @objc func saveIfDirty() { if isDirty { save() } }

    /// Re-applies fonts after a zoom change, keeping the cursor line in view.
    @objc func applyFontSize() {
        guard let storage = textView.textStorage else { return }
        let caret = textView.selectedRange()
        textView.font = EditorTheme.font
        textView.typingAttributes = SyntaxHighlighter.baseAttributes
        storage.beginEditing()
        highlighter.highlight(storage, in: NSRange(location: 0, length: storage.length))
        storage.endEditing()
        textView.scrollRangeToVisible(caret)
        ruler.rebuildLineIndex()
        ruler.needsDisplay = true
    }

    /// Picks up edits made outside ADE (e.g. Claude changing the file).
    private func checkDisk() {
        guard let m = modificationDate(), m != lastModified else { return }
        if Date().timeIntervalSince(m) < 0.3 { return }    // still being written
        if isDirty {
            hasConflict = true
        } else {
            load()
        }
    }

    func keepMine() {
        lastModified = modificationDate()
        hasConflict = false
        save()
    }

    // MARK: Navigation

    /// Scrolls to a 1-based line, selects it and flashes it.
    func jump(to line: Int) {
        let ns = textView.string as NSString
        let start = ruler.characterOffset(ofLine: line - 1)
        guard start <= ns.length else { return }
        var lineRange = ns.lineRange(for: NSRange(location: start, length: 0))
        if lineRange.length > 0, NSMaxRange(lineRange) <= ns.length, ns.character(at: NSMaxRange(lineRange) - 1) == 10 {
            lineRange.length -= 1
        }
        textView.window?.makeFirstResponder(textView)
        textView.setSelectedRange(NSRange(location: lineRange.location, length: 0))
        // Put the line about a third of the way down.
        if let lm = textView.layoutManager, let tc = textView.textContainer {
            lm.ensureLayout(for: tc)
            let glyphs = lm.glyphRange(forCharacterRange: lineRange, actualCharacterRange: nil)
            let rect = lm.boundingRect(forGlyphRange: glyphs, in: tc)
            let target = max(0, rect.minY - scrollView.contentView.bounds.height / 3)
            scrollView.contentView.scroll(to: NSPoint(x: 0, y: target))
            scrollView.reflectScrolledClipView(scrollView.contentView)
        }
        if lineRange.length > 0 { textView.showFindIndicator(for: lineRange) }
        ruler.needsDisplay = true
    }

    // MARK: NSTextViewDelegate

    func textDidChange(_ notification: Notification) {
        guard !loading else { return }
        isDirty = true
        ruler.rebuildLineIndex()
    }

    func textViewDidChangeSelection(_ notification: Notification) {
        let loc = textView.selectedRange().location
        let line = ruler.lineIndex(for: loc)
        onCursor?(line + 1, loc - ruler.characterOffset(ofLine: line) + 1)
        ruler.needsDisplay = true
    }
}

// MARK: - SwiftUI

/// Hosts an editor's scroll view. The controller outlives this view (see EditorRegistry), so the
/// scroll view is re-parented rather than recreated, like terminals.
struct CodeEditorView: NSViewRepresentable {
    let controller: EditorController

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ container: NSView, context: Context) {
        let sv = controller.container
        guard sv.superview !== container else { return }
        sv.removeFromSuperview()
        sv.frame = container.bounds
        sv.autoresizingMask = [.width, .height]
        container.addSubview(sv)
    }
}

/// Editor tab: header (name, line:col, save state), conflict banner, and the editor.
struct TextFilePane: View {
    @EnvironmentObject var store: AppStore
    let path: String
    let workspaceId: UUID
    @StateObject private var model = EditorModel()

    var body: some View {
        VStack(spacing: 0) {
            header
            if model.conflict {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.orange)
                    Text("This file changed on disk while you had unsaved edits.").font(.system(size: 12))
                    Spacer()
                    Button("Reload from Disk") { model.controller?.load() }
                    Button("Keep Mine") { model.controller?.keepMine() }
                }
                .controlSize(.small)
                .padding(.horizontal, 12).padding(.vertical, 7)
                .background(Theme.orange.opacity(0.14))
            }
            if let controller = model.controller {
                CodeEditorView(controller: controller)
            } else {
                Color(nsColor: EditorTheme.background)
            }
        }
        .onAppear { model.attach(path: path, store: store) }
        .onDisappear { model.detach() }
        .onChange(of: store.editorJump) { _, jump in model.applyJump(jump) }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: "chevron.left.forwardslash.chevron.right").font(.system(size: 10)).foregroundStyle(.secondary)
            Text(path.lastPathComponent).font(.system(size: 12, weight: .semibold))
            if model.dirty {
                Text("Edited").font(.system(size: 10.5, weight: .medium)).foregroundStyle(Theme.orange)
            }
            Spacer()
            Text("Ln \(model.line), Col \(model.column)").font(.system(size: 10.5).monospacedDigit()).foregroundStyle(.secondary)
            HStack(spacing: 0) {
                Button { store.zoomEditor(by: -1) } label: { Image(systemName: "minus").font(.system(size: 9, weight: .semibold)) }
                    .help("Zoom out (⌘- or pinch)")
                Button { store.resetEditorZoom() } label: {
                    Text("\(Int((store.settings.editorFontSize / Double(EditorTheme.defaultFontSize) * 100).rounded()))%")
                        .font(.system(size: 10.5).monospacedDigit())
                        .frame(minWidth: 34)
                }
                .help("Reset zoom")
                Button { store.zoomEditor(by: 1) } label: { Image(systemName: "plus").font(.system(size: 9, weight: .semibold)) }
                    .help("Zoom in (⌘= or pinch)")
            }
            .buttonStyle(HoverButtonStyle(padding: 3))
            .foregroundStyle(.secondary)
            Button { model.controller?.save() } label: {
                Text("Save").font(.system(size: 11, weight: .semibold))
            }
            .buttonStyle(HoverButtonStyle(padding: 4))
            .disabled(!model.dirty)
            .help("Save (⌘S)")
            Menu {
                Button("Reload from Disk") { model.controller?.load() }
                Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }
                Button("Open in External Editor") { DocumentBuild.openInEditor(file: path, line: model.line) }
            } label: {
                Image(systemName: "ellipsis")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
        }
        .padding(.horizontal, 12)
        .frame(height: 30)
        .background(Color(nsColor: EditorTheme.background))
        .overlay(alignment: .bottom) { Theme.hairline.frame(height: 1) }
    }
}

/// Keeps editors alive while their tab is open (like terminals), so switching tabs keeps
/// unsaved edits and undo history.
final class EditorRegistry {
    private var controllers: [String: EditorController] = [:]

    func controller(for path: String) -> EditorController {
        if let c = controllers[path] { return c }
        let c = EditorController(path: path)
        controllers[path] = c
        return c
    }

    func existing(_ path: String) -> EditorController? { controllers[path] }

    func close(_ path: String) {
        controllers.removeValue(forKey: path)?.stop()
    }

    func save(_ path: String) { controllers[path]?.saveIfDirty() }

    var dirtyPaths: [String] { controllers.values.filter(\.isDirty).map(\.path) }

    /// The editor that has keyboard focus, if any.
    var focused: EditorController? {
        guard let tv = NSApp.keyWindow?.firstResponder as? NSTextView else { return nil }
        return controllers.values.first { $0.textView === tv }
    }

    /// ⌘S: saves the editor being typed in, or every editor with unsaved edits.
    func saveFocused() {
        if let tv = NSApp.keyWindow?.firstResponder as? NSTextView,
           let c = controllers.values.first(where: { $0.textView === tv }) {
            c.save()
        } else {
            controllers.values.filter(\.isDirty).forEach { $0.save() }
        }
    }
}

/// Bridges the AppKit controller to SwiftUI state and the store.
final class EditorModel: ObservableObject {
    @Published var controller: EditorController?
    @Published var dirty = false
    @Published var conflict = false
    @Published var line = 1
    @Published var column = 1
    private weak var store: AppStore?

    func attach(path: String, store: AppStore) {
        guard controller == nil else { return }
        self.store = store
        let c = store.editors.controller(for: path)
        c.onSave = { [weak store] path in store?.builds.sourceSaved(path) }
        (c.textView as? EditorTextView)?.onZoom = { [weak store] step in store?.zoomEditor(by: Double(step)) }
        dirty = c.isDirty
        conflict = c.hasConflict
        c.onDirtyChange = { [weak self] dirty in
            DispatchQueue.main.async {
                self?.dirty = dirty
                if dirty { store.dirtyFiles.insert(path) } else { store.dirtyFiles.remove(path) }
            }
        }
        c.onConflict = { [weak self] conflict in DispatchQueue.main.async { self?.conflict = conflict } }
        c.onCursor = { [weak self] line, col in self?.line = line; self?.column = col }
        controller = c
        // A jump may have been requested before this tab existed.
        DispatchQueue.main.async { [weak self] in self?.applyJump(store.editorJump) }
    }

    func applyJump(_ jump: EditorJump?) {
        guard let jump, let c = controller, jump.path == c.path else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { c.jump(to: jump.line) }
    }

    func detach() {
        // The registry keeps the editor (and any unsaved edits) until its tab is closed.
        controller?.onCursor = nil
    }
}
