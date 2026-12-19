import Foundation
import UserNotifications

/// Shows Plateau's notifications while Plateau is the active app too. Without a delegate macOS drops
/// them silently then, which is exactly when someone presses "Send a test" in Settings.
final class ForegroundNotificationPresenter: NSObject, UNUserNotificationCenterDelegate, Sendable {   // no stored state
    static let shared = ForegroundNotificationPresenter()

    /// Installs the presenter. Call once at launch, before anything is posted.
    static func install() { UNUserNotificationCenter.current().delegate = shared }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler(Self.options)
    }

    /// A banner and a place in Notification Centre; no sound, as when Plateau isn't active.
    static let options: UNNotificationPresentationOptions = [.banner, .list]
}

/// Posts through macOS's notification centre. Permission is asked on the first post, not at launch:
/// someone who never gets a notification is never asked. If it's refused, nothing is posted (and the
/// Settings page says so).
final class SystemNotificationPort: NotificationPort {
    func post(_ note: PlateauNotification) {
        // Only plain values cross into the notification centre's callbacks; the request is built there.
        let id = "plateau.\(note.kind.rawValue).\(UUID().uuidString)", title = note.title, body = note.body
        @Sendable func add() {
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
        }
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            switch settings.authorizationStatus {
            case .authorized, .provisional:
                add()
            case .notDetermined:
                UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, _ in
                    if granted { add() }
                }
            default:
                break   // refused in System Settings: nothing is posted
            }
        }
    }

    /// Whether macOS lets Plateau post (nil: not asked yet). Read for the Settings page.
    static func permission(_ done: @escaping @Sendable (Bool?) -> Void) {
        UNUserNotificationCenter.current().getNotificationSettings { s in
            switch s.authorizationStatus {
            case .notDetermined: done(nil)
            case .authorized, .provisional: done(true)
            default: done(false)
            }
        }
    }
}
