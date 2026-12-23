import Foundation

/// When the "Reconnecting…" overlay covers the screen: only once the Mac has been gone for `delay` seconds, so a blip
/// (a socket swapped after a network change) never flashes it, and away as soon as the Mac is back. It never changes
/// anything beneath: `dropsDrag` says when a tile being dragged should be put down where it is.
public struct OfflineOverlay: Equatable, Sendable {
    public static let delay: TimeInterval = 4

    public let delay: TimeInterval
    /// Since when the Mac has been gone; nil while connected (or not paired).
    public private(set) var downSince: Date?
    public private(set) var shown = false
    /// How many times it came up: a screen that keeps something half done (a drag) puts it down when this changes.
    public private(set) var appearances = 0

    public init(delay: TimeInterval = OfflineOverlay.delay) { self.delay = delay }

    /// The connection now. `paired` false (the pairing screen shows) never shows the overlay.
    public mutating func update(connected: Bool, paired: Bool = true, now: Date) {
        if connected || !paired {
            downSince = nil
            shown = false
            return
        }
        if downSince == nil { downSince = now }
        tick(now)
    }

    /// Time passed: shows it once the Mac has been gone long enough.
    public mutating func tick(_ now: Date) {
        guard let since = downSince, !shown, now.timeIntervalSince(since) >= delay else { return }
        shown = true
        appearances += 1
    }

    /// When to look again (to show it on time); nil when nothing waits.
    public func nextCheck() -> Date? {
        guard let since = downSince, !shown else { return nil }
        return since.addingTimeInterval(delay)
    }

    /// True when the overlay just came up compared with `before`: put a drag down in place.
    public func dropsDrag(since before: OfflineOverlay) -> Bool { appearances > before.appearances }

    /// What the card says: the Mac's name, and whether it is still the first try.
    public static func title(mac: String, everConnected: Bool) -> String {
        everConnected ? "Reconnecting to \(mac)…" : "Connecting to \(mac)…"
    }
}

/// What the overlay's card says: a title, a quieter line, which buttons it offers, whether it is busy with something
/// the user asked for (`busy`: a spinner, and the buttons wait), and `note`, how the last thing they asked for went.
public struct OverlayText: Equatable, Sendable {
    public var title: String
    public var detail: String?
    public var start = false
    public var restart = false
    public var connect = false
    public var busy = false
    public var note: String?

    public init(_ title: String, _ detail: String?, start: Bool = false, restart: Bool = false, connect: Bool = false, busy: Bool = false,
                note: String? = nil) {
        self.title = title
        self.detail = detail
        self.start = start
        self.restart = restart
        self.connect = connect
        self.busy = busy
        self.note = note
    }

    /// `trying`: the user just tapped Retry; `triedJustNow`: that try is over and MindWheel still isn't there.
    /// `everConnected`: the phone was connected since launch, for "Reconnecting…" over "Connecting…".
    public static func of(_ state: ConnectionState, mac: String, switching: InstanceSwitch?, restart: RestartState, launch: LaunchState,
                          canStart: Bool, canRestart: Bool, everConnected: Bool = false, trying: Bool = false,
                          triedJustNow: Bool = false) -> OverlayText {
        if let s = switching {
            return OverlayText("Switching to \(s.name)…", "MindWheel restarts on \(mac), and the phone reconnects by itself.", busy: true)
        }
        switch restart {
        case .asking: return OverlayText("Asking \(mac) to restart MindWheel…", nil, busy: true)
        case .restarting: return OverlayText("Restarting MindWheel on \(mac)…", "The phone reconnects by itself.", busy: true)
        default: break
        }
        switch launch {
        case .asking: return OverlayText("Starting MindWheel on \(mac)…", "Asking \(mac) to open it.", busy: true)
        case let .starting(_, wasRunning, _):
            return OverlayText(wasRunning ? "Connecting to \(mac)…" : "Starting MindWheel on \(mac)…",
                               wasRunning ? "MindWheel is running there." : "It takes a few seconds.", busy: true)
        default: break
        }
        if trying { return OverlayText("Trying to reach MindWheel on \(mac)…", "This takes a few seconds.", busy: true) }
        var text = base(state, mac: mac, canStart: canStart, canRestart: canRestart, everConnected: everConnected)
        switch (restart, launch) {
        case let (.failed(_, message), _): text.note = message
        case let (.unsaved(_, reason), _): text.note = "MindWheel didn't restart: \(trimmed(reason))."
        case let (_, .failed(m, result)): text.note = result.message(m)
        default: text.note = triedJustNow ? "Tried just now: no answer yet. The phone keeps trying by itself." : nil
        }
        return text
    }

    private static func base(_ state: ConnectionState, mac: String, canStart: Bool, canRestart: Bool, everConnected: Bool) -> OverlayText {
        switch state {
        case let .macClosed(_, canStartIt, _, notAnswering):
            if notAnswering && canStartIt {
                return OverlayText("MindWheel doesn't answer on \(mac)", "It may be stuck, or closed. Restart it from here, or open it on \(mac).",
                                   start: true, restart: true, connect: true)
            }
            if !canStartIt { return OverlayText("MindWheel isn't running on \(mac)", "Open it there, and the phone connects by itself.", connect: true) }
            return OverlayText("MindWheel is closed on \(mac)", "Start it from here, or open it there.", start: true, connect: true)
        case let .unreachable(_, p, _, _):
            return OverlayText("Can't reach \(mac)", p.message(mac), start: canStart, restart: canRestart)
        case let .reconnecting(_, p, _, _, _):
            return OverlayText("Reconnecting to \(mac)…", p.message(mac), restart: canRestart)
        case let .connecting(_, _, _, wasConnected):
            return OverlayText(OfflineOverlay.title(mac: mac, everConnected: wasConnected || everConnected), nil)
        default:
            return OverlayText(OfflineOverlay.title(mac: mac, everConnected: everConnected), nil)
        }
    }

    private static func trimmed(_ reason: String) -> String {
        var r = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        if r.hasSuffix(".") { r.removeLast() }
        return r
    }
}

/// What a tap on Retry looks like: "Trying…" from the tap until the try it started is over (the connection's
/// `RemoteConnection.tries` moves on), for at least `minimum` and at most `maximum`; then for `says` that it got no
/// answer. A tap never looks like nothing happened.
public struct TryFeedback: Equatable, Sendable {
    public static let minimum: TimeInterval = 1.2
    public static let maximum: TimeInterval = 15
    public static let says: TimeInterval = 8

    public private(set) var tappedAt: Date?
    public private(set) var triesAtTap = 0
    public private(set) var endedAt: Date?

    public init() {}

    public func tapped(at now: Date, tries: Int) -> TryFeedback {
        var f = TryFeedback()
        f.tappedAt = now
        f.triesAtTap = tries
        return f
    }

    public func trying(at now: Date, tries: Int) -> Bool {
        guard let t = tappedAt, endedAt == nil else { return false }
        let since = now.timeIntervalSince(t)
        return since < Self.minimum || (tries == triesAtTap && since < Self.maximum)
    }

    /// The try is over at `now`: from here on it says how it went, for a while.
    public func ended(at now: Date) -> TryFeedback {
        guard tappedAt != nil, endedAt == nil else { return self }
        var f = self
        f.endedAt = now
        return f
    }

    /// The tap's try is over by now, but not yet marked so.
    public func isOver(at now: Date, tries: Int) -> Bool { tappedAt != nil && endedAt == nil && !trying(at: now, tries: tries) }

    public func saysNoAnswer(at now: Date) -> Bool {
        guard let e = endedAt else { return false }
        return now.timeIntervalSince(e) < Self.says
    }

    /// When the next change is due, from `now`; nil when nothing more changes by itself.
    public func nextChange(at now: Date, tries: Int) -> TimeInterval? {
        if trying(at: now, tries: tries) { return 0.2 }
        if tappedAt != nil && endedAt == nil { return 0 }
        if let e = endedAt, saysNoAnswer(at: now) { return Self.says - now.timeIntervalSince(e) }
        return nil
    }
}
