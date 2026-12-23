import MindWheelCore
import SwiftUI

/// "Claude needs you to sign in again": the one card for Claude's sign-in on the Mac, first on Home and in place of
/// Try Again under a session's error. Sign In starts it on the Mac and shows its page over the app; once the user
/// signed in there, the page's answer comes back to the phone, goes to the Mac, and the page closes by itself. From a
/// Mac without that (`ClaudeSignIn.oneTap`), or with Use a Code Instead, the page opens in the browser and shows a
/// code to copy and paste here. Nothing shows while nothing waits for a sign-in.
struct ClaudeSignInCard: View {
    @Environment(AppModel.self) private var app
    @Environment(\.openURL) private var openURL
    @State private var code = ""

    var body: some View {
        if let s = app.claudeSignIn, s.shows {
            card(s)
                .onChange(of: s.running) { _, running in if !running { code = "" } }
        }
    }

    private func card(_ s: ClaudeSignIn) -> some View {
        let oneTap = s.oneTap && !app.signInByCode
        return VStack(alignment: .leading, spacing: 8) {
            Text(Self.title(s))
                .font(.subheadline.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            Text(Self.text(s, oneTap: oneTap))
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            switch s.phase {
            case .waitingForCode where oneTap:
                ButtonRow {
                    Button(s.startedFrom == "phone" ? "Open the Sign-In Page Again" : "Sign In Here") {
                        Task { await app.openSignInPage(s) }
                    }
                    .buttonStyle(.borderedProminent)
                    Button("Use a Code Instead") { Task { await app.openSignInPage(s, codePage: true) } }
                    Button("Cancel") { app.cancelClaudeSignIn() }
                }
            case .waitingForCode:
                TextField("Code from the sign-in page", text: $code)
                    .textFieldStyle(.roundedBorder)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.done)
                    .onSubmit { submit(code) }
                ButtonRow {
                    if ClaudeSignIn.cleanCode(code) != nil {
                        Button("Sign In") { submit(code) }
                            .buttonStyle(.borderedProminent)
                    } else {
                        PasteButton(payloadType: String.self) { pasted in
                            Task { @MainActor in paste(pasted.first ?? "") }
                        }
                    }
                    if let u = s.url {
                        Button("Open the Page Again") { openURL(u) }
                    }
                    Button("Cancel") { app.cancelClaudeSignIn() }
                }
            case .starting, .finishing, .checking:
                HStack(spacing: 12) {
                    ProgressView().controlSize(.small)
                    if s.phase == .starting {
                        Button("Cancel") { app.cancelClaudeSignIn() }
                            .buttonStyle(.bordered)
                    }
                }
            default:
                ButtonRow {
                    Button(s.phase == .failed ? "Try Again" : "Sign In") { app.startClaudeSignIn() }
                        .buttonStyle(.borderedProminent)
                    Button("I Signed In Another Way") { app.checkClaudeSignIn() }
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Brand.attention.opacity(0.08), in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Brand.attention.opacity(0.35), lineWidth: 1))
    }

    private func submit(_ text: String) {
        guard ClaudeSignIn.cleanCode(text) != nil else { return }
        app.sendClaudeSignInCode(text)
    }

    private func paste(_ text: String) {
        guard ClaudeSignIn.cleanCode(text) != nil else {
            app.problem("Copy the code from the sign-in page first, then paste it here.")
            return
        }
        code = text
        submit(text)
    }

    static func title(_ s: ClaudeSignIn) -> String {
        s.needed ? s.headline : "Signing Claude in on the \(s.machine)"
    }

    static func text(_ s: ClaudeSignIn, oneTap: Bool = false) -> String {
        switch s.phase {
        case .starting:
            return "Starting the sign-in on the \(s.machine)…"
        case .waitingForCode where oneTap:
            return s.startedFrom == "phone"
                ? "Sign in on the page that opened. MindWheel comes back by itself when you're done."
                : "A sign-in runs on the \(s.machine). Finish it there, or sign in here."
        case .waitingForCode:
            return s.startedFrom == "phone"
                ? "Sign in on the page that opened in your browser, then copy the code it shows and paste it here."
                : "A sign-in runs on the \(s.machine). Finish it there, or here: open the page, sign in, and paste the code it shows."
        case .finishing:
            return "Finishing the sign-in on the \(s.machine)…"
        case .checking:
            return "Asking the \(s.machine) whether Claude is signed in…"
        case .failed:
            return "Signing in didn't work: \(s.message ?? "the \(s.machine) didn't say why.")"
        case .signedOut:
            return (["Claude isn't signed in on the \(s.machine)."] + [s.detail()].compactMap { $0 }).joined(separator: " ")
        default:
            return s.detail() ?? "Sessions and factories on the \(s.machine) wait until Claude is signed in again."
        }
    }
}
