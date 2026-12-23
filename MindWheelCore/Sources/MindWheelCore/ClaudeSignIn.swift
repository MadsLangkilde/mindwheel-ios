import Foundation

/// Claude Code's sign-in on the Mac (`claude.signIn.get`, `claude.signIn.changed`; Macs with the `claudeSignIn`
/// feature): whether sessions fail because its login ran out or was refused (`needed`), and a sign-in run from here.
/// The Mac starts `claude auth login`. With `browserURL` the phone listens on `callbackPort` and shows that page over
/// the app: once the user signed in, the page comes back to the phone with its answer, which goes to the Mac
/// (`SignInCallback`). Otherwise the phone opens `url` in the browser and the user pastes the code it shows. Once it
/// worked, the sessions that failed carry on by themselves.
public struct ClaudeSignIn: Equatable, Sendable {
    public enum Phase: String, Sendable {
        case idle, checking, signedIn, signedOut, starting, waitingForCode, finishing, done, failed
    }

    /// A session that failed for it and carries on once signed in.
    public struct Waiting: Equatable, Sendable, Identifiable {
        public var id: String
        public var title: String
        public var factory: String?
    }

    public var needed: Bool
    public var phase: Phase
    /// "Claude needs you to sign in again", or "Claude refused MindWheel's sign-in".
    public var headline: String
    /// Claude Code's error, in a line.
    public var reason: String?
    public var sessions: [Waiting]
    /// The page that ends on a code to paste.
    public var url: URL?
    /// The page that ends on `http://localhost:<callbackPort>/callback`: signing in there needs no code.
    public var browserURL: URL?
    public var callbackPort: Int?
    public var account: String?
    /// Why it didn't work, while `phase` is `failed`.
    public var message: String?
    /// `phone`, or `Mac`/`PC`: where the sign-in that runs was started.
    public var startedFrom: String?
    /// What the Mac calls itself in a sentence: "Mac", "PC".
    public var machine: String

    /// `claude auth login` runs on the Mac.
    public var running: Bool { [.starting, .waitingForCode, .finishing].contains(phase) }

    /// The `state` the browser page's answer must carry.
    public var state: String? {
        guard let browserURL, let items = URLComponents(url: browserURL, resolvingAgainstBaseURL: false)?.queryItems,
              let state = items.first(where: { $0.name == "state" })?.value, !state.isEmpty else { return nil }
        return state
    }

    /// Signing in here takes one button: the page's answer comes back to this phone.
    public var oneTap: Bool { browserURL != nil && callbackPort != nil && state != nil }

    /// The card shows: sessions wait for a sign-in, or one runs or just failed.
    public var shows: Bool { needed || running || (phase == .failed && message != nil) }

    /// Under the headline: which sessions wait for it, else Claude Code's reason.
    public func detail() -> String? {
        guard !sessions.isEmpty else { return reason }
        let n = sessions.count
        let names = sessions.prefix(3).map(\.title).joined(separator: ", ") + (n > 3 ? " and \(n - 3) more" : "")
        return "\(n == 1 ? "1 session waits" : "\(n) sessions wait") for it and carr\(n == 1 ? "ies" : "y") on once you have: \(names)."
    }

    /// The snackbar once it worked.
    public func doneLine() -> String {
        "Claude is signed in again\(account.map { " as \($0)" } ?? "")." + (sessions.isEmpty ? "" : " The sessions that waited carry on.")
    }

    public static func parse(_ o: JSONObject) -> ClaudeSignIn {
        func nonBlank(_ k: String) -> String? {
            o.string(k).flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
        }
        return ClaudeSignIn(
            needed: o.bool("needed") == true,
            phase: o.string("phase").flatMap(Phase.init(rawValue:)) ?? .idle,
            headline: nonBlank("headline") ?? "Claude needs you to sign in again",
            reason: nonBlank("reason"),
            sessions: o.objects("sessions").compactMap { s in
                guard let id = s.string("id") else { return nil }
                let title = s.string("title") ?? ""
                return Waiting(id: id, title: title.isEmpty ? "Session" : title,
                               factory: s.string("factory").flatMap { $0.isEmpty ? nil : $0 })
            },
            url: o.string("url").flatMap { $0.hasPrefix("https://") ? URL(string: $0) : nil },
            browserURL: o.string("browserUrl").flatMap { $0.hasPrefix("https://") ? URL(string: $0) : nil },
            callbackPort: o.int("callbackPort").flatMap { (1...65535).contains($0) ? $0 : nil },
            account: nonBlank("account"),
            message: nonBlank("message"),
            startedFrom: nonBlank("startedFrom"),
            machine: nonBlank("machine") ?? "Mac")
    }

    /// The error a session's sign-in card goes under, in place of Try Again: its last error, while the session waits
    /// for the sign-in and the card shows.
    public static func errorIndex(_ items: [ChatItem], session: SessionInfo?, busy: Bool, shows: Bool) -> Int? {
        guard session?.needsSignIn == true, shows, !busy else { return nil }
        return items.lastIndex { $0.role == "error" && !$0.local && !$0.pending }
    }

    /// The code as pasted, as the Mac takes it: spaces and line breaks dropped; the sign-in page's own address
    /// (`…/callback?code=…&state=…`) becomes `code#state`. nil when there is none.
    public static func cleanCode(_ pasted: String) -> String? {
        let t = pasted.components(separatedBy: .whitespacesAndNewlines).joined()
        guard !t.isEmpty else { return nil }
        if t.hasPrefix("http"), let c = URLComponents(string: t),
           let code = c.queryItems?.first(where: { $0.name == "code" })?.value, !code.isEmpty {
            let state = c.queryItems?.first { $0.name == "state" }?.value ?? ""
            return state.isEmpty ? code : "\(code)#\(state)"
        }
        return t
    }
}

public extension MacFeature {
    static let claudeSignIn = "claudeSignIn"
}
