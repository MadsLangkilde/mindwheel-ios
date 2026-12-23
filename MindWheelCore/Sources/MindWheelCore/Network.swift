import CryptoKit
import Foundation

// Other people's MindWheels (remote-api.md, "Other people's MindWheels"): the phone joins one with its own key and sees
// only the factories its owner shares; on the phone's own Mac it manages who may join and what each factory shares.

public enum FactoryPermission: String, CaseIterable, Sendable, Hashable {
    case see, view, answer, control, edit, couple

    public var title: String {
        switch self {
        case .see: return "See it's there"
        case .view: return "View the board"
        case .answer: return "Answer its questions"
        case .control: return "Start, pause and stop"
        case .edit: return "Change allowed settings"
        case .couple: return "Couple with their factory"
        }
    }

    public static func parse(_ ids: [String]) -> Set<FactoryPermission> { Set(ids.compactMap(FactoryPermission.init(rawValue:))) }

    /// Anything beyond `see` needs `view`, and everything needs `see`, as the Mac stores them.
    public static func normalized(_ p: Set<FactoryPermission>) -> Set<FactoryPermission> {
        if p.isEmpty { return p }
        let out = p.union([.see])
        return out.subtracting([.see, .view]).isEmpty ? out : out.union([.view])
    }
}

public enum FactoryRole: String, CaseIterable, Sendable, Hashable {
    case none, listed, viewer, `operator`, editor, partner

    public var title: String {
        switch self {
        case .none: return "Nothing"
        case .listed: return "Listed only"
        case .viewer: return "Viewer"
        case .operator: return "Operator"
        case .editor: return "Editor"
        case .partner: return "Partner"
        }
    }

    public var summary: String {
        switch self {
        case .none: return "Can't see it."
        case .listed: return "Sees that it exists, nothing more."
        case .viewer: return "Sees the board, status and settings."
        case .operator: return "Also answers questions, and starts, pauses and stops it."
        case .editor: return "Also changes the settings the owner allows."
        case .partner: return "Also couples it with a factory of their own."
        }
    }

    public var permissions: Set<FactoryPermission> {
        switch self {
        case .none: return []
        case .listed: return [.see]
        case .viewer: return [.see, .view]
        case .operator: return [.see, .view, .answer, .control]
        case .editor: return [.see, .view, .answer, .control, .edit]
        case .partner: return Set(FactoryPermission.allCases)
        }
    }

    public static func matching(_ p: Set<FactoryPermission>) -> FactoryRole? {
        let n = FactoryPermission.normalized(p)
        return allCases.first { $0.permissions == n }
    }

    /// "Operator", or "Custom: view the board, answer its questions" for a set no role has.
    public static func label(_ p: Set<FactoryPermission>) -> String {
        if let r = matching(p) { return r.title }
        return "Custom: " + FactoryPermission.allCases.filter { p.contains($0) && $0 != .see }.map { $0.title.lowercased() }.joined(separator: ", ")
    }
}

/// Who a sharing rule is about: `person` (a key id), `email`, `team` (a project), `trusted` or `everyone`.
public struct Audience: Equatable, Sendable, Hashable {
    public var kind: String
    public var value: String?

    public init(_ kind: String, _ value: String? = nil) {
        self.kind = kind
        self.value = value
    }

    public static let everyone = Audience("everyone")
    public static let trusted = Audience("trusted")

    public var namesSomeone: Bool { kind == "person" || kind == "email" || kind == "team" }

    public var json: JSONObject { jsonOf(("kind", kind), ("value", value)) }

    public static func parse(_ o: JSONObject?) -> Audience? {
        guard let k = o.string("kind") else { return nil }
        return Audience(k, o.string("value"))
    }
}

public struct AccessRule: Equatable, Sendable, Hashable, Identifiable {
    public var id: String
    public var who: Audience
    public var permissions: Set<FactoryPermission>

    public init(id: String = UUID().uuidString, who: Audience, permissions: Set<FactoryPermission>) {
        self.id = id
        self.who = who
        self.permissions = permissions
    }

    public var json: JSONObject {
        jsonOf(("id", id), ("who", who.json), ("permissions", FactoryPermission.allCases.filter { permissions.contains($0) }.map(\.rawValue)))
    }

    public static func parse(_ o: JSONObject) -> AccessRule? {
        guard let who = Audience.parse(o.obj("who")) else { return nil }
        return AccessRule(id: o.text("id") ?? UUID().uuidString, who: who,
                          permissions: FactoryPermission.normalized(FactoryPermission.parse(o.strings("permissions"))))
    }
}

/// A factory's sharing on the phone's own Mac (`factory.sharing.get`). `adding` is nil from Macs without `approvals`;
/// it is sent back only when the Mac gave it, so an older Mac never gets it.
public struct FactorySharing: Equatable, Sendable {
    public var visibility: String
    public var rules: [AccessRule]
    public var editable: [String]?
    public var adding: FactoryAdding?

    public init(visibility: String = "private", rules: [AccessRule] = [], editable: [String]? = nil, adding: FactoryAdding? = nil) {
        self.visibility = visibility
        self.rules = rules
        self.editable = editable
        self.adding = adding
    }

    public var isOpen: Bool { visibility == "network" }

    public var json: JSONObject {
        jsonOf(("visibility", visibility), ("rules", rules.map(\.json)), ("editable", editable), ("adding", adding?.json))
    }

    public static func parse(_ o: JSONObject?) -> FactorySharing {
        FactorySharing(visibility: o.string("visibility") ?? "private", rules: o.objects("rules").compactMap(AccessRule.parse),
                       editable: o?["editable"]?.array != nil ? o.strings("editable") : nil, adding: FactoryAdding.parse(o.obj("adding")))
    }
}

/// Someone to name in a rule, as `network.suggest` gives them.
public struct PersonSuggestion: Equatable, Sendable, Hashable {
    public var name: String
    public var email: String
    public var source: String
    public var who: Audience

    public static func parse(_ o: JSONObject) -> PersonSuggestion? {
        guard let who = Audience.parse(o.obj("who")) else { return nil }
        return PersonSuggestion(name: o.string("name") ?? "", email: o.string("email") ?? "", source: o.string("source") ?? "", who: who)
    }
}

/// The owner's side (`network.get`).
public struct NetworkInfo: Equatable, Sendable {
    public struct Person: Equatable, Sendable, Identifiable, Hashable {
        public var id: String
        public var name: String
        public var email: String
        public var status: String
        public var via: String
        public var devices: [String]
        public var connected: [String]
        public var words: String
        public var teams: [String]
        public var role: MemberRole = .member
    }

    public struct Request: Equatable, Sendable, Identifiable, Hashable {
        public var id: String
        public var name: String
        public var email: String
        public var device: String
        public var words: String
        public var waiting: Bool
        public var teams: [String]
    }

    public var ownerName: String
    public var ownerWords: String
    public var joining: String
    public var advertise: Bool
    public var defaults: [AccessRule]
    public var joiningChoices: [(id: String, title: String)]
    public var people: [Person]
    public var requests: [Request]
    /// Task requests waiting, on all factories; 0 from Macs without `approvals`.
    public var pendingRequests: Int = 0
    /// The Mac gives roles (`approvals`): the role picker shows.
    public var hasRoles: Bool = false

    public var isOn: Bool { joining != "off" }

    public static func == (a: NetworkInfo, b: NetworkInfo) -> Bool {
        a.ownerName == b.ownerName && a.ownerWords == b.ownerWords && a.joining == b.joining && a.advertise == b.advertise
            && a.defaults == b.defaults && a.joiningChoices.map(\.id) == b.joiningChoices.map(\.id)
            && a.joiningChoices.map(\.title) == b.joiningChoices.map(\.title) && a.people == b.people && a.requests == b.requests
            && a.pendingRequests == b.pendingRequests && a.hasRoles == b.hasRoles
    }

    public static func words(_ o: JSONObject?) -> String { o.string("words") ?? o.strings("words").joined(separator: " ") }

    public static func people(_ list: [JSONObject]) -> [Person] {
        list.compactMap { p in
            guard let id = p.text("id") else { return nil }
            return Person(id: id, name: p.string("name") ?? "", email: p.string("email") ?? "", status: p.string("status") ?? "approved",
                          via: p.string("via") ?? "", devices: p.strings("devices"), connected: p.strings("connected"),
                          words: words(p), teams: p.strings("teams"), role: p.string("role").flatMap(MemberRole.init(rawValue:)) ?? .member)
        }
    }

    public static func parse(_ o: JSONObject) -> NetworkInfo {
        let s = o.obj("settings")
        return NetworkInfo(
            ownerName: o.obj("owner").string("name") ?? "", ownerWords: words(o.obj("owner")),
            joining: s.string("joining") ?? "off", advertise: s.bool("advertise") ?? true,
            defaults: s.objects("defaults").compactMap(AccessRule.parse),
            joiningChoices: o.objects("joiningChoices").compactMap { c in c.string("id").map { ($0, c.string("title") ?? $0) } },
            people: people(o.objects("people")),
            requests: o.objects("requests").compactMap { r in
                guard let id = r.text("id") else { return nil }
                return Request(id: id, name: r.string("name") ?? "", email: r.string("email") ?? "", device: r.string("device") ?? "",
                               words: words(r), waiting: r.bool("waiting") ?? false, teams: r.strings("teams"))
            },
            pendingRequests: o.int("pendingRequests") ?? 0, hasRoles: o["memberRoles"] != nil)
    }
}

/// A factory shared with the phone on someone else's MindWheel (`factories.shared`).
public struct SharedFactory: Equatable, Sendable, Identifiable, Hashable {
    public struct Question: Equatable, Sendable, Hashable, Identifiable {
        public var id: String
        public var text: String
        public var options: [String]
        public var workItem: Int?
    }

    public var id: String
    public var name: String
    public var status: String
    public var running: Bool
    public var can: Set<FactoryPermission>
    public var questions: [Question]
    /// How the phone may add tasks to it; nil from Macs without `approvals`, which take none from guests.
    public var adding: TaskAdding? = nil
    /// The phone's requests on it that wait, and for an admin everyone's.
    public var requestsPending: Int = 0

    public var role: String { FactoryRole.label(can) }
    public func may(_ p: FactoryPermission) -> Bool { can.contains(p) }

    /// Add tasks shows only when the owner lets the phone add, directly or for approval.
    public var mayAdd: Bool { adding == .direct || adding == .approval }

    public var statusTitle: String {
        switch status {
        case "never": return "Hasn't run"
        case "windingDown": return "Finishing up"
        default: return status.prefix(1).uppercased() + status.dropFirst()
        }
    }

    public static func parse(_ o: JSONObject) -> SharedFactory? {
        guard let id = o.text("id") else { return nil }
        return SharedFactory(id: id, name: o.string("name") ?? "Factory", status: o.string("status") ?? "never", running: o.bool("running") ?? false,
                             can: FactoryPermission.parse(o.strings("can")),
                             questions: o.objects("questions").compactMap { q in
                                 guard let qid = q.text("id") else { return nil }
                                 return Question(id: qid, text: q.string("text") ?? "", options: q.strings("options"), workItem: q.int("workItem"))
                             },
                             adding: o.string("adding").flatMap(TaskAdding.init(rawValue:)), requestsPending: o.int("requestsPending") ?? 0)
    }
}

/// A shared factory's board as a guest sees it (`factory.board`): its summary and lanes, each card in a line.
public struct SharedBoard: Equatable, Sendable {
    public struct Card: Equatable, Sendable, Hashable, Identifiable {
        public var workItem: Int
        public var title: String
        public var bug: Bool
        public var busy: Bool
        /// Why it needs the user, or what it does now.
        public var line: String?
        public var needsYou: Bool
        public var landing: String?
        public var id: Int { workItem }
    }

    public struct Lane: Equatable, Sendable, Identifiable {
        public var id: String
        public var title: String
        public var caption: String
        public var count: Int
        public var empty: String
        public var more: Int
        public var cards: [Card]
    }

    public var summary: String
    public var lanes: [Lane]

    public static func parse(_ o: JSONObject) -> SharedBoard {
        SharedBoard(summary: o.string("summary") ?? "", lanes: o.objects("lanes").map { l in
            let cards: [Card] = l.objects("cards").compactMap { c in
                guard let n = c.int("workItem") else { return nil }
                let waits = c.obj("waits")
                let line = waits.map { w -> String in
                    switch w.string("kind") {
                    case "blocked": return w.string("title") ?? w.string("text") ?? ""
                    case FactoryReview.kind: return w.string("text") ?? ""
                    default: return "Asks: \(w.string("text") ?? "")"
                    }
                } ?? c.string("now")
                return Card(workItem: n, title: c.string("title") ?? "", bug: c.bool("bug") == true, busy: c.bool("busy") == true,
                            line: line.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 }, needsYou: waits != nil,
                            landing: c.obj("landing").string("title").flatMap { $0.isEmpty ? nil : $0 })
            }
            return Lane(id: l.string("id") ?? "", title: l.string("title") ?? "", caption: l.string("caption") ?? "",
                        count: l.int("count") ?? cards.count, empty: l.string("empty") ?? "", more: l.int("more") ?? 0, cards: cards)
        })
    }
}

/// What a nearby MindWheel's announcement says about letting others in.
public func joiningText(_ joining: String?) -> String? {
    switch joining {
    case "off": return "doesn't take other MindWheels now"
    case "ask": return "asks its owner to let you in"
    case "teamOrAsk": return "lets its team in, asks for others"
    case "teamOnly": return "only its team"
    case "anyone": return "lets anyone in"
    default: return nil
    }
}

/// The text a guest signs to join: the host's challenge and the certificate the guest saw.
public enum JoinProof {
    public static func message(nonce: String, fingerprint: String) -> Data {
        Data("mindwheel-join-v1\n\(nonce)\n\(fingerprint.lowercased())".utf8)
    }

    public static func keyId(publicKeyBase64: String) -> String {
        let der = Data(base64Encoded: publicKeyBase64) ?? Data()
        return SHA256.hash(data: der).map { String(format: "%02x", $0) }.joined()
    }

    /// Four words from a key id, the same ones the Mac shows, to compare.
    public static func words(_ keyId: String) -> String {
        let chars = Array(keyId)
        return (0..<4).compactMap { i -> String? in
            guard chars.count >= i * 2 + 2, let n = Int(String(chars[(i * 2)..<(i * 2 + 2)]), radix: 16) else { return nil }
            return wordList[n % wordList.count]
        }.joined(separator: " ")
    }

    static let wordList = [
        "acorn", "anchor", "apple", "arrow", "badge", "basil", "beach", "bell", "berry", "birch", "bison", "blade",
        "bloom", "board", "boat", "bolt", "bread", "brick", "bridge", "brook", "cabin", "cactus", "camel", "candle",
        "canoe", "cedar", "chalk", "cherry", "cliff", "clock", "cloud", "clover", "coast", "comet", "coral", "crane",
        "crown", "daisy", "delta", "desk", "dove", "dune", "eagle", "ember", "fern", "field", "flame", "flute",
        "forest", "fox", "frost", "garden", "gecko", "ginger", "glacier", "globe", "grape", "harbor", "hazel", "heron",
        "hill", "honey", "island", "ivy", "jade", "jungle", "kayak", "kettle", "kiwi", "ladder", "lake", "lantern",
        "lemon", "lily", "lime", "lotus", "maple", "marble", "meadow", "melon", "mint", "moon", "moss", "nest",
        "oak", "ocean", "olive", "orbit", "otter", "owl", "palm", "panda", "pearl", "pebble", "pepper", "pine",
        "planet", "plum", "pond", "poppy", "prism", "quartz", "rabbit", "rain", "raven", "reef", "ridge", "river",
        "robin", "rose", "ruby", "sage", "salmon", "sand", "shell", "silver", "sky", "slate", "snow", "spark",
        "spruce", "star", "stone", "storm", "sun", "swan", "thistle", "tiger", "trail", "tulip", "valley", "violet",
        "wave", "whale", "willow", "wind", "wolf", "zebra",
    ]
}
