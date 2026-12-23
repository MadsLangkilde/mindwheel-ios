import Foundation

/// The sessions that matter now, at the top of the sessions menu and on Home: those that need the user first, then
/// those working, then the most recently touched.
public enum RecentSessions {
    /// How many the top of Sessions lists.
    public static let listed = 6

    /// `mode`'s sessions, `limit` in all. Archived ones stay out, and so do Build's overview session and questions
    /// from Ask MindWheel unless they need the user.
    public static func top(_ all: [SessionInfo], mode: Mode? = nil, limit: Int = RecentSessions.listed) -> [SessionInfo] {
        let mine = all.filter { s in
            !s.archived && (s.needsYou || (s.role != "overseer" && !s.ask)) && (mode.map { ($0 == .build) == (s.space == "build") } ?? true)
        }.sorted { $0.updated > $1.updated }
        let working = mine.filter { !$0.needsYou && ($0.busy || $0.state == "working") }
        let ids = Set(working.map(\.id))
        let rest = mine.filter { !$0.needsYou && !ids.contains($0.id) }
        return Array((mine.filter(\.needsYou) + working + rest).prefix(limit))
    }

    /// A session's one line: why it needs the user, that it works, or when it was last touched.
    public static func stateLine(_ s: SessionInfo, now: Date = Date()) -> String {
        let st = status(s)
        if !st.isEmpty { return st }
        return s.updatedDate.map { MessageTimes.label($0, now: now) } ?? SessionGroups.stateTitle(s.state.isEmpty ? "idle" : s.state)
    }

    /// Why a session needs the user (and which factory), or that it works.
    public static func status(_ s: SessionInfo) -> String {
        if s.needsYou {
            let why = s.waitsFor ?? SessionGroups.stateTitle(s.state.isEmpty ? "waiting" : s.state)
            return [why, s.factoryName].compactMap { $0 }.joined(separator: " · ")
        }
        if s.busy || s.state == "working" { return "Working" }
        if s.canBeArchived { return "Can be archived" }
        return ""
    }
}

/// Only the sessions a dashboard tile counted.
public enum SessionFilter: String, CaseIterable, Sendable {
    case needsYou
    case working

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .needsYou: return "Need you"
        case .working: return "Working now"
        }
    }

    public var empty: String {
        switch self {
        case .needsYou: return "Nothing needs you right now."
        case .working: return "Nothing is working right now."
        }
    }

    /// Working now is the work: a question from Ask MindWheel that is answering doesn't count.
    public func matches(_ s: SessionInfo) -> Bool {
        guard !s.archived else { return false }
        switch self {
        case .needsYou: return s.needsYou
        case .working: return !s.ask && (s.busy || s.state == "working")
        }
    }

    public func pick(_ all: [SessionInfo], space: Mode) -> [SessionInfo] {
        all.filter { ($0.space == "build") == (space == .build) && matches($0) }
    }

    public static func of(_ id: String?) -> SessionFilter? { id.flatMap(SessionFilter.init(rawValue:)) }
}

/// A fact waiting for the user's yes or no, from `facts.pending`: a new one (`isChange` false), or a change to the
/// fact `updates` (titled `updatesTitle`).
public struct PendingFact: Equatable, Sendable, Identifiable, Hashable {
    public var id: String
    public var title: String
    public var scope: String
    public var isChange: Bool
    public var text: String?
    public var reason: String?
    public var question: String?
    public var updates: String?
    public var updatesTitle: String?
    public var proposedBy: String?

    public init(id: String, title: String, scope: String = "", isChange: Bool = false, text: String? = nil, reason: String? = nil,
                question: String? = nil, updates: String? = nil, updatesTitle: String? = nil, proposedBy: String? = nil) {
        self.id = id
        self.title = title
        self.scope = scope
        self.isChange = isChange
        self.text = text
        self.reason = reason
        self.question = question
        self.updates = updates
        self.updatesTitle = updatesTitle
        self.proposedBy = proposedBy
    }

    public static func parse(_ o: JSONObject) -> PendingFact? {
        guard let id = o.text("id"), !id.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        func s(_ k: String) -> String? { o.string(k).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 } }
        return PendingFact(id: id, title: s("title") ?? "Untitled fact", scope: s("scope") ?? "", isChange: o.string("kind") == "change",
                           text: s("text"), reason: s("reason"), question: s("question"),
                           updates: o.text("updates").flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 },
                           updatesTitle: s("updatesTitle"), proposedBy: s("proposedBy"))
    }
}

/// `facts.pending`'s answer; `supported` is false on a Mac older than it, which has only `facts.proposed` per scope.
public struct PendingFacts: Equatable, Sendable {
    public var supported: Bool
    public var entries: [PendingFact]

    public init(supported: Bool, entries: [PendingFact]) {
        self.supported = supported
        self.entries = entries
    }

    public static let missing = PendingFacts(supported: false, entries: [])

    public static func parse(_ o: JSONObject) -> PendingFacts { PendingFacts(supported: true, entries: o.objects("entries").compactMap(PendingFact.parse)) }

    /// The entries by scope, in `order` (the Mac's scopes), then scopes it doesn't list, then those without one.
    public func byScope(_ order: [String]) -> [(scope: String, facts: [PendingFact])] {
        var keys: [String] = order.filter { k in entries.contains { $0.scope == k } }
        for e in entries where !e.scope.isEmpty && !keys.contains(e.scope) { keys.append(e.scope) }
        if entries.contains(where: { $0.scope.isEmpty }) { keys.append("") }
        return keys.map { k in (k, entries.filter { $0.scope == k }) }
    }

    /// The facts waiting in `scope` (every scope with none). A Mac from before 2026-12-23 answers with every scope's:
    /// `visible` (`Scopes.visible`) then keeps those of the scopes `scope` shows, unless `macFilters`.
    public static func load(scope: String? = nil, visible: Set<String>? = nil, macFilters: Bool = true,
                            _ call: (String, JSONObject) async throws -> JSONObject) async throws -> PendingFacts {
        do {
            let all = parse(try await call("facts.pending", jsonOf(("scope", scope))))
            if macFilters { return all }
            return PendingFacts(supported: true, entries: all.entries.filter { Scopes.shows(visible, $0.scope, unscoped: true) })
        } catch let e as RemoteError where e.isUnknownMethod {
            return missing
        }
    }

    /// `facts.decide`: what the Mac says it did, or a sentence of the phone's own when it says nothing.
    public static func decide(_ fact: PendingFact, approve: Bool, _ call: (String, JSONObject) async throws -> JSONObject) async throws -> String {
        let r = try await call("facts.decide", jsonOf(("id", fact.id), ("decision", approve ? "approve" : "decline")))
        let m = r.string("message")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return m.isEmpty ? doneText(fact, approve: approve) : m
    }

    public static func doneText(_ fact: PendingFact, approve: Bool) -> String {
        switch (fact.isChange, approve) {
        case (true, true): return "Updated “\(fact.updatesTitle ?? fact.title)”."
        case (true, false): return "Kept “\(fact.updatesTitle ?? fact.title)” as it is."
        case (false, true): return "Added “\(fact.title)”."
        case (false, false): return "Declined “\(fact.title)”."
        }
    }
}
