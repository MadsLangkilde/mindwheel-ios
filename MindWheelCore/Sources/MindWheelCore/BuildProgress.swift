import Foundation

/// `fix` on a delivery: the session asked to fix it (`title`), and how that goes.
public struct DeliveryFix: Equatable, Sendable, Hashable {
    public enum State: String, Sendable {
        /// The session is on it.
        case working
        /// It asks the user something first.
        case needsYou
        /// It stopped before it finished.
        case stopped
        /// The fixed version is building.
        case building
        case fixed
        /// The fixed version failed too.
        case failed
    }

    public var session: String
    public var title: String?
    public var state: State
    public var next: String?

    public init(session: String, title: String? = nil, state: State, next: String? = nil) {
        self.session = session
        self.title = title
        self.state = state
        self.next = next
    }

    /// No fixed version yet: the session works on it, waits for the user, or stopped.
    public var pending: Bool { state == .working || state == .needsYou || state == .stopped }

    /// The Test screen keeps looking while this goes on by itself.
    public var underway: Bool { state == .working || state == .building }

    public static func parse(_ o: JSONObject) -> DeliveryFix? {
        guard let session = o.text("session"), !session.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        let title = o.string("title").flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 }
        let next = o.text("next").flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 }
        return DeliveryFix(session: session, title: title, state: State(rawValue: o.string("state") ?? "") ?? .working, next: next)
    }
}

/// Why a build failed in plain words, and what to try in the order to offer it: a failed delivery's `diagnosis`.
public struct Diagnosis: Equatable, Sendable, Hashable {
    public enum Fix: String, Sendable, CaseIterable {
        case retry, repair, restart

        public var label: String {
            switch self {
            case .retry: return "Build again"
            case .repair: return "Fix testing"
            case .restart: return "Restart MindWheel"
            }
        }
    }

    public var title: String
    public var detail: String?
    public var fixes: [Fix]

    public init(title: String, detail: String? = nil, fixes: [Fix] = []) {
        self.title = title
        self.detail = detail
        self.fixes = fixes
    }

    /// Nil when the Mac sent none; fixes this phone doesn't know are left out.
    public static func parse(_ o: JSONObject?) -> Diagnosis? {
        guard let title = o.string("title")?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty else { return nil }
        let detail = o.string("detail")?.trimmingCharacters(in: .whitespacesAndNewlines)
        var fixes: [Fix] = []
        for f in o.strings("fixes").compactMap(Fix.init(rawValue:)) where !fixes.contains(f) { fixes.append(f) }
        return Diagnosis(title: title, detail: detail?.isEmpty == false ? detail : nil, fixes: fixes)
    }
}

/// Asking the Mac for a build failed before it made one (it was refused, or the Mac didn't answer) at `at`.
/// `latestThen` is the target's newest build the phone knew then, and whether it was building: the failure stands on
/// the target's card until a newer build turns up or the one that was building ends. A build the phone didn't know
/// yet that had started before the ask (the one the Mac was busy with) keeps it too, while it builds.
public struct BuildProblem: Equatable, Sendable {
    public var message: String
    public var latestThen: String?
    public var latestWasBuilding: Bool
    public var at: Double

    public init(message: String, latestThen: String? = nil, latestWasBuilding: Bool = false, at: Double = Date().timeIntervalSince1970) {
        self.message = message
        self.latestThen = latestThen
        self.latestWasBuilding = latestWasBuilding
        self.at = at
    }

    public func appliesTo(_ latest: Delivery?) -> Bool {
        guard let latest else { return latestThen == nil }
        if latest.id == latestThen { return !(latestWasBuilding && !latest.isBuilding) }
        return latest.isBuilding && (latest.created ?? .greatestFiniteMagnitude) <= at
    }

    public static func of(_ message: String, latest: Delivery?, at: Double = Date().timeIntervalSince1970) -> BuildProblem {
        BuildProblem(message: message, latestThen: latest?.id, latestWasBuilding: latest?.isBuilding == true, at: at)
    }
}

/// Targets the phone asked to build, checked against what the Mac's `test.status` says builds now.
public enum BuildsStarting {
    /// The Mac lists a build some seconds after it was asked for: until then the phone's own word stands.
    public static let grace: TimeInterval = 20

    /// The targets the phone still waits on although the Mac says nothing builds them.
    public static func stale(asked: [String: Date], building: Set<String>, macSaysStates: Bool, now: Date = Date()) -> Set<String> {
        guard macSaysStates else { return [] }
        return Set(asked.filter { !building.contains($0.key) && now.timeIntervalSince($0.value) >= grace }.keys)
    }
}

/// How a test build is named on Test, so builds of the same app can be told apart.
public enum BuildLabel {
    /// "Build 12 · today 14:32", or "Build 12 · 1 Dec 14:32" on another day (with the year when it isn't this one).
    /// Without a number only the time; nil when there is neither.
    public static func of(_ number: Int?, _ created: Double?, now: Date = Date(), timeZone: TimeZone = .current) -> String? {
        var parts: [String] = []
        if let number { parts.append("Build \(number)") }
        if let created {
            let at = Date(timeIntervalSince1970: created)
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = timeZone
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_GB")
            f.timeZone = timeZone
            if cal.isDate(at, inSameDayAs: now) { f.dateFormat = "'today' HH:mm" }
            else if cal.component(.year, from: at) == cal.component(.year, from: now) { f.dateFormat = "d MMM HH:mm" }
            else { f.dateFormat = "d MMM yyyy HH:mm" }
            parts.append(f.string(from: at))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// "Version 1.4.0 · code 52", or whichever of the two is known; nil with neither.
    public static func version(_ name: String?, _ code: String?) -> String? {
        let parts = [name.map { "Version \($0)" }, code.map { "code \($0)" }].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

/// One target of `test.status`: what a Build session can deliver to test, and what stops it when it can't.
public struct TestTarget: Equatable, Sendable, Identifiable {
    /// A build under way: its `step` ("Compiling", "Running the tests") and since when (`since`, seconds since 1970).
    public struct Working: Equatable, Sendable {
        public var step: String?
        public var since: Double?

        public static func parse(_ o: JSONObject?) -> Working? {
            guard let o else { return nil }
            return Working(step: o.string("step")?.trimmingCharacters(in: .whitespaces).nonEmpty, since: o.double("since"))
        }
    }

    public var id: String
    public var title: String
    public var ready: Bool
    /// Why this computer can't deliver it at all (an iPhone build on Windows).
    public var unavailable: String?
    /// The required set-up items that aren't done yet; optional ones (Tailscale for away from home) don't block.
    public var missing: [String] = []
    public var type: String?
    /// How it reaches the phone: url, testflight, preview…
    public var kind: String?
    /// What the Mac is doing for it now, while a build of it runs.
    public var working: Working?
    /// The scope whose set-up it is: the one asked about, or for one that shows others the part it belongs to; what
    /// `test.deliver` and `test.stop` take. Nil from a Mac before 2026-12-23.
    public var scope: String?

    public init(id: String, title: String, ready: Bool, unavailable: String? = nil, missing: [String] = [], type: String? = nil,
                kind: String? = nil, working: Working? = nil, scope: String? = nil) {
        self.id = id
        self.title = title
        self.ready = ready
        self.unavailable = unavailable
        self.missing = missing
        self.type = type
        self.kind = kind
        self.working = working
        self.scope = scope
    }

    /// An iPhone app (installed from a link or TestFlight) rather than a website or a preview.
    public var isApp: Bool { type == "ios" || kind == "testflight" || kind == "ipa" }

    public var buildLabel: String {
        if isApp { return "Build and send to this phone" }
        return kind == "url" ? "Start it and open it here" : "Build a preview"
    }

    public var canDeliver: Bool { ready && unavailable == nil }

    /// Why it can't be delivered now, in one line; nil when it can.
    public var whyNot: String? {
        if let unavailable { return unavailable }
        if ready { return nil }
        if !missing.isEmpty { return "Needs: " + missing.joined(separator: ", ") }
        return "Not set up yet"
    }

    /// Only what this phone can try itself: iPhone apps and websites (a Mac that doesn't say: everything).
    public static func forIPhone(_ type: String?) -> Bool { type == nil || type == "ios" || type == "web" }

    public static func list(_ status: JSONObject?) -> [TestTarget] {
        status.objects("targets").compactMap { t in
            guard let id = t.text("id")?.nonEmpty else { return nil }
            return TestTarget(
                id: id, title: t.string("title") ?? id, ready: t.bool("ready") == true, unavailable: t.string("unavailable")?.nonEmpty,
                missing: t.objects("checklist").filter { $0.string("status") != "ok" && $0.bool("required") != false }.compactMap { $0.string("title") },
                type: t.string("type"), kind: t.string("kind"), working: Working.parse(t.obj("working")), scope: t.text("scope")?.nonEmpty)
        }
    }

    /// The scopes whose builds `status` lists, so a build of theirs it doesn't list is gone: its `scopes[]`, nil for
    /// every scope's (`all`). A Mac from before 2026-12-23 lists only those of the `scope` asked about.
    public static func covers(_ status: JSONObject?, scope: String?) -> Set<String>? {
        if status.bool("all") == true { return nil }
        if case .array? = status?["scopes"] { return Set(status.strings("scopes")) }
        return scope.map { [$0] } ?? []
    }

    /// The targets the Mac builds now: those it says it works on, and those with a delivery still building.
    public static func building(_ status: JSONObject?) -> Set<String> {
        Set(status.objects("targets").filter { $0.obj("working") != nil }.compactMap { $0.text("id") }
            + status.objects("deliveries").filter { $0.string("state") == "building" }.compactMap { $0.string("target") })
    }

    /// Whether the Mac's deliveries say how they are: a Mac too old for that can't say a build ended.
    public static func saysStates(_ status: JSONObject?) -> Bool {
        let d = status.objects("deliveries")
        return d.isEmpty || d.contains { $0.string("state") != nil }
    }
}

/// Where one target's latest build is, for its card on Test: the steps from building on the Mac to installed on this
/// phone, each done, going on, failed or still to come, and the one thing to do next. A failed build says why
/// (`diagnosis`) and offers its `fixes`; `offerFix`: a session can be asked to fix it (`test.fix`); `note` is why
/// asking for another build failed while one is still under way.
public struct BuildProgress: Equatable, Sendable {
    public enum State: Sendable { case todo, active, done, failed }

    public struct Step: Equatable, Sendable {
        public var title: String
        public var state: State
        public var detail: String?

        public init(_ title: String, _ state: State, _ detail: String? = nil) {
            self.title = title
            self.state = state
            self.detail = detail
        }
    }

    public enum Next: Sendable {
        /// Build it (again).
        case build
        /// Nothing to tap: the Mac builds.
        case wait
        /// Install it from its link, or open TestFlight.
        case install
        /// A link or preview to open.
        case open
        /// The session fixing it waits for the user, or stopped: go to it.
        case openSession
    }

    public enum Headline: String, Sendable {
        case none = "Not built yet"
        case building = "Building"
        case buildFailed = "Build failed"
        case ready = "Ready to install"
        case installed = "Installed"
        case notInstalled = "Not installed"
        case open = "Ready to open"
        case fixing = "Being fixed"
        case fixWaits = "The fix needs you"
    }

    public var steps: [Step]
    public var next: Next
    public var headline: Headline
    public var fixes: [Diagnosis.Fix] = []
    public var diagnosis: Diagnosis?
    public var note: String?
    public var offerFix = false

    public var isBuilding: Bool { headline == .building }

    static let install = "Install it"
    static let installTestFlight = "Install it from TestFlight"

    /// `latest`: the build the card shows (see `onCard`); `app`: the target is an iPhone app; `asking`: the phone just
    /// asked for a build the Mac doesn't list yet; `askFailed`: why asking for one failed; `working`: what the Mac
    /// says it is doing for the target now.
    public static func of(kind: String?, app: Bool, mac: String, latest: Delivery?, asking: Bool, askFailed: String?,
                          working: TestTarget.Working? = nil, now: Date = Date()) -> BuildProgress {
        let isApp = latest?.isAppBuild ?? app
        let testFlight = latest.map { d in if case .testFlight = d.action { return true } else { return false } } ?? (kind == "testflight")
        let installStep = testFlight ? installTestFlight : install
        let buildTitle = !isApp && (latest?.kind ?? kind) == "url" ? "Start it on \(mac)" : "Build on \(mac)"
        if asking || working != nil || latest?.isBuilding == true {
            let building = latest?.isBuilding == true ? latest : nil
            let title = building?.fixes != nil ? "Build the fixed version on \(mac)" : buildTitle
            let since = working?.since ?? building?.created
            let parts = [working?.step ?? building?.step, since.map { "for " + elapsed(now.timeIntervalSince1970 - $0) }].compactMap { $0 }
            let detail = parts.isEmpty ? "This can take a few minutes." : parts.joined(separator: " · ")
            let steps = [Step(title, .active, detail)] + (isApp ? [Step(installStep, .todo)] : [])
            return BuildProgress(steps: steps, next: .wait, headline: .building, note: askFailed)
        }
        if let askFailed {
            return BuildProgress(steps: [Step(buildTitle, .failed, askFailed)], next: .build, headline: .buildFailed, fixes: [.retry])
        }
        guard let latest else { return BuildProgress(steps: [], next: .build, headline: .none) }
        if let fix = latest.fix, fix.pending || fix.state == .building {
            return fixing(latest, fix, buildTitle: buildTitle, installStep: installStep, mac: mac, app: isApp)
        }
        if latest.hasFailed {
            let d = latest.diagnosis
            return BuildProgress(steps: [Step(buildTitle, .failed, d?.title ?? latest.message ?? "The build failed.")], next: .build,
                                 headline: .buildFailed, fixes: (d?.fixes.isEmpty == false ? d!.fixes : [.retry]), diagnosis: d, offerFix: true)
        }
        let built = Step(buildTitle, .done)
        if !isApp { return BuildProgress(steps: [built], next: .open, headline: .open) }
        if latest.state == "installed" {
            return BuildProgress(steps: [built, Step(installStep, .done)], next: .build, headline: .installed)
        }
        if latest.state == "sent", let m = latest.message {
            return BuildProgress(steps: [built, Step(installStep, .failed, m)], next: .install, headline: .notInstalled, offerFix: true)
        }
        let hint = testFlight ? "TestFlight shows the build once Apple has processed it, usually within 15–30 minutes." : "iOS asks to install it. Away from home, keep Tailscale on."
        return BuildProgress(steps: [built, Step(installStep, .todo, hint)], next: .install, headline: .ready)
    }

    /// A session works on what went wrong with `latest`; then the Mac builds the fixed version and sends it.
    private static func fixing(_ latest: Delivery, _ fix: DeliveryFix, buildTitle: String, installStep: String, mac: String, app: Bool) -> BuildProgress {
        let broken = latest.hasFailed
            ? [Step(buildTitle, .failed, latest.diagnosis?.title ?? latest.message ?? "The build failed.")]
            : [Step(buildTitle, .done), Step(installStep, .failed, latest.message ?? "It didn't install.")]
        let who = fix.title.map { "“\($0)”" } ?? "A session"
        let fixStep: Step
        let next: Next
        let headline: Headline
        switch fix.state {
        case .needsYou:
            (fixStep, next, headline) = (Step("Fix it on \(mac)", .failed, "\(who) asks you something first. Answer it; the build follows."), .openSession, .fixWaits)
        case .stopped:
            (fixStep, next, headline) = (Step("Fix it on \(mac)", .failed, "\(who) stopped before it finished. Tell it to go on, and the build follows."), .openSession, .fixWaits)
        case .building:
            (fixStep, next, headline) = (Step("Fix it on \(mac)", .done, "\(who) fixed it."), .wait, .fixing)
        default:
            (fixStep, next, headline) = (Step("Fix it on \(mac)", .active, "\(who) is working on it."), .wait, .fixing)
        }
        let rebuild = Step("Build the fixed version", fix.state == .building ? .active : .todo)
        return BuildProgress(steps: broken + [fixStep, rebuild] + (app ? [Step(installStep, .todo)] : []), next: next, headline: headline)
    }

    /// The build a target's card shows: its `latest` one, unless asking for a newer one failed (`problem`) and nothing
    /// builds now. Then the card shows that failure, and the older build goes with the earlier ones.
    public static func onCard(_ latest: Delivery?, problem: BuildProblem?, working: TestTarget.Working?) -> Delivery? {
        if let problem, problem.appliesTo(latest), working == nil, latest?.isBuilding != true { return nil }
        return latest
    }

    /// "45 s", "3 min", "1 h 5 min": how long a build has run.
    public static func elapsed(_ seconds: Double) -> String {
        let s = max(0, Int(seconds))
        if s < 60 { return "\(s) s" }
        if s < 3600 { return "\(s / 60) min" }
        let m = s % 3600 / 60
        return "\(s / 3600) h" + (m > 0 ? " \(m) min" : "")
    }

    /// The newest build of `target`, by when the Mac started it, else the order the list has.
    public static func latest(_ target: String, _ deliveries: [Delivery]) -> Delivery? {
        deliveries.enumerated().filter { $0.element.target == target }
            .min { a, b in
                let ca = a.element.created ?? -.greatestFiniteMagnitude, cb = b.element.created ?? -.greatestFiniteMagnitude
                return ca != cb ? ca > cb : a.offset < b.offset
            }?.element
    }

    /// What an earlier build's row says became of it.
    public static func earlierStatus(_ d: Delivery) -> (words: String, failed: Bool, running: Bool, done: Bool) {
        if d.state == "installed" { return ("Installed", false, false, true) }
        if d.isAppBuild && d.state == "sent" && d.message != nil { return ("Not installed", true, false, false) }
        if d.isBuilding { return ("Building", false, true, false) }
        if d.hasFailed { return ("Build failed", true, false, false) }
        if d.isAppBuild { return ("Built", false, false, false) }
        return ("Ready to open", false, false, false)
    }

    /// The chip on an earlier build a session was asked to fix.
    public static func fixWords(_ f: DeliveryFix) -> String {
        switch f.state {
        case .fixed: return "Fixed in a later build"
        case .failed: return "The fix didn't build"
        default: return "Being fixed"
        }
    }
}

/// A Build session working in its own copy of one of the scope's repositories, as `test.sources` lists it.
public struct BuildSource: Equatable, Sendable, Hashable, Identifiable {
    public var id: String
    public var title: String
    public var branch: String?

    public init(id: String, title: String, branch: String? = nil) {
        self.id = id
        self.title = title
        self.branch = branch
    }

    /// “title” (last part of the branch), both shortened so a menu stays narrow.
    public var label: String {
        "“\(BuildSource.shorten(title, 40))”" + (branch.map { " (\(BuildSource.shorten(BuildSource.lastPart($0), 24)))" } ?? "")
    }

    /// The whole title and branch, for when `label` had to shorten them.
    public var fullLabel: String { "“\(title)”" + (branch.map { ", on \($0)" } ?? "") }

    public var isShortened: Bool {
        BuildSource.shorten(title, 40) != title || (branch.map { BuildSource.shorten(BuildSource.lastPart($0), 24) != $0 } ?? false)
    }

    public static func parse(_ o: JSONObject) -> BuildSource? {
        guard let id = o.text("id")?.nonEmpty else { return nil }
        return BuildSource(id: id, title: o.string("title")?.nonEmpty ?? id, branch: o.string("branch")?.nonEmpty)
    }

    public static func shorten(_ s: String, _ limit: Int) -> String {
        s.count > limit ? String(s.prefix(limit - 1)).trimmingCharacters(in: .whitespaces) + "…" : s
    }

    /// `feature/team/1234-login-flow` → `1234-login-flow`.
    public static func lastPart(_ branch: String) -> String {
        var b = branch
        while b.hasSuffix("/") { b.removeLast() }
        let last = b.split(separator: "/").last.map(String.init) ?? ""
        return last.isEmpty ? branch : last
    }
}

/// What `test.sources` answers: the branch the Mac's own copy is on, and the sessions whose version can be built
/// instead. `supported` is false for a Mac older than it. `localTitle` is how the Mac names what it builds without a
/// session ("The latest main": it fetches the newest commit of the default branch first, `localLatest`).
public struct TestSources: Equatable, Sendable {
    public static let local = "The project's own copy"
    public static let missing = TestSources(localBranch: nil, sessions: [], supported: false)

    public var localBranch: String?
    public var sessions: [BuildSource]
    public var supported = true
    public var localTitle: String?
    public var localLatest = false

    public init(localBranch: String?, sessions: [BuildSource], supported: Bool = true, localTitle: String? = nil, localLatest: Bool = false) {
        self.localBranch = localBranch
        self.sessions = sessions
        self.supported = supported
        self.localTitle = localTitle
        self.localLatest = localLatest
    }

    public var localLabel: String {
        localTitle.map { BuildSource.shorten($0, 40) } ?? (TestSources.local + (localBranch.map { " (\(BuildSource.shorten($0, 30)))" } ?? ""))
    }

    public var localFullLabel: String { localTitle ?? (TestSources.local + (localBranch.map { ", on \($0)" } ?? "")) }

    public var isLocalShortened: Bool {
        if let localTitle { return BuildSource.shorten(localTitle, 40) != localTitle }
        return localBranch.map { BuildSource.shorten($0, 30) != $0 } ?? false
    }

    public func find(_ id: String?) -> BuildSource? { sessions.first { $0.id == id } }

    public static func parse(_ o: JSONObject) -> TestSources {
        let local = o.obj("local")
        return TestSources(localBranch: local.string("branch")?.nonEmpty, sessions: o.objects("sessions").compactMap(BuildSource.parse),
                           localTitle: local.string("title")?.trimmingCharacters(in: .whitespaces).nonEmpty,
                           localLatest: local.bool("latest") == true)
    }

    /// The session whose version Build builds: the `picked` one while `sources` still lists it, or while they are
    /// still loading (nil); none (the Mac's own copy) once it's gone or from a Mac without sessions' versions.
    public static func sessionToBuild(_ picked: BuildSource?, _ sources: TestSources?) -> String? {
        guard let picked else { return nil }
        guard let sources else { return picked.id }
        guard sources.supported else { return nil }
        return sources.find(picked.id)?.id
    }
}

/// The Test screen's "Build from" for each scope while the app runs: a session's version, or none for the Mac's own.
public struct BuildFromPicks: Equatable, Sendable {
    public private(set) var picks: [String: BuildSource] = [:]

    public init() {}

    public func of(_ scope: String?) -> BuildSource? { picks[scope ?? ""] }

    public mutating func pick(_ scope: String?, _ source: BuildSource?) { picks[scope ?? ""] = source }

    /// After `test.sources`: a pick that is no longer listed goes back to the Mac's version; a listed one takes its new title.
    public mutating func reconcile(_ scope: String?, _ sources: TestSources) {
        guard let picked = of(scope) else { return }
        pick(scope, sources.supported ? sources.find(picked.id) : nil)
    }

    public mutating func clear() { picks = [:] }
}

/// `test.log`: what the build and tests printed (the end of it), and the first error line in it. `live` while it
/// still builds: ask again every few seconds to follow it.
public struct BuildLog: Equatable, Sendable {
    public var log: String
    public var firstError: String?
    public var live: Bool

    public static func parse(_ o: JSONObject) -> BuildLog {
        BuildLog(log: o.string("log") ?? "", firstError: o.string("firstError")?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty,
                 live: o.bool("live") == true)
    }
}

/// `test.fix`'s answer: the session asked to fix a build (`continued`: the build's own session goes on), and what to say.
public struct FixAsked: Equatable, Sendable {
    public static let updateMac = "MindWheel on the Mac can't fix builds yet. Update it there."

    public var session: String
    public var title: String
    public var continued: Bool
    public var speech: String

    public static func parse(_ o: JSONObject) -> FixAsked? {
        guard let session = o.text("session")?.nonEmpty else { return nil }
        let title = o.string("title")?.nonEmpty ?? "the session"
        return FixAsked(session: session, title: title, continued: o.bool("continued") == true,
                        speech: o.string("speech")?.nonEmpty ?? "Asked “\(title)” to fix it. When it's done, the new version comes here.")
    }
}

/// The builds the phone knows, kept in step with `test.status`, `test.delivery` and `test.removed`.
public struct DeliveryList: Equatable, Sendable {
    public private(set) var items: [Delivery] = []

    public init(_ items: [Delivery] = []) { self.items = items }

    /// What `test.status` lists for the scopes it `covers` (`TestTarget.covers`; nil: every scope): the Mac's list
    /// stands, so a build of theirs removed or replaced there goes here too. Other scopes' builds stay.
    public mutating func replaceShown(covers: Set<String>?, _ listed: [Delivery]) {
        let ids = Set(listed.map(\.id))
        items = listed + items.filter { d in
            guard let covers, !ids.contains(d.id), !d.scope.isEmpty else { return false }
            return !covers.contains(d.scope)
        }
    }

    public mutating func removed(_ id: String) { items.removeAll { $0.id == id } }

    /// A `test.delivery` event: a build is ready. It says less than `test.status`, so what the list knew stays.
    public mutating func arrived(_ d: Delivery, now: Date = Date()) {
        let was = items.first { $0.id == d.id }
        items = [d.merged(into: was, now: now)] + items.filter { $0.id != d.id }
    }

    public mutating func insert(_ d: Delivery, at index: Int) {
        guard !items.contains(where: { $0.id == d.id }) else { return }
        items.insert(d, at: min(max(index, 0), items.count))
    }

    /// The builds of the scopes `visible` shows (`Scopes.visible`; nil: all), and those that don't say.
    public func of(visible: Set<String>?) -> [Delivery] { items.filter { Scopes.shows(visible, $0.scope, unscoped: true) } }
}

fileprivate extension String {
    var nonEmpty: String? { trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : self }
}

public extension ActionOutcome {
    /// A Mac older than the action `name` answers that it can't do it.
    func isMissingAction(_ name: String) -> Bool {
        status == .failed && speech.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "’", with: "'").hasPrefix("I can't do \(name)")
    }
}

public extension RemoteError {
    /// A Mac older than the method answers that it doesn't know it, or can't do it.
    var isMissingOnMac: Bool { code == ErrorCode.unknownMethod || code == ErrorCode.unavailable }
}
