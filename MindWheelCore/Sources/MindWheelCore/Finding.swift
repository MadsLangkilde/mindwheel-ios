import Foundation

/// A MindWheel found nearby, over Tailscale, by name, or from an invite link: where it is and the certificate to pin.
/// Known by its certificate (`id` is the start of its fingerprint). Used both to pair with one of the user's Macs and
/// to join someone else's MindWheel as a guest. Nothing secret.
public struct MindWheelLink: Equatable, Sendable, Hashable, Identifiable {
    public var id: String
    public var name: String
    public var owner: String
    /// The Bonjour service name it was announced as.
    public var service: String?
    public var hosts: [String]
    public var port: Int
    public var fingerprint: String
    public var invite: String?
    /// Who it lets in, as it announces nearby (`off`, `on`, `ask`, `teamOrAsk`, `teamOnly`, `anyone`); not kept.
    public var joining: String?
    /// How it lets a phone pair, as it says when found (`open`: no code, `code`, `off`); not kept.
    public var pairing: String?
    /// What its owner named it ("Anna's MindWheel"); nil from a Mac before names, which goes by `name`.
    public var title: String?

    public init(id: String? = nil, name: String, owner: String = "", service: String? = nil, hosts: [String] = [], port: Int = 7878,
                fingerprint: String, invite: String? = nil, joining: String? = nil, pairing: String? = nil, title: String? = nil) {
        self.id = id ?? MindWheelLink.idOf(fingerprint)
        self.name = name
        self.owner = owner
        self.service = service
        self.hosts = hosts
        self.port = port
        self.fingerprint = fingerprint.lowercased()
        self.invite = invite
        self.joining = joining
        self.pairing = pairing
        self.title = MindWheelLink.titleOf(title)
    }

    /// What to call it: the name its owner gave it, else the computer's.
    public var shownName: String { title ?? name }

    /// A name as its owner gave it, trimmed; nil when there is none.
    public static func titleOf(_ s: String?) -> String? {
        guard let t = s?.trimmingCharacters(in: .whitespaces), !t.isEmpty else { return nil }
        return t
    }

    /// Its owner lets any phone pair without a code.
    public var pairsWithoutCode: Bool { pairing == "open" }
    /// Takes other people's MindWheels, as far as its announcement says.
    public var takesOthers: Bool { joining != "off" }

    public var json: JSONObject {
        jsonOf(("id", id), ("name", name), ("owner", owner), ("service", service), ("hosts", hosts), ("port", port),
               ("fingerprint", fingerprint), ("invite", invite), ("title", title))
    }

    /// What was saved, updated with how it was just found.
    public func merged(_ found: MindWheelLink) -> MindWheelLink {
        var m = self
        m.name = found.name
        if !found.owner.isEmpty { m.owner = found.owner }
        m.service = found.service ?? service
        if !found.hosts.isEmpty { m.hosts = found.hosts; m.port = found.port }
        m.invite = found.invite ?? invite
        m.joining = found.joining ?? joining
        m.pairing = found.pairing ?? pairing
        m.title = found.title ?? title
        return m
    }

    public static func idOf(_ fingerprint: String) -> String { String(fingerprint.lowercased().prefix(16)) }

    public static func from(_ o: JSONObject) -> MindWheelLink? {
        guard let fp = o.string("fingerprint"), fp.count >= 16 else { return nil }
        return MindWheelLink(id: o.string("id"), name: o.string("name") ?? "MindWheel", owner: o.string("owner") ?? "", service: o.string("service"),
                            hosts: o.strings("hosts"), port: o.int("port") ?? 7878, fingerprint: fp, invite: o.string("invite"), title: o.string("title"))
    }

    /// One entry of the Mac's `network.nearby` `mindwheels[]`.
    public static func fromNearby(_ o: JSONObject) -> MindWheelLink? {
        guard let fp = o.string("fingerprint"), fp.count >= 16 else { return nil }
        let hosts = o.strings("hosts")
        guard !hosts.isEmpty else { return nil }
        let joining: String? = o.bool("takesOthers").map { $0 ? "on" : "off" }
        return MindWheelLink(name: o.string("name") ?? "MindWheel", owner: o.string("owner") ?? "", hosts: hosts, port: o.int("port") ?? 7878,
                            fingerprint: fp, joining: joining, title: o.string("title"))
    }

    /// `mindwheel://join?v=1&hosts=…&port=…&fp=…&invite=…&name=…&owner=…&title=…`; nil when it isn't one.
    public static func parseInvite(_ text: String) -> MindWheelLink? {
        guard let c = URLComponents(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
              c.scheme?.lowercased() == "mindwheel", c.host?.lowercased() == "join" else { return nil }
        var q: [String: String] = [:]
        for item in c.queryItems ?? [] { q[item.name] = item.value ?? "" }
        guard let fp = q["fp"], fp.count >= 16 else { return nil }
        let hosts = (q["hosts"] ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard !hosts.isEmpty else { return nil }
        func nonEmpty(_ s: String?) -> String? { s.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 } }
        return MindWheelLink(name: nonEmpty(q["name"]) ?? "MindWheel", owner: q["owner"] ?? "", hosts: hosts,
                            port: q["port"].flatMap { Int($0) } ?? 7878, fingerprint: fp, invite: nonEmpty(q["invite"]), title: q["title"])
    }

    /// A MindWheel announced nearby, from its service name, TXT record and resolved address.
    public static func nearby(service: String, txt: [String: String], host: String?, port: Int?) -> MindWheelLink? {
        guard let fp = txt["fp"], fp.count >= 16 else { return nil }
        func nonEmpty(_ s: String?) -> String? { s.flatMap { $0.isEmpty ? nil : $0 } }
        return MindWheelLink(name: service, owner: txt["owner"] ?? "", service: service, hosts: host.map { [$0] } ?? [], port: port ?? 7878,
                            fingerprint: fp, joining: nonEmpty(txt["joining"]), pairing: nonEmpty(txt["pair"]), title: txt["title"])
    }

    /// One entry per MindWheel however it was found: the first way's name, every address, what it said about joining.
    public static func merge(_ lists: [[MindWheelLink]]) -> [MindWheelLink] {
        var order: [String] = []
        var out: [String: MindWheelLink] = [:]
        for l in lists.flatMap({ $0 }) {
            if var had = out[l.id] {
                for h in l.hosts where !had.hosts.contains(h) { had.hosts.append(h) }
                had.joining = had.joining ?? l.joining
                if had.owner.isEmpty { had.owner = l.owner }
                had.pairing = l.pairing ?? had.pairing
                had.title = had.title ?? l.title
                out[l.id] = had
            } else {
                order.append(l.id)
                out[l.id] = l
            }
        }
        return order.compactMap { out[$0] }
    }
}

/// A MindWheel announced nearby, as this phone knows it.
public struct NearbyMindWheel: Equatable, Sendable, Identifiable {
    public enum Kind: Int, Sendable, Comparable {
        /// The Mac this phone uses now.
        case activeMac
        /// Another Mac this phone is paired with.
        case ownMac
        /// Someone else's MindWheel the phone joined before.
        case joined
        /// Someone else's MindWheel, or one of the user's Macs not paired yet: the phone can't tell which.
        case new

        public static func < (a: Kind, b: Kind) -> Bool { a.rawValue < b.rawValue }
    }

    public var link: MindWheelLink
    public var kind: Kind
    /// It offers to pair right now (its pairing code shows on the Mac).
    public var offering: Bool
    public var id: String { link.id }

    public init(link: MindWheelLink, kind: Kind, offering: Bool = false) {
        self.link = link
        self.kind = kind
        self.offering = offering
    }

    /// `found` sorted the phone's own Macs first, then the ones joined before, then new ones, each by name.
    public static func of(_ found: [MindWheelLink], paired: Set<String>, active: String?, joined: Set<String> = [],
                          offering: Set<String> = []) -> [NearbyMindWheel] {
        let mine = Set(paired.map { $0.lowercased() })
        var seen = Set<String>()
        return found.filter { seen.insert($0.id).inserted }.map { l in
            let kind: Kind
            if let active, l.fingerprint.caseInsensitiveCompare(active) == .orderedSame { kind = .activeMac }
            else if mine.contains(l.fingerprint.lowercased()) { kind = .ownMac }
            else if joined.contains(l.id) { kind = .joined }
            else { kind = .new }
            return NearbyMindWheel(link: l, kind: kind, offering: offering.contains(l.id))
        }.sorted { a, b in
            if a.kind != b.kind { return a.kind < b.kind }
            if a.offering != b.offering { return a.offering }
            return a.link.name.lowercased() < b.link.name.lowercased()
        }
    }
}

/// A computer on the user's tailnet, as a Mac listed it (`network.nearby` → `computers`) or offered to pair from.
/// Bonjour doesn't cross Tailscale, so the phone asks these itself for a MindWheel each time the app opens.
public struct TailnetComputer: Equatable, Sendable, Hashable {
    public var name: String
    public var hosts: [String]

    public init(name: String, hosts: [String]) {
        self.name = name
        self.hosts = hosts
    }

    public var json: JSONObject { jsonOf(("name", name), ("hosts", hosts)) }

    public static func from(_ o: JSONObject) -> TailnetComputer? {
        let hosts = o.strings("hosts").filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        guard let first = hosts.first else { return nil }
        return TailnetComputer(name: o.string("name") ?? first, hosts: hosts)
    }

    /// `list` first, then the ones known before that share no address with them.
    public static func remembered(_ list: [TailnetComputer], before: [TailnetComputer]) -> [TailnetComputer] {
        list + before.filter { c in !list.contains { n in n.hosts.contains { c.hosts.contains($0) } } }
    }
}

/// A Mac showing its pairing code told the phone it wants to pair: where it is and the certificate to pin. The code
/// isn't in it; the user types it from the Mac's screen.
public struct PairOffer: Equatable, Sendable {
    public static let port = 7879

    public var link: MindWheelLink
    public var expiresAt: Date

    public init(link: MindWheelLink, expiresAt: Date) {
        self.link = link
        self.expiresAt = expiresAt
    }

    public func live(_ now: Date = Date()) -> Bool { now < expiresAt }

    /// One line from a Mac; nil when it isn't a pairing offer.
    public static func parse(_ line: String, now: Date = Date()) -> PairOffer? {
        guard let o = parseJSONObject(line.trimmingCharacters(in: .whitespacesAndNewlines)), o.string("kind") == "mindwheel.pair",
              let fp = o.string("fp").flatMap(PairingInvite.normalizeFingerprint) else { return nil }
        let hosts = o.strings("hosts").filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        guard !hosts.isEmpty, let port = o.int("port"), (1...65535).contains(port) else { return nil }
        let left = min(max(o.int("expiresIn") ?? 600, 0), 3600)
        let name = o.string("name").flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 } ?? "Mac"
        let link = MindWheelLink(name: name, owner: o.string("owner") ?? "", hosts: hosts, port: port, fingerprint: fp,
                                pairing: o.bool("open") == true ? "open" : "code")
        return PairOffer(link: link, expiresAt: now.addingTimeInterval(TimeInterval(left)))
    }

    /// Tailscale's own addresses (100.64.0.0/10 and fd7a:115c:a1e0::/48, also IPv4-mapped): offers come from nowhere else.
    public static func fromTailnet(_ address: String) -> Bool {
        var a = address.lowercased()
        if let pct = a.firstIndex(of: "%") { a = String(a[..<pct]) }
        if a.hasPrefix("::ffff:") { a = String(a.dropFirst(7)) }
        if a.contains(".") {
            let parts = a.split(separator: ".").compactMap { Int($0) }
            guard parts.count == 4, parts.allSatisfy({ (0...255).contains($0) }) else { return false }
            return parts[0] == 100 && (parts[1] & 0xc0) == 64
        }
        var v6 = in6_addr()
        guard inet_pton(AF_INET6, a, &v6) == 1 else { return false }
        let b = withUnsafeBytes(of: &v6) { Array($0) }
        return b[0] == 0xfd && b[1] == 0x7a && b[2] == 0x11 && b[3] == 0x5c && b[4] == 0xa1 && b[5] == 0xe0
    }

    /// The phone's answer: one line naming it.
    public static func answer(device: String) -> String { jsonOf(("ok", true), ("device", device)).encoded + "\n" }
}

/// Finds a MindWheel by name or address, for networks Bonjour doesn't cross (Tailscale).
public enum MindWheelTarget {
    public static let defaultPort = 7878

    /// `host`, `host:port` or `[v6]:port` as typed; nil when it isn't an address at all.
    public static func parse(_ text: String) -> (host: String, port: Int)? {
        var t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        for p in ["wss://", "https://"] where t.hasPrefix(p) { t = String(t.dropFirst(p.count)) }
        while t.hasSuffix("/") { t.removeLast() }
        if t.isEmpty || t.contains(where: \.isWhitespace) { return nil }
        if t.hasPrefix("[") {
            guard let close = t.firstIndex(of: "]") else { return nil }
            let host = String(t[t.index(after: t.startIndex)..<close])
            let rest = t[t.index(after: close)...]
            let port = rest.hasPrefix(":") ? Int(rest.dropFirst()) : nil
            return host.isEmpty ? nil : (host, port ?? defaultPort)
        }
        let colons = t.filter { $0 == ":" }.count
        if colons == 1 {
            let parts = t.split(separator: ":", maxSplits: 1).map(String.init)
            guard parts.count == 2, let port = Int(parts[1]), (1...65535).contains(port), !parts[0].isEmpty else { return nil }
            return (parts[0], port)
        }
        return (t, defaultPort)
    }

    /// What a MindWheel asked directly said about itself; an older one without `join.challenge` is named by its host.
    public static func link(fingerprint: String, challenge: JSONObject?, host: String, port: Int) -> MindWheelLink {
        let name = challenge?.string("name").flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 }
            ?? String(host.split(separator: ".").first ?? Substring(host))
        let joining: String? = challenge?.bool("joining").map { $0 ? "on" : "off" }
        return MindWheelLink(name: name, owner: challenge?.obj("owner").string("name") ?? "", hosts: [host], port: port,
                            fingerprint: fingerprint, joining: joining, pairing: challenge?.string("pairing"))
    }
}
