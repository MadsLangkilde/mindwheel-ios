import Foundation

/// What a request to the Mac is, for the cache: the method (an action's name for `action.run`) and its params written
/// the same way every time, whatever order they were built in. `session.get`'s `since` is left out: the cache keeps
/// one whole transcript per session and merges what comes after it.
public struct CacheKey: Hashable, Sendable, CustomStringConvertible {
    public let method: String
    public let params: String

    public init(_ method: String, _ params: JSONObject = JSONObject()) {
        self.method = method
        var p = params
        if method == "session.get" { p["since"] = nil }
        self.params = CacheKey.canonical(.object(p))
    }

    init(method: String, params: String) {
        self.method = method
        self.params = params
    }

    /// The action's name for `action.run`, else the method.
    public var name: String {
        guard method == "action.run", let o = JSON.parse(params)?.object, let n = o.string("name") else { return method }
        return n
    }

    public var description: String { "\(method) \(params)" }

    /// Keys sorted at every level and nulls left out, so the same request always gives the same text.
    static func canonical(_ v: JSON) -> String {
        switch v {
        case .object(let o):
            let parts = o.keys.sorted().compactMap { k -> String? in
                guard let x = o[k], !x.isNull else { return nil }
                return JSON.string(k).encoded + ":" + canonical(x)
            }
            return "{" + parts.joined(separator: ",") + "}"
        case .array(let a): return "[" + a.map(canonical).joined(separator: ",") + "]"
        default: return v.encoded
        }
    }
}

/// Which requests are answered from the cache and kept, which are kept on disk too, and which change something on
/// the Mac (so that what was kept may be out of date).
public enum CachePolicy {
    /// Methods that only read.
    public static let reads: Set<String> = [
        "sessions.list", "session.get", "tracker.items", "entries.list", "entry.get", "test.status", "app.structure", "usage.get",
        "review.list", "facts.proposed", "skills.list", "plugins.list", "mcp.list", "meeting.get", "network.get", "sharing.defaults",
        "factory.config.get", "projects.config.get", "test.sources", "factory.sharing.get", "meetings.notes", "actions.list",
        "instances.list", "entries.search",
    ]
    /// Actions (`action.run`) that only read.
    public static let readActions: Set<String> = [
        "factories.status", "goals.list", "outside.list", "outside.get", "pr.get", "prs.list", "prs.reviews", "calendar.upcoming",
        "followups.list", "workitem.get", "reminders.list", "meetings.list", "meeting.mac.status", "factory.board", "overview",
        "projects.list",
    ]
    /// What a cold start shows at once: the lists (and, apart from these, the last few transcripts).
    public static let onDisk: Set<String> = [
        "sessions.list", "factories.status", "prs.list", "prs.reviews", "test.status", "tracker.items", "app.structure", "outside.list",
        "review.list", "usage.get", "calendar.upcoming", "followups.list", "reminders.list", "goals.list", "entries.list",
        "facts.proposed", "meetings.list", "meetings.notes",
    ]
    /// Calls that neither read anything worth keeping nor change anything: they leave the cache alone.
    public static let neutral: Set<String> = [
        "state", "hello", "ping", "preview.get", "test.log", "folders.list", "skill.get", "push.register", "voice.config", "voice.start",
        "voice.say", "voice.end", "voice.interrupt", "voice.test", "skill.draft", "network.suggest", "app.update.check",
        "factory.requests",
    ]

    public static func cached(_ k: CacheKey) -> Bool {
        k.method == "action.run" ? readActions.contains(k.name) : reads.contains(k.method)
    }

    public static func kept(_ k: CacheKey) -> Bool { onDisk.contains(k.name) }

    /// A call that may change what the Mac would answer: everything kept so far is asked again before it is trusted.
    public static func changes(_ k: CacheKey) -> Bool {
        if cached(k) { return false }
        if k.method.hasPrefix("voice.") { return false }
        return !neutral.contains(k.method)
    }

    /// What one of the Mac's events makes out of date: nil for nothing, an empty set for everything.
    public static func staleAfter(_ event: String) -> Set<String>? {
        switch event {
        case "index.changed", "projects.changed": return []
        case "session.changed", "sessions.changed": return ["sessions.list", "overview"]
        case "factory.changed": return ["factories.status", "factory.board", "overview", "sessions.list"]
        case "test.delivery", "test.removed", "test.changed": return ["test.status"]
        case "outside.changed": return ["outside.list", "outside.get", "sessions.list"]
        case "review.card": return ["review.list"]
        case "usage.changed": return ["usage.get"]
        case "prs.changed", "pr.changed": return ["prs.list", "prs.reviews", "pr.get"]
        default: return nil
        }
    }
}

/// Where the cache is kept between launches (a file in Caches on the phone, memory in tests).
public protocol CacheDisk: AnyObject {
    func load() -> Data?
    func save(_ data: Data)
}

public final class MemoryCacheDisk: CacheDisk {
    public var data: Data?
    public init(_ data: Data? = nil) { self.data = data }
    public func load() -> Data? { data }
    public func save(_ data: Data) { self.data = data }
}

/// The phone's one cache of the Mac's answers, so a screen shows what it had at once and refreshes quietly behind it.
/// Every answer is kept for the Mac instance it came from (`instance`) and never shown for another. Identical requests
/// in flight are one request; an answer to a request started earlier never replaces one started later; within
/// `freshFor` seconds of the last answer the kept one is used without asking (unless forced). Events and calls that
/// change something mark what they touch as out of date, but keep it to show.
@MainActor
public final class ResponseCache {
    public struct Entry: Equatable, Sendable {
        public var value: JSONObject
        public var at: Date
        /// When the request that brought it was started: a later answer to an earlier request is dropped.
        public var asked: Int
        public var stale: Bool
    }

    private struct Slot: Hashable {
        let instance: String
        let key: CacheKey
    }

    /// The Mac instance on now (the paired Mac and its open instance); nil before there is one.
    public var instance: String? {
        didSet { if instance != oldValue { inFlight = [:] } }
    }
    public let freshFor: TimeInterval
    public let maxEntries: Int
    /// How many transcripts are kept on disk per instance.
    public let sessionsOnDisk: Int
    /// Bumps whenever something is stored, so the app knows to write the disk copy.
    public private(set) var version = 0

    private var entries: [Slot: Entry] = [:]
    private var order: [Slot] = []
    private var inFlight: [Slot: Task<JSONObject, Error>] = [:]
    private var asks = 0
    private let now: () -> Date
    private let disk: CacheDisk?

    public init(disk: CacheDisk? = nil, freshFor: TimeInterval = 5, maxEntries: Int = 400, sessionsOnDisk: Int = 8,
                now: @escaping () -> Date = Date.init) {
        self.disk = disk
        self.freshFor = freshFor
        self.maxEntries = maxEntries
        self.sessionsOnDisk = sessionsOnDisk
        self.now = now
        if let d = disk?.load() { restore(d) }
    }

    public enum Miss: Error { case notCached }

    public var count: Int { entries.count }

    /// What is kept for this request on the instance on now.
    public func entry(_ key: CacheKey) -> Entry? {
        guard let instance else { return nil }
        return entries[Slot(instance: instance, key: key)]
    }

    public func peek(_ key: CacheKey) -> JSONObject? { entry(key)?.value }

    public func peek(_ method: String, _ params: JSONObject = JSONObject()) -> JSONObject? { peek(CacheKey(method, params)) }

    /// Whether the kept answer is recent enough to use without asking.
    public func isFresh(_ key: CacheKey) -> Bool {
        guard let e = entry(key), !e.stale else { return false }
        return now().timeIntervalSince(e.at) < freshFor
    }

    public var inFlightCount: Int { inFlight.count }

    /// Answers `key` with `run`, through the cache: the kept answer while it is fresh (unless `force`), else the request
    /// already on its way, else a new one whose answer is kept. `session.get` is always asked (its `since` asks only
    /// for what is new) and merged into the transcript kept. A forced request never joins one already on its way.
    public func fetch(_ key: CacheKey, params: JSONObject, force: Bool = false,
                      run: @escaping @MainActor () async throws -> JSONObject) async throws -> JSONObject {
        guard let instance else { return try await run() }
        let slot = Slot(instance: instance, key: key)
        if !force, key.method != "session.get", isFresh(key), let v = entries[slot]?.value { return v }
        if !force, key.method != "session.get", let t = inFlight[slot] { return try await t.value }
        asks += 1
        let asked = asks
        let task = Task { @MainActor in try await run() }
        if key.method != "session.get" { inFlight[slot] = task }
        defer { if inFlight[slot] == task { inFlight[slot] = nil } }
        let value = try await task.value
        store(slot, value, params: params, asked: asked)
        return value
    }

    /// Keeps an answer got elsewhere (a request made without `fetch`).
    public func store(_ key: CacheKey, _ value: JSONObject, params: JSONObject = JSONObject()) {
        guard let instance else { return }
        asks += 1
        store(Slot(instance: instance, key: key), value, params: params, asked: asks)
    }

    private func store(_ slot: Slot, _ value: JSONObject, params: JSONObject, asked: Int) {
        let old = entries[slot]
        if let old, old.asked > asked { return }
        var v = value
        if slot.key.method == "session.get" {
            guard let merged = Self.mergeTranscript(old?.value, value, since: params.int("since") ?? 0) else {
                drop(slot)
                return
            }
            v = merged
        }
        entries[slot] = Entry(value: v, at: now(), asked: asked, stale: false)
        touch(slot)
        version += 1
    }

    /// A transcript asked with `since`: the items kept before it and the new ones after. Nil when what is kept doesn't
    /// reach `since` (it can't be joined), or the Mac has fewer items than that (the session was cleared).
    public static func mergeTranscript(_ old: JSONObject?, _ new: JSONObject, since: Int) -> JSONObject? {
        guard since > 0 else { return new }
        if let total = new.int("count"), total < since { return nil }
        guard let old else { return nil }
        let kept = old.objects("items")
        guard kept.count >= since else { return nil }
        var out = new
        out["items"] = .array(kept.prefix(since).map { JSON.object($0) } + new.objects("items").map { JSON.object($0) })
        return out
    }

    /// Marks what a call or event touched as out of date: shown until the next answer, never trusted as fresh. An
    /// empty set marks everything of the instance on now.
    public func markStale(_ names: Set<String>) {
        guard let instance else { return }
        for (slot, var e) in entries where slot.instance == instance && (names.isEmpty || names.contains(slot.key.name)) {
            e.stale = true
            entries[slot] = e
        }
    }

    /// `session.changed` for one session: what the lists show of it (busy, state, count) changes in place at once.
    public func patchSession(id: String, busy: Bool?, state: String?, count: Int?) {
        guard let instance else { return }
        for (slot, var e) in entries where slot.instance == instance && slot.key.method == "sessions.list" {
            let list = e.value.objects("sessions")
            guard list.contains(where: { $0.text("id") == id }) else { continue }
            e.value["sessions"] = .array(list.map { s in
                guard s.text("id") == id else { return .object(s) }
                var x = s
                if let busy { x["busy"] = .bool(busy) }
                if let state { x["state"] = .string(state) }
                if let count { x["count"] = .number(Double(count)) }
                return .object(x)
            })
            e.stale = true
            entries[slot] = e
            version += 1
        }
    }

    public func forget(_ key: CacheKey) {
        guard let instance else { return }
        drop(Slot(instance: instance, key: key))
    }

    /// Forgets everything of one instance (a Mac that was removed).
    public func forget(instance: String) {
        for s in entries.keys where s.instance == instance { drop(s) }
    }

    public func clear() {
        entries = [:]
        order = []
        inFlight = [:]
        version += 1
    }

    private func drop(_ slot: Slot) {
        entries[slot] = nil
        order.removeAll { $0 == slot }
        version += 1
    }

    private func touch(_ slot: Slot) {
        order.removeAll { $0 == slot }
        order.append(slot)
        while order.count > maxEntries { entries[order.removeFirst()] = nil }
    }

    // MARK: Disk

    /// What goes on disk: the lists, and the last `sessionsOnDisk` transcripts of each instance.
    public func snapshot() -> Data {
        var sessions: [String: Int] = [:]
        var out: [JSON] = []
        for slot in order.reversed() {
            guard let e = entries[slot] else { continue }
            if slot.key.method == "session.get" {
                let n = sessions[slot.instance, default: 0]
                guard n < sessionsOnDisk else { continue }
                sessions[slot.instance] = n + 1
            } else if !CachePolicy.kept(slot.key) {
                continue
            }
            out.append(.object(jsonOf(("instance", slot.instance), ("method", slot.key.method), ("params", slot.key.params),
                                      ("at", e.at.timeIntervalSince1970), ("value", e.value))))
        }
        return Data(JSON.object(jsonOf(("v", 1), ("entries", JSON.array(out.reversed())))).encoded.utf8)
    }

    /// Takes back what `snapshot` wrote. Everything from disk counts as out of date until asked again.
    public func restore(_ data: Data) {
        guard let o = JSON.parse(data)?.object, o.int("v") == 1 else { return }
        for e in o.objects("entries") {
            guard let i = e.string("instance"), let m = e.string("method"), let p = e.string("params"), let v = e.obj("value") else { continue }
            let slot = Slot(instance: i, key: CacheKey(method: m, params: p))
            entries[slot] = Entry(value: v, at: Date(timeIntervalSince1970: e.double("at") ?? 0), asked: 0, stale: true)
            touch(slot)
        }
    }

    /// Writes the disk copy now.
    public func save() { disk?.save(snapshot()) }
}

/// How a request may use the cache, set for the work of one screen: `normal` uses a fresh answer or asks; `cacheOnly`
/// answers from the cache or fails at once (what a screen shows before it asks); `force` always asks (pull to refresh).
public enum CacheUse: Sendable {
    case normal, cacheOnly, force

    @TaskLocal public static var current: CacheUse = .normal
}
