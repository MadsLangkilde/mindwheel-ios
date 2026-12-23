import MindWheelCore
import SwiftUI
import UIKit

struct RootView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        @Bindable var confirm = app.confirmations
        Group {
            switch app.connection.state {
            case .notPaired:
                NavigationStack { PairingView(firstTime: true) }
            case .unauthorized(let message):
                NavigationStack { PairingView(firstTime: false, problem: message) }
            default:
                if app.askingWhich {
                    NavigationStack { MacChooser(atLaunch: true) }
                } else {
                    MainView(mode: app.mode)
                }
            }
        }
        .animation(.easeInOut(duration: 0.25), value: app.askingWhich)
        .alert("Are you sure?", isPresented: Binding(get: { app.confirmations.pending != nil }, set: { if !$0 { app.confirmations.answer(false) } }),
               presenting: app.confirmations.pending) { _ in
            Button("Yes") { app.confirmations.answer(true) }
            Button("No", role: .cancel) { app.confirmations.answer(false) }
        } message: { q in Text(q.text) }
    }
}

/// Where the user is, in both modes (`NavState`): each mode has its tabs, each tab keeps its own stack. Back, the
/// tabs and Plan | Build ask the screen on top first when it asks before it is left (`gate`).
@MainActor
@Observable
final class Navigator {
    var state: NavState
    @ObservationIgnored let gate = LeaveGate()
    /// The navigator on screen, for the swipe back.
    static weak var shown: Navigator?
    /// The sessions menu is open over the screens.
    private(set) var sessionsOpen = false
    /// The offline overlay is up.
    @ObservationIgnored var offline = false

    /// Something over the screens takes back (the offline overlay, the sessions menu): the screens' swipe back waits.
    var backBlocked: Bool { sessionsOpen || offline }

    func openSessions() { sessionsOpen = true }

    func closeSessions() { sessionsOpen = false }

    init(mode: Mode) { state = NavState(mode: mode) }

    func go(_ r: Route) {
        PerfLog.begin(r)
        state.go(r)
    }

    func replace(_ r: Route) { state.replace(r) }

    func back() {
        gate.leave {
            self.state.back()
            PerfLog.begin(self.state.top)
        }
    }

    func select(_ tab: String, root: Route) {
        gate.leave {
            self.state.select(tab, root: root)
            PerfLog.begin(self.state.top)
        }
    }

    func switchMode(_ m: Mode, animated: Bool) {
        guard m != state.mode else { return }
        gate.leave {
            if animated {
                withAnimation(.easeInOut(duration: 0.2)) { self.state.switchMode(m) }
            } else {
                self.state.switchMode(m)
            }
        }
    }

    func open(_ t: DeepTarget, root: Route) {
        gate.leave {
            self.state.open(t, root: root)
            PerfLog.begin(t.path.last ?? root)
        }
    }

    /// Whether a swipe back may start: not while the screen on top asks first; then its question shows instead,
    /// and answering it goes back.
    func swipeBackMayStart() -> Bool {
        var deciding = true
        var allowed = false
        gate.leave {
            if deciding { allowed = true } else { self.state.back() }
        }
        deciding = false
        return allowed
    }
}

/// The paired app: Plan and Build as two apps in one. Each mode has its own tabs (Home, three places, More), its own
/// Home and its own accent; Plan | Build at the top of every tab's root switches the whole app around. Both modes stay
/// built once seen, the one not shown hidden, so switching only cross-fades: no screen is built again and nothing is
/// fetched again (a hidden mode catches up on the Mac's events once it shows). Over the screens: the sessions menu from
/// the left, the snackbars from the bottom, and the offline overlay over everything.
struct MainView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var navigator: Navigator
    @State private var built: Set<Mode>
    @State private var opened: Set<String> = []
    @State private var keyboard = KeyboardWatch()
    @State private var width: CGFloat = 0

    init(mode: Mode) {
        _navigator = State(initialValue: Navigator(mode: mode))
        _built = State(initialValue: [mode])
    }

    private var mode: Mode { navigator.state.mode }
    private var kb: Set<String> { Set(app.connection.lastHello?.sections ?? []) }

    var body: some View {
        let bar = app.bar(mode)
        ZStack {
            ForEach(Mode.allCases, id: \.self) { m in
                if built.contains(m) || m == mode {
                    let shown = m == mode
                    tabs(m)
                        .opacity(shown ? 1 : 0)
                        .allowsHitTesting(shown)
                        .accessibilityHidden(!shown)
                        .environment(\.treeMode, m)
                        .environment(\.treeShown, shown)
                        .zIndex(shown ? 1 : 0)
                }
            }
            .blur(radius: app.overlay.shown ? 5 : 0)
            .animation(.easeInOut(duration: 0.3), value: app.overlay.shown)
            SessionsMenu(mode: mode).zIndex(1.5)
            SnackbarHost(go: { r in
                navigator.closeSessions()
                navigator.go(r)
            })
            .padding(.bottom, keyboard.shown ? 8 : GlassTabBar.space + 6)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .zIndex(1.6)
            ConnectionOverlay().zIndex(2)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: {
            width = $0
            if $0 > 0, app.windowWidth != $0 { app.windowWidth = $0 }
        }
        .environment(\.screenWidth, width)
        .sheet(isPresented: Binding(get: { app.showingMacPicker }, set: { app.showingMacPicker = $0 })) {
            NavigationStack {
                MacChooser(openGuest: { l in
                    let st = app.guests.connection(id: l.id)?.state
                    if st == nil || st == .idle { app.guests.connect(l) }
                    app.pendingRoute = .guestMindWheel(id: l.id)
                })
            }
            .tint(Brand.accent(mode))
        }
        .fullScreenCover(isPresented: Binding(get: { app.updates.screenShown }, set: { if !$0 { app.updates.close() } })) {
            UpdateProgressView().environment(app).tint(Brand.accent(mode))
        }
        .environment(navigator)
        .environment(\.switchMode) { m in
            app.homeEditing = false
            built.insert(m)
            navigator.switchMode(m, animated: !reduceMotion)
        }
        .sensoryFeedback(.selection, trigger: mode)
        .modifier(EndLiveWhenLeft(state: navigator.state))
        .modifier(DropGoneSessions(navigator: navigator))
        .onChange(of: navigator.state.mode) { _, m in
            built.insert(m)
            if app.mode != m { app.setMode(m) }
        }
        .onChange(of: navigator.state.tab) { _, t in if t != NavState.home { app.homeEditing = false } }
        .onChange(of: app.mode) { _, m in if navigator.state.mode != m { navigator.state.switchMode(m) } }
        .onChange(of: bar.map(\.id)) { _, ids in navigator.state.keep(ids, in: mode) }
        .onChange(of: app.connection.active?.fingerprint) { _, _ in
            navigator.closeSessions()
            navigator.state.restart()
        }
        .onChange(of: app.overlay.shown, initial: true) { _, shown in navigator.offline = shown }
        .onChange(of: app.connection.lastHello?.instance?.id) { old, new in
            guard let old, let new, old != new else { return }
            let onInstances = navigator.state.top == .instances
            navigator.state.restart()
            if onInstances { openPending(.instances) }
        }
        .onChange(of: app.pendingRoute) { _, r in openPending(r) }
        .onAppear {
            Navigator.shown = navigator
            openPending(app.pendingRoute)
        }
        .task(id: app.connection.state.isConnected) {
            // The other mode is built quietly once the shown one has settled, so even the first switch is instant.
            guard app.connection.state.isConnected, built.count < Mode.allCases.count else { return }
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            built.formUnion(Mode.allCases)
        }
    }

    /// Mode `m`'s tab bar and stacks, as that mode left them. Each tab keeps its stack once opened; the one not shown
    /// is hidden, not rebuilt. The bar floats over the content as glass and steps aside for the keyboard.
    private func tabs(_ m: Mode) -> some View {
        let bar = app.bar(m)
        let badges = TabBadges.badges(m, sections: app.structure.sections(m), bar: bar, extras: app.badgeExtras(m))
        let current = navigator.state.tab(in: m)
        return ZStack {
            ForEach(bar) { place in
                let shown = place.id == current
                if shown || opened.contains(m.rawValue + "#" + place.id) {
                    stack(place, in: m)
                        .opacity(shown ? 1 : 0)
                        .allowsHitTesting(shown)
                        .accessibilityHidden(!shown)
                        .zIndex(shown ? 1 : 0)
                }
            }
        }
        .environment(\.tabBarSpace, keyboard.shown ? 0 : GlassTabBar.space)
        .overlay(alignment: .bottom) {
            if !keyboard.shown {
                GlassTabBar(places: bar, selected: current, badges: badges, accent: Brand.accent(m),
                            edit: { if m == mode { navigator.go(.customise) } }) { id in
                    if m == mode { select(id, in: bar) }
                }
                .transition(.opacity)
            }
        }
        .onAppear { opened.insert(m.rawValue + "#" + current) }
        .onChange(of: current) { _, t in opened.insert(m.rawValue + "#" + t) }
        .tint(Brand.accent(m))
        .accentColor(Brand.accent(m))
        .environment(\.modeFill, Brand.fill(m))
    }

    private func select(_ id: String, in bar: [PhonePlace]) {
        guard let place = bar.first(where: { $0.id == id }) else { return }
        navigator.select(id, root: place.root(mode: mode, kbSections: kb))
    }

    /// A notification or a link: the right mode and tab first, then the screen.
    private func openPending(_ r: Route?) {
        guard let r else { return }
        app.pendingRoute = nil
        navigator.closeSessions()
        let bars = Dictionary(uniqueKeysWithValues: Mode.allCases.map { ($0, app.bar($0).map(\.id)) })
        let t = DeepLink.target(r, current: mode, bars: bars)
        let place = app.bar(t.mode).first { $0.id == t.tab } ?? .phone(.more)
        navigator.open(t, root: place.root(mode: t.mode, kbSections: kb))
    }

    private func stack(_ place: PhonePlace, in m: Mode) -> some View {
        let root = place.root(mode: m, kbSections: kb)
        return NavigationStack(path: Binding(get: { navigator.state.path(place.id, in: m) },
                                             set: { p in if m == navigator.state.mode { navigator.state.setPath(p, tab: place.id) } })) {
            RouteView(route: root, isRoot: true, tab: place.id, go: navigator.go, replace: navigator.replace)
                .navigationDestination(for: Route.self) { r in
                    RouteView(route: r, isRoot: false, tab: place.id, go: navigator.go, replace: navigator.replace)
                }
        }
    }
}

/// One screen, with what every screen has: on a tab's root the sessions menu's button, the Mac, Plan | Build and the
/// mic; deeper, a back button in the sessions button's place.
struct RouteView: View {
    @Environment(AppModel.self) private var app
    @Environment(Navigator.self) private var navigator
    let route: Route
    let isRoot: Bool
    var tab: String = NavState.home
    let go: (Route) -> Void
    var replace: (Route) -> Void = { _ in }

    @Environment(\.treeMode) private var treeMode
    @Environment(\.tabBarSpace) private var tabBarSpace
    private var mode: Mode { treeMode ?? navigator.state.mode }

    var body: some View {
        ScreenView(route: route)
            .labelStyle(.titleAndIcon)
            .scrollContentBackground(.hidden)
            .background(ModeBackdrop(mode: mode))
            .fadingEdges()
            .safeAreaInset(edge: .bottom, spacing: 0) { Color.clear.frame(height: tabBarSpace).allowsHitTesting(false) }
            .navigationBarBackButtonHidden(true)
            .modifier(RootBar(isRoot: isRoot))
            .toolbar {
                if isRoot {
                    ToolbarItem(placement: .topBarLeading) { SessionsMenuButton(mode: mode, open: navigator.openSessions) }
                    ToolbarItem(placement: .topBarLeading) { MacChip() }
                    ToolbarItem(placement: .principal) { ModeSwitch() }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            app.askHandoff = .voice
                            go(.newSession(space: mode.rawValue))
                        } label: { Image(icon: "mic") }
                        .accessibilityLabel("Ask MindWheel by voice")
                    }
                } else {
                    ToolbarItem(placement: .topBarLeading) {
                        Button { navigator.back() } label: { Image(icon: "chevron.backward").fontWeight(.semibold) }
                            .accessibilityLabel("Back")
                    }
                }
            }
            .environment(\.navigate, go)
            .environment(\.replaceScreen, replace)
    }
}

/// A tab's root keeps its title out of the bar: Plan | Build takes its place there.
private struct RootBar: ViewModifier {
    let isRoot: Bool

    func body(content: Content) -> some View {
        if isRoot { content.navigationBarTitleDisplayMode(.inline) } else { content }
    }
}

/// Live voice talks in one session: once that session isn't on the way back any more (the user went back from it,
/// or to another place or mode), it stops talking and listening. A new chat being started live counts as its session.
private struct EndLiveWhenLeft: ViewModifier {
    @Environment(AppModel.self) private var app
    let state: NavState

    func body(content: Content) -> some View {
        let live = app.live.chat
        let v = app.voice!
        let voiceOn = v.active || v.starting
        let talking = (live.active ? live.session : nil) ?? (voiceOn ? v.session : nil)
        let startingNew = (live.active && live.fromNew && live.session == nil) || (voiceOn && v.newSession != nil && v.session == nil)
        let keeps = state.keepsLive(talking: talking, startingNew: startingNew)
        content.onChange(of: keeps) { _, now in if !now { app.live.end() } }
    }
}

/// A session the Mac no longer has leaves every back stack, so coming back to a tab never lands on it; the one the
/// user is looking at stays until they leave it, saying it is gone (`NavState.dropSessions`).
private struct DropGoneSessions: ViewModifier {
    let navigator: Navigator

    func body(content: Content) -> some View {
        content
            .onChange(of: SessionArchive.shared.gone) { _, _ in sweep() }
            .onChange(of: navigator.state) { _, _ in sweep() }
    }

    private func sweep() {
        let gone = SessionArchive.shared.gone
        guard !gone.isEmpty else { return }
        var next = navigator.state
        next.dropSessions(gone)
        if next != navigator.state { navigator.state = next }
    }
}

private struct ScreenWidthKey: EnvironmentKey {
    static let defaultValue: CGFloat = 0
}

private struct TabBarSpaceKey: EnvironmentKey {
    static let defaultValue: CGFloat = 0
}

private struct NavigateKey: EnvironmentKey {
    static let defaultValue: (Route) -> Void = { _ in }
}

private struct ReplaceKey: EnvironmentKey {
    static let defaultValue: (Route) -> Void = { _ in }
}

extension EnvironmentValues {
    /// The app's width, for the few things that change on the smallest screens.
    var screenWidth: CGFloat {
        get { self[ScreenWidthKey.self] }
        set { self[ScreenWidthKey.self] = newValue }
    }

    /// The room the floating tab bar takes at the bottom: screens keep their content clear of it, and scroll under it.
    var tabBarSpace: CGFloat {
        get { self[TabBarSpaceKey.self] }
        set { self[TabBarSpaceKey.self] = newValue }
    }

    /// Opens a screen on top of the current place's stack.
    var navigate: (Route) -> Void {
        get { self[NavigateKey.self] }
        set { self[NavigateKey.self] = newValue }
    }

    /// Opens a screen in place of the current one (a finished recording becomes its meeting).
    var replaceScreen: (Route) -> Void {
        get { self[ReplaceKey.self] }
        set { self[ReplaceKey.self] = newValue }
    }
}

/// A usage limit in a line, in slate with an hourglass: where it stopped a session, or why the message box waits.
struct LimitLine: View {
    let text: String

    var body: some View {
        HStack(spacing: 8) {
            Image(icon: "hourglass").foregroundStyle(Brand.waiting)
            Text(text).font(.subheadline).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .foregroundStyle(Brand.onWaitingContainer)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Brand.waitingContainer, in: RoundedRectangle(cornerRadius: 12))
    }
}

/// Swipe back keeps working with the system back button hidden for the navigation button. In the app's own stack (not
/// in a sheet) it asks the screen on top first, as back does, and waits while the offline overlay or the sessions menu
/// is over the screens.
extension UINavigationController: @retroactive UIGestureRecognizerDelegate {
    override open func viewDidLoad() {
        super.viewDidLoad()
        interactivePopGestureRecognizer?.delegate = self
    }

    public func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard viewControllers.count > 1 else { return false }
        if presentingViewController != nil { return true }
        guard let n = Navigator.shown else { return true }
        return !n.backBlocked && n.swipeBackMayStart()
    }
}
