import Foundation
import UsageCore
import UserNotifications

/// The ONE file that touches macOS's notification system (a lint rule holds
/// it; spec §10, notifications amendment 2026-12-25). It decides nothing:
/// `AlertDesk` says what and when, and only the person's click on "Send
/// alerts" or "Ask macOS" reaches `ask()`.
///
/// Whoever creates one must be a real app bundle: the notification center has
/// no answer for a bare program.
///
/// macOS answers on a queue of its own, so every closure handed to it says
/// `@Sendable`: one that counted as main-actor code would crash there.
@MainActor
final class AlertSender: NSObject, AlertDelivery {
    nonisolated private static let providerKey = "provider"
    private static let category = "reset"

    private let center = UNUserNotificationCenter.current()
    /// A click, with the provider whose page it is about.
    private let onOpen: @MainActor (String) -> Void

    init(onOpen: @escaping @MainActor (String) -> Void) {
        self.onOpen = onOpen
        super.init()
        // Set at launch: a click on an alert starts a closed app, and macOS
        // hands the click over only to a delegate that is already there.
        center.delegate = self
        // What a locked screen shows when it hides previews.
        center.setNotificationCategories([
            UNNotificationCategory(
                identifier: Self.category, actions: [], intentIdentifiers: [],
                hiddenPreviewsBodyPlaceholder: "News about a limit reset", options: []),
        ])
    }

    func permission() async -> AlertPermission {
        await withCheckedContinuation { answer in
            center.getNotificationSettings { @Sendable settings in
                let permission: AlertPermission = switch settings.authorizationStatus {
                case .notDetermined: .notAsked
                case .denied: .refused
                default: Self.canBeSeen(settings) ? .allowed : .refused
                }
                answer.resume(returning: permission)
            }
        }
    }

    /// Allowed, but with nowhere to be seen, a reset would count as told and
    /// nobody would have been.
    nonisolated private static func canBeSeen(_ settings: UNNotificationSettings) -> Bool {
        let hasBanner = settings.alertSetting != .disabled && settings.alertStyle != .none
        return hasBanner || settings.notificationCenterSetting != .disabled
            || settings.lockScreenSetting != .disabled
    }

    func ask() async -> AlertPermission {
        // Alerts only: no sound, no badge.
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            center.requestAuthorization(options: [.alert]) { @Sendable _, _ in done.resume() }
        }
        return await permission()
    }

    func post(_ alert: Alert) async throws {
        let content = UNMutableNotificationContent()
        content.title = alert.title
        content.subtitle = alert.subtitle
        content.body = alert.body
        content.categoryIdentifier = Self.category
        content.userInfo = [Self.providerKey: alert.providerID]
        if alert.isQuiet { content.interruptionLevel = .passive }
        let request = UNNotificationRequest(identifier: alert.id, content: content, trigger: nil)
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, any Error>) in
            center.add(request) { @Sendable error in
                if let error { done.resume(throwing: error) } else { done.resume() }
            }
        }
    }

    func delivered() async -> Set<String> {
        await withCheckedContinuation { answer in
            center.getDeliveredNotifications { @Sendable notifications in
                let ids = notifications.map(\.request.identifier)
                answer.resume(returning: Set(ids.filter { $0.hasPrefix(Alert.prefix) }))
            }
        }
    }

    func withdraw(_ ids: Set<String>) {
        center.removeDeliveredNotifications(withIdentifiers: Array(ids))
    }
}

extension AlertSender: UNUserNotificationCenterDelegate {
    /// Without this macOS shows no banner while one of our windows is in front.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler(
            notification.request.content.interruptionLevel == .passive ? [.list] : [.banner, .list])
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        if response.actionIdentifier == UNNotificationDefaultActionIdentifier,
           let provider = response.notification.request.content.userInfo[Self.providerKey] as? String {
            Task { @MainActor in self.onOpen(provider) }
        }
        completionHandler()
    }
}
