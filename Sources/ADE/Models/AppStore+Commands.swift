import Foundation

/// `ade` CLI commands beyond the core ones handled in AppStore.handleBridge.
extension AppStore {
    func handleExtendedCommand(_ msg: BridgeMessage) {
        switch msg.command {
        case "calendar":
            let days = Int(msg.args.first ?? "1") ?? 1
            bridge.respond(msg.requestId, calendar?.agendaText(days: days) ?? "Calendar unavailable.")

        default:
            bridge.respond(msg.requestId, "ade: unknown command '\(msg.command)'. Run `ade help`.")
        }
    }
}
