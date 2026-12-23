import MindWheelCore
import SwiftUI

/// One line a tile lists: a title, a second line for large tiles, something on the right, a status dot; and for Needs
/// you, the session whose question can be answered inline.
struct TileRow: Identifiable {
    var id: String
    var title: String
    var detail: String?
    var trailing: String?
    var dot: Color?
    var route: Route?
    var session: SessionInfo?
    /// The trailing text as a chip (Needs you's age).
    var chip = false
    /// A status icon at the end (a pull request's checks).
    var mark: (symbol: String, color: Color)?
}

/// A part of a whole, with the colour of what it means when it has one.
struct TilePart: Identifiable {
    var id: String
    var title: String
    var value: Int
    var color: Color?
}

/// Parts per thing: each factory's lanes.
struct TileGroup: Identifiable {
    var id: String
    var title: String
    var detail: String?
    var parts: [TilePart]
    var route: Route?
    var live = false
}

/// Values per day, one line per part (stacked when there are several).
struct TileSeries {
    struct Line: Identifiable {
        var id: String
        var title: String
        var values: [Int]
        var color: Color?
    }

    var dates: [String]
    var lines: [Line]

    var first: [Int] { lines.first?.values ?? [] }
    var sums: [Int] { dates.indices.map { i in lines.reduce(0) { $0 + (i < $1.values.count ? $1.values[i] : 0) } } }
    var total: Int { sums.reduce(0, +) }
    var hasData: Bool { total > 0 }

    static func one(_ id: String, _ title: String, values: [Int], dates: [String], color: Color? = nil) -> TileSeries {
        TileSeries(dates: dates, lines: [Line(id: id, title: title, values: values, color: color)])
    }
}

/// One value against a limit.
struct TileLimit {
    var fraction: Double
    var text: String
    var caption: String?
    var warn = false
}

/// Everything a tile has to show, in each shape it has: the number and its label, rows, parts, parts per thing, a
/// series and a limit. The visual the user picks draws from it.
struct TileFeed {
    var number: String
    var label: String
    var rows: [TileRow] = []
    var total: Int?
    var empty: String
    var loading = false
    /// The number is the screen's one urgent thing (the Needs you count): coral.
    var urgent = false
    var numberDot: Color?
    var parts: [TilePart]?
    var groups: [TileGroup]?
    var series: TileSeries?
    var limit: TileLimit?
    /// Dots of their own, for the dot grid (a build each, oldest first).
    var dots: [Color]?
    var needs: NeedsYouSummary?
    var working: [SessionInfo]?
    var events: [CalendarEvent]?
    /// What the series counts, for its caption: "sessions", "done".
    var seriesLabel = ""

    static func loading(_ label: String) -> TileFeed { TileFeed(number: "", label: label, empty: "", loading: true) }

    var count: Int { Int(number) ?? rows.count }
}

/// What each tile has, from what Home loaded.
@MainActor
struct TileFeeds {
    let app: AppModel
    let data: HomeData?
    let mode: Mode
    let options: TileOptions
    let answered: Set<String>

    func feed(_ id: TileId) -> TileFeed {
        let d = data
        switch id {
        case .needsYou: return needsYou(d)
        case .ask: return TileFeed(number: "Ask", label: "Tap to ask", empty: "")
        case .usage: return usage
        case .connection: return connection
        case .statistics: return statistics(d)
        case .recentPlan:
            guard let all = d?.sessions else { return .loading("recent") }
            let list = HomeSessions.recent(all.filter { $0.space != "build" }, count: 12)
            let plan = all.filter { $0.space != "build" && !$0.archived }
            var f = TileFeed(number: "\(list.count)", label: list.count == 1 ? "recent session" : "recent sessions",
                             rows: list.map { sessionRow($0, dot: nil) }, empty: "No other Plan sessions yet.")
            f.series = perDay(id, "sessions", "Sessions", times: plan.map(\.updated))
            f.seriesLabel = "sessions"
            return f
        case .facts:
            guard let p = d?.pending else { return .loading("to approve") }
            let list = p.supported ? p.entries : []
            return TileFeed(number: "\(list.count)", label: list.first.map { "newest: " + $0.title } ?? "to approve",
                            rows: list.map { TileRow(id: $0.id, title: $0.title, detail: $0.reason, route: .factsToApprove) },
                            empty: "Nothing to approve.")
        case .today:
            guard let ev = d?.events else { return .loading("left today") }
            let events = MeetingsToday.remaining(ev)
            var f = TileFeed(number: "\(events.count)", label: events.first.map { "next: " + $0.title } ?? "left today",
                             rows: events.map { TileRow(id: $0.id, title: $0.title, detail: $0.whenText(), trailing: CalendarEvent.clock($0.start),
                                                        dot: $0.status == "live" ? Brand.running : nil, route: .meetings) },
                             empty: "Nothing more in the calendar today.")
            f.events = events
            return f
        case .followups:
            guard let list = d?.followups else { return .loading("follow-ups") }
            var f = TileFeed(number: "\(list.count)", label: list.count == 1 ? "follow-up" : "follow-ups",
                             rows: list.map { TileRow(id: $0.id, title: $0.title, trailing: $0.date.isEmpty ? nil : String($0.date.prefix(10)), route: .entry(id: $0.id)) },
                             empty: "No follow-ups waiting.")
            f.series = perDay(id, "new", "New", dates: list.map(\.date))
            f.seriesLabel = "new"
            return f
        case .reminders:
            guard let r = d?.reminders else { return .loading("reminders") }
            let objects = r.data.objects("reminders")
            let items = objects.enumerated().compactMap { i, o -> TileRow? in
                guard let t = o.string("title") ?? o.string("text") else { return nil }
                return TileRow(id: "\(i)", title: t, detail: o.string("due") ?? o.string("when"))
            }
            var f = TileFeed(number: "\(items.count)", label: items.count == 1 ? "open reminder" : "open reminders", rows: items,
                             empty: r.speech.isEmpty ? "No open reminders." : r.speech)
            f.series = perDay(id, "new", "New", dates: objects.compactMap { $0.string("created") ?? $0.string("date") })
            f.seriesLabel = "new"
            return f
        case .goals:
            guard let gs = d?.goals else { return .loading("active goals") }
            let active = gs.filter { $0.status == "active" }
            var f = TileFeed(number: "\(active.count)", label: active.count == 1 ? "active goal" : "active goals",
                             rows: active.map { TileRow(id: $0.id, title: $0.title, detail: $0.lastProgress, trailing: $0.horizon.isEmpty ? nil : $0.horizon, route: .goals) },
                             empty: "No active goals.")
            let groups = Dictionary(grouping: gs, by: { $0.status.isEmpty ? "other" : $0.status })
            let keys = groups.keys.sorted { $0 == "active" ? true : $1 == "active" ? false : $0 < $1 }
            f.parts = keys.map { k in
                TilePart(id: k, title: k.prefix(1).uppercased() + k.dropFirst(), value: groups[k]!.count,
                         color: k == "active" ? Brand.accent(mode) : k == "done" ? Brand.done : Brand.waiting.opacity(0.6))
            }
            return f
        case .meetingNotes:
            guard let ns = d?.notes else { return .loading("notes") }
            var f = TileFeed(number: "\(ns.count)", label: ns.count == 1 ? "recent note" : "recent notes",
                             rows: ns.map { TileRow(id: $0.id, title: $0.title, detail: $0.preview, trailing: String($0.date.prefix(10)),
                                                    route: .meetingNote(id: $0.id, title: $0.title)) },
                             empty: "No meeting notes yet.")
            f.series = perDay(id, "notes", "Notes", dates: ns.map(\.date))
            f.seriesLabel = "notes"
            return f
        case .working:
            guard let all = d?.sessions else { return .loading("working") }
            let list = HomeSessions.working(all).filter { $0.space == "build" }
            var f = TileFeed(number: "\(list.count)", label: "working", rows: list.map { sessionRow($0, dot: Brand.running) },
                             empty: SessionFilter.working.empty)
            f.working = list
            return f
        case .factories: return factories(d)
        case .pullRequests: return pullRequests(d)
        case .myWork:
            guard let list = d?.myWork else { return .loading("assigned to you") }
            var f = TileFeed(number: "\(list.count)", label: "assigned to you",
                             rows: list.map { TileRow(id: "\($0.id)", title: $0.title, detail: $0.state, trailing: "#\($0.id)", route: .workItem(id: $0.id)) },
                             empty: "Nothing is assigned to you.")
            f.parts = StateBar.parts(list).map { TilePart(id: $0.0, title: $0.0, value: $0.1) }
            return f
        case .latestBuild: return latestBuild(d)
        case .backlog:
            guard let list = d?.backlog else { return .loading("open items") }
            var f = TileFeed(number: "\(list.count)", label: list.count == 1 ? "open item" : "open items",
                             rows: list.map { TileRow(id: "\($0.id)", title: $0.title, detail: $0.state, trailing: "#\($0.id)", route: .workItem(id: $0.id)) },
                             empty: "The backlog is empty.")
            f.parts = StateBar.parts(list).map { TilePart(id: $0.0, title: $0.0, value: $0.1) }
            return f
        case .outside:
            guard let list = d?.outside else { return .loading("outside") }
            var f = TileFeed(number: "\(list.count)", label: list.count == 1 ? "outside session" : "outside sessions",
                             rows: list.map { TileRow(id: $0.id, title: $0.title, detail: $0.originTitle, dot: $0.activeNow ? Brand.running : nil,
                                                      route: .outsideSession(id: $0.id, title: $0.title)) },
                             empty: "No sessions from the terminal or Claude desktop.")
            let active = list.filter(\.activeNow).count
            f.parts = [TilePart(id: "active", title: "Active now", value: active, color: Brand.running),
                       TilePart(id: "idle", title: "Quiet", value: list.count - active, color: Brand.waiting.opacity(0.5))]
            return f
        }
    }

    // MARK: Series

    private func days(_ id: TileId) -> Int { options.range(id) }

    private func perDay(_ id: TileId, _ key: String, _ title: String, times: [Double]) -> TileSeries {
        let n = days(id)
        return .one(key, title, values: DayBuckets.count(times, days: n), dates: DayBuckets.dates(days: n))
    }

    private func perDay(_ id: TileId, _ key: String, _ title: String, dates: [String]) -> TileSeries {
        let n = days(id)
        return .one(key, title, values: DayBuckets.count(dates: dates, days: n), dates: DayBuckets.dates(days: n))
    }

    // MARK: Tiles

    private func factoryList(_ d: HomeData?) -> [Factory] {
        let fs = d?.factories ?? []
        guard let id = options.factory else { return fs }
        let one = fs.filter { $0.id == id }
        return one.isEmpty ? fs : one
    }

    private func factories(_ d: HomeData?) -> TileFeed {
        guard d?.factories != nil else { return .loading("factories") }
        let fs = factoryList(d)
        let running = fs.filter(\.isRunning).count
        var f = TileFeed(number: "\(running)", label: running == 1 ? "factory running" : "factories running",
                         rows: fs.map { f in
                             TileRow(id: f.id, title: f.name, detail: FactoryLine.text(f),
                                     dot: FactoryLine.needsYou(f) ? Brand.attention : f.isRunning ? Brand.running : nil,
                                     route: .factoryBoard(id: f.id, name: f.name))
                         },
                         empty: options.factory == nil ? "No factories in this project yet." : "That factory isn't here.")
        let all = LaneBar.counts(fs)
        f.parts = FactoryLane.allCases.map { TilePart(id: $0.rawValue, title: $0.title, value: all[$0] ?? 0, color: ChartColors.lane($0)) }
        f.groups = fs.map { fac in
            let c = LaneBar.counts(fac)
            return TileGroup(id: fac.id, title: fac.name, detail: fac.statusTitle,
                             parts: FactoryLane.allCases.map { TilePart(id: $0.rawValue, title: $0.title, value: c[$0] ?? 0, color: ChartColors.lane($0)) },
                             route: .factoryBoard(id: fac.id, name: fac.name), live: fac.isRunning)
        }
        let metric = options.factoryMetric
        if let s = d?.stats, s.knows(metric.stats) {
            let last = s.last(days(.factories))
            f.series = .one(metric.rawValue, metric.title, values: last.series(metric.stats), dates: last.dates, color: metric == .done ? Brand.done : nil)
            f.seriesLabel = metric == .done ? "done" : "merged"
        }
        return f
    }

    private func pullRequests(_ d: HomeData?) -> TileFeed {
        guard d?.reviews != nil || d?.myPRs != nil else { return .loading("reviews wait") }
        let reviews = d?.reviews ?? []
        let mine = d?.myPRs ?? []
        let rows = reviews.enumerated().map { i, r in
            TileRow(id: "r\(i)", title: r.string("title") ?? "Pull request", detail: "Review waits", dot: Brand.attention.opacity(0.9),
                    route: r.int("id").map { .pullRequest(id: $0, title: r.string("title") ?? "Pull request") } ?? .pullRequests)
        } + mine.map { p in
            TileRow(id: "p\(p.id)", title: p.title, detail: [PRKind.of(p).title, p.draft ? "Draft" : nil, p.openThreads > 0 ? "\(p.openThreads) open comments" : nil].compactMap { $0 }.joined(separator: " · "),
                    trailing: "#\(p.id)", dot: ChartColors.pr(PRKind.of(p)), route: .pullRequest(id: p.id, title: p.title), mark: checkMark(p))
        }
        var f = TileFeed(number: "\(reviews.count)", label: reviews.count == 1 ? "review waits" : "reviews wait", rows: rows,
                         empty: "No reviews wait, and none of yours are open.")
        let c = PRRing.counts(reviews: reviews.count, mine: mine)
        f.parts = PRKind.allCases.map { TilePart(id: $0.rawValue, title: $0.title, value: c[$0] ?? 0, color: ChartColors.pr($0)) }
        return f
    }

    private func latestBuild(_ d: HomeData?) -> TileFeed {
        guard d?.builds != nil else { return .loading("latest build") }
        let list = BuildStrip.filter(d?.builds ?? [], target: options.buildTarget)
        guard let latest = list.first else { return TileFeed(number: "–", label: "no builds yet", empty: "No builds yet.") }
        let st = BuildProgress.earlierStatus(latest)
        let color: Color? = st.failed ? Brand.error : st.running ? Brand.build : st.done ? Brand.done : nil
        var f = TileFeed(number: latest.number.map { "#\($0)" } ?? "–", label: st.words.lowercased(),
                         rows: list.map { b in
                             let s = BuildProgress.earlierStatus(b)
                             return TileRow(id: b.id, title: b.title, detail: [s.words, b.label()].compactMap { $0 }.joined(separator: " · "),
                                            trailing: b.number.map { "#\($0)" }, dot: ChartColors.build(BuildStrip.chip(b)), route: .test)
                         },
                         empty: "No builds yet.", numberDot: color)
        let chips = list.map(BuildStrip.chip)
        f.parts = [BuildChip.ok, .failed, .building, .sent].map { k in
            TilePart(id: k.rawValue, title: k == .ok ? "Good" : k == .failed ? "Failed" : k == .building ? "Building" : "Sent", value: chips.filter { $0 == k }.count,
                     color: ChartColors.build(k))
        }
        f.dots = BuildStrip.chips(list, count: 40).map(ChartColors.build)
        let n = days(.latestBuild)
        let ok = DayBuckets.count(list.filter { BuildStrip.chip($0) == .ok }.compactMap(\.created), days: n)
        let failed = DayBuckets.count(list.filter { BuildStrip.chip($0) == .failed }.compactMap(\.created), days: n)
        f.series = TileSeries(dates: DayBuckets.dates(days: n), lines: [.init(id: "ok", title: "Good", values: ok, color: Brand.done),
                                                                         .init(id: "failed", title: "Failed", values: failed, color: Brand.error)])
        f.seriesLabel = "builds"
        return f
    }

    private func checkMark(_ p: PullRequest) -> (symbol: String, color: Color)? {
        switch PRChecks.of(p) {
        case .passing: return ("success-fill", Brand.done)
        case .failing: return ("failed-fill", Brand.error)
        case .running: return ("thinking", Brand.waiting)
        case .none: return nil
        }
    }

    private func statistics(_ d: HomeData?) -> TileFeed {
        guard let d else { return .loading("statistics") }
        guard let s = d.stats?.last(options.range) else { return TileFeed(number: "–", label: "Couldn't count", empty: "") }
        let m = options.metric
        guard s.knows(m) else { return TileFeed(number: "–", label: "Update MindWheel on the Mac to count \(m.title.lowercased())", empty: "") }
        var f = TileFeed(number: "\(s.total(m))", label: "\(m.label) · \(options.range) days", empty: "Nothing counted yet.")
        var lines = [TileSeries.Line(id: m.rawValue, title: m.title, values: s.series(m))]
        if let second = options.second, s.knows(second) { lines.append(.init(id: second.rawValue, title: second.title, values: s.series(second))) }
        f.series = TileSeries(dates: s.dates, lines: lines)
        f.seriesLabel = m.label
        f.parts = StatsMetric.allCases.filter(s.knows).map { TilePart(id: $0.rawValue, title: $0.title, value: s.total($0)) }
        return f
    }

    private func sessionRow(_ s: SessionInfo, dot: Color?) -> TileRow {
        TileRow(id: s.id, title: s.title, detail: RecentSessions.stateLine(s),
                trailing: s.updatedDate.map { TimeText.at($0.timeIntervalSince1970) },
                dot: s.needsYou ? Brand.attention : dot, route: .sessionChat(id: s.id, title: s.title))
    }

    private func waiting(_ d: HomeData?) -> [SessionInfo] {
        HomeSessions.waiting(d?.sessions ?? []).filter { ($0.space == "build") == (mode == .build) && !answered.contains($0.id) }
    }

    private func asking(_ d: HomeData?) -> [Factory] { mode == .build ? (d?.factories ?? []).filter(FactoryLine.needsYou) : [] }

    private func needsYou(_ d: HomeData?) -> TileFeed {
        guard d?.sessions != nil || d?.factories != nil else { return .loading("wait for you") }
        let rows = waiting(d).map { s in
            TileRow(id: s.id, title: s.title, detail: s.question?.text ?? s.waitsFor ?? RecentSessions.status(s),
                    trailing: s.updated > 0 ? WaitAge.text(since: s.updated) : nil,
                    dot: Brand.attention, route: .sessionChat(id: s.id, title: s.title), session: s, chip: true)
        } + asking(d).map { f in
            TileRow(id: "f" + f.id, title: f.name, detail: FactoryLine.text(f), dot: Brand.attention, route: .factoryBoard(id: f.id, name: f.name))
        }
        let summary = NeedsYouSummary.make(sessions: waiting(d), factories: asking(d))
        let n = rows.count
        var f = TileFeed(number: n == 0 ? "✓" : "\(n)", label: n == 0 ? "nothing waits" : summary.oldestText() ?? "wait for you", rows: rows,
                         empty: "Nothing waits for you ✓", urgent: n > 0)
        f.needs = summary.total > 0 ? summary : nil
        f.parts = NeedsYouKind.allCases.map { k in
            TilePart(id: k.rawValue, title: k.title.prefix(1).uppercased() + k.title.dropFirst(), value: summary.kinds[k] ?? 0, color: ChartColors.needs(k))
        }
        return f
    }

    private var usage: TileFeed {
        guard let u = app.usage else { return TileFeed(number: "–", label: "nothing reported yet", empty: "Nothing reported yet.") }
        let top = u.windows.max { ($0.percent ?? 0) < ($1.percent ?? 0) }
        var f = TileFeed(number: top?.percent.map { "\($0)%" } ?? "–", label: top?.title ?? "nothing reported yet",
                         rows: u.windows.map { w in
                             TileRow(id: w.id, title: w.title, detail: w.resetsAt.map { "Resets \(TimeText.at($0))" },
                                     trailing: w.percent.map { "\($0)%" }, dot: w.nearlyFull ? Brand.waiting : Brand.done)
                         },
                         empty: "Nothing reported yet: it shows after \(u.brain)'s next turn.", numberDot: top?.nearlyFull == true ? Brand.waiting : nil)
        if let top {
            f.limit = TileLimit(fraction: Double(top.percent ?? 0) / 100, text: top.percent.map { "\($0)%" } ?? "–",
                                caption: top.resetsAt.map { "\(top.title) · resets \(TimeText.at($0))" } ?? top.title, warn: top.nearlyFull)
        }
        f.parts = u.windows.map { TilePart(id: $0.id, title: $0.title, value: $0.percent ?? 0, color: $0.nearlyFull ? Brand.waiting : nil) }
        return f
    }

    private var connection: TileFeed {
        let on = app.connection.state.isConnected
        let mac = app.connection.pairedMacName ?? "No Mac"
        var rows = [TileRow(id: "mac", title: mac, detail: MacStatus.text(app.connection.active ?? StoredPairing(macName: mac, hosts: [], port: 0, fingerprint: "", token: ""),
                                                                     isActive: true, app.connection.state),
                            dot: on ? Brand.done : Color.secondary, route: .connection)]
        rows.append(TileRow(id: "scope", title: app.currentScopeTitle, detail: "Project on this phone", route: .projects))
        if let h = app.connection.lastHello {
            if let i = h.instance { rows.append(TileRow(id: "instance", title: i.name, detail: "Instance", route: .instances)) }
            rows.append(TileRow(id: "version", title: "MindWheel \(h.version)", detail: h.brain))
        }
        return TileFeed(number: on ? "Online" : "Offline", label: mac, rows: rows, empty: "", numberDot: on ? Brand.done : Color.secondary)
    }
}
