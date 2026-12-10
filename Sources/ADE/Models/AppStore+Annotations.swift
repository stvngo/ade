import AppKit
import Foundation

/// Sending images the user drew on to Claude.
extension AppStore {
    struct AnnotationSendError: LocalizedError {
        var message: String
        var errorDescription: String? { message }
    }

    /// Burns the marks into the image, saves it under `<workspace>/.ade/annotations/` (kept out of
    /// `git status`) and pastes a message pointing at it into the workspace's Claude session.
    /// Returns the session it went to.
    func sendAnnotatedImage(path: String, image: NSImage, wsId: UUID, note: String) -> Result<Session, AnnotationSendError> {
        guard let ws = workspace(wsId) else { return .failure(.init(message: "No workspace for this image.")) }
        let strokes = imageAnnotations[path] ?? []
        guard let png = AnnotationRenderer.renderPNG(image, strokes: strokes) else {
            return .failure(.init(message: "Couldn't render the annotated image."))
        }
        let dir = "\(ws.path)/.ade/annotations"
        let stamp = Self.annotationStamp.string(from: Date())
        let base = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        let out = "\(dir)/\(base)-annotated-\(stamp).png"
        do {
            try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            try png.write(to: URL(fileURLWithPath: out))
        } catch {
            return .failure(.init(message: "Couldn't save the annotated image: \(error.localizedDescription)"))
        }
        DispatchQueue.global(qos: .utility).async { Git.excludeLocally(".ade/", in: ws.path) }

        guard let target = targetSession(for: wsId) else { return .failure(.init(message: "No Claude session to send to.")) }
        let original = path.hasPrefix(ws.path + "/") ? String(path.dropFirst(ws.path.count + 1)) : path.abbreviatingHome
        var message = "The user drew on \(original) in ADE's image viewer"
        message += strokes.isEmpty ? " and sent it to you" : " (\(strokes.count) mark\(strokes.count == 1 ? "" : "s"): \(Self.describe(strokes)))"
        message += ". The annotated copy is at:\n\(out)\n\n"
        if note.isEmpty {
            message += "Read that image and act on what the markings point at."
        } else {
            let quoted = note.split(separator: "\n", omittingEmptySubsequences: false).map { "> \($0)" }.joined(separator: "\n")
            message += "The user wrote:\n\(quoted)\n\nRead the annotated image to see what the markings point at."
        }
        sendToClaude(target.id, message)
        return .success(target)
    }

    private static let annotationStamp: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss"
        return f
    }()

    /// "2 arrows, 1 box in red"
    private static func describe(_ strokes: [AnnotationStroke]) -> String {
        var counts: [(String, Int)] = []
        for tool in AnnotationTool.allCases {
            let n = strokes.filter { $0.tool == tool }.count
            guard n > 0 else { continue }
            let noun: String
            switch tool {
            case .pen: noun = n == 1 ? "freehand mark" : "freehand marks"
            case .highlighter: noun = n == 1 ? "highlight" : "highlights"
            case .arrow: noun = n == 1 ? "arrow" : "arrows"
            case .rectangle: noun = n == 1 ? "box" : "boxes"
            case .ellipse: noun = n == 1 ? "circle" : "circles"
            }
            counts.append((noun, n))
        }
        return counts.map { "\($0.1) \($0.0)" }.joined(separator: ", ")
    }
}
