import Foundation

// MARK: Statistics

/// What the Statistics tile counts per day (`stats.summary`).
public enum StatsMetric: String, CaseIterable, Sendable, Hashable, Identifiable {
    case sessions, messages, questionsAnswered, factoryDone, prsMerged, buildsOk, buildsFailed

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .sessions: return "Sessions"
        case .messages: return "Messages"
        case .questionsAnswered: return "Questions answered"
        case .factoryDone: return "Factory done"
        case .prsMerged: return "Pull requests merged"
        case .buildsOk: return "Good builds"
        case .buildsFailed: return "Failed builds"
        }
    }

    /// The tile's label under the total: "sessions", "factory done".
    public var label: String {
        switch self {
        case .prsMerged: return "merged"
        case .questionsAnswered: return "answered"
        default: return title.lowercased()
        }
    }

    /// What a phone can count itself from `sessions.list` and the builds, for a Mac without `stats.summary`.
    public static let countedOnPhone: Set<StatsMetric> = [.sessions, .buildsOk, .buildsFailed]
}

public enum StatsRange {
    public static let choices = [7, 14, 30, 90]
    public static let standard = 14
    public static let most = 90
}

/// One day of `stats.summary`.
public struct StatsDay: Equatable, Sendable, Hashable {
    public var date: String
    public var values: [StatsMetric: Int]

    public init(date: String, values: [StatsMetric: Int]) {
        self.date = date
        self.values = values
    }

    public func value(_ m: StatsMetric) -> Int { values[m] ?? 0 }
}

/// What the Statistics tile draws: a count per day per metric, oldest first. From the Mac's `stats.summary`, or
/// counted on the phone from what it already has when the Mac is older (`fromPhone`: only `countedOnPhone` known).
public struct StatsSummary: Equatable, Sendable {
    public var days: [StatsDay]
    public var generated: Double?
    public var fromPhone: Bool

    public init(days: [StatsDay], generated: Double? = nil, fromPhone: Bool = false) {
        self.days = days
        self.generated = generated
        self.fromPhone = fromPhone
    }

    public static let feature = "stats"
    public static let method = "stats.summary"

    /// `scope`: count only what it shows (a Mac from before 2026-12-23 counts every scope).
    public static func params(days: Int, scope: String? = nil) -> JSONObject {
        jsonOf(("days", min(max(days, 1), StatsRange.most)), ("scope", scope))
    }

    public static func parse(_ o: JSONObject) -> StatsSummary {
        let days = o.objects("days").compactMap { d -> StatsDay? in
            guard let date = d.string("date") else { return nil }
            var values: [StatsMetric: Int] = [:]
            for m in StatsMetric.allCases { values[m] = d.int(m.rawValue) ?? 0 }
            return StatsDay(date: String(date.prefix(10)), values: values)
        }.sorted { $0.date < $1.date }
        return StatsSummary(days: days, generated: o.double("generated"))
    }

    /// Counted on the phone: sessions by the day they last changed, builds by the day they were made.
    public static func fallback(sessions: [SessionInfo], builds: [Delivery], days: Int, now: Date = Date(),
                                calendar: Calendar = .current) -> StatsSummary {
        let dates = DayBuckets.dates(days: days, now: now, calendar: calendar)
        let s = DayBuckets.count(sessions.map(\.updated), days: days, now: now, calendar: calendar)
        let ok = DayBuckets.count(builds.filter { BuildStrip.chip($0) == .ok }.compactMap(\.created), days: days, now: now, calendar: calendar)
        let failed = DayBuckets.count(builds.filter { BuildStrip.chip($0) == .failed }.compactMap(\.created), days: days, now: now, calendar: calendar)
        let list = dates.enumerated().map { i, d in StatsDay(date: d, values: [.sessions: s[i], .buildsOk: ok[i], .buildsFailed: failed[i]]) }
        return StatsSummary(days: list, generated: now.timeIntervalSince1970, fromPhone: true)
    }

    public func knows(_ m: StatsMetric) -> Bool { !fromPhone || StatsMetric.countedOnPhone.contains(m) }

    /// The last `days` days (all of them when there are fewer).
    public func last(_ days: Int) -> StatsSummary {
        StatsSummary(days: Array(self.days.suffix(max(days, 1))), generated: generated, fromPhone: fromPhone)
    }

    public func series(_ m: StatsMetric) -> [Int] { days.map { $0.value(m) } }

    public var dates: [String] { days.map(\.date) }

    public func total(_ m: StatsMetric) -> Int { series(m).reduce(0, +) }
}

/// Counting things per calendar day.
public enum DayBuckets {
    public static func key(_ date: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    public static func date(_ key: String, calendar: Calendar = .current) -> Date? {
        let p = key.prefix(10).split(separator: "-").compactMap { Int($0) }
        guard p.count == 3 else { return nil }
        return calendar.date(from: DateComponents(year: p[0], month: p[1], day: p[2]))
    }

    /// The `days` days up to and with today, oldest first.
    public static func dates(days: Int, now: Date = Date(), calendar: Calendar = .current) -> [String] {
        let today = calendar.startOfDay(for: now)
        return (0..<max(days, 1)).reversed().compactMap { calendar.date(byAdding: .day, value: -$0, to: today) }.map { key($0, calendar: calendar) }
    }

    /// How many of `times` (seconds since 1970) fell on each of the last `days` days, oldest first.
    public static func count(_ times: [Double], days: Int, now: Date = Date(), calendar: Calendar = .current) -> [Int] {
        let keys = dates(days: days, now: now, calendar: calendar)
        let index = Dictionary(uniqueKeysWithValues: keys.enumerated().map { ($1, $0) })
        var out = Array(repeating: 0, count: keys.count)
        for t in times where t > 0 {
            if let i = index[key(Date(timeIntervalSince1970: t), calendar: calendar)] { out[i] += 1 }
        }
        return out
    }

    /// Like `count`, for dates written `YYYY-MM-DD…`.
    public static func count(dates written: [String], days: Int, now: Date = Date(), calendar: Calendar = .current) -> [Int] {
        let keys = dates(days: days, now: now, calendar: calendar)
        let index = Dictionary(uniqueKeysWithValues: keys.enumerated().map { ($1, $0) })
        var out = Array(repeating: 0, count: keys.count)
        for d in written { if let i = index[String(d.prefix(10))] { out[i] += 1 } }
        return out
    }
}

/// The spoken summary of a chart, for VoiceOver.
public enum ChartSpeech {
    /// "Factory done per day, last 14 days: 23 in total, most on Tuesday."
    public static func perDay(_ m: StatsMetric, values: [Int], dates: [String], calendar: Calendar = .current) -> String {
        let head = "\(m.title) per day, last \(values.count) days"
        let total = values.reduce(0, +)
        guard total > 0, let top = values.indices.max(by: { values[$0] < values[$1] }) else { return head + ": none." }
        var line = head + ": \(total) in total"
        if top < dates.count, let d = DayBuckets.date(dates[top], calendar: calendar) {
            line += ", most on " + weekday(d, calendar: calendar)
        }
        return line + "."
    }

    /// "Share over the last 14 days: Sessions 40, Messages 120…"
    public static func shares(_ parts: [(String, Int)], days: Int) -> String {
        let shown = parts.filter { $0.1 > 0 }
        guard !shown.isEmpty else { return "Nothing counted in the last \(days) days." }
        return "Share over the last \(days) days: " + shown.map { "\($0.0) \($0.1)" }.joined(separator: ", ") + "."
    }

    static func weekday(_ d: Date, calendar: Calendar) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = calendar
        f.timeZone = calendar.timeZone
        f.dateFormat = "EEEE"
        return f.string(from: d)
    }
}

/// A calendar heatmap: a column per week, Monday at the top; nil where the range doesn't reach.
public struct HeatmapGrid: Equatable, Sendable {
    public var weeks: [[Int?]]
    public var most: Int

    public static func make(values: [Int], dates: [String], calendar: Calendar = .current) -> HeatmapGrid {
        guard let first = dates.first.flatMap({ DayBuckets.date($0, calendar: calendar) }) else { return HeatmapGrid(weeks: [], most: 0) }
        let weekday = calendar.component(.weekday, from: first)
        let lead = (weekday + 5) % 7
        let cells: [Int?] = Array(repeating: nil, count: lead) + values.map { Optional($0) }
        var weeks: [[Int?]] = stride(from: 0, to: cells.count, by: 7).map { Array(cells[$0..<min($0 + 7, cells.count)]) }
        if var last = weeks.popLast() {
            while last.count < 7 { last.append(nil) }
            weeks.append(last)
        }
        return HeatmapGrid(weeks: weeks, most: values.max() ?? 0)
    }

    /// 0…1 for a cell's shade.
    public func level(_ v: Int) -> Double { most > 0 ? Double(v) / Double(most) : 0 }
}

// MARK: Rings and bars

/// A slice of a ring or a stretch of a bar: where it starts and ends, as fractions of the whole.
public struct Segment: Equatable, Sendable, Hashable {
    public var key: String
    public var value: Int
    public var start: Double
    public var end: Double

    public init(key: String, value: Int, start: Double, end: Double) {
        self.key = key
        self.value = value
        self.start = start
        self.end = end
    }
}

public enum Segments {
    /// The parts in order, zeros left out, each as long as its share, with `gap` (a fraction) between them.
    public static func make(_ parts: [(String, Int)], gap: Double = 0) -> [Segment] {
        let shown = parts.filter { $0.1 > 0 }
        let total = Double(shown.map(\.1).reduce(0, +))
        guard total > 0 else { return [] }
        let gaps = shown.count > 1 ? gap : 0
        let room = 1 - gaps * Double(shown.count)
        var at = 0.0
        return shown.map { k, v in
            let len = room * Double(v) / total
            defer { at += len + gaps }
            return Segment(key: k, value: v, start: at, end: at + len)
        }
    }

    /// A ring of `n` equal segments (one per running session), with gaps.
    public static func equal(_ n: Int, gap: Double = 0.04) -> [Segment] {
        make((0..<max(n, 0)).map { ("\($0)", 1) }, gap: n > 1 ? gap : 0)
    }
}

/// A factory's lanes, in the board's order.
public enum FactoryLane: String, CaseIterable, Sendable, Hashable {
    case upNext, working, needsYou, review, done

    public var title: String {
        switch self {
        case .upNext: return "Up next"
        case .working: return "Working"
        case .needsYou: return "Needs you"
        case .review: return "In review"
        case .done: return "Done"
        }
    }
}

public enum LaneBar {
    /// How many items are in each lane; Needs you counts the factory's open questions too.
    public static func counts(_ f: Factory) -> [FactoryLane: Int] {
        var out: [FactoryLane: Int] = [:]
        for l in FactoryLane.allCases { out[l] = f.lanes[l.rawValue] ?? 0 }
        out[.needsYou] = max(f.questions.count, out[.needsYou] ?? 0)
        if (out[.working] ?? 0) == 0 && f.isRunning { out[.working] = f.tasks.count }
        return out
    }

    /// Every factory's lanes added up.
    public static func counts(_ fs: [Factory]) -> [FactoryLane: Int] {
        fs.map(counts).reduce(into: [:]) { acc, c in for (k, v) in c { acc[k, default: 0] += v } }
    }

    public static func segments(_ counts: [FactoryLane: Int], gap: Double = 0) -> [Segment] {
        Segments.make(FactoryLane.allCases.map { ($0.rawValue, counts[$0] ?? 0) }, gap: gap)
    }

    /// "2 working · 1 needs you · 3 done", for VoiceOver.
    public static func spoken(_ counts: [FactoryLane: Int]) -> String {
        let parts = FactoryLane.allCases.compactMap { l -> String? in
            guard let n = counts[l], n > 0 else { return nil }
            return "\(n) \(l.title.lowercased())"
        }
        return parts.isEmpty ? "Nothing on the board" : parts.joined(separator: ", ")
    }
}

/// A build as a square in the strip of recent builds.
public enum BuildChip: String, Sendable, Hashable {
    case ok, failed, building, sent
}

public enum BuildStrip {
    public static func chip(_ d: Delivery) -> BuildChip {
        if d.isBuilding { return .building }
        if d.wentWrong { return .failed }
        if d.state == "sent" { return .sent }
        return .ok
    }

    /// The newest `count` builds (given newest first) as squares, oldest on the left.
    public static func chips(_ builds: [Delivery], count: Int = 10) -> [BuildChip] {
        Array(builds.prefix(count).map(chip).reversed())
    }

    /// The builds for `target` (all with nil).
    public static func filter(_ builds: [Delivery], target: String?) -> [Delivery] {
        guard let target, !target.isEmpty else { return builds }
        return builds.filter { $0.target == target }
    }

    /// The targets the builds were made for, in the order they first come.
    public static func targets(_ builds: [Delivery]) -> [String] {
        var seen = Set<String>()
        return builds.map(\.target).filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    public static func spoken(_ chips: [BuildChip]) -> String {
        guard !chips.isEmpty else { return "No builds yet" }
        let ok = chips.filter { $0 == .ok }.count
        let failed = chips.filter { $0 == .failed }.count
        let building = chips.filter { $0 == .building }.count
        var parts = ["Last \(chips.count) builds: \(ok) good", "\(failed) failed"]
        if building > 0 { parts.append("\(building) building") }
        return parts.joined(separator: ", ")
    }
}

/// Pull requests as a ring: reviews waiting for the user, and the user's own by how their reviews stand.
public enum PRKind: String, CaseIterable, Sendable, Hashable {
    case waiting, open, approved, changes

    public var title: String {
        switch self {
        case .waiting: return "Waiting for your review"
        case .open: return "Open"
        case .approved: return "Approved"
        case .changes: return "Changes requested"
        }
    }

    public static func of(_ p: PullRequest) -> PRKind {
        if p.reviewers.contains(where: { $0.vote < 0 }) { return .changes }
        if p.reviewers.contains(where: { $0.vote >= 5 }) { return .approved }
        return .open
    }
}

/// Whether a pull request's checks pass.
public enum PRChecks: Sendable, Hashable {
    case passing, failing, running, none

    public static func of(_ p: PullRequest) -> PRChecks {
        let builds = p.policies.filter { $0.kind == "Build" }
        guard !builds.isEmpty else { return .none }
        if builds.contains(where: { $0.status == "rejected" }) { return .failing }
        if builds.allSatisfy({ $0.status == "approved" }) { return .passing }
        return .running
    }
}

public enum PRRing {
    public static func counts(reviews: Int, mine: [PullRequest]) -> [PRKind: Int] {
        var out: [PRKind: Int] = [.waiting: reviews]
        for p in mine { out[PRKind.of(p), default: 0] += 1 }
        return out
    }

    public static func segments(_ counts: [PRKind: Int], gap: Double = 0.02) -> [Segment] {
        Segments.make(PRKind.allCases.map { ($0.rawValue, counts[$0] ?? 0) }, gap: gap)
    }
}

/// Work items as a stacked bar by state, in the board's usual order.
public enum StateBar {
    static let order = ["new", "proposed", "to do", "approved", "committed", "active", "in progress", "doing", "resolved",
                        "review", "in review", "testing", "done", "closed"]

    public static func parts(_ items: [WorkItem]) -> [(String, Int)] {
        let counts = items.reduce(into: [String: Int]()) { $0[$1.state.isEmpty ? "No state" : $1.state, default: 0] += 1 }
        return counts.sorted { a, b in
            let ia = order.firstIndex(of: a.key.lowercased()) ?? order.count
            let ib = order.firstIndex(of: b.key.lowercased()) ?? order.count
            return ia != ib ? ia < ib : a.value > b.value
        }.map { ($0.key, $0.value) }
    }

    /// Item types with how many of each, most first: "Bug", "Product Backlog Item"…
    public static func types(_ items: [WorkItem]) -> [(String, Int)] {
        items.reduce(into: [String: Int]()) { $0[$1.type.isEmpty ? "Item" : $1.type, default: 0] += 1 }
            .sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.map { ($0.key, $0.value) }
    }
}

// MARK: Needs you, working, today

/// How long something has waited: "now", "12 min", "3 h", "2 d".
public enum WaitAge {
    public static func text(since: Double, now: Date = Date()) -> String {
        let s = max(0, now.timeIntervalSince1970 - since)
        if s < 60 { return "now" }
        if s < 3600 { return "\(Int(s / 60)) min" }
        if s < 86400 { return "\(Int(s / 3600)) h" }
        return "\(Int(s / 86400)) d"
    }

    /// "4:07" or "1:02:33": a running clock.
    public static func clock(since: Double, now: Date = Date()) -> String {
        let s = Int(max(0, now.timeIntervalSince1970 - since))
        let h = s / 3600, m = (s % 3600) / 60, sec = s % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%d:%02d", m, sec)
    }
}

/// What waits for the user, by kind, for Needs you's stacked icons.
public enum NeedsYouKind: String, CaseIterable, Sendable, Hashable {
    case question, refusal, workItem, factory

    public var title: String {
        switch self {
        case .question: return "questions"
        case .refusal: return "refused tools"
        case .workItem: return "work items to move"
        case .factory: return "factories asking"
        }
    }

    /// "1 question", "2 refused tools".
    public func count(_ n: Int) -> String {
        guard n == 1 else { return "\(n) \(title)" }
        switch self {
        case .question: return "1 question"
        case .refusal: return "1 refused tool"
        case .workItem: return "1 work item to move"
        case .factory: return "1 factory asking"
        }
    }

    public var symbol: String {
        switch self {
        case .question: return "question"
        case .refusal: return "refusal"
        case .workItem: return "work-item"
        case .factory: return "factory"
        }
    }

    public static func of(_ s: SessionInfo) -> NeedsYouKind {
        if s.state == "blocked" { return .refusal }
        if s.trackerAsk != nil { return .workItem }
        return .question
    }
}

public struct NeedsYouSummary: Equatable, Sendable {
    public var kinds: [NeedsYouKind: Int]
    /// When the one that has waited longest started to (seconds since 1970).
    public var oldest: Double?

    public static func make(sessions: [SessionInfo], factories: [Factory]) -> NeedsYouSummary {
        var kinds: [NeedsYouKind: Int] = [:]
        for s in sessions { kinds[NeedsYouKind.of(s), default: 0] += 1 }
        if !factories.isEmpty { kinds[.factory] = factories.count }
        return NeedsYouSummary(kinds: kinds, oldest: sessions.map(\.updated).filter { $0 > 0 }.min())
    }

    public var total: Int { kinds.values.reduce(0, +) }

    /// The kinds that wait, in a steady order.
    public var shown: [(NeedsYouKind, Int)] { NeedsYouKind.allCases.compactMap { k in kinds[k].flatMap { $0 > 0 ? (k, $0) : nil } } }

    /// "oldest 12 min"; nil when nothing has a time.
    public func oldestText(now: Date = Date()) -> String? { oldest.map { "oldest " + WaitAge.text(since: $0, now: now) } }
}

/// When each running session was first seen working on this phone, for the Working tile's ticking clock: the Mac
/// doesn't say when a turn started.
public final class WorkingClock: @unchecked Sendable {
    private var since: [String: Double] = [:]
    private let lock = NSLock()

    public init() {}

    /// Keeps the start of the sessions that work now, from their last change when first seen; forgets the others.
    public func observe(_ sessions: [SessionInfo], now: Date = Date()) {
        lock.lock()
        defer { lock.unlock() }
        let busy = sessions.filter(\.busy)
        let ids = Set(busy.map(\.id))
        since = since.filter { ids.contains($0.key) }
        for s in busy where since[s.id] == nil { since[s.id] = min(s.updated > 0 ? s.updated : now.timeIntervalSince1970, now.timeIntervalSince1970) }
    }

    public func started(_ id: String) -> Double? {
        lock.lock()
        defer { lock.unlock() }
        return since[id]
    }
}

/// Today's meetings on a bar from the morning to the evening: blocks, and where now is.
public struct DayTimeline: Equatable, Sendable {
    public struct Block: Equatable, Sendable, Hashable {
        public var id: String
        public var title: String
        public var start: Double
        public var end: Double
        public var live: Bool
    }

    public var blocks: [Block]
    /// Where now is on the bar (0…1), nil before or after it.
    public var now: Double?
    public var startHour: Int
    public var endHour: Int

    /// Minutes after midnight of "09:30" or "2026-12-18T09:30".
    public static func minutes(_ s: String) -> Int? {
        guard let r = s.range(of: "\\d{1,2}:\\d{2}", options: .regularExpression) else { return nil }
        let p = s[r].split(separator: ":").compactMap { Int($0) }
        return p.count == 2 ? p[0] * 60 + p[1] : nil
    }

    /// From 8 to 18, widened to take every meeting.
    public static func make(_ events: [CalendarEvent], now: Date = Date(), calendar: Calendar = .current) -> DayTimeline {
        let spans = events.compactMap { e -> (CalendarEvent, Int, Int)? in
            guard let s = minutes(e.start) else { return nil }
            return (e, s, max(minutes(e.end) ?? s + 30, s + 10))
        }
        let first = min(8 * 60, spans.map(\.1).min() ?? 8 * 60)
        let last = max(18 * 60, spans.map(\.2).max() ?? 18 * 60)
        let startHour = first / 60
        let endHour = min(24, (last + 59) / 60)
        let from = Double(startHour * 60), to = Double(endHour * 60)
        let len = max(to - from, 60)
        let blocks = spans.map { e, s, end in
            Block(id: e.id, title: e.title, start: (Double(s) - from) / len, end: min(1, (Double(end) - from) / len), live: e.status == "live")
        }
        let c = calendar.dateComponents([.hour, .minute], from: now)
        let n = Double((c.hour ?? 0) * 60 + (c.minute ?? 0))
        return DayTimeline(blocks: blocks, now: n >= from && n <= to ? (n - from) / len : nil, startHour: startHour, endHour: endHour)
    }
}

// MARK: Options

/// What each tile on a Home is set to show (the gear in edit mode): kept with the layout, per mode and per Mac.
public struct TileOptions: Equatable, Sendable {
    private var values: [TileId: [String: String]]

    public init() { values = [:] }

    public func value(_ id: TileId, _ key: String) -> String? { values[id]?[key] }

    public mutating func set(_ id: TileId, _ key: String, _ value: String?) {
        values[id, default: [:]][key] = value.flatMap { $0.isEmpty ? nil : $0 }
        if values[id]?.isEmpty == true { values[id] = nil }
    }

    /// The keys set for tile `id`.
    public func keys(_ id: TileId) -> [String] { values[id].map { Array($0.keys).sorted() } ?? [] }

    /// `statistics.chart=bars;statistics.metric=sessions`.
    public var serialized: String {
        values.keys.sorted { $0.rawValue < $1.rawValue }.flatMap { id in
            values[id]!.keys.sorted().map { "\(id.rawValue).\($0)=\(escape(values[id]![$0]!))" }
        }.joined(separator: ";")
    }

    public static func parse(_ s: String?) -> TileOptions {
        var o = TileOptions()
        for part in (s ?? "").split(separator: ";") {
            let kv = part.split(separator: "=", maxSplits: 1).map(String.init)
            guard kv.count == 2 else { continue }
            let path = kv[0].split(separator: ".", maxSplits: 1).map(String.init)
            guard path.count == 2, let id = TileId(rawValue: path[0]) else { continue }
            o.set(id, path[1], kv[1].removingPercentEncoding ?? kv[1])
        }
        o.migrate()
        return o
    }

    private func escape(_ v: String) -> String {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: ";=&")
        return v.addingPercentEncoding(withAllowedCharacters: allowed) ?? v
    }

    // MARK: Statistics

    /// The Statistics tile's metrics, stored as `metric=sessions` or, with a second for a large tile, `metric=a+b`.
    private var metrics: [StatsMetric] {
        (value(.statistics, "metric") ?? "").split(separator: "+").compactMap { StatsMetric(rawValue: String($0)) }
    }
    public var metric: StatsMetric { metrics.first ?? .sessions }
    /// A large Statistics tile's second metric.
    public var second: StatsMetric? { metrics.dropFirst().first.flatMap { $0 == metric ? nil : $0 } }

    public mutating func setStatistics(metric: StatsMetric, second: StatsMetric?) {
        let all = [metric] + (second.map { $0 == metric ? [] : [$0] } ?? [])
        set(.statistics, "metric", all == [.sessions] ? nil : all.map(\.rawValue).joined(separator: "+"))
    }
    public var range: Int { range(.statistics) }

    // MARK: Factories and builds

    /// The factory the Factories tile shows; nil for all of them.
    public var factory: String? { value(.factories, "factory") }
    /// The target the Latest builds tile shows; nil for all.
    public var buildTarget: String? { value(.latestBuild, "target") }
}
