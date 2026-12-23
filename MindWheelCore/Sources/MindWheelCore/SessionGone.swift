import Foundation

/// Whether the Mac's answer about one session means the session is gone: deleted there (an incognito one archived, a
/// conversation not kept, an archived one cleared out after its days). An archived session is still found, so this
/// never stands for archived. Such a session gets a calm word on its own screen and nothing anywhere else: no error.
public enum SessionGone {
    /// What the Mac says for a session it doesn't have, as the method error and as an action's words.
    static let noSuchSession = "no such session"

    public static func of(_ error: Error) -> Bool {
        guard let e = error as? RemoteError else { return false }
        return e.code == ErrorCode.notFound || says(e.message)
    }

    public static func of(_ outcome: ActionOutcome) -> Bool { outcome.status == .failed && says(outcome.speech) }

    public static func says(_ text: String) -> Bool {
        var t = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        while t.hasSuffix(".") { t.removeLast() }
        return t == noSuchSession
    }
}
