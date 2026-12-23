import Foundation
import MindWheelCore
import Network
import Observation
import Speech
import UIKit

/// A message for the user, in a snackbar from the bottom; `route` is where `action` leads.
struct Notice: Equatable, Identifiable {
    var id = UUID()
    var text: String
    var action: String?
    var route: Route?
    var error = false
}

/// A yes-or-no the Mac asked before a risky action.
@MainActor
@Observable
final class ConfirmationBroker {
    struct Question: Identifiable {
        let id = UUID()
        let text: String
        fileprivate let answer: (Bool) -> Void
    }

    private(set) var pending: Question?

    func ask(_ text: String) async -> Bool {
        await withCheckedContinuation { c in
            var done = false
            pending = Question(text: text) { yes in
                guard !done else { return }
                done = true
                c.resume(returning: yes)
            }
        }
    }

    func answer(_ yes: Bool) {
        let q = pending
        pending = nil
        q?.answer(yes)
    }
}

/// Fans the Mac's events out to every screen that listens.
@MainActor
final class EventHub {
    private var listeners: [UUID: AsyncStream<(String, JSONObject)>.Continuation] = [:]

    func stream() -> AsyncStream<(String, JSONObject)> {
        let id = UUID()
        return AsyncStream { c in
            listeners[id] = c
            c.onTermination = { [weak self] _ in Task { @MainActor in self?.listeners[id] = nil } }
        }
    }

    func send(_ name: String, _ data: JSONObject) { listeners.values.forEach { $0.yield((name, data)) } }
}

@MainActor
@Observable
final class AppModel {
    let store: PairingStore
    let connection: RemoteConnection
    let confirmations = ConfirmationBroker()
    @ObservationIgnored let events = EventHub()
    @ObservationIgnored private(set) var actions: ActionRunner!
    /// Other people's MindWheels: joined before, nearby, and a connection to each (`GuestsSupport.swift`).
    @ObservationIgnored private(set) lazy var guests: Guests = makeGuests()
    @ObservationIgnored private(set) lazy var finder = MindWheelFinder(app: self)
    private(set) var voice: VoiceConversation!
    /// Live voice in a session or a new chat, and the Mac's voice settings (`LiveVoice.swift`).
    @ObservationIgnored private(set) lazy var live = LiveVoice(app: self)
    @ObservationIgnored private let phoneAudio = PhoneAudio()
    @ObservationIgnored private let monitor = NWPathMonitor()

    private(set) var settings: AppSettings
    /// What Home's Ask MindWheel card hands to the Ask MindWheel screen it opens: the words to send, or to talk.
    var askHandoff: AskHandoff?
    /// Bumps on `index.changed` and on reconnect: screens reload their lists.
    private(set) var refresh = 0
    private(set) var notice: Notice?
    /// What each place on screen loaded last, so going back to it shows that at once while it loads again.
    @ObservationIgnored let lastLoaded = LastLoaded()
    /// The Mac's answers, per Mac instance, in memory and (the lists, the last few sessions) on disk: screens show them
    /// at once and refresh quietly behind them.
    @ObservationIgnored let cache = ResponseCache(disk: FileCacheDisk())
    @ObservationIgnored private var cacheSaving: Task<Void, Never>?
    /// The "Reconnecting…" overlay: only after the Mac has been gone a while, never for a blip or a quiet reconnect.
    private(set) var overlay = OfflineOverlay()
    /// Updating MindWheel on the Mac from the phone.
    let updates = MacUpdates()
    @ObservationIgnored private var overlayCheck: Task<Void, Never>?
    /// Connected at least once since launch, for "Connecting…" or "Reconnecting…".
    private(set) var connectedOnce = false
    /// "Which MindWheel?" covers the app: at launch with several paired, or when a remembered one can't be reached.
    var askingWhich = false
    /// The same picker as a sheet, from the top bar or the overlay.
    var showingMacPicker = false
    /// The launch connected to a remembered choice without asking; it falls back to asking if that can't be reached.
    @ObservationIgnored private var launchedRemembered = false
    /// This Mac doesn't know `session.allow_always` yet.
    var alwaysAllowMissing = false
    @ObservationIgnored private var boards: [String: FactoryBoardSource] = [:]
    private(set) var reviewCards: [JSONObject] = []
    private(set) var structure = AppStructure.default()
    @ObservationIgnored let layouts = PhoneLayouts(store: DefaultsStore())
    /// When each working session was first seen working, for Home's ticking clocks.
    @ObservationIgnored let workingClock = WorkingClock()
    /// Bumps when a layout is saved: screens that read one draw again.
    private(set) var layoutsVersion = 0
    private(set) var factsToApprove = 0
    private(set) var inboxCount: Int?
    /// Home of the mode on screen is being laid out (Edit, or a long press on a tile).
    var homeEditing = false
    /// The brain's usage limits as the Mac last reported them; nil from a Mac without `usage.get`.
    private(set) var usage: Usage?
    /// The snackbar that said a limit was reached: it goes when the limit lifts, if it still shows.
    @ObservationIgnored private var limitNotice: UUID?
    /// Claude's sign-in on the Mac as last heard, kept fresh by `claude.signIn.changed`; nil from a Mac without it.
    private(set) var claudeSignIn: ClaudeSignIn?
    /// This phone started a sign-in: its page opens once the Mac has it.
    @ObservationIgnored private var signInPageWanted = false
    /// The sign-in page shown over the app (`ClaudeSignInPresenter`), whose answer comes back to the phone.
    private(set) var signInSheet: URL?
    /// The sign-in that runs goes by the code to paste: asked for, or the phone couldn't listen for the answer.
    private(set) var signInByCode = false
    /// Listens for the sign-in page's answer while the page shows.
    @ObservationIgnored private var signInListener: SignInCallbackServer?
    var assistantSession: String?
    /// Opened from a notice or notification: the root view moves there.
    var pendingRoute: Route?
    /// A pairing link opened from outside, for the pairing screen.
    var pendingInvite: String?
    /// The APNs device token, once iOS gives one; sent to each Mac with `push.register`.
    @ObservationIgnored var pushToken: String?
    var pushRegistered = false
    /// The delivery the user asked to install from a review card: it opens as soon as the Mac sends it.
    @ObservationIgnored var awaitingInstall: String?

    /// At most a few reads in flight to the Mac at once; writes never wait here.
    @ObservationIgnored let reads = CallLimiter(limit: 4)
    @ObservationIgnored private var refreshSoonTask: Task<Void, Never>?
    @ObservationIgnored private var catalog: (actions: [ActionInfo], areas: [String])?
    @ObservationIgnored private var wasConnected = false
    @ObservationIgnored private var structureReload: Task<Void, Never>?
    @ObservationIgnored private var lastActive: String?

    init() {
        PerfLog.begin("home")
        PerfLog.write("launch")
        store = PairingStore(secrets: KeychainStore(), plain: DefaultsStore())
        var loaded = store.loadSettings()
        if !loaded.homeCards.isEmpty {
            PhoneLayouts(store: DefaultsStore()).migrate(oldHomeCards: loaded.homeCards)
            loaded.homeCards = ""
            store.saveSettings(loaded)
        }
        settings = loaded
        connection = RemoteConnection(store: store)
        connection.helloExtras = jsonOf(("app", Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"))
        updates.app = self
        actions = ActionRunner(call: { [unowned self] m, p in try await self.call(m, p) }, ask: { [unowned self] q in await self.confirmations.ask(q) })
        lastActive = connection.active?.fingerprint
        connection.rpc.onEvent { [weak self] name, data in self?.handle(name, data) }
        let device = PhoneKeylessDevice(audio: phoneAudio) { [weak self] in self?.settings.voiceIdentifier }
        device.turnPauseMs = { [weak self] in self?.settings.turnPauseMs ?? LiveChatMachine.pauseMs }
        voice = VoiceConversation(remote: RpcVoiceRemote(app: self), device: device, apiAudio: PhoneApiAudio(audio: phoneAudio))
        voice.speechLocale = { [weak self] mac in self?.speechLocale(mac: mac) ?? VoiceConfig.locale(for: mac) }
        connection.rpc.onFrame { [weak self] f in if f.kind == "voice" { self?.voice.onFrame(f) } }
        AudioSessionManager.shared.speaker = settings.speaker
        monitor.pathUpdateHandler = { [weak self] path in
            let ok = path.status == .satisfied
            Task { @MainActor in
                guard self?.askingWhich == false else { return }
                self?.connection.onNetworkChanged(available: ok)
            }
        }
        monitor.start(queue: DispatchQueue(label: "mindwheel.network"))
        cache.instance = cacheInstance
        seedFromCache()
        switch MacChoice.launch(connection.pairings, remember: settings.rememberMac, remembered: settings.rememberedMac) {
        case .ask(let fp):
            askingWhich = true
            if connection.active?.isMac(fp) != true { connection.choose(fp) }
        case .connect(let fp):
            launchedRemembered = connection.pairings.macs.count > 1
            if connection.active?.isMac(fp) != true { connection.choose(fp) }
            connection.start()
        case .pair:
            connection.start()
        }
        finder.shown()
        observeConnection()
        saveCacheWhenChanged()
        #if DEBUG
        debugLaunch()
        #endif
    }

    private func observeConnection() {
        withObservationTracking {
            _ = connection.state
            _ = connection.pairings
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.connectionChanged()
                self?.observeConnection()
            }
        }
    }

    private func connectionChanged() {
        let active = connection.active?.fingerprint
        if active != lastActive {
            lastActive = active
            forgetMacData()
        }
        let connected = connection.state.isConnected
        if connected, let fp = active, let id = connection.lastHello?.instance?.id, rememberedInstance(fp) != id {
            DefaultsStore().set("cache.instance.\(fp)", id)
        }
        if cache.instance != cacheInstance {
            cache.instance = cacheInstance
            lastLoaded.clear()
            seedFromCache()
            layoutsVersion += 1
        }
        updateOverlay()
        if !askingWhich, launchedRemembered,
           MacChoice.fallsBack(connection.state, connectedOnce: connectedOnce, pairedCount: connection.pairings.macs.count) {
            launchedRemembered = false
            askingWhich = true
        }
        if connected {
            connectedOnce = true
            launchedRemembered = false
        }
        if connected && !wasConnected {
            catalog = nil
            refresh += 1
            if connection.active?.scope == nil, let s = connection.state.hello?.scope { setScope(s) }
            Task { await loadStructure() }
            Task { await loadReviewCards() }
            Task { await registerPush() }
            Task { await loadUsage() }
            Task { await loadClaudeSignIn() }
        }
        if !connected && wasConnected && voice.active { voice.end() }
        if connected != wasConnected { updates.connectionChanged(connected: connected, running: connection.lastHello?.appVersion) }
        wasConnected = connected
    }

    /// What belonged to the Mac the phone just left: nothing of it may show for the next one.
    private func forgetMacData() {
        if voice?.active == true { voice.end() }
        catalog = nil
        assistantSession = nil
        reviewCards = []
        notice = nil
        limitNotice = nil
        lastLoaded.clear()
        boards = [:]
        structure = AppStructure.default()
        factsToApprove = 0
        inboxCount = nil
        usage = nil
        claudeSignIn = nil
        signInPageWanted = false
        signInByCode = false
        signInSheet = nil
        stopSignInListener()
        connectedOnce = false
        alwaysAllowMissing = false
        cache.instance = cacheInstance
        seedFromCache()
        refresh += 1
    }

    // MARK: Cache

    private func rememberedInstance(_ fp: String) -> String? { DefaultsStore().string("cache.instance.\(fp)") }

    /// The Mac instance the cache and the layouts are kept for: the paired Mac and the instance open there, as the last
    /// `hello` said, so a cold start shows the right one before it connects.
    var cacheInstance: String? {
        guard let fp = connection.active?.fingerprint else { return nil }
        return fp + "/" + (connection.lastHello?.instance?.id ?? rememberedInstance(fp) ?? "")
    }

    /// What the cache has for the bar and the badges, so they show at once.
    private func seedFromCache() {
        let kb = Set(connection.lastHello?.sections ?? [])
        if let s = cache.peek("app.structure", jsonOf(("scope", currentScope))).flatMap(AppStructure.parse) {
            structure = s.forPhone(kbSections: kb)
        }
        if let u = cache.peek("usage.get") { usage = Usage.parse(u) }
        if let r = cache.peek("review.list", jsonOf(("scope", currentScope))) { reviewCards = r.objects("cards") }
    }

    /// Writes the cache to disk a moment after it changes, and when the app goes to the background.
    private func saveCacheWhenChanged() {
        cacheSaving = Task { @MainActor [weak self] in
            var saved = self?.cache.version ?? 0
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                guard let self else { return }
                if self.cache.version != saved {
                    saved = self.cache.version
                    self.cache.save()
                }
            }
        }
    }

    func onBackground() { cache.save() }

    // MARK: Overlay

    func updateOverlay() {
        var o = overlay
        o.update(connected: connection.state.isConnected,
                 paired: !connection.pairings.isEmpty && !askingWhich && !updates.flow.hidesOverlay, now: Date())
        if o != overlay { overlay = o }
        overlayCheck?.cancel()
        guard let at = overlay.nextCheck() else { return }
        overlayCheck = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(max(0, at.timeIntervalSinceNow) * 1_000_000_000) + 20_000_000)
            guard let self, !Task.isCancelled else { return }
            var o = self.overlay
            o.tick(Date())
            if o != self.overlay { self.overlay = o }
        }
    }

    // MARK: Which MindWheel

    /// Connects to the paired Mac `fp`, chosen in Which MindWheel?; remembered for the next launch when asked to.
    func chooseMac(_ fp: String) {
        if settings.rememberMac { updateSettings { $0.rememberedMac = fp } }
        askingWhich = false
        showingMacPicker = false
        launchedRemembered = false
        if connection.active?.isMac(fp) == true {
            connection.start()
            connection.retryNow()
        } else {
            connection.switchTo(fp)
        }
        updateOverlay()
    }

    func setRememberMac(_ on: Bool, current: String?) {
        updateSettings {
            $0.rememberMac = on
            $0.rememberedMac = on ? (current ?? $0.rememberedMac) : nil
        }
    }

    var mode: Mode { Mode.of(settings.mode) }

    /// The one language speech is recognised in: the phone's choice, else the Mac's (`mac`), else the phone's own
    /// language as far as the recogniser supports it. Never left to the recogniser to guess.
    func speechLocale(mac: String?) -> Locale {
        let supported = SFSpeechRecognizer.supportedLocales().map(\.identifier)
        return Locale(identifier: VoiceLocale.pick(phone: settings.voiceLanguage, mac: mac, preferred: Locale.preferredLanguages, supported: supported))
    }

    /// What the Mac can do that older ones couldn't (`MacFeature`).
    func hasFeature(_ f: String) -> Bool { connection.lastHello?.features.contains(f) ?? false }

    /// While a usage limit holds, nothing can be sent: the line to show above every message box.
    var sendLock: String? { usage?.lockLine() }

    func setMode(_ m: Mode) { updateSettings { $0.mode = m.rawValue } }

    // MARK: Layouts

    /// This Mac's open instance, for layouts kept per paired Mac instance.
    var layoutInstance: String? { cacheInstance }

    /// How wide the app's window is, for how many tabs fit on the tab bar; the main view keeps it up to date.
    var windowWidth: CGFloat = 393

    /// Each mode's tabs: Home, the user's places (as many as fit), More.
    func bar(_ mode: Mode) -> [PhonePlace] {
        _ = layoutsVersion
        return TabLayout.bar(layouts.tabs(mode, instance: layoutInstance), mode: mode, sections: structure.sections(mode),
                             fits: TabLayout.freeSlots(width: windowWidth))
    }

    func setTabs(_ mode: Mode, _ ids: [String]) { saveLayout(.tabs, mode, TabLayout.serialize(ids)) }

    func home(_ mode: Mode) -> DashboardLayout {
        _ = layoutsVersion
        return layouts.home(mode, instance: layoutInstance)
    }

    func setHome(_ layout: DashboardLayout) { saveLayout(.home, layout.mode, layout.serialized) }

    /// What each tile on the mode's Home is set to show.
    func homeOptions(_ mode: Mode) -> TileOptions {
        _ = layoutsVersion
        return layouts.options(mode, instance: layoutInstance)
    }

    func setHomeOptions(_ mode: Mode, _ options: TileOptions) { saveLayout(.tileOptions, mode, options.serialized) }

    func strip(_ kind: PhoneLayouts.Kind, _ mode: Mode = .build) -> StripLayout {
        _ = layoutsVersion
        return layouts.strip(kind, mode: mode, instance: layoutInstance)
    }

    func setStrip(_ kind: PhoneLayouts.Kind, _ strip: StripLayout, _ mode: Mode = .build) { saveLayout(kind, mode, strip.serialized) }

    private func saveLayout(_ kind: PhoneLayouts.Kind, _ mode: Mode, _ value: String) {
        layouts.save(kind, mode: mode, instance: layoutInstance, value)
        layoutsVersion += 1
    }

    /// Counts of the phone's own for the tab badges, per mode: facts to approve, and the Inbox's size.
    func badgeExtras(_ mode: Mode) -> [String: Int] {
        mode == .plan ? ["factsToApprove": factsToApprove, "inbox": inboxCount ?? 0] : [:]
    }

    func loadBadgeCounts() async {
        if let p = try? await pendingFacts(), p.supported { factsToApprove = p.entries.count }
        if structure.sections(.plan).contains(where: { $0.id == "inbox" }),
           let r = try? await call("entries.list", jsonOf(("scope", currentScope), ("section", "inbox"), ("limit", 200))) {
            inboxCount = r.objects("entries").count
        } else {
            inboxCount = nil
        }
    }

    func updateSettings(_ change: (inout AppSettings) -> Void) {
        var s = settings
        change(&s)
        settings = s
        store.saveSettings(s)
    }

    /// The scope requests go to: the phone's own choice on this Mac while the Mac still has it, else the Mac's current one.
    var currentScope: String? {
        let hello = connection.lastHello
        return Scopes.resolve(chosen: connection.active?.scope, macCurrent: hello?.scope, scopes: hello?.scopes)
    }

    var scopes: [Scope] { connection.lastHello?.scopes ?? [] }

    /// The scopes whose sessions, factories, pull requests and builds show in `currentScope`; nil shows everything.
    var visibleScopes: Set<String>? { Scopes.visible(currentScope, in: connection.lastHello?.scopes) }

    /// The Mac keeps lists to the scope asked for (Macs from 2026-12-23).
    var macFiltersByScope: Bool { Scopes.filteredOnMac(scopes) }

    /// `facts.pending` in the current scope.
    func pendingFacts() async throws -> PendingFacts {
        try await PendingFacts.load(scope: currentScope, visible: visibleScopes, macFilters: macFiltersByScope) { m, q in try await call(m, q) }
    }

    var currentScopeTitle: String {
        guard let id = currentScope else { return "No project" }
        return scopes.first { $0.id == id }.map(Scopes.label) ?? id
    }

    /// Makes `id` the phone's scope on this Mac; with `alsoOnMac`, the Mac's current one too (`project.select`).
    func setScope(_ id: String, alsoOnMac: Bool = false) {
        connection.setScope(id)
        refresh += 1
        Task { await loadStructure() }
        if alsoOnMac {
            Task {
                await runAndReport("project.select", jsonOf(("scope", id)))
                try? await connection.refreshState()
            }
        }
    }

    func switchMac(_ fingerprint: String) { connection.switchTo(fingerprint) }
    func removeMac(_ fingerprint: String) { connection.remove(fingerprint) }

    var deviceName: String { UIDevice.current.name }

    // MARK: Messages

    func show(_ text: String, action: String? = nil, route: Route? = nil, error: Bool = false) {
        notice = Notice(text: text, action: action, route: route, error: error)
    }

    func dismissNotice() { notice = nil }

    /// Something the user asked for didn't work: said in a snackbar from the bottom, which goes by itself.
    func problem(_ text: String, action: String? = nil, route: Route? = nil) {
        notice = Notice(text: text, action: action, route: route, error: true)
    }

    /// Says nothing for work cancelled because its screen closed.
    func problem(_ error: Error) {
        if !error.isCancellation { problem(error.userMessage) }
    }

    /// A message that wasn't sent, said in a snackbar: a reached usage limit (and the limit is asked for again),
    /// anything else as "Not sent: …". Nothing for a send cancelled because its screen closed.
    func notSent(_ error: Error) {
        if error.isCancellation { return }
        if let r = error as? RemoteError, r.code == "limited" {
            show(r.userMessage)
            limitNotice = notice?.id
            Task { await loadUsage() }
        } else {
            problem("Not sent: \(error.userMessage)")
        }
    }

    /// The session transcripts open on the phone, shared by every screen that shows one and by live chat.
    var chats: SessionChats { SessionChats.shared }

    func bumpRefresh() { refresh += 1 }

    /// A factory's board, the same for every screen that shows it: one opened again, or come back to, shows what was
    /// loaded last at once and loads again behind it.
    func board(_ factory: String) -> FactoryBoardSource {
        if let b = boards[factory] { return b }
        let b = FactoryBoardSource(id: factory)
        boards[factory] = b
        return b
    }

    /// Whether this Mac makes tasks without a session (`work.create`, `factory.queue`).
    var quickWork: Bool { QuickWork.available(connection.lastHello?.features ?? []) }

    /// What this Mac can do that older ones couldn't (`hello` `features`).
    var features: Set<String> { connection.lastHello?.features ?? [] }

    // MARK: Calls

    /// A request to the Mac that waits a little for the connection when it is between tries, then fails with a
    /// sentence the user can act on instead of hanging.
    func call(_ method: String, _ params: JSONObject = JSONObject(), timeout: TimeInterval = 30) async throws -> JSONObject {
        let key = CacheKey(method, params)
        let use = CacheUse.current
        if CachePolicy.cached(key) {
            if use == .cacheOnly {
                if let v = cache.peek(key) { return v }
                throw ResponseCache.Miss.notCached
            }
            return try await cache.fetch(key, params: params, force: use == .force) { [unowned self] in
                try await self.send(method, params, timeout: timeout)
            }
        }
        if use == .cacheOnly { throw ResponseCache.Miss.notCached }
        defer { if CachePolicy.changes(key) { cache.markStale([]) } }
        return try await send(method, params, timeout: timeout)
    }

    /// Reads wait a few seconds for the connection and take turns (at most `reads.limit` at once). Writes (answers,
    /// messages, starts) made while the phone reconnects queue and go out, once each and in order, when it is back.
    private func send(_ method: String, _ params: JSONObject, timeout: TimeInterval) async throws -> JSONObject {
        let write = CachePolicy.changes(CacheKey(method, params))
        let target = ServerTag.of(connection.active)
        if !connection.rpc.isOpen {
            let ok = write ? await connection.awaitConnectedForWrite() : await connection.awaitConnected(timeout: 8)
            if !ok {
                let name = connection.pairedMacName ?? "the Mac"
                throw RemoteError(ErrorCode.offline, "Can't reach \(name) right now. Check the connection and try again.")
            }
        }
        if let target, !ServerTag.same(target, ServerTag.of(connection.active)) {
            throw RemoteError(ServerTag.switchedCode, "Not sent: the phone switched to another MindWheel meanwhile.")
        }
        do {
            if write { return try await connection.rpc.call(method, params, timeout: timeout) }
            return try await reads.run { try await connection.rpc.call(method, params, timeout: timeout) }
        } catch let e as RemoteError where e.code == ErrorCode.timeout {
            connection.checkResponsive()
            throw e
        }
    }

    /// `index.changed` comes in bursts: the screens reload once, when it settles.
    private func refreshSoon() {
        refreshSoonTask?.cancel()
        refreshSoonTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(Coalesce.burst * 1_000_000_000))
            guard let self, !Task.isCancelled else { return }
            self.refreshSoonTask = nil
            self.refresh += 1
            await self.loadStructure()
        }
    }

    func runAction(_ name: String, _ params: JSONObject = JSONObject()) async throws -> ActionOutcome {
        try await actions.run(name, params)
    }

    /// Runs an action; when it fails, says why in a snackbar.
    @discardableResult
    func runAndReport(_ name: String, _ params: JSONObject = JSONObject()) async -> ActionOutcome? {
        do {
            let o = try await actions.run(name, params)
            if o.status == .failed, !sessionGone(name, params, SessionGone.of(o)) { problem(o.speech.isEmpty ? "That didn't work." : o.speech) }
            return o
        } catch {
            if !sessionGone(name, params, SessionGone.of(error)) { problem(error) }
            return nil
        }
    }

    /// A session action that failed because the Mac no longer has the session: marked gone, and nothing to report.
    private func sessionGone(_ name: String, _ params: JSONObject, _ gone: Bool) -> Bool {
        guard gone, name.hasPrefix("session."), let id = params.string("id") else { return false }
        SessionArchive.shared.markGone(id)
        return true
    }

    /// `actions.list`, kept until the connection changes.
    func actionCatalog(force: Bool = false) async throws -> (actions: [ActionInfo], areas: [String]) {
        if !force, let catalog { return catalog }
        let r = try await call("actions.list")
        let c = (ActionInfo.list(r), ActionInfo.areaOrder(r))
        catalog = c
        return c
    }

    func loadStructure() async {
        let kb = Set(connection.lastHello?.sections ?? [])
        let parsed = (try? await call("app.structure", jsonOf(("scope", currentScope)))).flatMap(AppStructure.parse)
        structure = (parsed ?? AppStructure.default(kbSections: kb)).forPhone(kbSections: kb)
        await loadBadgeCounts()
    }

    func loadReviewCards() async {
        guard let r = try? await call("review.list", jsonOf(("scope", currentScope))) else { return }
        reviewCards = r.objects("cards")
    }

    func loadUsage() async {
        guard let r = try? await call("usage.get") else { return }
        heardUsage(Usage.parse(r))
    }

    /// New usage from the Mac. A limit just reached is said once in a snackbar (which limit, until when); the snackbar
    /// goes when the limit lifts, if it still shows.
    private func heardUsage(_ u: Usage) {
        let was = usage?.limited == true
        usage = u
        if u.limited && !was && limitNotice == nil {
            let b = u.banner() ?? (heading: "\(u.brain)'s limit is reached", text: "")
            show([b.heading, b.text].filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.joined(separator: ". "))
            limitNotice = notice?.id
        } else if !u.limited {
            if let l = limitNotice, notice?.id == l { dismissNotice() }
            limitNotice = nil
        }
    }

    func loadClaudeSignIn() async {
        guard features.contains(MacFeature.claudeSignIn) else {
            claudeSignIn = nil
            return
        }
        guard let r = try? await call("claude.signIn.get") else { return }
        heardClaudeSignIn(ClaudeSignIn.parse(r))
    }

    /// New sign-in state from the Mac. Sessions starting to wait for it are said once in a snackbar; a sign-in that
    /// worked is said in one too, and put away on the Mac. A sign-in this phone started opens its page once known:
    /// over the app when its answer can come back to the phone, else in the browser with the code to paste.
    private func heardClaudeSignIn(_ s: ClaudeSignIn) {
        let was = claudeSignIn
        claudeSignIn = s
        if s.phase == .done, was?.phase != .done {
            signInPageWanted = false
            show(s.doneLine())
            Task { _ = try? await call("claude.signIn.dismiss") }
        } else if s.needed, let was, !was.needed {
            show("\(s.headline): sessions wait until you do. Home has the sign-in.")
        }
        if s.phase == .waitingForCode, signInPageWanted {
            signInPageWanted = false
            Task { await openSignInPage(s) }
        }
        if !s.running {
            signInPageWanted = false
            signInByCode = false
            signInSheet = nil
            stopSignInListener()
        }
    }

    /// Opens the page to sign in on: over the app, listening on its port for the answer, when the Mac gives it and
    /// the port can be taken; else (or `codePage`) the page that shows a code, in the browser.
    func openSignInPage(_ s: ClaudeSignIn, codePage: Bool = false) async {
        if !codePage, let page = s.browserURL, await listenForSignIn(s) {
            signInSheet = page
            return
        }
        stopSignInListener()
        signInByCode = true
        if let url = s.url { UIApplication.shared.open(url) }
    }

    private func listenForSignIn(_ s: ClaudeSignIn) async -> Bool {
        guard let port = s.callbackPort, let state = s.state else { return false }
        if let l = signInListener, l.isListening, l.port == port, l.state == state { return true }
        stopSignInListener()
        let listener = SignInCallbackServer(port: port, state: state) { [weak self] query in
            Task { @MainActor in self?.signInAnswered(query) }
        }
        guard await listener.start() else { return false }
        signInListener = listener
        return true
    }

    private func stopSignInListener() {
        signInListener?.stop()
        signInListener = nil
    }

    /// The page's answer reached the phone: the Mac's `claude auth login` gets it, and says how it went.
    private func signInAnswered(_ query: String) {
        signInListener = nil
        if var s = claudeSignIn, s.running {
            s.phase = .finishing
            claudeSignIn = s
        }
        signInCall("claude.signIn.callback", jsonOf(("query", query))) { [weak self] in
            Task { await self?.loadClaudeSignIn() }
        }
    }

    /// The page over the app closed: sent on to the app by the answer, or closed by the user.
    func signInSheetEnded() { signInSheet = nil }

    private func signInCall(_ method: String, _ params: JSONObject = JSONObject(), failed: @escaping () -> Void = {}) {
        Task {
            do {
                heardClaudeSignIn(ClaudeSignIn.parse(try await call(method, params, timeout: 60)))
            } catch {
                failed()
                problem(error)
            }
        }
    }

    /// Starts `claude auth login` on the Mac; its page opens in the browser when it is ready.
    func startClaudeSignIn() {
        signInPageWanted = true
        signInByCode = false
        signInCall("claude.signIn.start") { [weak self] in self?.signInPageWanted = false }
    }

    func sendClaudeSignInCode(_ code: String) { signInCall("claude.signIn.code", jsonOf(("code", code))) }

    func cancelClaudeSignIn() {
        signInPageWanted = false
        stopSignInListener()
        signInCall("claude.signIn.cancel")
    }

    func checkClaudeSignIn() { signInCall("claude.signIn.check") }

    func dropReviewCard(_ id: String) { reviewCards.removeAll { $0.text("id") == id } }

    private func handle(_ name: String, _ data: JSONObject) {
        if let stale = CachePolicy.staleAfter(name) { cache.markStale(stale) }
        if name == "session.changed", let id = data.text("id") {
            cache.patchSession(id: id, busy: data.bool("busy"), state: data.string("state"), count: data.int("count"))
        }
        switch name {
        case "index.changed":
            refreshSoon()
        case "usage.changed":
            heardUsage(Usage.parse(data))
        case "claude.signIn.changed":
            heardClaudeSignIn(ClaudeSignIn.parse(data))
        case "app.update.progress":
            updates.event(data)
        case "projects.changed":
            Task {
                try? await connection.refreshState()
                refresh += 1
                await loadStructure()
            }
        case "review.card":
            let id = data.text("id")
            reviewCards = [data] + reviewCards.filter { $0.text("id") != id }
            show("Ready for review: \(data.string("title") ?? "a change")", action: "Review", route: .test)
            notifyIfInBackground(title: "Ready for review", body: data.string("title") ?? "A change", route: "test")
        case "test.delivery":
            if let d = Delivery.parse(data), !d.isForThisPhone { break }
            if let d = Delivery.parse(data), d.id == awaitingInstall {
                awaitingInstall = nil
                switch d.action {
                case .installLink(let u), .testFlight(let u): UIApplication.shared.open(u)
                default: break
                }
            }
            let shown = Scopes.shows(visibleScopes, data.string("scope"), unscoped: true)
            if shown { notifyIfInBackground(title: "New build to test", body: data.string("title") ?? "", route: "test") }
            if let d = Delivery.parse(data), TestBuilds.shared.arrived(self, d) { break }
            if shown { show("New \(data.string("kind") == "preview" ? "preview" : "build") to test: \(data.string("title") ?? "")", action: "Open Test", route: .test) }
        case "test.removed":
            if let id = data.text("id") { TestBuilds.shared.removed(id) }
        case "factory.changed" where data.int("questions").map({ $0 > 0 }) ?? false:
            if data["scopes"] == nil || Scopes.showsAny(visibleScopes, data.strings("scopes")) {
                notifyIfInBackground(title: "A factory needs you", body: "It has a question.", route: "factories")
            }
        default:
            if name.hasPrefix("voice.") { voice.onEvent(name, data) }
        }
        if name == "session.changed" || name == "factory.changed" { structureSoon() }
        events.send(name, data)
    }

    /// What waits changes as sessions and factories move: the tab badges follow, at most every couple of seconds.
    private func structureSoon() {
        guard structureReload == nil else { return }
        structureReload = Task {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            structureReload = nil
            await loadStructure()
        }
    }

    /// Starts talking, after asking for the microphone and speech recognition the first time.
    func startVoice() async {
        if LiveMeetingRecorder.shared.state.isLive || LiveMeetingRecorder.shared.state.starting {
            voice.notice = "A meeting is recording on this phone: it has the microphone. Stop it first."
            return
        }
        guard await SpeechListener.authorize() else {
            voice.notice = "MindWheel needs the microphone and speech recognition to talk. Allow them in Settings."
            return
        }
        await voice.begin(scope: currentScope, keylessOnly: settings.keylessOnly)
    }

    func onForeground() {
        guard !askingWhich else { return }
        connection.onForeground()
        if connection.state.isConnected {
            Task { await loadStructure() }
        }
    }
}

enum AskHandoff: Equatable {
    case text(String)
    case voice
}
