import Foundation

/// A Mac this phone is paired with, and what the phone keeps for it alone (`scope`). The device token is the only
/// secret, and it only opens this one Mac.
public struct StoredPairing: Equatable, Sendable, Identifiable {
    public var macName: String
    public var hosts: [String]
    public var port: Int
    public var fingerprint: String
    public var token: String
    public var lastHost: String?
    /// The phone's own current scope on this Mac; the Mac's current one is separate.
    public var scope: String?
    /// The port of the Mac's launcher, which starts MindWheel when asked, as the last `hello` said; nil when it is off.
    public var launcherPort: Int?
    /// When the phone last connected to it (seconds since 1970), for "Which MindWheel?".
    public var lastUsed: Double?
    /// What its owner named this MindWheel and who that is, as the last `hello` said (nil from older Macs).
    public var title: String?
    public var owner: String?
    /// The instance open on the Mac at the last `hello`, and the phone's scope in each of its other instances, so
    /// switching back finds it again.
    public var instance: String?
    public var instanceScopes: [String: String] = [:]

    public var id: String { fingerprint }

    /// What to call it: the name its owner gave it, else the computer's.
    public var shownName: String {
        guard let title, !title.trimmingCharacters(in: .whitespaces).isEmpty else { return macName }
        return title
    }

    public init(macName: String, hosts: [String], port: Int, fingerprint: String, token: String, lastHost: String? = nil, scope: String? = nil,
                launcherPort: Int? = nil) {
        self.macName = macName
        self.hosts = hosts
        self.port = port
        self.fingerprint = fingerprint
        self.token = token
        self.lastHost = lastHost
        self.scope = scope
        self.launcherPort = launcherPort
    }

    /// What a `hello` from this Mac at `host` changes: where it answered, its `name`, `title` and owner, its launcher,
    /// and the phone's scope: when another instance opened there, the one the phone had in it before; forgotten when
    /// the Mac no longer has it.
    public func afterHello(host: String, name: String?, info: HelloInfo, now: Date = Date()) -> StoredPairing {
        var p = self
        p.lastHost = host
        p.lastUsed = now.timeIntervalSince1970
        if let n = name, !n.trimmingCharacters(in: .whitespaces).isEmpty { p.macName = n }
        p.launcherPort = info.launcherPort
        if let t = info.title { p.title = t }
        if let o = info.owner?.name.trimmingCharacters(in: .whitespaces), !o.isEmpty { p.owner = o }
        if let now = info.instance?.id {
            if let before = instance, before != now {
                if let s = scope { p.instanceScopes[before] = s }
                p.scope = instanceScopes[now]
            }
            p.instance = now
        }
        if let s = p.scope, !info.scopes.isEmpty, !info.scopes.contains(where: { $0.id == s }) { p.scope = nil }
        return p
    }

    /// Hosts to try, the one that answered last time first.
    public var orderedHosts: [String] {
        var seen = Set<String>()
        return ([lastHost].compactMap { $0 } + hosts).filter { seen.insert($0).inserted }
    }

    public func isMac(_ fp: String) -> Bool { fingerprint.caseInsensitiveCompare(fp) == .orderedSame }

    public var json: JSONObject {
        var scopes = JSONObject()
        for (k, v) in instanceScopes.sorted(by: { $0.key < $1.key }) { scopes[k] = .string(v) }
        return jsonOf(("name", macName), ("hosts", hosts), ("port", port), ("fingerprint", fingerprint), ("token", token),
                      ("lastHost", lastHost), ("scope", scope), ("launcherPort", launcherPort), ("lastUsed", lastUsed),
                      ("title", title), ("owner", owner), ("instance", instance), ("instanceScopes", instanceScopes.isEmpty ? nil : scopes))
    }

    public static func from(_ o: JSONObject) -> StoredPairing? {
        guard let token = o.string("token"), !token.isEmpty, let fp = o.string("fingerprint"), !fp.isEmpty else { return nil }
        let hosts = o.strings("hosts")
        guard !hosts.isEmpty else { return nil }
        var p = StoredPairing(macName: o.string("name") ?? "Mac", hosts: hosts, port: o.int("port") ?? 7878, fingerprint: fp, token: token,
                              lastHost: o.string("lastHost"), scope: o.string("scope"),
                              launcherPort: o.int("launcherPort").flatMap { (1...65535).contains($0) ? $0 : nil })
        p.lastUsed = o.double("lastUsed")
        p.title = o.string("title").flatMap { $0.isEmpty ? nil : $0 }
        p.owner = o.string("owner").flatMap { $0.isEmpty ? nil : $0 }
        p.instance = o.string("instance")
        if let scopes = o.obj("instanceScopes") {
            for (k, v) in scopes { if let s = v.stringValue { p.instanceScopes[k] = s } }
        }
        return p
    }
}

/// Every Mac this phone is paired with, in the order they were paired, and the one it talks to. A Mac is known by its
/// certificate fingerprint: pairing the same Mac again replaces its entry.
public struct Pairings: Equatable, Sendable {
    public var macs: [StoredPairing]
    public var activeFingerprint: String?

    public init(macs: [StoredPairing] = [], activeFingerprint: String? = nil) {
        self.macs = macs
        self.activeFingerprint = activeFingerprint
    }

    /// The Mac the phone talks to: the chosen one, else the first.
    public var active: StoredPairing? { activeFingerprint.flatMap(find) ?? macs.first }
    public var isEmpty: Bool { macs.isEmpty }

    public func find(_ fp: String) -> StoredPairing? { macs.first { $0.isMac(fp) } }
    public func isActive(_ p: StoredPairing) -> Bool { active?.isMac(p.fingerprint) == true }

    /// `p` just paired: it replaces the same Mac's entry (keeping the phone's scope there) or is added; it becomes the active one.
    public func paired(_ p: StoredPairing) -> Pairings {
        var entry = p
        if let old = find(p.fingerprint), p.scope == nil { entry.scope = old.scope }
        let list = find(p.fingerprint) != nil ? macs.map { $0.isMac(p.fingerprint) ? entry : $0 } : macs + [entry]
        return Pairings(macs: list, activeFingerprint: entry.fingerprint)
    }

    /// Talk to `fp` from now on; an unknown Mac changes nothing.
    public func activate(_ fp: String) -> Pairings {
        guard let m = find(fp) else { return self }
        return Pairings(macs: macs, activeFingerprint: m.fingerprint)
    }

    /// Forgets `fp`. When it was the active one, the next Mac in the list (or the one before it) takes over.
    public func removed(_ fp: String) -> Pairings {
        guard let at = macs.firstIndex(where: { $0.isMac(fp) }) else { return self }
        let wasActive = active?.isMac(fp) == true
        var list = macs
        list.remove(at: at)
        let next = wasActive ? (list.isEmpty ? nil : list[min(at, list.count - 1)].fingerprint) : active?.fingerprint
        return Pairings(macs: list, activeFingerprint: next)
    }

    public func updated(_ fp: String, _ change: (inout StoredPairing) -> Void) -> Pairings {
        Pairings(macs: macs.map { var m = $0; if m.isMac(fp) { change(&m) }; return m }, activeFingerprint: activeFingerprint)
    }

    public var json: JSONObject { jsonOf(("active", active?.fingerprint), ("macs", JSON.array(macs.map { .object($0.json) }))) }

    public static func from(_ o: JSONObject?) -> Pairings {
        var seen = Set<String>()
        let macs = o.objects("macs").compactMap(StoredPairing.from).filter { seen.insert($0.fingerprint.lowercased()).inserted }
        return Pairings(macs: macs, activeFingerprint: o.string("active"))
    }
}

/// Plain preferences for the phone as a whole: nothing secret, nothing about one Mac.
public struct AppSettings: Equatable, Sendable {
    public var keylessOnly = false
    public var routeToHeadset = true
    /// Plan or Build, as last chosen at the top.
    public var mode = "plan"
    /// Picking a scope on the phone also makes it the Mac's current one (`project.select`).
    public var alsoSwitchMac = false
    /// The identifier of the voice the keyless engine speaks with; nil lets the Mac's hint or the language decide.
    public var voiceIdentifier: String?
    /// Speak through the loudspeaker rather than the earpiece when nothing else is connected.
    public var speaker = true
    /// Where a link in a reply opens: `ask`, `app` (the viewer in the app) or `browser`.
    public var linkOpening = "ask"
    /// A factory's board as `lanes` side by side or one `list`.
    public var boardLayout = "lanes"
    /// The language the phone listens and speaks in: `auto` follows the Mac's voice setting, and when that is `auto`
    /// too, the phone's own language. Never detected from what is said.
    public var voiceLanguage = "auto"
    /// Silence after the last words that ends the user's turn in live voice, in milliseconds.
    public var turnPauseMs = LiveChatMachine.pauseMs
    /// Home's cards, in order, as `DashboardConfig` keeps them; empty for the default.
    public var homeCards = ""
    /// "Remember this choice" in Which MindWheel?: connect to `rememberedMac` at launch without asking.
    public var rememberMac = false
    public var rememberedMac: String?

    public init() {}

    public var json: JSONObject {
        jsonOf(("keylessOnly", keylessOnly), ("routeToHeadset", routeToHeadset), ("mode", mode), ("alsoSwitchMac", alsoSwitchMac),
               ("voiceIdentifier", voiceIdentifier), ("speaker", speaker), ("linkOpening", linkOpening), ("boardLayout", boardLayout),
               ("voiceLanguage", voiceLanguage), ("turnPauseMs", turnPauseMs), ("homeCards", homeCards), ("rememberMac", rememberMac),
               ("rememberedMac", rememberedMac))
    }

    public static func from(_ o: JSONObject?) -> AppSettings {
        var s = AppSettings()
        s.keylessOnly = o.bool("keylessOnly") ?? false
        s.routeToHeadset = o.bool("routeToHeadset") ?? true
        s.mode = o.string("mode") ?? "plan"
        s.alsoSwitchMac = o.bool("alsoSwitchMac") ?? false
        s.voiceIdentifier = o.string("voiceIdentifier")
        s.speaker = o.bool("speaker") ?? true
        s.linkOpening = o.string("linkOpening") ?? "ask"
        s.boardLayout = o.string("boardLayout") ?? "lanes"
        s.voiceLanguage = o.string("voiceLanguage") ?? "auto"
        s.turnPauseMs = min(LiveChatMachine.pauseRange.upperBound, max(LiveChatMachine.pauseRange.lowerBound, o.int("turnPauseMs") ?? LiveChatMachine.pauseMs))
        s.homeCards = o.string("homeCards") ?? ""
        s.rememberMac = o.bool("rememberMac") ?? false
        s.rememberedMac = o.string("rememberedMac")
        return s
    }
}

/// Where secrets go: the Keychain on the phone, memory in tests.
public protocol SecretStore: AnyObject {
    func read(_ name: String) -> Data?
    func write(_ name: String, _ data: Data?)
}

/// Where plain settings go: UserDefaults on the phone, memory in tests.
public protocol PlainStore: AnyObject {
    func string(_ name: String) -> String?
    func set(_ name: String, _ value: String?)
}

/// Everything the app persists: the paired Macs (with their device tokens) in the Keychain, and plain settings.
public final class PairingStore {
    public static let pairingsEntry = "pairings"
    public static let settingsEntry = "settings"

    private let secrets: SecretStore
    private let plain: PlainStore

    public init(secrets: SecretStore, plain: PlainStore) {
        self.secrets = secrets
        self.plain = plain
    }

    public func loadPairings() -> Pairings {
        guard let data = secrets.read(Self.pairingsEntry) else { return Pairings() }
        return Pairings.from(JSON.parse(data)?.object)
    }

    public func savePairings(_ p: Pairings) {
        secrets.write(Self.pairingsEntry, Data(p.json.encoded.utf8))
    }

    /// One more thing kept in the Keychain (`entry` other than the Macs): other people's MindWheels joined, the tailnet's
    /// computers.
    public func loadSecret(_ entry: String) -> JSONObject? {
        secrets.read(entry).flatMap { JSON.parse($0)?.object }
    }

    public func saveSecret(_ entry: String, _ value: JSONObject?) {
        secrets.write(entry, value.map { Data($0.encoded.utf8) })
    }

    public static let tailnetEntry = "tailnet"

    /// The computers on the user's tailnet, as a Mac last listed them: where the phone looks for MindWheels itself.
    public func loadTailnet() -> [TailnetComputer] {
        loadSecret(Self.tailnetEntry).objects("computers").compactMap(TailnetComputer.from)
    }

    public func saveTailnet(_ list: [TailnetComputer]) {
        saveSecret(Self.tailnetEntry, jsonOf(("computers", JSON.array(list.map { .object($0.json) }))))
    }

    public func loadSettings() -> AppSettings { AppSettings.from(plain.string(Self.settingsEntry).flatMap(parseJSONObject)) }

    public func saveSettings(_ s: AppSettings) { plain.set(Self.settingsEntry, s.json.encoded) }
}

public final class MemorySecretStore: SecretStore {
    public var items: [String: Data] = [:]
    public init() {}
    public func read(_ name: String) -> Data? { items[name] }
    public func write(_ name: String, _ data: Data?) { items[name] = data }
}

public final class MemoryPlainStore: PlainStore {
    public var items: [String: String] = [:]
    public init() {}
    public func string(_ name: String) -> String? { items[name] }
    public func set(_ name: String, _ value: String?) { items[name] = value }
}

/// Which MindWheel, and which of its instances, a request is for: `<fingerprint>/<instance>`. One made for one that
/// would go to another (the phone switched while it waited) fails instead.
public enum ServerTag {
    public static func of(_ p: StoredPairing?) -> String? {
        p.map { "\($0.fingerprint.lowercased())/\($0.instance ?? "")" }
    }

    /// Whether `now` is the server `target` was made for. An instance not known yet (before the first `hello`)
    /// matches any of that Mac's.
    public static func same(_ target: String, _ now: String?) -> Bool {
        guard let now else { return false }
        let t = target.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        let n = now.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        let instance = t.count > 1 ? t[1] : ""
        return t[0] == n[0] && (instance.isEmpty || instance == (n.count > 1 ? n[1] : ""))
    }

    public static let switchedCode = "switched"
}
