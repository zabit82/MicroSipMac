import Foundation
import UserNotifications

public enum IncomingCallAction: String, Sendable {
    case answer
    case reject
}

public final class NotificationService: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    public static let incomingCallCategoryIdentifier = "INCOMING_CALL"
    public static let answerActionIdentifier = "ANSWER_CALL"
    public static let rejectActionIdentifier = "REJECT_CALL"

    private let lock = NSLock()
    private var actionHandler: (@Sendable (Int32, IncomingCallAction) -> Void)?

    public var onAction: (@Sendable (Int32, IncomingCallAction) -> Void)? {
        get { lock.withLock { actionHandler } }
        set { lock.withLock { actionHandler = newValue } }
    }

    public override init() {
        super.init()
        configureNotificationCenterIfAvailable()
    }

    public func requestAuthorization() {
        guard let center = availableNotificationCenter() else { return }
        center.requestAuthorization(options: [.alert, .badge]) { _, _ in }
    }

    public func showIncomingCallNotification(callID: Int32, callerName: String, remoteURI: String) {
        guard let center = availableNotificationCenter() else { return }

        let content = UNMutableNotificationContent()
        content.title = callerName.isEmpty ? "Incoming Call" : callerName
        content.subtitle = "Incoming SIP Call"
        content.body = remoteURI
        content.categoryIdentifier = Self.incomingCallCategoryIdentifier
        content.userInfo = ["callID": Int(callID)]

        let request = UNNotificationRequest(
            identifier: notificationIdentifier(for: callID),
            content: content,
            trigger: nil
        )
        center.add(request) { _ in }
    }

    public func removeCallNotification(callID: Int32) {
        guard let center = availableNotificationCenter() else { return }
        let identifier = notificationIdentifier(for: callID)
        center.removeDeliveredNotifications(withIdentifiers: [identifier])
        center.removePendingNotificationRequests(withIdentifiers: [identifier])
    }

    // MARK: - UNUserNotificationCenterDelegate

    public func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        // Ringtone playback is routed directly via RingtonePlayer to the chosen CoreAudio device.
        completionHandler([.banner, .list])
    }

    public func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        defer { completionHandler() }

        let userInfo = response.notification.request.content.userInfo
        guard let callID = extractCallID(from: userInfo) else { return }

        let action: IncomingCallAction?
        switch response.actionIdentifier {
        case Self.answerActionIdentifier:
            action = .answer
        case Self.rejectActionIdentifier:
            action = .reject
        default:
            action = nil
        }

        if let action, let handler = onAction {
            handler(callID, action)
        }
    }

    // MARK: - Helpers

    private func availableNotificationCenter() -> UNUserNotificationCenter? {
        guard Bundle.main.bundleIdentifier != nil,
              Bundle.main.bundleURL.pathExtension == "app" else {
            return nil
        }
        return UNUserNotificationCenter.current()
    }

    private func configureNotificationCenterIfAvailable() {
        guard let center = availableNotificationCenter() else { return }

        center.delegate = self

        let answerAction = UNNotificationAction(
            identifier: Self.answerActionIdentifier,
            title: "Answer",
            options: [.foreground]
        )
        let rejectAction = UNNotificationAction(
            identifier: Self.rejectActionIdentifier,
            title: "Reject",
            options: [.destructive]
        )
        let incomingCategory = UNNotificationCategory(
            identifier: Self.incomingCallCategoryIdentifier,
            actions: [answerAction, rejectAction],
            intentIdentifiers: [],
            options: [.customDismissAction]
        )
        center.setNotificationCategories([incomingCategory])
    }

    private func notificationIdentifier(for callID: Int32) -> String {
        "microsipmac.incoming.call.\(callID)"
    }

    private func extractCallID(from userInfo: [AnyHashable: Any]) -> Int32? {
        if let value = userInfo["callID"] as? Int32 {
            return value
        }
        if let value = userInfo["callID"] as? Int {
            return Int32(exactly: value)
        }
        if let number = userInfo["callID"] as? NSNumber {
            return number.int32Value
        }
        return nil
    }
}
