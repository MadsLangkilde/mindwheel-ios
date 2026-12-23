import Foundation

/// Why the phone can't talk to the Mac, in words the user can act on. `notAnswering`: MindWheel took the connection but
/// didn't answer it, as when it hangs.
public struct ConnectionProblem: Equatable, Sendable {
    public enum Kind: Equatable, Sendable { case noNetwork, refused, timeout, notFound, certificate, dropped, notAnswering, other }

    public var kind: Kind
    public var detail: String?

    public init(_ kind: Kind, _ detail: String? = nil) {
        self.kind = kind
        self.detail = detail
    }

    public func message(_ mac: String) -> String {
        switch kind {
        case .noNetwork: return "This phone is offline."
        case .refused: return "\(mac) answered, but MindWheel isn't listening there."
        case .notAnswering: return "MindWheel on \(mac) doesn't answer."
        case .timeout: return "\(mac) didn't answer."
        case .notFound: return "Can't find \(mac) on this network."
        case .certificate: return "This isn't the Mac you paired with: its certificate changed."
        case .dropped: return "The connection to \(mac) dropped."
        case .other:
            if let d = detail, !d.trimmingCharacters(in: .whitespaces).isEmpty { return "Couldn't connect to \(mac): \(d)" }
            return "Couldn't connect to \(mac)."
        }
    }

    public func tips(_ mac: String) -> [String] {
        let network = "Put the phone on the same Wi-Fi as \(mac), or turn on Tailscale on both."
        let running = "Check that MindWheel is open on \(mac)."
        let remote = "On \(mac), turn on MindWheel → Settings → Remote."
        switch kind {
        case .noNetwork: return ["Turn on Wi-Fi or mobile data.", "Away from home, connect to Tailscale on the phone and on \(mac)."]
        case .refused: return [running, remote]
        case .certificate: return ["If MindWheel was reinstalled on \(mac), remove it here (More → Connection) and pair again."]
        case .notAnswering: return ["MindWheel may be stuck on \(mac): restart it, from here or by quitting it on \(mac) and opening it again."]
        default: return [network, running, remote]
        }
    }

    /// No point retrying fast: the user has to change something first.
    public var needsUser: Bool { kind == .certificate }

    public static func from(_ error: Error?) -> ConnectionProblem {
        guard let error else { return ConnectionProblem(.timeout) }
        if error is PinMismatch { return ConnectionProblem(.certificate) }
        if let p = error as? ConnectionProblemError { return p.problem }
        if let r = error as? RemoteError {
            return r.code == ErrorCode.timeout ? ConnectionProblem(.notAnswering) : ConnectionProblem(.other, r.userMessage)
        }
        let ns = error as NSError
        guard ns.domain == NSURLErrorDomain else { return ConnectionProblem(.other, error.localizedDescription) }
        switch URLError.Code(rawValue: ns.code) {
        case .notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff: return ConnectionProblem(.noNetwork)
        case .cannotConnectToHost: return ConnectionProblem(.refused)
        case .timedOut: return ConnectionProblem(.timeout)
        case .cannotFindHost, .dnsLookupFailed: return ConnectionProblem(.notFound)
        case .serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid:
            return ConnectionProblem(.certificate)
        case .secureConnectionFailed: return ConnectionProblem(.other, "the secure connection failed")
        case .networkConnectionLost: return ConnectionProblem(.dropped)
        default: return ConnectionProblem(.other, ns.localizedDescription)
        }
    }

    /// Of the problems seen trying every host, the one that says most about what to do.
    public static func mostTelling(_ problems: [ConnectionProblem]) -> ConnectionProblem? {
        let order: [Kind] = [.certificate, .notAnswering, .refused, .other, .dropped, .timeout, .notFound, .noNetwork]
        return problems.min { (order.firstIndex(of: $0.kind) ?? 99) < (order.firstIndex(of: $1.kind) ?? 99) }
    }
}

/// The Mac's certificate isn't the pinned one.
public struct PinMismatch: Error {}

public struct ConnectionProblemError: Error {
    public let problem: ConnectionProblem
    public init(_ p: ConnectionProblem) { problem = p }
}

/// What `hello` (and `state`) says about the Mac.
public struct HelloInfo: Equatable, Sendable {
    public var name: String
    public var version: Int
    public var brain: String
    public var scope: String?
    public var scopes: [Scope]
    public var sections: [String]
    /// The MindWheel instance open on the Mac; nil from a Mac older than instances.
    public var instance: InstanceRef?
    /// The launcher's port when it may start MindWheel on the Mac; nil when it is off or the Mac is older.
    public var launcherPort: Int?
    /// What the Mac can do that older ones couldn't (`MacFeature`); empty from older Macs.
    public var features: Set<String>
    /// Whose MindWheel it is, and who the phone is to it (`you.owner` is true on the owner's own phones).
    public var owner: PersonRef?
    public var youOwner: Bool
    /// The running MindWheel's version ("2026.12.18"); nil from older Macs and development builds.
    public var appVersion: String?
    /// What its owner named this MindWheel ("Acme build server"); nil from a Mac before names, which goes by `name`.
    public var title: String?

    /// What to call this MindWheel: its `title`, else the computer's `name`.
    public var shownName: String { title ?? name }

    public init(name: String, version: Int = 1, brain: String = "Claude", scope: String? = nil, scopes: [Scope] = [], sections: [String] = [],
                instance: InstanceRef? = nil, launcherPort: Int? = nil, features: Set<String> = [], owner: PersonRef? = nil, youOwner: Bool = true,
                appVersion: String? = nil, title: String? = nil) {
        self.name = name
        self.version = version
        self.brain = brain
        self.scope = scope
        self.scopes = scopes
        self.sections = sections
        self.instance = instance
        self.launcherPort = launcherPort
        self.features = features
        self.owner = owner
        self.youOwner = youOwner
        self.appVersion = appVersion
        self.title = title
    }

    public func has(_ feature: String) -> Bool { features.contains(feature) }

    /// Live voice writes what is said into the session, so the chat shows it from there.
    public var writesLiveVoice: Bool { has(MacFeature.liveVoiceTranscript) }

    public static func parse(_ o: JSONObject) -> HelloInfo {
        HelloInfo(name: o.string("name") ?? "Mac", version: o.int("version") ?? 1, brain: o.string("brain") ?? "Claude",
                  scope: o.string("scope"), scopes: o.objects("scopes").compactMap(Scope.parse), sections: o.strings("sections"),
                  instance: InstanceRef.parse(o.obj("instance")),
                  launcherPort: o.obj("launcher").int("port").flatMap { (1...65535).contains($0) ? $0 : nil },
                  features: Set(o.strings("features")), owner: PersonRef.parse(o.obj("owner")),
                  youOwner: o.obj("you").bool("owner") ?? true, appVersion: o.string("appVersion").flatMap { $0.isEmpty ? nil : $0 },
                  title: o.string("title").map { $0.trimmingCharacters(in: .whitespaces) }.flatMap { $0.isEmpty ? nil : $0 })
    }
}

public enum ConnectionState: Equatable, Sendable {
    case notPaired
    /// Trying now. `attempt` 0 is the first try since the app started, the network changed or it connected.
    case connecting(macName: String, host: String?, attempt: Int, wasConnected: Bool)
    case connected(macName: String, host: String, hello: HelloInfo)
    /// A try failed; the next is at `retryAt`.
    case reconnecting(macName: String, problem: ConnectionProblem, attempt: Int, retryAt: Date, wasConnected: Bool)
    /// Several tries failed: say why and how to fix it. Still retries at `retryAt`.
    case unreachable(macName: String, problem: ConnectionProblem, attempt: Int, retryAt: Date)
    /// The Mac is there but MindWheel isn't running on it (closed, or Remote off): not an error. `canStart` when the Mac's
    /// launcher can open it from the phone; `declined` once the user said not now. `notAnswering`: its launcher greets
    /// (or said MindWheel runs) but MindWheel didn't take the connection, so it may be stuck rather than closed. The phone
    /// keeps checking quietly.
    case macClosed(macName: String, canStart: Bool, declined: Bool, notAnswering: Bool)
    case unauthorized(message: String)

    public var isConnected: Bool { if case .connected = self { return true }; return false }

    public var macName: String? {
        switch self {
        case let .connecting(n, _, _, _), let .connected(n, _, _), let .reconnecting(n, _, _, _, _), let .unreachable(n, _, _, _),
             let .macClosed(n, _, _, _): return n
        default: return nil
        }
    }

    public var hello: HelloInfo? { if case let .connected(_, _, h) = self { return h }; return nil }
}

public struct Backoff: Sendable {
    public var steps: [TimeInterval]

    public init(steps: [TimeInterval] = [1, 2, 4, 8, 15, 30]) { self.steps = steps }

    /// The wait after the `failures`th failure in a row (1 is the first).
    public func delay(failures: Int) -> TimeInterval { steps[min(max(failures - 1, 0), steps.count - 1)] }
    public var longest: TimeInterval { steps.last ?? 30 }
}

/// What the connection shows and how long it waits, from what happened. No I/O, so it can be tested: the connection
/// loop reports each try and acts on the delay it gets back.
public final class ConnectionMachine {
    public let macName: String
    private let backoff: Backoff
    private let unreachableAfter: Int
    public private(set) var failures = 0
    public private(set) var everConnected = false

    public init(macName: String, backoff: Backoff = Backoff(), unreachableAfter: Int = 4) {
        self.macName = macName
        self.backoff = backoff
        self.unreachableAfter = unreachableAfter
    }

    public func trying(_ host: String?) -> ConnectionState {
        .connecting(macName: macName, host: host, attempt: failures, wasConnected: everConnected)
    }

    public func connected(host: String, hello: HelloInfo) -> ConnectionState {
        failures = 0
        everConnected = true
        return .connected(macName: macName, host: host, hello: hello)
    }

    /// A try failed or the socket dropped: the state to show and how long to wait before the next try.
    public func failed(_ problem: ConnectionProblem, now: Date) -> (ConnectionState, TimeInterval) {
        failures += 1
        let delay = problem.needsUser ? backoff.longest : backoff.delay(failures: failures)
        let at = now.addingTimeInterval(delay)
        let telling = failures >= unreachableAfter || problem.kind == .noNetwork || problem.needsUser
        let state: ConnectionState = telling
            ? .unreachable(macName: macName, problem: problem, attempt: failures, retryAt: at)
            : .reconnecting(macName: macName, problem: problem, attempt: failures, retryAt: at, wasConnected: everConnected)
        return (state, delay)
    }

    /// The network changed or the app came back: start the backoff over.
    public func reset() { failures = 0 }
}

/// Whether a failed try means MindWheel is closed on a Mac that is there: it refused the connection (nothing listens on
/// the port), or its launcher greeted. Not when the phone is offline, MindWheel hangs, or the certificate is wrong.
public func mindwheelClosed(_ problem: ConnectionProblem, launcherGreets: Bool) -> Bool {
    problem.kind != .noNetwork && problem.kind != .notAnswering && !problem.needsUser && (problem.kind == .refused || launcherGreets)
}

/// Whether to offer starting MindWheel on `mac`: the phone can't reach it, the network is there, it is the Mac the
/// phone paired with (no certificate trouble), and the Mac said it has a launcher.
public func canStartMindWheel(_ mac: StoredPairing?, _ state: ConnectionState) -> Bool {
    guard mac?.launcherPort != nil else { return false }
    switch state {
    case .macClosed: return true
    case let .unreachable(_, p, _, _), let .reconnecting(_, p, _, _, _): return p.kind != .noNetwork && !p.needsUser
    default: return false
    }
}

/// Whether to offer restarting MindWheel on `mac` where the phone can't use it: the Mac said it has a launcher, and
/// MindWheel takes the connection without answering, or the launcher answers while MindWheel doesn't.
public func canRestartMindWheel(_ mac: StoredPairing?, _ state: ConnectionState) -> Bool {
    guard mac?.launcherPort != nil else { return false }
    switch state {
    case let .macClosed(_, _, _, notAnswering): return notAnswering
    case let .unreachable(_, p, _, _), let .reconnecting(_, p, _, _, _): return p.kind == .notAnswering
    default: return false
    }
}

/// What `app.restart` came to.
public enum AppRestartAnswer: Equatable, Sendable {
    /// MindWheel restarts once its answer is out.
    case restarting
    /// MindWheel didn't, because of `reason` (an entry being edited): "Restart anyway" sends `force`.
    case unsaved(String)
    /// Not connected, or no answer in time: MindWheel may hang.
    case noAnswer
    /// The Mac's MindWheel is older than `app.restart`.
    case tooOld
    case failed(String)

    public static func parse(_ o: JSONObject) -> AppRestartAnswer {
        if o.bool("restarting") == true { return .restarting }
        let reason = o.string("reason")?.trimmingCharacters(in: .whitespacesAndNewlines)
        return .unsaved(reason.flatMap { $0.isEmpty ? nil : $0 } ?? "MindWheel on the Mac has changes that aren't saved.")
    }

    /// `wasOpen`: the connection was up when it was asked, so a closed one means MindWheel already went to restart.
    public static func from(_ e: RemoteError, wasOpen: Bool) -> AppRestartAnswer {
        if (e.code == ErrorCode.offline || e.code == ErrorCode.interrupted) && wasOpen { return .restarting }
        if e.isOffline { return .noAnswer }
        if e.isUnknownMethod { return .tooOld }
        return .failed(e.userMessage)
    }
}

/// The next step of restarting MindWheel from the phone.
public enum RestartStep: Equatable, Sendable {
    /// It restarts: say so and reconnect.
    case reconnect
    /// Show the reason and offer "Restart anyway".
    case askForce(String)
    /// Ask the Mac's launcher with `RESTART`.
    case useLauncher
    /// The phone can't restart it: say why in the layout.
    case explain(String)
}

/// Restarting MindWheel on a Mac: `app.restart` while it answers, else the launcher's `RESTART` when the Mac has one,
/// else the user restarts it on the Mac.
public enum RestartFlow {
    public static func afterApp(_ answer: AppRestartAnswer, hasLauncher: Bool, mac: String) -> RestartStep {
        switch answer {
        case .restarting: return .reconnect
        case .unsaved(let reason): return .askForce(reason)
        default:
            if hasLauncher { return .useLauncher }
            switch answer {
            case .tooOld: return .explain("MindWheel on \(mac) needs updating before the phone can restart it. Quit it on \(mac) and open it again.")
            case .failed(let m): return .explain("\(m) Quit MindWheel on \(mac) and open it again.")
            default:
                return .explain("MindWheel on \(mac) doesn't answer, and the phone may not start it there. Quit MindWheel on \(mac) and open it again. "
                    + "To restart it from the phone next time, allow it on \(mac): Settings → General → In the Background.")
            }
        }
    }

    public static func afterLauncher(_ result: RestartResult, mac: String) -> RestartStep {
        result.ok ? .reconnect : .explain(result.message(mac))
    }

    /// What to say when MindWheel isn't back a minute after it was restarted; `neverLeft`: the old connection never closed.
    public static func gaveUp(mac: String, neverLeft: Bool) -> String {
        neverLeft ? "MindWheel on \(mac) didn't restart. Try again, or quit it on \(mac) and open it again."
            : "MindWheel on \(mac) didn't come back within a minute. Start it from here, or open it on \(mac)."
    }
}

/// Restarting MindWheel on the active Mac from the phone.
public enum RestartState: Equatable, Sendable {
    case idle
    /// Asking MindWheel (`app.restart`) or the Mac's launcher.
    case asking(macName: String)
    /// It restarts; the phone reconnects.
    case restarting(macName: String, since: Date)
    /// MindWheel has changes that aren't saved, so it didn't: show the reason and offer "Restart anyway".
    case unsaved(macName: String, reason: String)
    case failed(macName: String, message: String)
    /// It restarted and the phone is connected again.
    case done(macName: String)

    public var busy: Bool {
        switch self {
        case .asking, .restarting: return true
        default: return false
        }
    }
}

/// Asking a Mac's launcher to start MindWheel there.
public enum LaunchState: Equatable, Sendable {
    case idle
    case asking(macName: String)
    /// The launcher said OK; `wasRunning` when MindWheel ran already.
    case starting(macName: String, wasRunning: Bool, since: Date)
    case failed(macName: String, result: LaunchResult)

    public var busy: Bool {
        switch self {
        case .asking, .starting: return true
        default: return false
        }
    }
}

/// The phone asked the Mac to open another instance and waits for MindWheel to come back with it.
public struct InstanceSwitch: Equatable, Sendable {
    public var id: String?
    public var name: String
    public var since: Date

    public init(id: String?, name: String, since: Date = Date()) {
        self.id = id
        self.name = name
        self.since = since
    }
}

public enum ConnectionTiming {
    /// How long the phone says MindWheel is restarting (on another instance, or because it asked) before it shows the
    /// plain connection state again.
    public static let switchPatience: TimeInterval = 60
    /// How often the phone checks quietly whether MindWheel was opened on a Mac where it is closed.
    public static let closedRecheck: TimeInterval = 10
    /// How long the phone says MindWheel is starting after the launcher said OK.
    public static let startPatience: TimeInterval = 45
    /// `app.restart` answers at once from a MindWheel that works; one that doesn't within this may hang.
    public static let appRestartTimeout: TimeInterval = 8
    /// How long "MindWheel restarted" stays once the phone is back.
    public static let restartedNotice: TimeInterval = 8
}
