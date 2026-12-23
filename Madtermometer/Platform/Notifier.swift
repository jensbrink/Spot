import UserNotifications

/// Local notifications: the alarm when the app is in the background, and battery warnings.
/// A notification plays its sound once, so the alarm is posted again every 30 s
/// (up to 10 times) until it is stopped.
@MainActor
final class Notifier: NSObject, Notifying, UNUserNotificationCenterDelegate {
    private let center = UNUserNotificationCenter.current()
    private static let repeats = 10
    private var alarmIDs: [String] { (0..<Self.repeats).map { "alarm-\($0)" } }

    /// Tapping the alarm notification opens the app and stops the sound.
    var onAlarmTapped: (@MainActor () -> Void)?
    /// "Afslut måling" on a notification: ends the cook without opening the app.
    var onEndCook: (@MainActor () -> Void)?

    nonisolated private static let endCookAction = "afslut-maaling"
    nonisolated private static let endCookCategory = "ingen-maalinger"

    override init() {
        super.init()
        center.delegate = self
        let end = UNNotificationAction(identifier: Self.endCookAction, title: "Afslut måling", options: [])
        center.setNotificationCategories([
            UNNotificationCategory(identifier: Self.endCookCategory, actions: [end], intentIdentifiers: [], options: []),
        ])
    }

    func currentPermission(_ done: @escaping (NotificationPermission) -> Void) {
        center.getNotificationSettings { settings in
            let p = Self.map(settings.authorizationStatus)
            DispatchQueue.main.async { done(p) }
        }
    }

    func requestPermission(_ done: @escaping (NotificationPermission) -> Void) {
        center.requestAuthorization(options: [.alert, .sound]) { [weak self] _, _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.currentPermission(done) }
            }
        }
    }

    nonisolated private static func map(_ s: UNAuthorizationStatus) -> NotificationPermission {
        switch s {
        case .notDetermined: return .notDetermined
        case .denied: return .denied
        default: return .allowed
        }
    }

    func postAlarm(title: String, withSound: Bool) {
        cancelAlarm()
        let count = withSound ? Self.repeats : 1
        for i in 0..<count {
            let content = UNMutableNotificationContent()
            content.title = title
            content.threadIdentifier = "alarm"
            content.interruptionLevel = .timeSensitive
            content.sound = withSound
                ? UNNotificationSound(named: UNNotificationSoundName("alarm-besked.wav"))
                : nil
            let trigger = i == 0 ? nil : UNTimeIntervalNotificationTrigger(timeInterval: Double(i) * 30, repeats: false)
            center.add(UNNotificationRequest(identifier: "alarm-\(i)", content: content, trigger: trigger))
        }
    }

    func cancelAlarm() {
        center.removePendingNotificationRequests(withIdentifiers: alarmIDs)
        center.removeDeliveredNotifications(withIdentifiers: alarmIDs)
    }

    func postInfo(id: String, title: String, body: String, after: TimeInterval, offerEndCook: Bool) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        if offerEndCook { content.categoryIdentifier = Self.endCookCategory }
        let trigger = after > 0 ? UNTimeIntervalNotificationTrigger(timeInterval: after, repeats: false) : nil
        center.add(UNNotificationRequest(identifier: id, content: content, trigger: trigger))
    }

    func cancelInfo(id: String) {
        center.removePendingNotificationRequests(withIdentifiers: [id])
        center.removeDeliveredNotifications(withIdentifiers: [id])
    }

    // While the app is open, the screen already shows the alarm and a lost connection.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        let id = notification.request.identifier
        let shownOnScreen = id.hasPrefix("alarm") || id == "forbindelse"
        completionHandler(shownOnScreen ? [] : [.banner, .list, .sound])
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        let isAlarm = response.notification.request.identifier.hasPrefix("alarm")
        let endCook = response.actionIdentifier == Self.endCookAction
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                if isAlarm { self.onAlarmTapped?() }
                if endCook { self.onEndCook?() }
            }
            completionHandler()
        }
    }
}
