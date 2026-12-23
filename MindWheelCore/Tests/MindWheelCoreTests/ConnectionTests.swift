import XCTest
@testable import MindWheelCore

final class ConnectionMachineTests: XCTestCase {
    let hello = HelloInfo(name: "Studio")
    let timeout = ConnectionProblem(.timeout)
    let t0 = Date(timeIntervalSince1970: 0)

    func testFirstTryIsQuietConnecting() {
        XCTAssertEqual(ConnectionMachine(macName: "Studio").trying(nil), .connecting(macName: "Studio", host: nil, attempt: 0, wasConnected: false))
    }

    func testBackoffThenUnreachableAfterFourTries() {
        let m = ConnectionMachine(macName: "Studio")
        let (s1, d1) = m.failed(timeout, now: t0)
        XCTAssertEqual(d1, 1)
        XCTAssertEqual(s1, .reconnecting(macName: "Studio", problem: timeout, attempt: 1, retryAt: t0.addingTimeInterval(1), wasConnected: false))
        XCTAssertEqual(m.failed(timeout, now: t0).1, 2)
        XCTAssertEqual(m.failed(timeout, now: t0).1, 4)
        let (s4, d4) = m.failed(timeout, now: t0)
        XCTAssertEqual(d4, 8)
        guard case .unreachable(_, _, 4, _) = s4 else { return XCTFail("\(s4)") }
        var last: TimeInterval = 0
        for _ in 0..<20 { last = m.failed(timeout, now: t0).1 }
        XCTAssertEqual(last, 30)
    }

    func testConnectingResetsAndRemembersItWasConnected() {
        let m = ConnectionMachine(macName: "Studio")
        _ = m.failed(timeout, now: t0)
        XCTAssertEqual(m.connected(host: "10.0.0.2", hello: hello), .connected(macName: "Studio", host: "10.0.0.2", hello: hello))
        let (s, d) = m.failed(ConnectionProblem(.dropped), now: t0)
        XCTAssertEqual(d, 1)
        guard case .reconnecting(_, _, _, _, true) = s else { return XCTFail() }
    }

    func testOfflineAndCertificateAreToldAtOnce() {
        let m = ConnectionMachine(macName: "Studio")
        guard case .unreachable = m.failed(ConnectionProblem(.noNetwork), now: t0).0 else { return XCTFail() }
        m.reset()
        let (s, d) = m.failed(ConnectionProblem(.certificate), now: t0)
        guard case .unreachable = s else { return XCTFail() }
        XCTAssertEqual(d, 30)
    }

    func testProblemsFromErrors() {
        XCTAssertEqual(ConnectionProblem.from(URLError(.cannotConnectToHost)).kind, .refused)
        XCTAssertEqual(ConnectionProblem.from(URLError(.timedOut)).kind, .timeout)
        XCTAssertEqual(ConnectionProblem.from(URLError(.cannotFindHost)).kind, .notFound)
        XCTAssertEqual(ConnectionProblem.from(URLError(.notConnectedToInternet)).kind, .noNetwork)
        XCTAssertEqual(ConnectionProblem.from(PinMismatch()).kind, .certificate)
        XCTAssertEqual(ConnectionProblem.mostTelling([ConnectionProblem(.timeout), ConnectionProblem(.refused), ConnectionProblem(.notFound)])?.kind, .refused)
        XCTAssertTrue(ConnectionProblem(.certificate).tips("Studio").first!.contains("pair again"))
    }
}

/// A Mac that answers on some hosts, refuses on others, and can be told to drop the socket.
@MainActor
final class FakeMac: SocketOpener {
    var reachable: Set<String> = []
    var refusing: Set<String> = []
    var wrongCertificate = false
    var unauthorized = false
    var opened: [String] = []
    var requests: [(method: String, params: JSONObject)] = []
    /// Methods it takes but never answers, as a Mac whose main thread is busy.
    var silent: Set<String> = []
    /// Whether its socket answers pings: false is a link that died without saying so.
    var pongs = true
    var pings = 0
    private(set) var current: FakeSocket?

    func open(host: String, port: Int, pin: String, timeout: TimeInterval, events: SocketEvents) async throws -> SocketLink {
        opened.append(host)
        if wrongCertificate { throw PinMismatch() }
        if refusing.contains(host) { throw URLError(.cannotConnectToHost) }
        guard reachable.contains(host) else { throw URLError(.timedOut) }
        let s = FakeSocket(mac: self, events: events)
        current = s
        return s
    }

    func answer(_ text: String) {
        guard case let .request(id, method, params)? = RemoteMessage.decode(text) else { return }
        requests.append((method, params))
        if silent.contains(method) { return }
        let reply: RemoteMessage
        switch method {
        case "hello" where unauthorized: reply = .failure(id: id, code: "unauthorized", message: "Pair again.")
        case "hello", "state": reply = .response(id: id, result: .object(jsonOf(("name", "Studio"), ("scope", "acme"))))
        case "pair": reply = .response(id: id, result: .object(jsonOf(("token", "tok-1"))))
        case "session.send": reply = .response(id: id, result: .object(jsonOf(("sent", true))))
        default: reply = .failure(id: id, code: "unknown_method", message: "")
        }
        let s = current
        Task { @MainActor in s?.events.text(reply.encoded) }
    }

    func drop() {
        let s = current
        current = nil
        s?.closedByMac()
    }
}

@MainActor
final class FakeSocket: SocketLink {
    let mac: FakeMac
    let events: SocketEvents
    var closed = false

    init(mac: FakeMac, events: SocketEvents) {
        self.mac = mac
        self.events = events
    }

    func send(_ text: String) -> Bool {
        guard !closed else { return false }
        mac.answer(text)
        return true
    }

    func send(_ data: Data) -> Bool { !closed }

    func close() { closed = true }

    func ping(timeout: TimeInterval) async -> Bool {
        mac.pings += 1
        return !closed && mac.pongs
    }

    func closedByMac() {
        closed = true
        events.closed(URLError(.networkConnectionLost))
    }
}

@MainActor
final class RemoteConnectionTests: XCTestCase {
    let fp = String(repeating: "ab", count: 32)

    func paired(_ hosts: [String] = ["192.168.1.5", "100.64.0.2"]) -> PairingStore {
        let store = PairingStore(secrets: MemorySecretStore(), plain: MemoryPlainStore())
        store.savePairings(Pairings().paired(StoredPairing(macName: "Studio", hosts: hosts, port: 7878, fingerprint: fp, token: "tok")))
        return store
    }

    func waitFor(_ what: String = "", timeout: TimeInterval = 3, _ condition: @escaping () -> Bool) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline { try? await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertTrue(condition(), "timed out waiting \(what)")
    }

    func testTriesHostsInOrderAndRemembersTheOneThatAnswered() async {
        let mac = FakeMac()
        mac.reachable = ["100.64.0.2"]
        let store = paired()
        let c = RemoteConnection(store: store, opener: mac)
        c.start()
        await waitFor { c.state.isConnected }
        XCTAssertEqual(mac.opened, ["192.168.1.5", "100.64.0.2"])
        XCTAssertEqual(mac.requests.first?.method, "hello")
        XCTAssertEqual(mac.requests.first?.params.string("token"), "tok")
        XCTAssertEqual(mac.requests.first?.params.string("platform"), "ios")
        XCTAssertEqual(store.loadPairings().active?.lastHost, "100.64.0.2")
        XCTAssertEqual(c.lastHello?.scope, "acme")
        c.stop()

        mac.opened = []
        let again = RemoteConnection(store: store, opener: mac)
        again.start()
        await waitFor { again.state.isConnected }
        XCTAssertEqual(mac.opened, ["100.64.0.2"])
        again.stop()
    }

    func testEachTryThatDoesntGetInIsCounted() async {
        let mac = FakeMac()
        let c = RemoteConnection(store: paired(), opener: mac)
        XCTAssertEqual(c.tries, 0)
        c.start()
        await waitFor("a try over") { c.tries >= 1 }
        let after = c.tries
        mac.reachable = ["192.168.1.5"]
        c.connectNow()
        await waitFor { c.state.isConnected }
        XCTAssertEqual(c.tries, after, "getting in ends no try")
        mac.drop()
        await waitFor("the drop counted") { c.tries == after + 1 }
        c.stop()
    }

    func testReconnectsAfterTheSocketDrops() async {
        let mac = FakeMac()
        mac.reachable = ["192.168.1.5"]
        let c = RemoteConnection(store: paired(), opener: mac)
        c.start()
        await waitFor { c.state.isConnected }
        mac.drop()
        await waitFor("reconnecting") { if case .reconnecting(_, _, _, _, true) = c.state { return true }; return false }
        c.retryNow()
        await waitFor("connected again") { c.state.isConnected }
        XCTAssertEqual(mac.requests.filter { $0.method == "hello" }.count, 2)
        c.stop()
    }

    func testUnreachableMacSaysWhyAndRecoversWhenTheNetworkComesBack() async {
        let mac = FakeMac()
        mac.refusing = ["192.168.1.5", "100.64.0.2"]
        let c = RemoteConnection(store: paired(), opener: mac)
        c.start()
        await waitFor("closed") { c.state == .macClosed(macName: "Studio", canStart: false, declined: false, notAnswering: false) }
        c.onNetworkChanged(available: false)
        c.retryNow()
        await waitFor { if case let .unreachable(_, p, _, _) = c.state { return p.kind == .noNetwork }; return false }
        mac.refusing = []
        mac.reachable = ["192.168.1.5"]
        c.onNetworkChanged(available: true)
        await waitFor { c.state.isConnected }
        c.stop()
    }

    func testCertificateChangeIsUnreachableAtOnce() async {
        let mac = FakeMac()
        mac.wrongCertificate = true
        let c = RemoteConnection(store: paired(), opener: mac)
        c.start()
        await waitFor { if case let .unreachable(_, p, 1, _) = c.state { return p.kind == .certificate }; return false }
        c.stop()
    }

    func testRemovedPhoneGoesBackToPairing() async {
        let mac = FakeMac()
        mac.reachable = ["192.168.1.5"]
        mac.unauthorized = true
        let c = RemoteConnection(store: paired(), opener: mac)
        c.start()
        await waitFor { if case .unauthorized = c.state { return true }; return false }
        c.retryNow()
        try? await Task.sleep(nanoseconds: 50_000_000)
        guard case .unauthorized = c.state else { return XCTFail() }
    }

    func testCallsWaitForTheConnection() async {
        let mac = FakeMac()
        let c = RemoteConnection(store: paired(), opener: mac)
        c.start()
        let early = await c.awaitConnected(timeout: 0.2)
        XCTAssertFalse(early)
        mac.reachable = ["192.168.1.5"]
        c.retryNow()
        let ok = await c.awaitConnected(timeout: 3)
        XCTAssertTrue(ok)
        let state = try? await c.rpc.call("state")
        XCTAssertEqual(state?.string("name"), "Studio")
        c.stop()
    }

    func testPairingStoresTheTokenAndConnects() async throws {
        let mac = FakeMac()
        mac.reachable = ["10.0.0.9"]
        let store = PairingStore(secrets: MemorySecretStore(), plain: MemoryPlainStore())
        let c = RemoteConnection(store: store, opener: mac)
        XCTAssertEqual(c.state, .notPaired)
        let invite = PairingInvite(hosts: ["10.0.0.9"], port: 7878, fingerprint: fp, code: "123456", name: "Studio")
        let p = try await c.pair(invite, code: "123456", deviceName: "iPhone 17 Pro")
        XCTAssertEqual(p.token, "tok-1")
        let pair = mac.requests.first { $0.method == "pair" }
        XCTAssertEqual(pair?.params.string("name"), "iPhone 17 Pro")
        XCTAssertEqual(pair?.params.string("platform"), "ios")
        XCTAssertEqual(store.loadPairings().active?.token, "tok-1")
        await waitFor { c.state.isConnected }
        c.stop()
    }

    func testPairingAnUnreachableMacSaysWhy() async {
        let mac = FakeMac()
        let c = RemoteConnection(store: PairingStore(secrets: MemorySecretStore(), plain: MemoryPlainStore()), opener: mac)
        let invite = PairingInvite(hosts: ["10.0.0.9"], port: 7878, fingerprint: fp, code: "1", name: "Studio")
        do {
            try await c.pair(invite, code: "1", deviceName: "iPhone")
            XCTFail()
        } catch let e as PairingFailed {
            XCTAssertEqual(e.problem.kind, .timeout)
        } catch { XCTFail("\(error)") }
        XCTAssertEqual(c.state, .notPaired)
    }
}

final class PairingsTests: XCTestCase {
    func p(_ name: String, _ fp: String, scope: String? = nil) -> StoredPairing {
        StoredPairing(macName: name, hosts: ["h"], port: 7878, fingerprint: fp, token: "t-\(name)", scope: scope)
    }

    func testPairingTheSameMacAgainReplacesItAndKeepsTheScope() {
        let a = Pairings().paired(p("A", "aa", scope: "acme")).paired(p("B", "bb"))
        XCTAssertEqual(a.active?.macName, "B")
        let again = a.paired(p("A2", "AA"))
        XCTAssertEqual(again.macs.count, 2)
        XCTAssertEqual(again.active?.macName, "A2")
        XCTAssertEqual(again.active?.scope, "acme")
    }

    func testRemovingTheActiveMacMovesOn() {
        let all = Pairings().paired(p("A", "aa")).paired(p("B", "bb")).paired(p("C", "cc")).activate("bb")
        XCTAssertEqual(all.removed("bb").active?.macName, "C")
        XCTAssertEqual(all.removed("aa").active?.macName, "B")
        XCTAssertTrue(Pairings().paired(p("A", "aa")).removed("aa").isEmpty)
    }

    func testStoreKeepsPairingsInSecretsAndSettingsApart() {
        let secrets = MemorySecretStore()
        let plain = MemoryPlainStore()
        let store = PairingStore(secrets: secrets, plain: plain)
        store.savePairings(Pairings().paired(p("A", "aa")))
        var s = AppSettings()
        s.mode = "build"
        store.saveSettings(s)
        XCTAssertEqual(store.loadPairings().active?.token, "t-A")
        XCTAssertEqual(store.loadSettings().mode, "build")
        XCTAssertFalse(plain.items.values.joined().contains("t-A"), "the token never goes to plain storage")
        XCTAssertNotNil(secrets.items[PairingStore.pairingsEntry])
    }

    func testOrderedHostsTryTheLastOneFirst() {
        var m = StoredPairing(macName: "A", hosts: ["a", "b", "c"], port: 1, fingerprint: "f", token: "t")
        m.lastHost = "b"
        XCTAssertEqual(m.orderedHosts, ["b", "a", "c"])
    }

    func testScopesResolveAndGroup() {
        let scopes = [Scope(id: "android", title: "Android", project: "go", projectTitle: "Acme Go"),
                      Scope(id: "go", title: "Overview", project: "go", projectTitle: "Acme Go", wide: true),
                      Scope(id: "home", title: "Home")]
        XCTAssertEqual(Scopes.grouped(scopes).map(\.title), ["Acme Go", nil])
        XCTAssertEqual(Scopes.grouped(scopes).first?.scopes.first?.id, "go")
        XCTAssertEqual(Scopes.resolve(chosen: "android", macCurrent: "home", scopes: scopes), "android")
        XCTAssertEqual(Scopes.resolve(chosen: "gone", macCurrent: "home", scopes: scopes), "home")
        XCTAssertEqual(Scopes.resolve(chosen: "x", macCurrent: nil, scopes: nil), "x")
        XCTAssertEqual(Scopes.label(scopes[0]), "Acme Go · Android")
    }
}

/// What drops the connection and what doesn't: only a closed socket or missed pongs do; a slow answer never does.
@MainActor
final class ConnectionStateMachineTests: XCTestCase {
    let fp = String(repeating: "ab", count: 32)

    func connected(_ mac: FakeMac) async -> RemoteConnection {
        mac.reachable = ["192.168.1.5"]
        let store = PairingStore(secrets: MemorySecretStore(), plain: MemoryPlainStore())
        store.savePairings(Pairings().paired(StoredPairing(macName: "Studio", hosts: ["192.168.1.5"], port: 7878, fingerprint: fp, token: "tok")))
        let c = RemoteConnection(store: store, opener: mac)
        c.start()
        await waitFor { c.state.isConnected }
        return c
    }

    func waitFor(_ what: String = "", timeout: TimeInterval = 3, _ condition: @escaping () -> Bool) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline { try? await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertTrue(condition(), "timed out waiting \(what)")
    }

    func hellos(_ mac: FakeMac) -> Int { mac.requests.filter { $0.method == "hello" }.count }

    func testASlowRequestIsNotALostConnection() async {
        let mac = FakeMac()
        let c = await connected(mac)
        mac.silent = ["factory.board"]
        do {
            _ = try await c.rpc.call("factory.board", timeout: 0.1)
            XCTFail("it should time out")
        } catch let e as RemoteError {
            XCTAssertEqual(e.code, ErrorCode.timeout)
        } catch { XCTFail("\(error)") }
        c.checkResponsive()
        await waitFor("two pings") { mac.pings >= 1 }
        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertTrue(c.state.isConnected, "the Mac answers pings, so it is only busy")
        XCTAssertEqual(hellos(mac), 1, "no reconnect")
        XCTAssertFalse(mac.current?.closed ?? true)
        c.stop()
    }

    func testMissedPongsReconnectAtOnceWithoutBackoff() async {
        let mac = FakeMac()
        let c = await connected(mac)
        mac.pongs = false
        let began = Date()
        c.checkResponsive()
        await waitFor("reconnected") { self.hellos(mac) == 2 && c.state.isConnected }
        XCTAssertEqual(mac.pings, LinkCheck.slowAnswer.pings, "two missed pongs before it gives the link up")
        XCTAssertLessThan(Date().timeIntervalSince(began), 0.9, "no backoff before the new try")
        c.stop()
    }

    func testComingBackFromTheBackgroundReconnectsQuietly() async {
        let mac = FakeMac()
        let c = await connected(mac)
        var seen: [ConnectionState] = []
        mac.pongs = false
        c.onForeground()
        let deadline = Date().addingTimeInterval(2)
        while hellos(mac) < 2 && Date() < deadline {
            if seen.last != c.state { seen.append(c.state) }
            try? await Task.sleep(nanoseconds: 2_000_000)
        }
        await waitFor("connected again") { c.state.isConnected && self.hellos(mac) == 2 }
        XCTAssertEqual(mac.pings, 1, "one quick ping")
        XCTAssertFalse(seen.contains { if case .reconnecting = $0 { return true }; if case .unreachable = $0 { return true }; return false },
                       "never a failure to show: \(seen)")
        var overlay = OfflineOverlay()
        let t0 = Date()
        overlay.update(connected: false, now: t0)
        overlay.update(connected: true, now: t0.addingTimeInterval(0.5))
        XCTAssertEqual(overlay.appearances, 0)
        c.stop()
    }

    func testALiveLinkStaysAfterTheBackground() async {
        let mac = FakeMac()
        let c = await connected(mac)
        c.onForeground()
        await waitFor("pinged") { mac.pings == 1 }
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertTrue(c.state.isConnected)
        XCTAssertEqual(hellos(mac), 1)
        c.stop()
    }

    func testWritesWaitForTheReconnectAndGoOnceInOrder() async {
        let mac = FakeMac()
        let c = await connected(mac)
        mac.reachable = []
        mac.drop()
        await waitFor("down") { !c.state.isConnected }
        var answers: [String] = []
        for text in ["one", "two", "three"] {
            Task { @MainActor in
                guard await c.awaitConnectedForWrite() else { return answers.append("gave up") }
                let r = try? await c.rpc.call("session.send", jsonOf(("id", "s1"), ("text", text)))
                answers.append(r?.bool("sent") == true ? text : "failed")
            }
            await Task.yield()
        }
        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(c.writes.count, 3, "queued while reconnecting, not failed")
        mac.reachable = ["192.168.1.5"]
        c.retryNow()
        await waitFor("sent") { answers.count == 3 }
        XCTAssertEqual(answers, ["one", "two", "three"])
        XCTAssertEqual(mac.requests.filter { $0.method == "session.send" }.map { $0.params.string("text") ?? "" }, ["one", "two", "three"],
                       "each once, oldest first")
        c.stop()
    }

    func testARequestCutOffBySocketLossMayHaveArrived() async {
        let mac = FakeMac()
        let c = await connected(mac)
        mac.silent = ["session.send"]
        async let r = c.rpc.call("session.send", jsonOf(("id", "s1"), ("text", "hi")))
        try? await Task.sleep(nanoseconds: 20_000_000)
        mac.drop()
        do {
            _ = try await r
            XCTFail()
        } catch let e as RemoteError {
            XCTAssertEqual(e.code, ErrorCode.interrupted)
            XCTAssertTrue(e.mayHaveArrived)
            XCTAssertTrue(e.isOffline)
        } catch { XCTFail("\(error)") }
        c.stop()
    }

    func testRemovedPhoneFailsQueuedWrites() async {
        let mac = FakeMac()
        let c = await connected(mac)
        mac.reachable = []
        mac.drop()
        await waitFor("down") { !c.state.isConnected }
        var result: Bool?
        Task { @MainActor in result = await c.awaitConnectedForWrite() }
        try? await Task.sleep(nanoseconds: 50_000_000)
        mac.unauthorized = true
        mac.reachable = ["192.168.1.5"]
        c.retryNow()
        await waitFor("failed") { result != nil }
        XCTAssertEqual(result, false)
        c.stop()
    }

    func testLivenessCountsMissedPongsInARow() {
        var l = Liveness()
        XCTAssertTrue(l.after(answered: false), "one miss is a hiccup")
        XCTAssertTrue(l.after(answered: true))
        XCTAssertTrue(l.after(answered: false))
        XCTAssertFalse(l.after(answered: false), "two in a row: gone")
    }

    func testReadsAreLimitedAndAllFinish() async {
        let limiter = CallLimiter(limit: 4)
        var done = 0
        await withTaskGroup(of: Void.self) { g in
            for _ in 0..<20 {
                g.addTask { @MainActor in
                    await limiter.run { try? await Task.sleep(nanoseconds: 5_000_000) }
                    done += 1
                }
            }
        }
        XCTAssertEqual(done, 20)
        XCTAssertEqual(limiter.peak, 4)
        XCTAssertEqual(limiter.running, 0)
    }
}
