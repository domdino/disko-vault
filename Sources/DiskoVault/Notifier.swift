import Foundation
import UserNotifications
import VaultCore

/// Banners, and what is done when one is clicked.
@MainActor
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = Notifier()

    enum Answer: String { case open, allow, block }
    var onAccessAnswer: ((UUID, String, Answer) -> Void)?

    private static let accessCategory = "access"

    func start() {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.setNotificationCategories([UNNotificationCategory(
            identifier: Self.accessCategory,
            actions: [UNNotificationAction(identifier: Answer.allow.rawValue, title: "Allow Read and Write"),
                      UNNotificationAction(identifier: Answer.block.rawValue, title: "Not Allowed", options: .destructive)],
            intentIdentifiers: [])])
    }

    /// Asked for when it is first of use, not at launch.
    func requestAuthorization() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    func isOff() async -> Bool {
        await UNUserNotificationCenter.current().notificationSettings().authorizationStatus == .denied
    }

    func notify(title: String, body: String) { post(title: title, body: body) }

    func notifyAccess(title: String, body: String, watchID: UUID, appKey: String) {
        // One banner per app and folder: the newest takes the older one's place.
        post(title: title, body: body, id: "\(watchID)|\(appKey)", category: Self.accessCategory,
             info: ["watch": watchID.uuidString, "app": appKey])
    }

    private func post(title: String, body: String, id: String = UUID().uuidString, category: String = "",
                      info: [String: String] = [:]) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.categoryIdentifier = category
        content.userInfo = info
        let center = UNUserNotificationCenter.current()
        let request = UNNotificationRequest(identifier: id, content: content, trigger: nil)
        Task {
            // Asks the first time only; afterwards it answers at once.
            if (try? await center.requestAuthorization(options: [.alert, .sound])) == true { try? await center.add(request) }
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification)
        async -> UNNotificationPresentationOptions { [.banner, .list, .sound] }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let info = response.notification.request.content.userInfo
        guard let watch = (info["watch"] as? String).flatMap(UUID.init(uuidString:)), let app = info["app"] as? String else { return }
        let answer: Answer? = switch response.actionIdentifier {
        case UNNotificationDefaultActionIdentifier: .open
        default: Answer(rawValue: response.actionIdentifier)
        }
        if let answer { await MainActor.run { onAccessAnswer?(watch, app, answer) } }
    }
}
