import Foundation
import Observation

/// Pairing couldn't reach the Mac at all.
public struct PairingFailed: Error, LocalizedError {
    public let problem: ConnectionProblem
    public let macName: String
    public var errorDescription: String? { problem.message(macName) }
}

/// The one WebSocket to the active Mac: tries its hosts in order, says hello with the device token, and reconnects
/// with backoff when the socket drops. `ConnectionMachine` decides what to show and how long to wait. The phone can be
/// paired with several Macs and talks to one at a time; `switchTo` moves to another.
@MainActor
@Observable
public final class RemoteConnection {
    public let rpc = RpcChannel()
    /// Writes made while the phone reconnects wait here and go out once it is back.
    public let writes = WriteQueue()

    /// Every paired Mac and which one is active, as stored.
    public private(set) var pairings: Pairings
    public private(set) var state: ConnectionState
    /// What the active Mac said last, kept while the connection is down so its scopes stay pickable.
    public private(set) var lastHello: HelloInfo?
    /// False while the system says there is no network at all.
    public private(set) var networkAvailable = true
    /// Set while the Mac restarts MindWheel on another instance the phone asked for, until it is back.
    public private(set) var switching: InstanceSwitch?
    /// Asking the active Mac's launcher to start MindWheel, and what it said.
    public private(set) var launch: LaunchState = .idle
    /// Restarting MindWheel on the active Mac from the phone, and how it went; see `restartMac`.
    public private(set) var restart: RestartState = .idle
    /// Moves on each time a try to connect is over without getting in: the overlay's "Trying…" ends with it.
    public private(set) var tries = 0

    /// Sent with `pair` and `hello` so the Mac sends this phone only what it can use.
    public var platform = "ios"
    /// Extra `hello` params (the app version).
    public var helloExtras = JSONObject()

    @ObservationIgnored private let store: PairingStore
    @ObservationIgnored private let opener: SocketOpener
    @ObservationIgnored private let hostTimeout: TimeInterval
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var link: Link?
    @ObservationIgnored private let wake = Wake()
    @ObservationIgnored private var machine: ConnectionMachine?
    @ObservationIgnored private let launcher: MacLauncher
    /// The launcher said MindWheel runs, yet it doesn't take the connection: it may be stuck. Until it connects.
    @ObservationIgnored private var startSaidRunning = false
    /// Counts the `hello`s that got through, so a restart can tell a new connection from the one it began on.
    @ObservationIgnored private var hellos = 0
    @ObservationIgnored private var checkingAlive = false
    /// The user said not now to starting MindWheel on the Mac; until it connects again.
    @ObservationIgnored private var declined = false
    /// The next try shows itself (the user asked to connect) even while MindWheel is known to be closed.
    @ObservationIgnored private var loud = false
    /// The link was dropped on purpose because it stopped answering: the next try goes at once, with no backoff.
    @ObservationIgnored private var quick = false

    public init(store: PairingStore, opener: SocketOpener = URLSessionSocketOpener(), launcher: MacLauncher = MacLauncher(),
                hostTimeout: TimeInterval = 4, now: @escaping () -> Date = Date.init) {
        self.store = store
        self.opener = opener
        self.launcher = launcher
        self.hostTimeout = hostTimeout
        self.now = now
        let p = store.loadPairings()
        pairings = p
        state = p.active.map { .connecting(macName: $0.macName, host: nil, attempt: 0, wasConnected: false) } ?? .notPaired
    }

    public var active: StoredPairing? { pairings.active }
    public var hello: HelloInfo? { state.hello }
    public var pairedMacName: String? { active?.macName }

    private func setState(_ s: ConnectionState) {
        state = s
        switch s {
        case .connected: if rpc.isOpen { writes.release() }
        case .unauthorized, .notPaired: writes.release(false)
        default: break
        }
    }

    private func save(_ p: Pairings) {
        store.savePairings(p)
        pairings = p
    }

    public func start() {
        if let loop, !loop.isCancelled { return }
        guard let pairing = active else { setState(.notPaired); return }
        loop = Task { @MainActor [weak self] in await self?.runLoop(pairing) }
    }

    public func stop() {
        loop?.cancel()
        loop = nil
        wake.wake()
        closeLink()
    }

    /// The Mac said it restarts MindWheel on the instance `id` (`name`): the connection is about to close. Until the next
    /// `hello` the phone says it is switching rather than that it can't reach the Mac.
    public func instanceSwitching(id: String?, name: String) {
        let s = InstanceSwitch(id: id, name: name, since: now())
        switching = s
        machine?.reset()
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(ConnectionTiming.switchPatience * 1_000_000_000))
            if self?.switching == s { self?.switching = nil }
        }
    }

    /// Starts MindWheel on the active Mac: first just connects, in case it was opened there meanwhile; only then asks
    /// the Mac's launcher to open it, and keeps trying while it starts.
    public func startMac() {
        guard let pairing = active, let port = pairing.launcherPort else { return }
        if case .asking = launch { return }
        launch = .asking(macName: pairing.macName)
        declined = false
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.machine?.reset()
            self.loud = true
            self.retryNow()
            if await self.awaitConnected(timeout: 3) {
                self.launch = .idle
                return
            }
            let result = await self.launcher.start(hosts: pairing.orderedHosts, port: port, token: pairing.token)
            guard self.active?.isMac(pairing.fingerprint) == true else { return }
            if result == .running { self.startSaidRunning = true }
            guard result.ok else {
                self.launch = .failed(macName: pairing.macName, result: result)
                return
            }
            let starting = LaunchState.starting(macName: pairing.macName, wasRunning: result == .running, since: self.now())
            self.launch = starting
            self.machine?.reset()
            self.retryNow()
            try? await Task.sleep(nanoseconds: UInt64(ConnectionTiming.startPatience * 1_000_000_000))
            if self.launch == starting { self.launch = .idle }
        }
    }

    /// The user doesn't want MindWheel started on the Mac now: a plain disconnected state, still checking quietly.
    public func declineStart() {
        declined = true
        if case let .macClosed(n, c, _, na) = state { setState(.macClosed(macName: n, canStart: c, declined: true, notAnswering: na)) }
    }

    /// Connect now, for when MindWheel was opened on the Mac by hand: the try shows itself.
    public func connectNow() {
        machine?.reset()
        loud = true
        retryNow()
    }

    public func dismissLaunch() {
        if case .failed = launch { launch = .idle }
    }

    /// Restarts MindWheel on the active Mac: `app.restart` while it answers (`force` even with changes not saved there),
    /// else the Mac's launcher (`RESTART`), else it says to restart it on the Mac. While it restarts the phone says so,
    /// reconnects by itself, and gives up after a minute.
    public func restartMac(force: Bool = false) {
        guard let pairing = active, !restart.busy else { return }
        restart = .asking(macName: pairing.macName)
        Task { @MainActor [weak self] in
            guard let self else { return }
            let answer = await self.askAppToRestart(force: force)
            guard self.active?.isMac(pairing.fingerprint) == true else { return }
            let begun = self.hellos
            let fresh = self.pairings.find(pairing.fingerprint) ?? pairing
            var step = RestartFlow.afterApp(answer, hasLauncher: fresh.launcherPort != nil, mac: fresh.macName)
            if step == .useLauncher, let port = fresh.launcherPort {
                let result = await self.launcher.restart(hosts: fresh.orderedHosts, port: port, token: fresh.token)
                guard self.active?.isMac(pairing.fingerprint) == true else { return }
                step = RestartFlow.afterLauncher(result, mac: fresh.macName)
                if result.ok, self.hellos == begun, self.state.isConnected { self.closeLink() }
            }
            switch step {
            case .reconnect: self.awaitRestart(mac: fresh.macName, begun: begun)
            case .askForce(let reason): self.restart = .unsaved(macName: fresh.macName, reason: reason)
            case .explain(let message): self.restart = .failed(macName: fresh.macName, message: message)
            case .useLauncher: self.restart = .idle
            }
        }
    }

    private func askAppToRestart(force: Bool) async -> AppRestartAnswer {
        guard state.isConnected, rpc.isOpen else { return .noAnswer }
        do {
            return AppRestartAnswer.parse(try await rpc.call("app.restart", jsonOf(("force", force ? true : nil)),
                                                             timeout: ConnectionTiming.appRestartTimeout))
        } catch let e as RemoteError {
            return AppRestartAnswer.from(e, wasOpen: true)
        } catch {
            return .noAnswer
        }
    }

    /// `begun`: `hellos` when the restart began; a later one means MindWheel is back.
    private func awaitRestart(mac: String, begun: Int) {
        if hellos != begun && state.isConnected { restarted(mac); return }
        let r = RestartState.restarting(macName: mac, since: now())
        restart = r
        machine?.reset()
        declined = false
        loud = true
        retryNow()
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(ConnectionTiming.switchPatience * 1_000_000_000))
            guard let self, self.restart == r else { return }
            if self.hellos != begun && self.state.isConnected { self.restarted(mac) }
            else { self.restart = .failed(macName: mac, message: RestartFlow.gaveUp(mac: mac, neverLeft: self.hellos == begun && self.state.isConnected)) }
        }
    }

    private func restarted(_ mac: String) {
        let done = RestartState.done(macName: mac)
        restart = done
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(ConnectionTiming.restartedNotice * 1_000_000_000))
            if self?.restart == done { self?.restart = .idle }
        }
    }

    /// Clears what restarting said (a reason to confirm, a failure, that it is back).
    public func dismissRestart() {
        switch restart {
        case .unsaved, .failed, .done: restart = .idle
        default: break
        }
    }

    /// A request got no answer in time. The Mac may only be busy, so that alone never drops the connection: the
    /// socket is pinged, and only missed pongs reconnect.
    public func checkResponsive() {
        Task { @MainActor [weak self] in await self?.check(.slowAnswer) }
    }

    /// Try again now instead of waiting out the backoff. Does nothing while connected.
    public func retryNow() {
        switch state {
        case .unauthorized, .connected: return
        default:
            if loop == nil { start() } else { wake.wake() }
        }
    }

    /// The app came to the foreground: start the backoff over and try now. A socket left over from the background is
    /// pinged; if it doesn't answer at once the phone reconnects quietly, and the screens keep showing what they had.
    public func onForeground() {
        machine?.reset()
        retryNow()
        if state.isConnected { Task { await check(.foreground) } }
    }

    public func onNetworkChanged(available: Bool) {
        networkAvailable = available
        guard available else { return }
        machine?.reset()
        if state.isConnected { Task { await check(.networkChanged) } } else { retryNow() }
    }

    /// Pings the socket; when the pongs don't come, drops it and connects again at once.
    public func check(_ why: LinkCheck) async {
        guard state.isConnected, !checkingAlive, let l = link, let socket = l.socket else { return }
        checkingAlive = true
        defer { checkingAlive = false }
        for _ in 0..<why.pings {
            if await socket.ping(timeout: why.pongWait) { return }
            if link !== l { return }
        }
        guard link === l else { return }
        reconnectNow()
    }

    /// Drops a link that stopped answering and tries again at once, with no backoff and no launcher check.
    public func reconnectNow() {
        guard link != nil else { retryNow(); return }
        machine?.reset()
        quick = true
        closeLink()
    }

    /// Waits for the connection for a write: in the order writes were made, for up to `WriteQueue.patience`.
    public func awaitConnectedForWrite() async -> Bool {
        if state.isConnected, rpc.isOpen { return true }
        switch state {
        case .notPaired, .unauthorized: return false
        default: break
        }
        retryNow()
        return await writes.wait()
    }

    /// Waits up to `timeout` for a connection; false when there is none by then.
    public func awaitConnected(timeout: TimeInterval) async -> Bool {
        if state.isConnected, rpc.isOpen { return true }
        retryNow()
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            switch state {
            case .connected: if rpc.isOpen { return true }
            case .notPaired, .unauthorized: return false
            default: break
            }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        return state.isConnected && rpc.isOpen
    }

    /// Disconnects from the active Mac and connects to `fingerprint`, a paired one.
    public func switchTo(_ fingerprint: String) {
        guard let target = pairings.find(fingerprint) else { return }
        if active?.isMac(fingerprint) == true, loop != nil { return }
        stop()
        save(pairings.activate(target.fingerprint))
        restartForActive()
    }

    /// Makes `fingerprint` the active Mac without connecting yet (Which MindWheel? is still open).
    public func choose(_ fingerprint: String) {
        guard let target = pairings.find(fingerprint) else { return }
        stop()
        save(pairings.activate(target.fingerprint))
        restartForActive(connect: false)
    }

    /// Forgets a paired Mac. When it was the active one, the phone moves on to another, or back to pairing.
    public func remove(_ fingerprint: String) {
        let wasActive = active?.isMac(fingerprint) == true
        if wasActive { stop() }
        save(pairings.removed(fingerprint))
        if wasActive { restartForActive() }
    }

    /// The phone's own scope on the active Mac.
    public func setScope(_ scopeId: String?) {
        guard let a = active, a.scope != scopeId else { return }
        save(pairings.updated(a.fingerprint) { $0.scope = scopeId })
    }

    private func restartForActive(connect: Bool = true) {
        machine = nil
        lastHello = nil
        switching = nil
        launch = .idle
        restart = .idle
        startSaidRunning = false
        declined = false
        let next = active
        setState(next.map { .connecting(macName: $0.macName, host: nil, attempt: 0, wasConnected: false) } ?? .notPaired)
        if next != nil && connect { start() }
    }

    public func refreshState() async throws {
        guard case let .connected(name, host, _) = state else { return }
        let info = HelloInfo.parse(try await rpc.call("state"))
        guard case .connected = state else { return }
        lastHello = info
        setState(.connected(macName: name, host: host, hello: info))
    }

    /// Pairs with the code shown on the Mac, stores what's needed to come back, and connects to it. Other paired Macs
    /// stay; pairing one of them again replaces its entry. When pairing fails, the phone goes back to the Mac it had.
    @discardableResult
    public func pair(_ invite: PairingInvite, code: String, deviceName: String) async throws -> StoredPairing {
        var shut: ConnectionState?
        if case .unauthorized = state { shut = state }
        stop()
        if active != nil, shut == nil { setState(.connecting(macName: invite.name, host: nil, attempt: 0, wasConnected: false)) }
        var paired = false
        defer {
            closeLink()
            if paired {
                restartForActive()
            } else if let shut {
                setState(shut)
            } else if active != nil {
                machine = nil
                start()
            }
        }
        var problems: [ConnectionProblem] = []
        guard let opened = await openFirst(invite.hosts, port: invite.port, pin: invite.fingerprint, problems: &problems, report: nil) else {
            throw PairingFailed(problem: ConnectionProblem.mostTelling(problems) ?? ConnectionProblem(.timeout), macName: invite.name)
        }
        let r = try await rpc.call("pair", jsonOf(("code", code.trimmingCharacters(in: .whitespaces)), ("name", deviceName), ("platform", platform)), timeout: 15)
        guard let token = r.string("token"), !token.isEmpty else { throw RemoteError(ErrorCode.failed, "The Mac didn't send a device token.") }
        let p = StoredPairing(macName: invite.name, hosts: invite.hosts, port: invite.port, fingerprint: invite.fingerprint, token: token, lastHost: opened.host)
        save(pairings.paired(p))
        paired = true
        return p
    }

    private func runLoop(_ initial: StoredPairing) async {
        let m: ConnectionMachine
        if let existing = machine, existing.macName == initial.macName { m = existing } else { m = ConnectionMachine(macName: initial.macName); machine = m }
        while !Task.isCancelled {
            let pairing = pairings.find(initial.fingerprint) ?? initial
            var problem: ConnectionProblem
            var quiet = false
            if case .macClosed = state, !loud { quiet = true }
            loud = false
            if !networkAvailable {
                problem = ConnectionProblem(.noNetwork)
            } else {
                if !quiet { setState(m.trying(pairing.lastHost)) }
                var problems: [ConnectionProblem] = []
                let report: ((String) -> Void)? = quiet ? nil : { [weak self] host in self?.setState(m.trying(host)) }
                let opened = await openFirst(pairing.orderedHosts, port: pairing.port, pin: pairing.fingerprint, problems: &problems, report: report)
                if Task.isCancelled { closeLink(); return }
                if let (l, host) = opened.map({ ($0.link, $0.host) }) {
                    do {
                        var params = helloExtras
                        params["token"] = .string(pairing.token)
                        params["platform"] = .string(platform)
                        let hello = try await rpc.call("hello", params, timeout: 10)
                        let info = HelloInfo.parse(hello)
                        if let known = pairings.find(pairing.fingerprint) {
                            let next = known.afterHello(host: host, name: hello.string("name"), info: info, now: now())
                            if next != known { save(pairings.updated(pairing.fingerprint) { $0 = next }) }
                        }
                        switching = nil
                        launch = .idle
                        lastHello = info
                        declined = false
                        startSaidRunning = false
                        hellos += 1
                        if case .restarting = restart { restarted(pairing.macName) }
                        setState(m.connected(host: host, hello: info))
                        await l.closed.wait()
                        if Task.isCancelled { return }
                        problems.append(ConnectionProblem(.dropped))
                    } catch let e as RemoteError {
                        if e.isUnauthorized {
                            closeLink()
                            setState(.unauthorized(message: "\(pairing.macName) doesn't know this phone any more. Pair again to connect."))
                            loop = nil
                            return
                        }
                        problems.append(e.code == ErrorCode.timeout ? ConnectionProblem(.notAnswering) : ConnectionProblem(.other, e.userMessage))
                    } catch {
                        problems.append(ConnectionProblem.from(error))
                    }
                    problem = problems.last ?? ConnectionProblem(.dropped)
                } else {
                    problem = ConnectionProblem.mostTelling(problems) ?? ConnectionProblem(.timeout)
                }
            }
            closeLink()
            tries += 1
            if Task.isCancelled { return }
            if quick {
                quick = false
                m.reset()
                continue
            }
            let current = pairings.find(initial.fingerprint) ?? pairing
            var greets = false
            if problem.kind != .refused, let port = current.launcherPort, networkAvailable, !problem.needsUser {
                greets = await launcher.awake(hosts: current.orderedHosts, port: port)
                if Task.isCancelled { return }
            }
            var restarting = false
            if case .restarting = restart { restarting = true }
            if networkAvailable && mindwheelClosed(problem, launcherGreets: greets) {
                m.reset()
                let notAnswering = (greets && problem.kind == .timeout) || startSaidRunning
                setState(.macClosed(macName: current.macName, canStart: current.launcherPort != nil, declined: declined, notAnswering: notAnswering))
                var starting = restarting
                if case .starting = launch { starting = true }
                await wake.sleep(starting ? 2 : ConnectionTiming.closedRecheck)
                continue
            }
            let (st, delay) = m.failed(problem, now: now())
            setState(st)
            await wake.sleep(restarting ? min(delay, 2) : delay)
        }
    }

    private func openFirst(_ hosts: [String], port: Int, pin: String, problems: inout [ConnectionProblem],
                           report: ((String) -> Void)?) async -> (link: Link, host: String)? {
        for host in hosts {
            if Task.isCancelled { return nil }
            report?(host)
            let l = Link()
            link = l
            do {
                let socket = try await opener.open(host: host, port: port, pin: pin, timeout: hostTimeout, events: SocketEvents(
                    text: { [weak self, weak l] t in if let l, self?.link === l { self?.rpc.onText(t) } },
                    data: { [weak self, weak l] d in if let l, self?.link === l { self?.rpc.onBinary(d) } },
                    closed: { [weak self, weak l] _ in
                        guard let l else { return }
                        if self?.link === l { self?.rpc.failAll() }
                        l.closed.fire()
                    }))
                guard link === l else { socket.close(); return nil }
                l.socket = socket
                rpc.sender = { [weak socket] text in socket?.send(text) ?? false }
                rpc.binarySender = { [weak socket] data in socket?.send(data) ?? false }
                return (l, host)
            } catch {
                problems.append(ConnectionProblem.from(error))
                if link === l { link = nil }
            }
        }
        return nil
    }

    private func closeLink() {
        guard let l = link else { return }
        link = nil
        rpc.failAll()
        l.socket?.close()
        l.closed.fire()
    }

    @MainActor
    final class Link {
        var socket: SocketLink?
        let closed = Signal()
    }
}
