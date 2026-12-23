import MindWheelCore
import UIKit
import UserNotifications

/// Push from the Mac (APNs) when something needs the user and the app isn't connected, and local notifications for
/// what arrives while it is in the background but still connected. Tapping one opens its screen.
final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    @MainActor static var model: AppModel?

    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        let hex = deviceToken.map { String(format: "%02x", $0) }.joined()
        Task { @MainActor in AppDelegate.model?.pushTokenArrived(hex) }
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {}

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        await MainActor.run { AppDelegate.model?.connection.state.isConnected == true } ? [] : [.banner, .sound]
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let info = response.notification.request.content.userInfo
        await MainActor.run {
            guard let model = AppDelegate.model else { return }
            if let other = NotificationRoute.otherMindWheel(info, in: model.connection.pairings) {
                model.switchMac(other.fingerprint)
                if let s = info["scope"] as? String, !s.isEmpty { model.connection.setScope(s) }
            } else if let s = NotificationRoute.scope(info, visible: model.visibleScopes) {
                model.setScope(s)
            }
            if let r = NotificationRoute.route(info) { model.pendingRoute = r }
        }
    }
}

extension AppModel {
    /// Asks once for permission, then registers with APNs; the token goes to the Mac with `push.register`.
    func setUpNotifications() {
        #if DEBUG
        if ProcessInfo.processInfo.environment["MINDWHEEL_PAIR"] != nil { return }
        #endif
        Task {
            let granted = (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])) ?? false
            if granted { UIApplication.shared.registerForRemoteNotifications() }
        }
    }

    func pushTokenArrived(_ hex: String) {
        pushToken = hex
        Task { await registerPush() }
    }

    /// Tells the active Mac where to push. A Mac without push (older, or no APNs key) says so; the app carries on.
    func registerPush() async {
        guard let token = pushToken, connection.state.isConnected else { return }
        #if DEBUG
        let env = PushEnvironment.name(debug: true)
        #else
        let env = PushEnvironment.name(debug: false)
        #endif
        let r = try? await call("push.register", jsonOf(("token", token), ("environment", env), ("topic", Bundle.main.bundleIdentifier ?? "")))
        pushRegistered = r?.bool("registered") ?? false
    }

    /// A local notification for something that arrived while the app is in the background.
    func notifyIfInBackground(title: String, body: String, route: String, id: String? = nil) {
        guard UIApplication.shared.applicationState != .active else { return }
        let c = UNMutableNotificationContent()
        c.title = title
        c.body = body
        if connection.pairings.macs.count > 1, let mac = connection.active { c.subtitle = mac.shownName }
        c.sound = .default
        var info: [String: String] = ["route": route]
        if let id { info["id"] = id }
        if let fp = connection.active?.fingerprint { info["mindwheel"] = MindWheelLink.idOf(fp) }
        c.userInfo = info
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
    }
}
