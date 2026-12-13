import UIKit
import UserNotifications

@MainActor
enum PushRegistration {
    static var token: String?
    static let changed = Notification.Name("xmas.apns.token")
    static let opened = Notification.Name("xmas.apns.opened")
    static func request() async -> Bool {
        let notifications = UNUserNotificationCenter.current()
        if (try? await notifications.requestAuthorization(options:[.alert,.badge,.sound])) == true {
            UIApplication.shared.registerForRemoteNotifications()
            return true
        }
        return false
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey:Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        return true
    }
    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        PushRegistration.token = deviceToken.map { String(format:"%02x",$0) }.joined()
        NotificationCenter.default.post(name:PushRegistration.changed,object:nil)
    }
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner,.sound]
    }
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        await MainActor.run { NotificationCenter.default.post(name:PushRegistration.opened,object:nil) }
    }
}
