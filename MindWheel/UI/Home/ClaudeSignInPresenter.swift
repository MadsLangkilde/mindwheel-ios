import AuthenticationServices
import MindWheelCore
import SwiftUI

/// Shows the sign-in page over the app when it comes back to the phone by itself (`AppModel.signInSheet`):
/// `ASWebAuthenticationSession` through SwiftUI, with Safari's sign-ins shared so an existing Claude login is used, and
/// never a web view (Google's sign-in refuses those). It ends when the phone's listener sends the page on to
/// `mindwheel://signin` (`SignInCallbackServer`), or when the user closes it.
struct ClaudeSignInPresenter: ViewModifier {
    @Environment(AppModel.self) private var app
    @Environment(\.webAuthenticationSession) private var webAuthenticationSession

    func body(content: Content) -> some View {
        content.task(id: app.signInSheet) {
            guard let url = app.signInSheet else { return }
            _ = try? await webAuthenticationSession.authenticate(using: url, callbackURLScheme: SignInCallback.scheme,
                                                                 preferredBrowserSession: .shared)
            app.signInSheetEnded()
        }
    }
}
