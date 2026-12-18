import UserNotifications

// Only fixed messages from MenuModel reach Notification Center.
final class MenuAlerts: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    static let shared = MenuAlerts()

    func requestPermission() async -> Bool {
        let center = UNUserNotificationCenter.current()
        return (try? await center.requestAuthorization(options: [.alert])) == true
    }

    func post(_ message: String) {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        let content = UNMutableNotificationContent()
        content.title = "Inkfall"
        content.body = message
        let request = UNNotificationRequest(identifier: "inkfall.playback", content: content, trigger: nil)
        center.add(request) { _ in }
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner])
    }
}
