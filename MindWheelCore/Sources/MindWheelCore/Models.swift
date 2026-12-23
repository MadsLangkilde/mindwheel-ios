import Foundation

public struct EntrySummary: Equatable, Sendable, Identifiable, Hashable {
    public var id: String
    public var section: String
    public var title: String
    public var date: String
    public var summary: String
    public var tags: [String]
    public var fields: [String: String]

    public func field(_ k: String) -> String? { fields[k].flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 } }

    public static func parse(_ o: JSONObject) -> EntrySummary {
        var fields: [String: String] = [:]
        for (k, v) in o.obj("fields") ?? JSONObject() { fields[k] = v.text ?? v.array?.compactMap(\.text).joined(separator: ", ") ?? "" }
        return EntrySummary(id: o.text("id") ?? "", section: o.string("section") ?? "", title: o.string("title") ?? o.text("id") ?? "",
                            date: o.string("date") ?? "", summary: o.string("summary") ?? "", tags: o.strings("tags"), fields: fields)
    }

    public static func list(_ o: JSONObject, key: String = "entries") -> [EntrySummary] { o.objects(key).map(parse) }
}

public struct WorkItem: Equatable, Sendable, Identifiable, Hashable {
    public struct Task: Equatable, Sendable, Hashable, Identifiable {
        public var id: Int
        public var title: String
        public var state: String
        public var assignee: String
    }

    public var id: Int
    public var type: String
    public var title: String
    public var state: String
    public var stage: String
    public var sprint: String
    public var assignee: String
    public var mine: Bool
    public var url: String
    public var tags: [String]
    public var tasks: [Task]
    public var raw: JSONObject

    public var sprintName: String { sprint.split(separator: "\\").last.map(String.init) ?? sprint }

    public static func parse(_ o: JSONObject) -> WorkItem {
        WorkItem(id: o.int("id") ?? 0, type: o.string("type") ?? "", title: o.string("title") ?? "", state: o.string("state") ?? "",
                 stage: o.string("stage") ?? "", sprint: o.string("sprint") ?? "", assignee: o.string("assignee") ?? "",
                 mine: o.bool("mine") == true, url: o.string("url") ?? "", tags: o.strings("tags"),
                 tasks: o.objects("tasks").map { Task(id: $0.int("id") ?? 0, title: $0.string("title") ?? "", state: $0.string("state") ?? "", assignee: $0.string("assignee") ?? "") },
                 raw: o)
    }
}

public struct SessionInfo: Equatable, Sendable, Identifiable, Hashable {
    public var id: String
    public var title: String
    public var space: String
    public var role: String
    public var state: String
    public var busy: Bool
    public var updated: Double
    public var count: Int
    public var scope: String?
    /// What the session is for, as Plan's Sessions page groups it (`assistant`, `workItems`, `research`…).
    public var kind: String?
    public var kindTitle: String?
    public var archived: Bool
    /// Where it was started from (an idea, a research entry…), for the row's subtitle.
    public var origin: String?
    /// The Build lead it works under, when the Mac says.
    public var lead: String?
    /// What the Mac says; older Macs don't, and the state tells.
    public var needsYouFlag: Bool?
    /// A conversation that lives in its own place on the Mac (a meeting's chat, a goal's coach, Ask): where.
    public var linkScreen: String?
    public var linkId: String?
    /// Its last reply asks something the user has since left behind in a session of the same work.
    public var questionLeftBehind: Bool = false
    /// Why it needs the user, in a line, when the Mac says.
    public var waitsFor: String?
    /// Its last reply ends with a question but no options and nothing else waits: the question in a line. Shown
    /// quietly as "Waiting for your reply", not as Needs you (Mac 2026-12-18 and later).
    public var waitsForReply: String?
    /// The software factory that started it, and the work item.
    public var factoryId: String?
    public var factoryName: String?
    public var factoryItem: Int?
    /// A usage limit stopped it; it carries on by itself at `resumesAt` (seconds since 1970).
    public var limitStopped: Bool = false
    public var resumesAt: Double?
    /// Where a Build session's code is, once the Mac looked.
    public var landing: Landing?
    /// What became of a Build session's pull request once it merged or closed.
    public var prOutcome: PROutcome?
    /// Started from Ask MindWheel: a question, listed apart from the work sessions.
    public var ask: Bool = false
    /// `undecided`, `saved` or `incognito`; nil for sessions without the choice.
    public var keeping: String?
    /// Messages waiting for the turn running now.
    public var queued: Int = 0
    /// The software factory the user started it about (`aboutFactory`), not one a factory started.
    public var aboutFactoryId: String?
    public var aboutFactoryName: String?
    /// A question the session put to the overview session, which the user may answer too.
    public var asks: SessionAsk?
    /// It thinks its work is done and asks to be archived; nothing is archived until the user says so.
    public var asksArchive: Bool = false
    /// Its work is done and it waits for the user to archive it or keep it open (`offersArchive`).
    public var offersArchive: Bool = false
    /// A Claude Code background session a project's skill started; its lead talks to it, so it has no message box.
    public var background: SessionBackground?
    /// It asked to have folders trusted in Claude Code, which `claude --bg` needs: answered with `session.trust`.
    public var trustAsk: TrustAsk?
    /// The index in its items of the reply whose question waits on the user (Macs with the `asking` feature).
    public var asking: Int?
    /// Where it is in its work (Macs with the `progress` feature).
    public var progress: SessionProgress?
    /// Its turn failed because Claude couldn't be reached; it carries on by itself once Claude answers again.
    public var connectionLost: Bool = false
    /// Its last error can be tried again with `session.retry`.
    public var canRetry: Bool = false
    /// Its turn failed because Claude isn't signed in on the Mac; it carries on by itself once signed in.
    public var needsSignIn: Bool = false
    /// The repository it works in that isn't a project in MindWheel, offered to add (`session.folder`).
    public var foreignFolder: String?
    /// It carries on a session started outside MindWheel: `together` or `takeOver`.
    public var carry: String?
    /// While it needs the user: the reply it waits on and its choices (`question`, Mac 2026-12-17 and later).
    public var question: SessionQuestion?
    /// It asks whether to move its work item on the board (`trackerAsk`, Mac 2026-12-17 and later). Counts as Needs you.
    public var trackerAsk: TrackerAsk?

    public init(id: String, title: String = "Session", space: String = "plan", role: String = "", state: String = "", busy: Bool = false,
                updated: Double = 0, count: Int = 0, scope: String? = nil, kind: String? = nil, kindTitle: String? = nil, archived: Bool = false,
                origin: String? = nil, lead: String? = nil, needsYouFlag: Bool? = nil, linkScreen: String? = nil, linkId: String? = nil) {
        self.id = id
        self.title = title
        self.space = space
        self.role = role
        self.state = state
        self.busy = busy
        self.updated = updated
        self.count = count
        self.scope = scope
        self.kind = kind
        self.kindTitle = kindTitle
        self.archived = archived
        self.origin = origin
        self.lead = lead
        self.needsYouFlag = needsYouFlag
        self.linkScreen = linkScreen
        self.linkId = linkId
    }

    public var needsYou: Bool { !archived && (needsYouFlag ?? (state == "waiting" || state == "blocked")) || (!archived && trackerAsk != nil) }
    public var isLink: Bool { linkScreen != nil || id.hasPrefix("link:") }
    public var updatedDate: Date? { updated > 0 ? Date(timeIntervalSince1970: updated) : nil }

    /// "Limit · carries on 14:32", for a session a usage limit stopped.
    public func limitText(now: Date = Date()) -> String? {
        guard limitStopped else { return nil }
        return "Limit · carries on " + (resumesAt.map { TimeText.at($0, now: now) } ?? "by itself")
    }

    /// "Pixel Elements backlog · #7": where a factory session comes from.
    public var factoryText: String? { factoryName.map { n in n + (factoryItem.map { " · #\($0)" } ?? "") } }

    /// Nothing of it is kept: archiving deletes it.
    public var incognito: Bool { keeping == "incognito" }

    /// It works now: the same rule the Working now count uses.
    public var working: Bool { !archived && (busy || state == "working") }

    /// Its work is done and all it waits for is the user's word to archive it: marked "Can be archived", not counted
    /// as waiting. An older Mac sends `needsYou` with `offersArchive`, and that stays "Needs you".
    public var canBeArchived: Bool { offersArchive && !archived && !needsYou && !working }

    public static func parse(_ o: JSONObject) -> SessionInfo {
        var s = SessionInfo(id: o.text("id") ?? "", title: o.string("title") ?? "Session", space: o.string("space") ?? "plan",
                    role: o.string("role") ?? "", state: o.string("state") ?? "", busy: o.bool("busy") == true,
                    updated: o.double("updated") ?? 0, count: o.int("count") ?? 0, scope: o.string("scope"), kind: o.string("kind"),
                    kindTitle: o.string("kindTitle"), archived: o.bool("archived") == true,
                    origin: o.string("origin") ?? o.obj("origin").flatMap { $0.string("title") ?? $0.text("id") },
                    lead: o.string("lead"), needsYouFlag: o.bool("needsYou"),
                    linkScreen: o.obj("link")?.string("screen"), linkId: o.obj("link")?.text("id"))
        s.questionLeftBehind = o.bool("questionLeftBehind") == true
        s.waitsFor = o.string("waitsFor").flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 }
        s.waitsForReply = o.string("waitsForReply").flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
        s.factoryId = o.obj("factory").text("id")
        s.factoryName = o.obj("factory").string("name")
        s.factoryItem = o.obj("factory").int("workItem")
        s.limitStopped = o.bool("limitStopped") == true
        s.resumesAt = o.double("resumesAt")
        s.landing = Landing.known(o.obj("landing"))
        s.prOutcome = PROutcome.parse(o.obj("prOutcome"))
        s.ask = o.bool("ask") == true
        s.keeping = o.string("keeping") ?? (o.bool("incognito") == true ? "incognito" : nil)
        s.queued = max(0, o.int("queued") ?? 0)
        s.aboutFactoryId = o.obj("aboutFactory").text("id").flatMap { $0.isEmpty ? nil : $0 }
        s.aboutFactoryName = o.obj("aboutFactory").string("name")
        s.asks = SessionAsk.parse(o.obj("asks"))
        s.asksArchive = o.bool("asksArchive") == true
        s.offersArchive = o.bool("offersArchive") == true
        s.background = SessionBackground.parse(o.obj("background"))
        s.trustAsk = TrustAsk.parse(o.obj("trustAsk"))
        s.asking = o.int("asking").flatMap { $0 >= 0 ? $0 : nil }
        s.progress = SessionProgress.parse(o.obj("progress"))
        s.connectionLost = o.bool("connectionLost") == true
        s.canRetry = o.bool("canRetry") == true
        s.needsSignIn = o.bool("needsSignIn") == true
        s.foreignFolder = o.string("foreignFolder").flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
        s.carry = o.string("carry")
        s.question = SessionQuestion.parse(o.obj("question"))
        s.trackerAsk = TrackerAsk.parse(o.obj("trackerAsk"))
        return s
    }
}

public struct Factory: Equatable, Sendable, Identifiable, Hashable {
    public struct FactoryTask: Equatable, Sendable, Hashable {
        public var workItem: Int?
        public var title: String
        public var session: String?
        public var milestone: String?
    }

    public struct FactoryQuestion: Equatable, Sendable, Hashable, Identifiable {
        public var id: String
        public var text: String
        public var options: [String]
        public var workItem: Int?
    }

    public var id: String
    public var name: String
    public var status: String
    public var progress: Double?
    public var maxParallel: Int
    public var questionsMode: String
    public var tasks: [FactoryTask]
    public var questions: [FactoryQuestion]
    /// How many items are in each lane of its board (working, needsYou, review, done).
    public var lanes: [String: Int] = [:]
    /// What's in the default branch, once its board has been looked at.
    public var mainText: String?
    /// The scopes it works in; empty from a Mac older than that.
    public var scopes: [String] = []

    public var isRunning: Bool { status == "running" }
    public var isPaused: Bool { status == "paused" }

    public var statusTitle: String {
        switch status {
        case "never": return "Hasn't run"
        case "running": return "Running"
        case "paused": return "Paused"
        case "windingDown": return "Finishing up"
        case "stopped": return "Stopped"
        default: return humanize(status)
        }
    }

    public static func parse(_ o: JSONObject) -> Factory {
        var f = Factory(id: o.text("id") ?? "", name: o.string("name") ?? "Factory", status: o.string("status") ?? "never",
                progress: o.double("progress"), maxParallel: o.int("maxParallel") ?? 1, questionsMode: o.string("questionsMode") ?? "",
                tasks: o.objects("tasks").map { FactoryTask(workItem: $0.int("workItem"), title: $0.string("title") ?? "", session: $0.string("session"), milestone: $0.string("milestone")) },
                questions: o.objects("questions").map { FactoryQuestion(id: $0.text("id") ?? "", text: $0.string("text") ?? "", options: $0.strings("options"), workItem: $0.int("workItem")) })
        if let l = o.obj("lanes") { for (k, _) in l { f.lanes[k] = l.int(k) ?? 0 } }
        f.mainText = o.string("mainText").flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
        f.scopes = (o["scopes"]?.array ?? []).compactMap { e -> String? in
            let id = e.stringValue ?? e.object?.text("id")
            return id.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 }
        }
        return f
    }

    /// The factories that matter in `scope`: those that work in it, in a scope of its project when it is the
    /// project-wide one, or in its project-wide scope. A factory that doesn't say where it works counts everywhere (an
    /// older Mac), and so does every factory when no scope is picked.
    public static func relevant(_ factories: [Factory], scope: String?, allScopes: [Scope]) -> [Factory] {
        guard let scope else { return factories }
        let picked = allScopes.first { $0.id == scope }
        let project = picked?.project
        let sameProject = allScopes.filter { project != nil && $0.project == project }
        let wideOfProject = Set(sameProject.filter(\.wide).map(\.id))
        let inProject = Set(sameProject.map(\.id))
        return factories.filter { f in
            f.scopes.isEmpty || f.scopes.contains(scope)
                || (picked?.wide == true && f.scopes.contains { inProject.contains($0) })
                || f.scopes.contains { wideOfProject.contains($0) }
        }
    }
}

/// One event of `calendar.upcoming`.
public struct CalendarEvent: Equatable, Sendable, Identifiable, Hashable {
    public var id: String
    public var title: String
    public var scope: String
    public var date: String
    public var start: String
    public var end: String
    public var attendees: [String]
    public var online: Bool
    public var status: String
    public var open: Bool

    public func whenText(today: Date = Date()) -> String {
        let time = [CalendarEvent.clock(start), CalendarEvent.clock(end)].filter { !$0.isEmpty }.joined(separator: "–")
        return [CalendarEvent.dayTitle(date, today: today), time, online ? "online" : "", statusTitle].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    public var statusTitle: String {
        switch status {
        case "live": return "live now"
        case "prepared": return "prepared"
        case "review": return "to review"
        case "filed": return "filed"
        case "cancelled": return "cancelled"
        default: return ""
        }
    }

    public var canStart: Bool { status == "scheduled" || status == "prepared" || status.isEmpty }

    /// "Today", "Tomorrow", "Yesterday", or the date as "Mon 24 Nov".
    public static func dayTitle(_ date: String, today: Date = Date()) -> String {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        guard let d = f.date(from: String(date.prefix(10))) else { return date }
        let cal = Calendar.current
        if cal.isDate(d, inSameDayAs: today) { return "Today" }
        if let t = cal.date(byAdding: .day, value: 1, to: today), cal.isDate(d, inSameDayAs: t) { return "Tomorrow" }
        if let y = cal.date(byAdding: .day, value: -1, to: today), cal.isDate(d, inSameDayAs: y) { return "Yesterday" }
        let out = DateFormatter()
        out.locale = Locale(identifier: "en_GB")
        out.dateFormat = "EEE d MMM"
        return out.string(from: d)
    }

    /// "2026-11-23T09:30:00+01:00" or "09:30" → "09:30".
    public static func clock(_ s: String) -> String {
        guard let r = s.range(of: "\\d{1,2}:\\d{2}", options: .regularExpression) else { return s }
        return String(s[r])
    }

    public static func parse(_ o: JSONObject) -> CalendarEvent {
        let attendees = o.strings("attendees").isEmpty ? o.objects("attendees").compactMap { $0.string("name") } : o.strings("attendees")
        return CalendarEvent(id: o.text("id") ?? "", title: o.string("title") ?? "Meeting", scope: o.string("scope") ?? "",
                             date: o.string("date") ?? "", start: o.text("start") ?? "", end: o.text("end") ?? "", attendees: attendees,
                             online: o.bool("online") == true || !(o.string("online") ?? "").isEmpty, status: o.string("status") ?? "",
                             open: o.bool("open") == true)
    }
}

/// A session list split the way the Mac's Sessions page shows it.
public struct SessionRow: Equatable, Sendable, Identifiable {
    public var session: SessionInfo
    public var indent: Int = 0
    public var id: String { session.id }
}

public struct SessionGroup: Equatable, Sendable, Identifiable {
    public var id: String
    public var title: String
    public var rows: [SessionRow]
    /// Sessions started outside MindWheel in this scope, under its own.
    public var outside: [OutsideSession] = []
    public var needsYou: Int { rows.filter { $0.session.needsYou }.count }

    /// "iOS · 3", or "iOS · 3 + 2 outside".
    public var heading: String { "\(title) · \(rows.count)" + (outside.isEmpty ? "" : " + \(outside.count) outside") }
}

public struct GroupedSessions: Equatable, Sendable {
    public var groups: [SessionGroup]
    public var archived: [SessionInfo]
    /// Plan sessions not touched for two weeks, folded as on the Mac.
    public var older: [SessionInfo] = []
    /// Build: the selected project's software factories, each with the sessions about it.
    public var factories: [FactoryGroup] = []
    /// Build: sessions started outside MindWheel that the user ignored, to show again.
    public var ignoredOutside: [OutsideSession] = []
    public var isEmpty: Bool { groups.isEmpty && archived.isEmpty && older.isEmpty && factories.isEmpty && ignoredOutside.isEmpty }
}

public enum SessionGroups {
    public static let planKinds: [(String, String)] = [
        ("assistant", "Assistant"), ("workItems", "Work items"), ("research", "Research"), ("ideas", "Ideas"),
        ("discussions", "Discussions"), ("followups", "Follow-ups"), ("meetings", "Meetings"), ("goals", "Goals"),
        ("entries", "On entries"), ("questions", "Questions"),
    ]

    /// A Plan session's kind; a Mac that doesn't send `kind` gets the assistant, or else a question.
    public static func kindOf(_ s: SessionInfo) -> String {
        if let k = s.kind, !k.trimmingCharacters(in: .whitespaces).isEmpty { return k }
        return s.role == "assistant" ? "assistant" : "questions"
    }

    /// Sessions whose archived state was just changed here, before the Mac's list says so.
    public static func withOverrides(_ sessions: [SessionInfo], _ overrides: [String: Bool]) -> [SessionInfo] {
        sessions.map { s in var c = s; if let a = overrides[s.id] { c.archived = a }; return c }
    }

    public static let olderAfter: TimeInterval = 14 * 24 * 3600

    /// Every Plan session, however it was started, by kind in the Mac's order, unknown kinds after. Those not touched
    /// for two weeks go in Older, unless they run or need the user; archived ones apart.
    public static func plan(_ all: [SessionInfo], now: TimeInterval = Date().timeIntervalSince1970) -> GroupedSessions {
        let plan = all.filter { $0.space != "build" }.sorted { $0.updated > $1.updated }
        func recent(_ s: SessionInfo) -> Bool { s.needsYou || s.busy || s.state == "working" || s.updated <= 0 || now - s.updated <= olderAfter }
        let live = plan.filter { !$0.archived && recent($0) }
        let known = Set(planKinds.map(\.0))
        var groups: [SessionGroup] = planKinds.compactMap { k, title in
            let list = live.filter { kindOf($0) == k }
            guard !list.isEmpty else { return nil }
            return SessionGroup(id: k, title: list.compactMap(\.kindTitle).first ?? title, rows: list.map { SessionRow(session: $0) })
        }
        var others: [String] = []
        for s in live where !known.contains(kindOf(s)) && !others.contains(kindOf(s)) { others.append(kindOf(s)) }
        groups += others.map { k in
            let list = live.filter { kindOf($0) == k }
            return SessionGroup(id: k, title: list.compactMap(\.kindTitle).first ?? humanize(k), rows: list.map { SessionRow(session: $0) })
        }
        return GroupedSessions(groups: groups, archived: plan.filter(\.archived), older: plan.filter { !$0.archived && !recent($0) })
    }

    /// "From Research" for a session started on `scope/research/…`; "From Goals" for `goals/…`.
    public static func originTitle(_ origin: String?) -> String? {
        let parts = (origin ?? "").split(separator: "/").map(String.init).filter { !$0.isEmpty }
        if parts.isEmpty { return nil }
        if parts[0] == "goals" { return "From Goals" }
        if parts.count >= 3 { return "From \(sectionTitle(parts[1]))" }
        return nil
    }

    /// Build sessions by scope, in the order of the Mac's projects, then scopes it doesn't list, then those without
    /// one. A helper goes under its lead when the Mac says which. Questions asked from Ask MindWheel go in their own
    /// section after the scopes' sessions. The overview session stays out, except at the top while it needs the user. A
    /// session started about one of `factories` goes under that factory instead of its scope. Sessions started outside
    /// MindWheel go after their scope's own (a scope of their own when it has none); ignored ones apart.
    public static func build(_ all: [SessionInfo], scopes: [(id: String, title: String)], factories: [Factory] = [],
                             outside: [OutsideSession] = []) -> GroupedSessions {
        let overview = all.filter { $0.space == "build" && $0.role == "overseer" && !$0.archived && $0.needsYou }
        let build = all.filter { $0.space == "build" && $0.role != "overseer" }.sorted { $0.updated > $1.updated }
        let live = build.filter { !$0.archived }
        let ids = Set(live.map(\.id))
        let leading = live.filter { $0.lead == nil || !ids.contains($0.lead!) }
        var members: [String: [SessionInfo]] = [:]
        for s in live { if let l = s.lead, ids.contains(l) { members[l, default: []].append(s) } }
        let factoryIds = Set(factories.map(\.id))
        let aboutFactory = leading.filter { $0.aboutFactoryId.map(factoryIds.contains) ?? false }
        let rest = leading.filter { !($0.aboutFactoryId.map(factoryIds.contains) ?? false) }
        let top = rest.filter { !$0.ask }
        let asks = rest.filter(\.ask)
        func withHelpers(_ list: [SessionInfo], _ indent: Int) -> [SessionRow] {
            list.flatMap { s in [SessionRow(session: s, indent: indent)] + (members[s.id] ?? []).map { SessionRow(session: $0, indent: indent + 1) } }
        }
        let factoryGroups = factories.map { f in FactoryGroup(factory: f, rows: withHelpers(aboutFactory.filter { $0.aboutFactoryId == f.id }, 1)) }
        let order = scopes.map(\.id)
        let titles = Dictionary(scopes.map { ($0.id, $0.title) }, uniquingKeysWith: { a, _ in a })
        func key(_ s: SessionInfo) -> String? { s.scope.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 } }
        let shownOutside = outside.filter { !$0.ignored }
        var bucketOrder: [String?] = order
        for s in top { if let k = key(s), !bucketOrder.contains(k) { bucketOrder.append(k) } }
        for o in shownOutside { if let k = o.scope, !bucketOrder.contains(k) { bucketOrder.append(k) } }
        bucketOrder.append(nil)
        var groups: [SessionGroup] = overview.isEmpty ? [] : [SessionGroup(id: "overview", title: "Overview", rows: overview.map { SessionRow(session: $0) })]
        groups += bucketOrder.compactMap { scope in
            let list = top.filter { key($0) == scope }
            let found = shownOutside.filter { $0.scope == scope }
            guard !list.isEmpty || !found.isEmpty else { return nil }
            return SessionGroup(id: scope ?? "-", title: scope.map { titles[$0] ?? $0 } ?? "No project", rows: withHelpers(list, 0), outside: found)
        }
        if !asks.isEmpty {
            let title = asks.compactMap { $0.kindTitle.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 } }.first ?? "Questions"
            groups.append(SessionGroup(id: questionsGroup, title: title, rows: withHelpers(asks, 0)))
        }
        return GroupedSessions(groups: groups, archived: build.filter(\.archived), factories: factoryGroups,
                               ignoredOutside: outside.filter(\.ignored))
    }

    /// Build's section for what was asked from Ask MindWheel; an id no scope has.
    public static let questionsGroup = ":questions"

    public static func stateTitle(_ state: String) -> String {
        switch state {
        case "working": return "Working"
        case "waiting": return "Needs you"
        case "blocked": return "Needs permission"
        case "idle": return "Idle"
        case "stopped": return "Not running"
        default: return state.prefix(1).uppercased() + state.dropFirst()
        }
    }
}

/// The reply a session waits on, with its choices, as `sessions.list` gives it, so a Needs you card can answer it.
public struct SessionQuestion: Equatable, Sendable, Hashable {
    public var text: String
    public var options: [String]

    public init(text: String, options: [String] = []) {
        self.text = text
        self.options = options
    }

    /// `ask` (the question in a line, when the reply asked to pick from a plain list) is shown in place of the reply.
    public static func parse(_ o: JSONObject?) -> SessionQuestion? {
        guard let o else { return nil }
        let ask = (o.string("ask") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let text = ask.isEmpty ? (o.string("text") ?? "").trimmingCharacters(in: .whitespacesAndNewlines) : ask
        let options = o.strings("options").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if text.isEmpty && options.isEmpty { return nil }
        return SessionQuestion(text: text, options: options)
    }
}
