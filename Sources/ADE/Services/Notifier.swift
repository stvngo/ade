import AppKit
import UserNotifications

/// macOS notifications for agents that finish (or need input) while ADE is in the background.
/// Clicking a notification jumps to that session.
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = Notifier()
    weak var store: AppStore?
    private var requested = false

    /// UNUserNotificationCenter crashes outside an app bundle (e.g. `swift run`).
    private var available: Bool { Bundle.main.bundleIdentifier != nil && Bundle.main.bundlePath.hasSuffix(".app") }

    func setUp(store: AppStore) {
        self.store = store
        guard available else { return }
        UNUserNotificationCenter.current().delegate = self
    }

    func notify(sessionId: UUID, title: String, body: String) {
        guard available else { return }
        let center = UNUserNotificationCenter.current()
        let post = {
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            content.sound = .default
            content.userInfo = ["session": sessionId.uuidString]
            let request = UNNotificationRequest(identifier: sessionId.uuidString, content: content, trigger: nil)
            center.add(request)
        }
        if requested { post(); return }
        requested = true
        center.requestAuthorization(options: [.alert, .sound, .badge]) { granted, _ in
            if granted { post() }
        }
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        if let id = (response.notification.request.content.userInfo["session"] as? String).flatMap(UUID.init) {
            DispatchQueue.main.async {
                NSApp.activate(ignoringOtherApps: true)
                self.store?.select(id)
            }
        }
        completionHandler()
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([])  // ADE is frontmost: the green highlight is enough.
    }
}
