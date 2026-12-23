import Foundation

// Teams on a MindWheel (remote-api.md, "Members and roles" and "Task requests"): each member has a role there, each
// factory says how each role adds tasks to it, and tasks from someone who needs approval wait as a request until the
// owner or an admin approves or declines it. Only Macs with the `approvals` feature have it.

public enum MemberRole: String, CaseIterable, Sendable, Hashable, Identifiable {
    case admin, member, viewer

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .admin: return "Admin"
        case .member: return "Member"
        case .viewer: return "Viewer"
        }
    }

    public var summary: String {
        switch self {
        case .admin: return "Approves others' tasks. Also answers, starts and stops the factories shared with them."
        case .member: return "Does what each factory's sharing allows, and adds tasks as each factory says."
        case .viewer: return "Only looks: never answers, controls, changes or adds, whatever a factory's sharing says."
        }
    }
}

/// How someone may add tasks to a factory.
public enum TaskAdding: String, CaseIterable, Sendable, Hashable, Identifiable {
    case direct, approval, never

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .direct: return "Add directly"
        case .approval: return "Needs approval"
        case .never: return "Can't add"
        }
    }
}

/// One factory's rule for adding tasks (`sharing.adding`): a way per role, and exceptions per person (key id).
public struct FactoryAdding: Equatable, Sendable {
    public static let defaults: [MemberRole: TaskAdding] = [.admin: .direct, .member: .approval, .viewer: .never]

    public var roles: [MemberRole: TaskAdding]
    public var people: [String: TaskAdding]

    public init(roles: [MemberRole: TaskAdding] = FactoryAdding.defaults, people: [String: TaskAdding] = [:]) {
        self.roles = roles
        self.people = people
    }

    public func mode(_ role: MemberRole) -> TaskAdding { roles[role] ?? Self.defaults[role] ?? .never }

    public func with(_ role: MemberRole, _ mode: TaskAdding) -> FactoryAdding {
        var a = self
        a.roles[role] = mode
        return a
    }

    /// `mode` nil: they add as their role says.
    public func with(person id: String, _ mode: TaskAdding?) -> FactoryAdding {
        var a = self
        a.people[id] = mode
        return a
    }

    public var json: JSONObject {
        var roles = JSONObject()
        for r in MemberRole.allCases { roles[r.rawValue] = .string(mode(r).rawValue) }
        var people = JSONObject()
        for id in self.people.keys.sorted() { people[id] = .string(self.people[id]!.rawValue) }
        return jsonOf(("roles", roles), ("people", people))
    }

    public static func parse(_ o: JSONObject?) -> FactoryAdding? {
        guard let o else { return nil }
        var roles = defaults
        for r in MemberRole.allCases { if let m = o.obj("roles").string(r.rawValue).flatMap(TaskAdding.init(rawValue:)) { roles[r] = m } }
        var people: [String: TaskAdding] = [:]
        if let p = o.obj("people") {
            for k in p.keys { if let m = p.string(k).flatMap(TaskAdding.init(rawValue:)) { people[k] = m } }
        }
        return FactoryAdding(roles: roles, people: people)
    }
}

/// A request to add tasks to a factory, as `factory.requests` gives it.
public struct TaskRequest: Equatable, Sendable, Identifiable, Hashable {
    public enum Status: String, CaseIterable, Sendable, Hashable {
        case pending, approved, declined, withdrawn, failed

        public var title: String {
            switch self {
            case .pending: return "Waiting for approval"
            case .approved: return "Approved"
            case .declined: return "Declined"
            case .withdrawn: return "Withdrawn"
            case .failed: return "Couldn't be made"
            }
        }
    }

    public var id: String
    public var factory: String
    public var factoryName: String
    public var byID: String
    public var byName: String
    public var byEmail: String
    public var byDevice: String
    public var byRole: MemberRole
    public var byWords: String
    public var titles: [String]
    public var items: [Int]
    public var kind: String
    public var description: String?
    public var scope: String
    public var start: Bool
    public var at: Double
    public var status: Status
    public var headline: String
    public var decidedBy: String?
    public var decidedAt: Double?
    public var note: String?
    public var created: [Int]
    public var problem: String?
    public var mine: Bool
    public var canDecide: Bool

    public var isPending: Bool { status == .pending }

    /// What it adds, one line each: the titles, or the work items it queues.
    public var what: [String] { titles + items.map { "#\($0)" } }

    /// Who asked: "Anna · Member · Anna's Pixel".
    public var who: String { [byName.isEmpty ? "Someone" : byName, byRole.title, byDevice].filter { !$0.isEmpty }.joined(separator: " · ") }

    /// How it went, for the requester: "Approved by Mads · #41, #42" or "Declined by Mads: Next sprint".
    public var outcome: String {
        var s = status.title
        if let d = decidedBy, !d.isEmpty, status != .withdrawn { s += " by \(d)" }
        if !created.isEmpty { s += " · " + created.map { "#\($0)" }.joined(separator: ", ") }
        if let n = note, !n.isEmpty { s += ": \(n)" }
        if let p = problem, !p.isEmpty { s += " (\(p))" }
        return s
    }

    private static func numbers(_ o: JSONObject, _ k: String) -> [Int] {
        (o[k]?.array ?? []).compactMap { v -> Int? in
            if case .number(let n) = v, n.isFinite { return Int(n) }
            return v.text.flatMap { Int($0) }
        }
    }

    public static func parse(_ o: JSONObject) -> TaskRequest? {
        guard let id = o.text("id") else { return nil }
        let by = o.obj("by")
        let titles = o.strings("titles")
        let items = numbers(o, "items")
        let factoryName = o.string("factoryName") ?? "a factory"
        let name = by.string("name") ?? ""
        return TaskRequest(
            id: id, factory: o.string("factory") ?? "", factoryName: factoryName,
            byID: by.string("id") ?? "", byName: name, byEmail: by.string("email") ?? "", byDevice: by.string("device") ?? "",
            byRole: by.string("role").flatMap(MemberRole.init(rawValue:)) ?? .member, byWords: by.string("words") ?? "",
            titles: titles, items: items, kind: o.string("kind") ?? "pbi", description: o.string("description"),
            scope: o.string("scope") ?? "", start: o.bool("start") == true, at: o.double("at") ?? 0,
            status: o.string("status").flatMap(Status.init(rawValue:)) ?? .pending,
            headline: o.string("headline") ?? "\(name.isEmpty ? "Someone" : name) wants to add \(TaskRequests.count(titles.count + items.count)) to \(factoryName)",
            decidedBy: o.string("decidedBy"), decidedAt: o.double("decidedAt"), note: o.string("note"),
            created: numbers(o, "created"), problem: o.string("problem"), mine: o.bool("mine") == true, canDecide: o.bool("canDecide") == true)
    }

    public static func list(_ o: JSONObject) -> [TaskRequest] { o.objects("requests").compactMap(parse) }
}

public enum TaskRequests {
    public static let feature = "approvals"
    public static let changed = "factory.requests.changed"

    public static func available(_ features: Set<String>) -> Bool { features.contains(feature) }

    public static func count(_ n: Int) -> String { n == 1 ? "1 task" : "\(n) tasks" }

    /// The requests that wait on this phone's user: pending, and this connection may decide them.
    public static func needsYou(_ list: [TaskRequest]) -> [TaskRequest] { list.filter { $0.isPending && $0.canDecide } }

    /// Pending first, then the rest as the Mac sent them (newest first).
    public static func ordered(_ list: [TaskRequest]) -> [TaskRequest] { list.filter(\.isPending) + list.filter { !$0.isPending } }

    public static func listParams(factory: String? = nil, pendingOnly: Bool = false) -> JSONObject {
        let status: String? = pendingOnly ? "pending" : nil
        return jsonOf(("factory", factory), ("status", status))
    }

    public static func decideParams(_ id: String, approve: Bool, note: String? = nil) -> JSONObject {
        let n = (note ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let kept: String? = n.isEmpty ? nil : n
        let decision = approve ? "approve" : "decline"
        return jsonOf(("id", id), ("decision", decision), ("note", kept))
    }

    public static func withdrawParams(_ id: String) -> JSONObject { jsonOf(("id", id)) }

    /// `work.create` for a factory on someone else's MindWheel: one task per line of `text`.
    public static func addParams(factory: String, text: String) -> JSONObject { jsonOf(("factory", factory), ("text", text)) }

    /// What adding tasks to someone else's factory did: in at once, or waiting for approval; `text` to show.
    public struct Added: Equatable, Sendable {
        public var pending: Bool
        public var text: String
        public var request: TaskRequest?
    }

    public static func added(_ o: JSONObject) -> Added {
        let given = (o.string("text") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return Added(pending: o.string("status") == "pending", text: given.isEmpty ? QuickWorkResult.parse(o).text : given,
                     request: o.obj("request").flatMap(TaskRequest.parse))
    }
}
