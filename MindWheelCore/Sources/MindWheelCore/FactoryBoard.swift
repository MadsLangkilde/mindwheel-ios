import Foundation

/// A factory's board as the Mac shows it (`factory.board`): its lanes, what's in main, and what it does now.
public struct FactoryBoard: Equatable, Sendable {
    public struct MainState: Equatable, Sendable {
        public var branch: String
        public var inMain: [Int]
        public var waiting: [Int]
        public var branchOnly: [Int]
        public var text: String
    }

    public struct Lane: Equatable, Sendable, Identifiable {
        public var id: String
        public var title: String
        public var caption: String
        public var count: Int
        public var cards: [Card]
        public var empty: String
        public var more: Int

        public var needsYou: Bool { id == FactoryBoard.needsYouLane }
    }

    public struct Card: Equatable, Sendable, Identifiable {
        public var workItem: Int
        public var title: String
        public var scope: String
        /// `task`: the factory works or worked on it; `next`: it would take it.
        public var kind: String
        public var lane: String
        public var bug: Bool
        public var url: String?
        public var strategy: String?
        public var now: String?
        public var outcome: String?
        public var busy: Bool
        public var active: Bool
        public var session: String?
        public var sessionTitle: String?
        public var helpers: Int
        public var questions: Int
        public var unassigned: Bool
        public var continues: Bool
        /// The user queued it: it comes first in Up next.
        public var queued: Bool = false
        /// In Up next with a place free: the factory takes it within seconds.
        public var starting: Bool = false
        public var started: Double?
        public var waits: Waits?
        public var landing: Landing?
        /// It waits in In review or Needs you with its session idle: the user may move it to Done by hand.
        public var canFinish = false
        /// What a task in Working waits for while its session isn't running, when the Mac says.
        public var waitsFor: String?

        public var id: Int { workItem }
        public var isTask: Bool { kind == "task" }

        /// In the Working lane: running now (a pulsing green dot), or waiting for something (and what).
        public var activity: Activity? {
            guard lane == "working" else { return busy ? .working : nil }
            if busy { return .working }
            return .waiting(waitsFor ?? now.map { "Waiting · \($0)" } ?? "Waiting for its session to go on")
        }

        public enum Activity: Equatable, Sendable {
            case working
            case waiting(String)
        }

        /// "Move to Done" shows only where the factory asks about it (a factory question on the card): merged items move
        /// to Done by themselves.
        public var offersFinish: Bool { canFinish && waits?.kind == "question" }

        /// The line under the title: why it needs the user, else what it does now.
        public var line: String? { waits?.line ?? now }
    }

    /// Why a card needs the user: a factory question, a question its session ended with, something it was refused,
    /// or its open pull request to review (`review`, with `pr`). `previews`: what its question shows to look at.
    public struct Waits: Equatable, Sendable {
        public var kind: String
        public var text: String
        public var options: [String]
        public var question: String?
        public var pr: ReviewPR?
        public var previews: ChatPreviews?
        /// Its session asks whether to move the work item on the board: shown as the work item card, never a field.
        public var trackerAsk: TrackerAsk?

        public init(kind: String, text: String, options: [String] = [], question: String? = nil, pr: ReviewPR? = nil,
                    previews: ChatPreviews? = nil, trackerAsk: TrackerAsk? = nil) {
            self.kind = kind
            self.text = text
            self.options = options
            self.question = question
            self.pr = pr
            self.previews = previews
            self.trackerAsk = trackerAsk
        }

        public var isReview: Bool { kind == FactoryReview.kind }

        public var title: String {
            switch kind {
            case "question": return "The factory asks you"
            case "blocked": return "It needs your OK"
            case FactoryReview.kind: return "It waits for your review"
            default: return "Its session asks you"
            }
        }

        public var line: String {
            switch kind {
            case "blocked": return title
            case FactoryReview.kind: return text.isEmpty ? title : text
            default: return trackerAsk?.line ?? "Asks: \(text)"
            }
        }

        /// What this wait is, so a wait hidden with "Not now" shows again once it changes.
        public var signature: String {
            [kind, question ?? "", pr.map { String($0.number) } ?? "", text].joined(separator: "|")
        }

        /// The Mac's previews of what the question shows, to offer beside it; never on a review or a refusal.
        public var shownPreviews: ChatPreviews? {
            kind == "blocked" || isReview ? nil : previews
        }
    }

    /// The pull request a review wait is about.
    public struct ReviewPR: Equatable, Sendable {
        public var number: Int
        public var url: String?
        public var title: String

        public init(number: Int, url: String?, title: String) {
            self.number = number
            self.url = url
            self.title = title
        }
    }

    public static let needsYouLane = "needsYou"
    public static let laneOrder = ["upNext", "working", needsYouLane, "review", "done"]

    public var id: String
    public var name: String
    public var status: String
    public var summary: String
    public var delivers: String
    public var main: MainState
    public var lanes: [Lane]
    public var checkedAt: Double?

    public func lane(_ id: String) -> Lane? { lanes.first { $0.id == id } }
    public func card(_ workItem: Int) -> Card? { lanes.lazy.flatMap(\.cards).first { $0.workItem == workItem } }
    public var needsYou: Int { lane(FactoryBoard.needsYouLane)?.count ?? 0 }

    public static func parse(_ o: JSONObject) -> FactoryBoard {
        let f = o.obj("factory")
        let main = o.obj("main")
        func ints(_ key: String) -> [Int] { (main?[key]?.array ?? []).compactMap { $0.text.flatMap { Int($0) } } }
        func rank(_ id: String) -> Int { laneOrder.firstIndex(of: id) ?? laneOrder.count }
        let lanes = o.objects("lanes").map(lane).enumerated()
            .sorted { (rank($0.element.id), $0.offset) < (rank($1.element.id), $1.offset) }
            .map(\.element)
        return FactoryBoard(
            id: f.text("id") ?? "", name: f.string("name") ?? "Factory", status: f.string("status") ?? "never",
            summary: o.string("summary") ?? "", delivers: o.obj("rules").string("delivers") ?? "",
            main: MainState(branch: main.string("branch") ?? "main", inMain: ints("inMain"), waiting: ints("waiting"),
                            branchOnly: ints("branchOnly"), text: main.string("text") ?? ""),
            lanes: lanes, checkedAt: o.double("checked"))
    }

    private static func lane(_ o: JSONObject) -> Lane {
        Lane(id: o.string("id") ?? "", title: o.string("title") ?? "", caption: o.string("caption") ?? "",
             count: o.int("count") ?? o.objects("cards").count, cards: o.objects("cards").compactMap(card),
             empty: o.string("empty") ?? "Nothing.", more: o.int("more") ?? 0)
    }

    private static func blankToNil(_ s: String?) -> String? {
        guard let s, !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return s
    }

    static func waits(_ w: JSONObject) -> Waits {
        let pr = w.obj("pr").flatMap { p in
            p.int("number").map { ReviewPR(number: $0, url: blankToNil(p.string("url")), title: p.string("title") ?? "") }
        }
        return Waits(kind: w.string("kind") ?? "session", text: w.string("text") ?? "", options: w.strings("options"),
                     question: w.text("question"), pr: pr, previews: ChatPreviews.parse(w.obj("previews")),
                     trackerAsk: TrackerAsk.parse(w.obj("trackerAsk")))
    }

    private static func card(_ o: JSONObject) -> Card? {
        guard let id = o.int("workItem") else { return nil }
        return Card(
            workItem: id, title: o.string("title") ?? "", scope: o.string("scope") ?? "", kind: o.string("kind") ?? "task",
            lane: o.string("lane") ?? "", bug: o.bool("bug") == true, url: blankToNil(o.string("url")),
            strategy: blankToNil(o.string("strategy")), now: blankToNil(o.string("now")), outcome: o.string("outcome"),
            busy: o.bool("busy") == true, active: o.bool("active") ?? true, session: o.text("session"),
            sessionTitle: o.string("sessionTitle"), helpers: o.int("helpers") ?? 0, questions: o.int("questions") ?? 0,
            unassigned: o.bool("unassigned") == true, continues: o.bool("continues") == true, queued: o.bool("queued") == true,
            starting: o.bool("starting") == true, started: o.double("started"),
            waits: o.obj("waits").map(waits),
            landing: Landing.known(o.obj("landing")),
            canFinish: o.bool("canFinish") == true,
            waitsFor: blankToNil(o.string("waitsFor")))
    }
}

/// Moving a card that is stuck in In review or Needs you to Done by hand (`factory.item.done`): it shows in Done at
/// once, until the board says where it really is.
public enum FactoryFinish {
    public static let action = "factory.item.done"
    public static let doneLane = "done"

    public static func params(factory: String, workItem: Int) -> JSONObject {
        jsonOf(("factory", factory), ("work_item", workItem))
    }

    /// The board with the cards being finished moved to the top of Done (and no longer waiting).
    public static func applying(_ finishing: Set<Int>, to board: FactoryBoard) -> FactoryBoard {
        guard !finishing.isEmpty else { return board }
        var b = board
        var moved: [FactoryBoard.Card] = []
        for i in b.lanes.indices where b.lanes[i].id != doneLane {
            let gone = b.lanes[i].cards.filter { finishing.contains($0.workItem) }
            guard !gone.isEmpty else { continue }
            b.lanes[i].cards.removeAll { finishing.contains($0.workItem) }
            b.lanes[i].count = max(0, b.lanes[i].count - gone.count)
            moved += gone.map { c in
                var c = c
                c.lane = doneLane
                c.waits = nil
                c.canFinish = false
                c.busy = false
                return c
            }
        }
        guard !moved.isEmpty, let d = b.lanes.firstIndex(where: { $0.id == doneLane }) else { return b }
        b.lanes[d].cards.insert(contentsOf: moved, at: 0)
        b.lanes[d].count += moved.count
        return b
    }

    /// Cards no longer being finished: the board shows them in Done, or they left it.
    public static func unsettled(_ finishing: Set<Int>, board: FactoryBoard) -> Set<Int> {
        finishing.filter { w in board.card(w).map { $0.lane != doneLane } ?? false }
    }
}

/// Start, pause, resume and stop, as a factory's status allows.
public enum FactoryControls {
    public static let actions: Set<String> = ["factory.start", "factory.pause", "factory.resume", "factory.stop"]

    /// What shows in place of the buttons while the Mac hasn't answered `action` yet.
    public static func pendingText(_ action: String) -> String {
        switch action {
        case "factory.start": return "Starting…"
        case "factory.pause": return "Pausing…"
        case "factory.resume": return "Resuming…"
        case "factory.stop": return "Stopping…"
        default: return "Working…"
        }
    }

    /// The buttons for `status`, each `(title, action, prominent)`.
    public static func buttons(_ status: String) -> [(title: String, action: String, prominent: Bool)] {
        switch status {
        case "running": return [("Pause", "factory.pause", false), ("Stop", "factory.stop", false)]
        case "paused": return [("Resume", "factory.resume", true), ("Stop", "factory.stop", false)]
        case "windingDown": return [("Keep Running", "factory.start", true), ("Stop Now", "factory.stop", false)]
        default: return [("Start", "factory.start", true)]
        }
    }

    /// The counts on a factory's row: "1 needs you" first (as a needs-you chip), then working, in review and done.
    public static func counts(_ f: Factory) -> (needsYou: String?, others: [String]) {
        let needs = max(f.lanes["needsYou"] ?? 0, f.questions.count)
        let labels = [("working", "working"), ("review", "in review"), ("done", "done")]
        var others = labels.compactMap { k, label in (f.lanes[k] ?? 0) > 0 ? "\(f.lanes[k]!) \(label)" : nil }
        if others.isEmpty && (f.lanes["needsYou"] ?? 0) == 0 && !f.tasks.isEmpty { others = ["\(f.tasks.count) working"] }
        return (needs > 0 ? (needs == 1 ? "1 needs you" : "\(needs) need you") : nil, others)
    }

    /// Only what a Home tile counted: `running`, or those with `questions`.
    public static func filtered(_ factories: [Factory], _ filter: String?) -> [Factory] {
        switch filter {
        case "running": return factories.filter { $0.status == "running" }
        case "questions": return factories.filter { !$0.questions.isEmpty }
        default: return factories
        }
    }

    /// What its session is told when the user says "Tell it to merge".
    public static func mergeMessage(pr: Int?, main: String) -> String {
        "I approve pull request #\(pr.map(String.init) ?? "?"): merge it into \(main) now with the repo's merge policy, if nothing blocks it. Then tell me in one line how it went."
    }
}
