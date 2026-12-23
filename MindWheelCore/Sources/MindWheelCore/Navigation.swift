import Foundation

/// Where the user is, in both modes. Pure: every change is a mutation of a value, so the rules are tested without UI.
///
/// Each mode has its tabs (by place id, `PhonePlace.id`), and each tab keeps its own stack (`path`, the screens opened
/// on top of its root). Switching mode or tab and coming back returns to exactly where the user was. Home is the
/// first tab of every mode and is never removed.
///
/// Back rules, in order:
/// 1. Pop the current tab's stack.
/// 2. At a tab's root that isn't Home, go to Home (as it was left).
/// 3. From Home's root there is nothing to go back to: the app is left.
public struct NavState: Equatable, Sendable {
    public struct Place: Equatable, Sendable {
        public var root: Route
        public var path: [Route]

        public init(root: Route, path: [Route] = []) {
            self.root = root
            self.path = path
        }

        public var top: Route { path.last ?? root }
    }

    public struct ModeNav: Equatable, Sendable {
        public var tabs: [String: Place]
        public var current: String
    }

    /// What tapping a tab did: switched to it, popped it to its root, or (already at its root) asks to scroll up.
    public enum Reselect: Equatable, Sendable {
        case switched, poppedToRoot, scrollToTop
    }

    public static let home = PhoneTab.home.rawValue

    public private(set) var mode: Mode
    private var modes: [Mode: ModeNav]

    public init(mode: Mode) {
        self.mode = mode
        modes = Dictionary(uniqueKeysWithValues: Mode.allCases.map {
            ($0, ModeNav(tabs: [NavState.home: Place(root: .home)], current: NavState.home))
        })
    }

    private var nav: ModeNav {
        get { modes[mode]! }
        set { modes[mode] = newValue }
    }

    public var tab: String { nav.current }
    /// The tab `m` shows, as it was left.
    public func tab(in m: Mode) -> String { modes[m]!.current }
    public var place: Place { nav.tabs[nav.current] ?? Place(root: .home) }
    public var top: Route { place.top }
    /// Deeper than a tab's root: the top bar shows a back button.
    public var canGoUp: Bool { !place.path.isEmpty }
    public var atHome: Bool { nav.current == NavState.home }

    /// The stack of `tab` in `m`, empty when it was never opened.
    public func path(_ tab: String, in m: Mode? = nil) -> [Route] { modes[m ?? mode]!.tabs[tab]?.path ?? [] }

    /// Opens a screen on top of the current tab. The same screen twice in a row is one.
    public mutating func go(_ r: Route) {
        guard r != top else { return }
        nav.tabs[nav.current, default: Place(root: .home)].path.append(r)
    }

    /// Opens a screen in place of the one on top (a tab's root stays).
    public mutating func replace(_ r: Route) {
        var p = place.path
        if !p.isEmpty { p.removeLast() }
        p.append(r)
        nav.tabs[nav.current, default: Place(root: .home)].path = p
    }

    /// Taps tab `id` with `root` at its bottom: another tab opens as it was left; the one shown pops to its root, and
    /// at its root asks to scroll to the top.
    @discardableResult
    public mutating func select(_ id: String, root: Route) -> Reselect {
        if nav.current == id {
            if place.path.isEmpty { return .scrollToTop }
            nav.tabs[id]?.path = []
            return .poppedToRoot
        }
        if let had = nav.tabs[id], had.root != root {
            nav.tabs[id] = Place(root: root)
        } else if nav.tabs[id] == nil {
            nav.tabs[id] = Place(root: root)
        }
        nav.current = id
        return .switched
    }

    /// What the stack shows after the system changed it (a swipe back, the tab bar popping to the root).
    public mutating func setPath(_ path: [Route], tab id: String? = nil) {
        let t = id ?? nav.current
        guard nav.tabs[t] != nil else { return }
        nav.tabs[t]!.path = path
    }

    public mutating func switchMode(_ m: Mode) { mode = m }

    /// The tabs of `m` are now `ids` (the user changed them): stacks of tabs that went are forgotten, and a mode that
    /// showed one of those goes to Home.
    public mutating func keep(_ ids: [String], in m: Mode) {
        var n = modes[m]!
        let keep = Set(ids + [NavState.home])
        n.tabs = n.tabs.filter { keep.contains($0.key) }
        if !keep.contains(n.current) { n.current = NavState.home }
        modes[m] = n
    }

    /// Opens a deep link's target: its mode and tab, with exactly its screens on top.
    public mutating func open(_ t: DeepTarget, root: Route) {
        mode = t.mode
        if nav.tabs[t.tab]?.root != root { nav.tabs[t.tab] = Place(root: root) }
        nav.current = t.tab
        nav.tabs[t.tab]!.path = t.path
    }

    /// One step back by the rules above; false when there is nothing to go back to.
    @discardableResult
    public mutating func back() -> Bool {
        if !place.path.isEmpty {
            nav.tabs[nav.current]!.path.removeLast()
            return true
        }
        if nav.current != NavState.home {
            nav.current = NavState.home
            return true
        }
        return false
    }

    /// Without the screens of sessions that are `gone` (deleted on the Mac): taken off every stack, in both modes, so
    /// coming back to a tab never lands on one. The screen on top of the tab the user is in stays, to say it calmly.
    public mutating func dropSessions(_ gone: Set<String>) {
        guard !gone.isEmpty else { return }
        let shown = (mode, nav.current, place.path.count - 1)
        for m in Mode.allCases {
            guard var n = modes[m] else { continue }
            for (id, p) in n.tabs {
                n.tabs[id]!.path = p.path.enumerated().filter { i, r in
                    (m, id, i) == shown || !(r.session.map(gone.contains) ?? false)
                }.map { $0.element }
            }
            modes[m] = n
        }
    }

    /// Everything starts over (another Mac, another instance): each mode on Home, at its root.
    public mutating func restart() {
        self = NavState(mode: mode)
    }

    /// The screens back leads through, the one on top last: Home's stack, then the current tab's.
    public var history: [Route] {
        let home = nav.tabs[NavState.home] ?? Place(root: .home)
        let here = atHome ? [] : [place]
        return ([home] + here).flatMap { [$0.root] + $0.path }
    }

    /// Whether live voice may keep talking: its session (`talking`) is still on the way back, or New Session is on top
    /// while it is starting there. Without either, it talks nowhere the user can see.
    public func keepsLive(talking: String?, startingNew: Bool) -> Bool {
        let onNew: Bool = { if case .newSession = top { return true }; return false }()
        if let talking {
            return onNew || history.contains { if case .sessionChat(let id, _) = $0 { return id == talking }; return false }
        }
        return startingNew ? onNew : true
    }
}

/// A screen that asks before the user leaves it. `ask` gets what leaving does, to run once the user has answered, and
/// says whether it asks; false lets the user leave at once.
public struct LeaveGuard: Identifiable {
    public let id = UUID()
    public let ask: (@escaping () -> Void) -> Bool

    public init(ask: @escaping (@escaping () -> Void) -> Bool) { self.ask = ask }
}

/// Holds the guard of the screen on top, if it has one: back, the tabs and Plan | Build go through it.
public final class LeaveGate {
    public private(set) var held: LeaveGuard?

    public init() {}

    public func hold(_ g: LeaveGuard) { held = g }

    public func release(_ g: LeaveGuard) { if held?.id == g.id { held = nil } }

    /// Does `move` now, or once the guard's question is answered.
    public func leave(_ move: @escaping () -> Void) {
        guard let g = held, g.ask({ [weak self] in
            self?.held = nil
            move()
        }) else { return move() }
    }
}

public extension Route {
    /// The session this screen shows or belongs to (its chat, a reply's links); nil for other screens.
    var session: String? {
        switch self {
        case .sessionChat(let id, _): return id
        case .linkViewer(let session, _, _): return session
        default: return nil
        }
    }

    /// Where a new session starts when the user asks from this screen: on one of the Mac's factories, a Build
    /// session about it; elsewhere, one in `mode`, a question from Ask MindWheel with `ask` or a work session without.
    func newSessionFrom(mode: Mode, ask: Bool = true) -> Route {
        switch self {
        case .factoryBoard(let id, let name), .factorySharing(let id, let name):
            return .newSession(space: "build", ask: true, factory: id, factoryName: name)
        case .factoryItem(let factory, _, _):
            return .newSession(space: "build", ask: true, factory: factory)
        case .factoryEditor(let id?, false):
            return .newSession(space: "build", ask: true, factory: id)
        default:
            return .newSession(space: mode.rawValue, ask: ask)
        }
    }
}
