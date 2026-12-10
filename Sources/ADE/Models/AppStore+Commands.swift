import Foundation

/// `ade` CLI commands beyond the core ones handled in AppStore.handleBridge.
extension AppStore {
    func handleExtendedCommand(_ msg: BridgeMessage) {
        switch msg.command {
        case "pdf.reply":
            guard msg.args.count >= 2 else {
                bridge.respond(msg.requestId, "usage: ade pdf.reply <thread-id> \"<text>\""); return
            }
            let id = msg.args[0].trimmingCharacters(in: .whitespaces)
            if claudeRepliedToThread(id, text: msg.args[1]) {
                bridge.respond(msg.requestId, "Replied in thread \(id).")
            } else {
                bridge.respond(msg.requestId, "ade: no PDF thread with id \(id)")
            }

        case "build":
            let wsId = session(msg.sessionId)?.workspaceId ?? selectedWorkspace?.id
            guard let pdf = pdfToBuild(argument: msg.args.first, wsId: wsId), let root = buildRoot(for: pdf, wsId: wsId) else {
                bridge.respond(msg.requestId, "ade: no PDF to build. Pass one: ade build path/to/file.pdf"); return
            }
            if let wsId { openFile(pdf, in: wsId, focus: false) }
            builds.build(pdf: pdf, root: root) { [weak self] result in
                self?.bridge.respond(msg.requestId, Self.buildReport(pdf: pdf, result: result))
            }

        case "calendar":
            let days = Int(msg.args.first ?? "1") ?? 1
            bridge.respond(msg.requestId, calendar?.agendaText(days: days) ?? "Calendar unavailable.")

        case "todo.add":
            let text = msg.args.joined(separator: " ")
            guard !text.trimmingCharacters(in: .whitespaces).isEmpty else {
                bridge.respond(msg.requestId, "usage: ade todo.add \"<text>\""); return
            }
            addTodo(text)
            bridge.respond(msg.requestId, "Added to Today: \(text)")

        case "todo.list":
            bridge.respond(msg.requestId, todoListText)

        default:
            bridge.respond(msg.requestId, "ade: unknown command '\(msg.command)'. Run `ade help`.")
        }
    }
}
