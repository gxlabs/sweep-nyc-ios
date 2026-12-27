import Foundation
import UserNotifications

/// Local notifications: street cleaning reminders and one-off alerts.
enum Notifier {
    static let reminderPrefix = "asp-"

    @discardableResult
    static func requestPermission() async -> Bool {
        (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])) ?? false
    }

    static func isAuthorized() async -> Bool {
        let status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        return status == .authorized || status == .provisional || status == .ephemeral
    }

    /// Replaces every pending street cleaning reminder with the given plan.
    static func replaceReminders(with planned: [PlannedReminder], now: Date = .now) async {
        let center = UNUserNotificationCenter.current()
        let pending = await center.pendingNotificationRequests().map(\.identifier).filter { $0.hasPrefix(reminderPrefix) }
        center.removePendingNotificationRequests(withIdentifiers: pending)

        for reminder in planned {
            let content = UNMutableNotificationContent()
            content.title = reminder.title
            content.body = reminder.body
            content.sound = .default
            content.interruptionLevel = .timeSensitive
            let interval = max(1, reminder.fireDate.timeIntervalSince(now))
            let trigger = UNTimeIntervalNotificationTrigger(timeInterval: interval, repeats: false)
            try? await center.add(UNNotificationRequest(identifier: reminder.id, content: content, trigger: trigger))
        }
    }

    /// Shows a notification now.
    static func post(id: String, title: String, body: String, category: String? = nil) async {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        if let category { content.categoryIdentifier = category }
        try? await UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: id, content: content, trigger: nil))
    }

    // MARK: Saved-spot notification

    static let parkedCategory = "parked"
    static let switchSideAction = "switch-side"

    /// Registers the Switch Side button. Called at launch and before posting, since the
    /// Shortcuts action can run without the app having been opened.
    static func registerCategories() {
        let switchSide = UNNotificationAction(
            identifier: switchSideAction, title: "Switch Side",
            icon: UNNotificationActionIcon(systemImageName: "arrow.left.arrow.right"))
        UNUserNotificationCenter.current().setNotificationCategories([
            UNNotificationCategory(identifier: parkedCategory, actions: [switchSide], intentIdentifiers: [])
        ])
    }

    /// Says which side of which street was saved. GPS can land mid-road or on the wrong side,
    /// so when there is another side to flip to the notification carries a Switch Side button.
    static func postParked(_ side: CurbOption, canSwitch: Bool) async {
        registerCategories()
        await post(
            id: "check-side",
            title: "Parked on \(side.street), \(side.sideText.lowercased())",
            body: "Street cleaning is \(side.rule.text). "
                + (canSwitch ? "Wrong side? Hold this notification to switch." : "Wrong spot? Open Sweep NYC to change it."),
            category: canSwitch ? parkedCategory : nil)
    }
}

/// Lets notifications appear while the app is open, and handles their buttons.
final class NotificationDelegate: NSObject, UNUserNotificationCenterDelegate {
    func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .sound, .list]
    }

    /// Switch Side runs in the background: flips the saved side, moves the reminders with it
    /// and replaces the notification with the new side, which can be flipped back.
    func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse
    ) async {
        guard response.actionIdentifier == Notifier.switchSideAction else { return }
        await AppStore.shared.switchSideFromNotification()
    }
}
