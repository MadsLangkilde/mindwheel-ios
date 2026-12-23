import Foundation

/// `reminders.list` kept to the chosen scope (remote-api.md, Only the selected scope): a reminder shows where its
/// `scope` shows; one of no scope, or of a scope that is gone, only where everything shows. The Mac does this when the
/// phone passes `scope`; one from before 2026-12-23 sends every reminder, so the phone keeps to it too.
public enum ScopedReminders {
    public static func keep(_ reminders: [JSONObject], visible: Set<String>?) -> [JSONObject] {
        reminders.filter { Scopes.shows(visible, $0.string("scope")) }
    }

    /// `o`, `reminders.list`'s answer, with only what `visible` shows; when that took some away, its sentence counts again.
    public static func keep(_ o: ActionOutcome, visible: Set<String>?) -> ActionOutcome {
        let all = o.data.objects("reminders")
        let kept = keep(all, visible: visible)
        guard kept.count != all.count else { return o }
        var o = o
        o.data["reminders"] = .array(kept.map { .object($0) })
        o.dataValue = .object(o.data)
        o.speech = speech(kept)
        return o
    }

    /// As the Mac says it: "2 reminders. The first: Call Anna, due 2026-12-24."
    public static func speech(_ reminders: [JSONObject]) -> String {
        guard let first = reminders.first else { return "No reminders in this scope." }
        let count = reminders.count == 1 ? "1 reminder" : "\(reminders.count) reminders"
        let due = first.string("due").flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 }
        return "\(count). The first: \(first.string("title") ?? "")" + (due.map { ", due \($0)." } ?? ".")
    }

    /// Where the reminders of no scope are while `current` is chosen: the scope that shows everything; nil when
    /// `current` does, or none does.
    public static func elsewhere(_ current: String?, scopes: [Scope]?) -> String? {
        guard Scopes.visible(current, in: scopes) != nil else { return nil }
        return scopes?.first(where: \.all)?.title
    }
}
