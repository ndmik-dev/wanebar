import Foundation
@preconcurrency import UserNotifications
import WaneCore

/// Delivers ledger events through Notification Center (SPEC §7).
@MainActor
final class Notifier {
    private var center: UNUserNotificationCenter { .current() }

    /// Asks once when notifications are on; macOS remembers the answer.
    func requestPermission() {
        Task {
            _ = try? await center.requestAuthorization(options: [.alert, .sound])
        }
    }

    /// True only when the system accepted the notification, so the ledger records it.
    func deliver(_ event: NotificationEvent) async -> Bool {
        let content = UNMutableNotificationContent()
        content.title = event.title
        content.body = event.body
        let request = UNNotificationRequest(identifier: event.keys.joined(separator: "|"), content: content, trigger: nil)
        do {
            try await center.add(request)
            return true
        } catch {
            return false
        }
    }
}
