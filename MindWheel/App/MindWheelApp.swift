import MindWheelCore
import SwiftUI

@main
struct MindWheelApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var app = AppModel()
    @Environment(\.scenePhase) private var phase

    init() { Typeface.styleBars() }

    var body: some Scene {
        WindowGroup {
            RootView()
                .modifier(ClaudeSignInPresenter())
                .debugWidth()
                .environment(app)
                .tint(Brand.accent)
                .onOpenURL { url in app.openURL(url) }
                .task {
                    AppDelegate.model = app
                    app.startGuests()
                    if !app.connection.pairings.isEmpty { app.setUpNotifications() }
                }
                .onChange(of: app.connection.pairings.isEmpty) { _, empty in if !empty { app.setUpNotifications() } }
        }
        .onChange(of: phase) { _, p in
            if p == .active { app.onForeground() }
            if p == .background { app.onBackground() }
            if p == .active { app.guestsShown() } else if p == .background { app.guestsHidden() }
        }
    }
}

extension AppModel {
    /// A `kb://pair?…` link opened from the camera or another app goes to pairing with the invite filled in.
    func openURL(_ url: URL) {
        if SignInCallback.isReturn(url) { return }
        if PairingInvite.parse(url.absoluteString) != nil { pendingInvite = url.absoluteString }
        if url.scheme?.lowercased() == "mindwheel" { pendingRoute = .otherMindWheels(invite: url.absoluteString) }
    }
}
