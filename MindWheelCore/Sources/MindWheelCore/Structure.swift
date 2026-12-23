import Foundation

/// Plan or Build, as the switch at the top of the Mac's window.
public enum Mode: String, CaseIterable, Sendable, Hashable {
    case plan, build

    public var title: String { self == .plan ? "Plan" : "Build" }
    public static func of(_ id: String?) -> Mode { Mode(rawValue: id ?? "") ?? .plan }
}

/// Where the phone goes. The same screens as the Android app, by the same names.
public enum Route: Hashable, Sendable {
    case home
    case myWork
    case backlog
    /// A mode's sessions; with `filter` (`needsYou`, `working`), only those a dashboard tile counted.
    case sessions(space: String, filter: String? = nil)
    case voice
    case more
    case assistant
    case facts(section: String, proposed: Bool)
    case followups(filter: String)
    case meetings
    case macMeeting
    case liveMeeting
    case meetingDetail(id: String, title: String)
    case factories
    case factoryEditor(id: String?, duplicate: Bool)
    case test
    case connection
    case pairMac
    case projects
    case projectEditor(id: String?)
    case allActions(area: String?)
    case runAction(name: String, defaults: [String: String])
    case knowledge
    case newEntry(section: String)
    case pullRequests
    case pullRequest(id: Int, title: String)
    case discussions
    case people
    case tags
    case quiz
    case factGraph(id: String?)
    case goals
    case actionView(title: String, action: String, area: String, about: String)
    case workItem(id: Int)
    case entry(id: String)
    case sessionChat(id: String, title: String)
    case web(title: String, url: String, preview: Bool)
    /// Ask MindWheel / New session: a session is made from the first thing written or said. `ask`: a question, kept
    /// apart from the work sessions. With `factory`, a Build session about that software factory.
    case newSession(space: String, ask: Bool = true, factory: String? = nil, factoryName: String? = nil)
    /// Facts proposed in every scope, to approve or decline (`facts.pending`).
    case factsToApprove
    /// Every meeting's summary and notes, by kind and date (`meetings.notes`).
    case meetingNotes
    /// One meeting's summary and notes, to read and edit.
    case meetingNote(id: String, title: String, date: String? = nil, scope: String? = nil)
    /// Only the factories a Home tile counted: `running`, or those with `questions`.
    case factoriesOnly(filter: String)
    /// One factory's board: its lanes, what's in main, and what it does now.
    case factoryBoard(id: String, name: String)
    /// One work item on a factory's board.
    case factoryItem(factory: String, workItem: Int, title: String)
    /// Pairing a Mac found nearby or over Tailscale: only its code is left to type.
    case pairFound(name: String, hosts: [String], port: Int, fingerprint: String)
    /// The Mac's MindWheel instances: knowledge bases of their own, one open at a time.
    case instances
    /// What a reply in `session` links to, as slides; `reply` is the item's index in the transcript.
    case linkViewer(session: String, reply: Int, start: Int = 0)
    /// What building and testing `delivery` printed (`test.log`).
    case buildLog(delivery: String, title: String)
    /// What the session's AI can use: skills, plugins and tools (MCP servers).
    case skillsTools(tab: String = "skills")
    /// One of the user's own skills; `name` nil writes a new one.
    case skillEditor(name: String?, location: String = "user", scope: String? = nil)
    /// Whether each kind of entry is private or shared by default, in `scope` (the current one when nil).
    case sharingDefaults(scope: String? = nil)
    /// Other people's MindWheels: nearby, joined before, or by an `invite` link.
    case otherMindWheels(invite: String? = nil)
    /// Someone else's MindWheel, by its link id.
    case guestMindWheel(id: String)
    /// A factory someone else's MindWheel shares with the phone.
    case guestFactory(mindwheel: String, factory: String, name: String)
    /// On the phone's Mac: who may connect from other MindWheels, and join requests.
    case network
    /// On the phone's Mac: who else may see and use a factory.
    case factorySharing(id: String, name: String)
    /// On the phone's Mac: task requests from others, all of them or one factory's, to approve or decline.
    case approvals(factory: String? = nil, name: String? = nil)
    /// A Mermaid diagram on the whole screen, to zoom.
    case diagram(title: String, source: String)
    /// The Mac's voice providers and keys, and the phone's own voice options.
    case voiceSettings
    /// Updating MindWheel on the Mac from the phone.
    case updateMindWheel
    /// New tasks without a session, in `scope` (nil: the phone's project), queued in `factory` when given.
    case newTask(scope: String? = nil, factory: String? = nil)
    /// A session started outside MindWheel (a terminal, Claude desktop): what was said in it, and carrying it on here.
    case outsideSession(id: String, title: String)
    /// Customise…: each mode's tabs, its Home, and the tile strips of Factories and Work.
    case customise
    /// Build's Work tab: My work, Pull requests, Backlog and Testing.
    case work
}

/// One row of a mode's sidebar on the Mac. `count` is how many there are (shown quietly); `needsYou` how many wait
/// for the user (shown as a badge), 0 when none.
public struct NavSection: Equatable, Sendable, Identifiable, Hashable {
    public var id: String
    public var title: String
    public var icon: String
    public var count: Int?
    public var needsYou: Int
    /// The sidebar heading it sits under on the Mac (Planning, Work, Sessions); nil for the rows at the top.
    public var group: String?

    public init(id: String, title: String, icon: String = "", count: Int? = nil, needsYou: Int = 0, group: String? = nil) {
        self.id = id
        self.title = title
        self.icon = icon
        self.count = count
        self.needsYou = needsYou
        self.group = group
    }

    public static func parse(_ o: JSONObject) -> NavSection? {
        guard let id = o.string("id"), !id.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        let count = o.int("count")
        var needs = 0
        switch o["needsYou"] {
        case .number(let n)?: needs = Int(n)
        case .bool(true)?: needs = (count ?? 0) > 0 ? count! : 1
        default: needs = 0
        }
        return NavSection(id: id, title: o.string("title") ?? defaultTitle(id), icon: o.string("icon") ?? "", count: count, needsYou: needs, group: o.string("group"))
    }

    public static func defaultTitle(_ id: String) -> String {
        switch id {
        case "home": return "Home"
        case "today": return "Today"
        case "pullRequests": return "Pull requests"
        case "followups": return "Follow-ups"
        case "overview": return "Overview"
        case "myWork": return "My Work"
        case "factories": return "Factories"
        case "testing": return "Testing"
        default: return sectionTitle(id)
        }
    }

    /// Where a section goes on the phone; a section without its own screen opens its area's actions.
    public func route(mode: Mode, kbSections: Set<String> = []) -> Route {
        switch id {
        case "home": return .home
        case "overview", "myWork": return mode == .build ? .myWork : .facts(section: "overview", proposed: false)
        case "sessions": return .sessions(space: mode.rawValue, filter: nil)
        case "backlog": return .backlog
        case "meetings": return .meetings
        case "meetingNotes": return .meetingNotes
        case "discussions": return .discussions
        case "followups": return .followups(filter: "mine")
        case "pullRequests", "prs": return .pullRequests
        case "factories": return .factories
        case "test", "testing": return .test
        case "knowledge": return .knowledge
        case "tags": return .tags
        case "people": return .people
        case "voice": return .voice
        case "assistant": return .assistant
        case "goals": return .goals
        case "today": return .actionView(title: title, action: "today.plan", area: "Today", about: "Your plan for today.")
        case "reminders": return .actionView(title: title, action: "reminders.list", area: "Reminders and Goals", about: "Your open reminders.")
        case "strategies": return .actionView(title: title, action: "strategies.list", area: "Strategies", about: "The strategies Build sessions and factories can use.")
        case "project", "projects": return .projects
        default:
            if NavSection.kbSections.contains(id) || kbSections.contains(id) { return .facts(section: id, proposed: false) }
            return .allActions(area: title)
        }
    }

    static let kbSections: Set<String> = ["notes", "inbox", "decisions", "facts", "architecture", "ideas", "research", "references"]
}

public struct ModeStructure: Equatable, Sendable {
    public var mode: Mode
    public var title: String
    public var sections: [NavSection]
}

/// What `app.structure` says the Mac's sidebars hold, per mode, in the user's order.
public struct AppStructure: Equatable, Sendable {
    public var modes: [ModeStructure]

    public init(modes: [ModeStructure]) { self.modes = modes }

    public func sections(_ mode: Mode) -> [NavSection] { modes.first { $0.mode == mode }?.sections ?? [] }
    public func needsYou(_ mode: Mode) -> Int { sections(mode).reduce(0) { $0 + $1.needsYou } }

    /// The phone's own additions: Plan starts on Home (what needs you, quick actions); Build starts on its overview. A
    /// mode the Mac left out, or left empty, takes the built-in one.
    public func forPhone(kbSections: Set<String> = []) -> AppStructure {
        let fallback = AppStructure.default(kbSections: kbSections)
        return AppStructure(modes: Mode.allCases.map { m in
            let given = modes.first { $0.mode == m && !$0.sections.isEmpty } ?? fallback.modes.first { $0.mode == m }!
            var seen = Set<String>()
            let sections = given.sections.filter { seen.insert($0.id).inserted }
            switch m {
            case .plan:
                return ModeStructure(mode: m, title: given.title, sections: sections.contains { $0.id == "home" } ? sections : [NavSection(id: "home", title: "Home", icon: "house")] + sections)
            case .build:
                let merged = AppStructure.mergeBuildSessions(sections)
                return ModeStructure(mode: m, title: given.title, sections: merged.contains { ["overview", "myWork"].contains($0.id) } ? merged : [NavSection(id: "overview", title: "Overview", icon: "square.grid.2x2")] + merged)
            }
        })
    }

    static func isBuildSessions(_ s: NavSection) -> Bool { s.id == "sessions" || s.id.hasPrefix("scope:") || s.id == "archived" }

    /// The Mac lists Build sessions as one row per scope (`scope:<id>`) and Archived; the phone shows them on one
    /// Sessions screen, grouped the same way, so they become one Sessions section where the first of them was.
    public static func mergeBuildSessions(_ sections: [NavSection]) -> [NavSection] {
        let live = sections.filter(isBuildSessions).filter { $0.id != "archived" }
        let count = live.reduce(0) { $0 + ($1.count ?? 0) }
        let merged = NavSection(id: "sessions", title: "Sessions", icon: "bubble.left.and.text.bubble.right",
                                count: count > 0 ? count : nil, needsYou: live.reduce(0) { $0 + $1.needsYou })
        let rest = sections.filter { !isBuildSessions($0) }
        guard let at = sections.firstIndex(where: isBuildSessions) else { return rest + [merged] }
        return Array(rest.prefix(at)) + [merged] + Array(rest.dropFirst(at))
    }

    /// `app.structure`'s result, or nil when it holds no mode.
    public static func parse(_ o: JSONObject) -> AppStructure? {
        var seen = Set<Mode>()
        let modes: [ModeStructure] = o.objects("modes").compactMap { m in
            guard let mode = Mode(rawValue: m.string("id") ?? ""), seen.insert(mode).inserted else { return nil }
            return ModeStructure(mode: mode, title: m.string("title") ?? mode.title, sections: m.objects("sections").compactMap(NavSection.parse))
        }
        return modes.isEmpty ? nil : AppStructure(modes: modes)
    }

    public static let planDefault = ["today", "reminders", "goals", "sessions", "inbox", "decisions", "meetings", "discussions", "ideas",
                                     "research", "facts", "followups", "references", "backlog", "pullRequests", "architecture"]
    public static let buildDefault = ["overview", "factories", "testing", "sessions"]
    static let notKB: Set<String> = ["today", "reminders", "goals", "sessions", "pullRequests", "overview", "factories", "testing"]

    /// The Mac's sidebars as they were before `app.structure`, for a Mac that doesn't send it.
    public static func `default`(kbSections: Set<String> = []) -> AppStructure {
        let plan = planDefault.filter { notKB.contains($0) || kbSections.isEmpty || kbSections.contains($0) }
        return AppStructure(modes: [
            ModeStructure(mode: .plan, title: "Plan", sections: plan.map { NavSection(id: $0, title: NavSection.defaultTitle($0)) }),
            ModeStructure(mode: .build, title: "Build", sections: buildDefault.map {
                NavSection(id: $0, title: $0 == "factories" ? "Software Factories" : NavSection.defaultTitle($0))
            }),
        ])
    }
}

public func sectionTitle(_ s: String) -> String {
    if s == "followups" { return "Follow-ups" }
    return s.prefix(1).uppercased() + s.dropFirst()
}

/// The Mac's SF Symbol for a section, or the phone's own when the Mac sent none.
public func sectionSymbol(_ s: NavSection) -> String {
    if !s.icon.isEmpty { return s.icon }
    switch s.id {
    case "home": return "home"
    case "today": return "today"
    case "reminders": return "reminders"
    case "goals": return "goals"
    case "sessions": return "sessions"
    case "inbox": return "inbox"
    case "decisions": return "decision"
    case "meetings": return "meetings"
    case "discussions": return "sessions"
    case "ideas": return "idea"
    case "research": return "research"
    case "facts": return "facts"
    case "followups": return "follow-ups"
    case "references": return "bookmark"
    case "backlog": return "backlog"
    case "pullRequests": return "pull-request"
    case "architecture": return "architecture"
    case "overview", "myWork": return "my-work"
    case "factories": return "factory"
    case "testing", "test": return "test"
    case "project", "projects": return "projects"
    default: return "circle"
    }
}
