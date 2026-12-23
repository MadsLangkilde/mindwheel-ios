import XCTest
@testable import MindWheelCore

@MainActor
final class ResponseCacheTests: XCTestCase {
    private var clock = Date(timeIntervalSince1970: 1_000)

    private func cache(_ disk: CacheDisk? = nil) -> ResponseCache {
        let c = ResponseCache(disk: disk, now: { [unowned self] in self.clock })
        c.instance = "macA/work"
        return c
    }

    private func list(_ ids: String...) -> JSONObject {
        jsonOf(("sessions", JSON.array(ids.map { .object(jsonOf(("id", $0), ("busy", false), ("state", "idle"))) })))
    }

    func testKeysIgnoreParamOrderNullsAndSince() {
        XCTAssertEqual(CacheKey("sessions.list", jsonOf(("scope", "a"), ("archived", true))),
                       CacheKey("sessions.list", jsonOf(("archived", true), ("scope", "a"))))
        XCTAssertEqual(CacheKey("sessions.list", jsonOf(("scope", nil as String?))), CacheKey("sessions.list"))
        XCTAssertNotEqual(CacheKey("sessions.list", jsonOf(("scope", "a"))), CacheKey("sessions.list", jsonOf(("scope", "b"))))
        XCTAssertEqual(CacheKey("session.get", jsonOf(("id", "s1"), ("since", 4))), CacheKey("session.get", jsonOf(("id", "s1"))))
        let action = CacheKey("action.run", jsonOf(("name", "factories.status"), ("params", jsonOf(("scope", "x")))))
        XCTAssertEqual(action.name, "factories.status")
        XCTAssertTrue(CachePolicy.cached(action))
        XCTAssertTrue(CachePolicy.kept(action))
        XCTAssertFalse(CachePolicy.cached(CacheKey("action.run", jsonOf(("name", "session.retry")))))
        XCTAssertTrue(CachePolicy.changes(CacheKey("action.run", jsonOf(("name", "session.retry")))))
        XCTAssertTrue(CachePolicy.changes(CacheKey("session.archive")))
        XCTAssertFalse(CachePolicy.changes(CacheKey("voice.say")))
        XCTAssertFalse(CachePolicy.changes(CacheKey("sessions.list")))
    }

    func testEachInstanceSeesOnlyItsOwnAnswers() async throws {
        let c = cache()
        let key = CacheKey("sessions.list")
        _ = try await c.fetch(key, params: JSONObject()) { self.list("a1") }
        XCTAssertEqual(c.peek(key), list("a1"))
        c.instance = "macB/home"
        XCTAssertNil(c.peek(key), "another Mac never shows this one's data")
        _ = try await c.fetch(key, params: JSONObject()) { self.list("b1") }
        c.instance = "macA/work"
        XCTAssertEqual(c.peek(key), list("a1"), "switching back shows its own at once")
        c.instance = nil
        XCTAssertNil(c.peek(key))
        c.instance = "macB/home"
        c.forget(instance: "macB/home")
        XCTAssertNil(c.peek(key))
    }

    func testIdenticalRequestsInFlightAreOne() async throws {
        let c = cache()
        var runs = 0
        var release: CheckedContinuation<Void, Never>?
        let key = CacheKey("factories.status")
        async let first = c.fetch(key, params: JSONObject()) {
            runs += 1
            await withCheckedContinuation { release = $0 }
            return self.list("f")
        }
        while release == nil { await Task.yield() }
        XCTAssertEqual(c.inFlightCount, 1)
        async let second = c.fetch(key, params: JSONObject()) {
            runs += 1
            return self.list("other")
        }
        await Task.yield()
        release?.resume()
        let (a, b) = try await (first, second)
        XCTAssertEqual(a, b)
        XCTAssertEqual(runs, 1)
        XCTAssertEqual(c.inFlightCount, 0)
    }

    func testAFreshAnswerIsUsedWithoutAskingUnlessForced() async throws {
        let c = cache()
        var runs = 0
        let key = CacheKey("sessions.list")
        let run: @MainActor () async throws -> JSONObject = { runs += 1; return self.list("r\(runs)") }
        _ = try await c.fetch(key, params: JSONObject(), run: run)
        clock += 3
        let again = try await c.fetch(key, params: JSONObject(), run: run)
        XCTAssertEqual(runs, 1)
        XCTAssertEqual(again, list("r1"))
        _ = try await c.fetch(key, params: JSONObject(), force: true, run: run)
        XCTAssertEqual(runs, 2, "pull to refresh always asks")
        clock += 6
        _ = try await c.fetch(key, params: JSONObject(), run: run)
        XCTAssertEqual(runs, 3, "older than 5 s is asked again")
    }

    func testStaleAnswersShowButAreAskedAgain() async throws {
        let c = cache()
        var runs = 0
        let key = CacheKey("sessions.list")
        _ = try await c.fetch(key, params: JSONObject()) { runs += 1; return self.list("a") }
        c.markStale(CachePolicy.staleAfter("session.changed")!)
        XCTAssertEqual(c.peek(key), list("a"))
        XCTAssertFalse(c.isFresh(key))
        _ = try await c.fetch(key, params: JSONObject()) { runs += 1; return self.list("a", "b") }
        XCTAssertEqual(runs, 2)
        XCTAssertTrue(c.isFresh(key))
        c.markStale([])
        XCTAssertFalse(c.isFresh(key))
        XCTAssertNil(CachePolicy.staleAfter("voice.sentence"))
    }

    func testAnEarlierRequestNeverReplacesALaterOne() async throws {
        let c = cache()
        let key = CacheKey("sessions.list")
        var releaseSlow: CheckedContinuation<Void, Never>?
        async let slow = c.fetch(key, params: JSONObject(), force: true) {
            await withCheckedContinuation { releaseSlow = $0 }
            return self.list("old")
        }
        while releaseSlow == nil { await Task.yield() }
        _ = try await c.fetch(key, params: JSONObject(), force: true) { self.list("new") }
        releaseSlow?.resume()
        _ = try await slow
        XCTAssertEqual(c.peek(key), list("new"))
    }

    func testAFailedRequestKeepsWhatWasThere() async {
        let c = cache()
        let key = CacheKey("sessions.list")
        c.store(key, list("kept"))
        clock += 10
        do {
            _ = try await c.fetch(key, params: JSONObject()) { throw RemoteError("offline", "gone") }
            XCTFail()
        } catch {}
        XCTAssertEqual(c.peek(key), list("kept"))
    }

    func testTranscriptsMergeWhatComesAfterSince() async throws {
        let c = cache()
        func items(_ texts: String...) -> JSON { .array(texts.map { .object(jsonOf(("role", "user"), ("text", $0))) }) }
        let key = CacheKey("session.get", jsonOf(("id", "s1")))
        _ = try await c.fetch(key, params: jsonOf(("id", "s1"), ("since", 0))) { jsonOf(("count", 2), ("items", items("a", "b"))) }
        _ = try await c.fetch(key, params: jsonOf(("id", "s1"), ("since", 2))) { jsonOf(("count", 3), ("items", items("c"))) }
        XCTAssertEqual(c.peek(key)?.objects("items").map { $0.string("text") }, ["a", "b", "c"])
        XCTAssertEqual(c.peek(key)?.int("count"), 3)
        _ = try await c.fetch(key, params: jsonOf(("id", "s1"), ("since", 3))) { jsonOf(("count", 1), ("items", items())) }
        XCTAssertNil(c.peek(key), "a cleared session is dropped, not joined wrongly")
        XCTAssertNil(ResponseCache.mergeTranscript(nil, jsonOf(("count", 5)), since: 2))
        XCTAssertNil(ResponseCache.mergeTranscript(jsonOf(("items", items("a"))), jsonOf(("count", 5)), since: 2))
    }

    func testSessionChangedPatchesTheListsInPlace() {
        let c = cache()
        let key = CacheKey("sessions.list", jsonOf(("scope", "a")))
        c.store(key, list("s1", "s2"))
        c.patchSession(id: "s2", busy: true, state: "working", count: 9)
        let s2 = c.peek(key)?.objects("sessions").first { $0.text("id") == "s2" }
        XCTAssertEqual(s2?.bool("busy"), true)
        XCTAssertEqual(s2?.string("state"), "working")
        XCTAssertEqual(s2?.int("count"), 9)
        XCTAssertEqual(c.peek(key)?.objects("sessions").map { $0.text("id") }, ["s1", "s2"], "the order stays")
        XCTAssertFalse(c.isFresh(key))
    }

    func testDiskKeepsTheListsAndTheLastFewTranscripts() {
        let disk = MemoryCacheDisk()
        let c = ResponseCache(disk: disk, sessionsOnDisk: 2, now: { [unowned self] in self.clock })
        c.instance = "macA/work"
        c.store(CacheKey("sessions.list"), list("a"))
        c.store(CacheKey("entry.get", jsonOf(("id", "x"))), jsonOf(("title", "Not kept on disk")))
        for i in 1...3 { c.store(CacheKey("session.get", jsonOf(("id", "s\(i)"))), jsonOf(("count", 0), ("items", JSON.array([])))) }
        c.instance = "macB/home"
        c.store(CacheKey("sessions.list"), list("b"))
        c.save()

        let cold = ResponseCache(disk: disk, now: { [unowned self] in self.clock })
        cold.instance = "macA/work"
        XCTAssertEqual(cold.peek(CacheKey("sessions.list")), list("a"))
        XCTAssertFalse(cold.isFresh(CacheKey("sessions.list")), "what came from disk is asked again")
        XCTAssertNil(cold.peek(CacheKey("entry.get", jsonOf(("id", "x")))))
        XCTAssertNil(cold.peek(CacheKey("session.get", jsonOf(("id", "s1")))), "only the last two transcripts")
        XCTAssertNotNil(cold.peek(CacheKey("session.get", jsonOf(("id", "s3")))))
        cold.instance = "macB/home"
        XCTAssertEqual(cold.peek(CacheKey("sessions.list")), list("b"))
        XCTAssertEqual(ResponseCache(disk: MemoryCacheDisk(Data("nonsense".utf8))).count, 0)
    }

    func testNoInstanceMeansNoCaching() async throws {
        let c = ResponseCache()
        var runs = 0
        _ = try await c.fetch(CacheKey("sessions.list"), params: JSONObject()) { runs += 1; return JSONObject() }
        _ = try await c.fetch(CacheKey("sessions.list"), params: JSONObject()) { runs += 1; return JSONObject() }
        XCTAssertEqual(runs, 2)
        XCTAssertEqual(c.count, 0)
    }

    func testTheOldestEntriesGoFirst() {
        let c = ResponseCache(maxEntries: 2)
        c.instance = "m"
        c.store(CacheKey("entry.get", jsonOf(("id", "1"))), JSONObject())
        c.store(CacheKey("entry.get", jsonOf(("id", "2"))), JSONObject())
        c.store(CacheKey("entry.get", jsonOf(("id", "3"))), JSONObject())
        XCTAssertNil(c.peek(CacheKey("entry.get", jsonOf(("id", "1")))))
        XCTAssertEqual(c.count, 2)
    }
}

final class OfflineOverlayTests: XCTestCase {
    let t0 = Date(timeIntervalSince1970: 0)

    func testABlipNeverShowsIt() {
        var o = OfflineOverlay()
        o.update(connected: true, now: t0)
        o.update(connected: false, now: t0.addingTimeInterval(1))
        XCTAssertFalse(o.shown)
        XCTAssertEqual(o.nextCheck(), t0.addingTimeInterval(5))
        o.tick(t0.addingTimeInterval(4.5))
        XCTAssertFalse(o.shown, "a quiet reconnect of under four seconds shows nothing")
        o.update(connected: true, now: t0.addingTimeInterval(4.8))
        o.tick(t0.addingTimeInterval(8))
        XCTAssertFalse(o.shown)
        XCTAssertEqual(o.appearances, 0)
        XCTAssertNil(o.nextCheck())
    }

    func testItShowsAfterTheDelayAndGoesAtOnce() {
        var o = OfflineOverlay()
        XCTAssertEqual(OfflineOverlay.delay, 4)
        o.update(connected: false, now: t0)
        o.update(connected: false, now: t0.addingTimeInterval(0.5))
        o.tick(t0.addingTimeInterval(3.9))
        XCTAssertFalse(o.shown)
        o.tick(t0.addingTimeInterval(4))
        XCTAssertTrue(o.shown)
        XCTAssertNil(o.nextCheck())
        let before = OfflineOverlay()
        XCTAssertTrue(o.dropsDrag(since: before))
        let shownOnce = o
        o.update(connected: false, now: t0.addingTimeInterval(9))
        XCTAssertFalse(o.dropsDrag(since: shownOnce), "staying down doesn't drop anything again")
        o.update(connected: true, now: t0.addingTimeInterval(10))
        XCTAssertFalse(o.shown)
        o.update(connected: false, now: t0.addingTimeInterval(11))
        XCTAssertFalse(o.shown, "the delay starts over")
        o.tick(t0.addingTimeInterval(15.1))
        XCTAssertEqual(o.appearances, 2)
    }

    func testNeverWhileNotPaired() {
        var o = OfflineOverlay()
        o.update(connected: false, paired: false, now: t0)
        o.tick(t0.addingTimeInterval(10))
        XCTAssertFalse(o.shown)
        XCTAssertEqual(OfflineOverlay.title(mac: "Studio", everConnected: true), "Reconnecting to Studio…")
        XCTAssertEqual(OfflineOverlay.title(mac: "Studio", everConnected: false), "Connecting to Studio…")
    }

    func testARetryTapSaysTryingUntilItsTryIsOverThenThatItGotNoAnswer() {
        let at = { (s: TimeInterval) in self.t0.addingTimeInterval(s) }
        var f = TryFeedback().tapped(at: at(1), tries: 4)
        XCTAssertTrue(f.trying(at: at(1.1), tries: 4))
        XCTAssertTrue(f.trying(at: at(1.5), tries: 5), "at least a moment, even when the try fails at once")
        XCTAssertTrue(f.trying(at: at(5), tries: 4))
        XCTAssertFalse(f.trying(at: at(5), tries: 5))
        XCTAssertTrue(f.isOver(at: at(5), tries: 5))
        XCTAssertFalse(f.trying(at: at(1 + TryFeedback.maximum), tries: 4), "never longer than the most")
        XCTAssertEqual(f.nextChange(at: at(2), tries: 4), 0.2)
        XCTAssertEqual(f.nextChange(at: at(5), tries: 5), 0)
        f = f.ended(at: at(5))
        XCTAssertFalse(f.trying(at: at(5.1), tries: 4))
        XCTAssertFalse(f.isOver(at: at(5.1), tries: 4))
        XCTAssertTrue(f.saysNoAnswer(at: at(5.1)))
        XCTAssertEqual(f.nextChange(at: at(6), tries: 5)!, TryFeedback.says - 1, accuracy: 1e-9)
        XCTAssertFalse(f.saysNoAnswer(at: at(5 + TryFeedback.says)))
        XCTAssertNil(f.nextChange(at: at(5 + TryFeedback.says), tries: 5))
        XCTAssertNil(TryFeedback().nextChange(at: t0, tries: 0))
        XCTAssertEqual(f.ended(at: at(9)), f)
    }

    func testTheCardSaysTryingAndHowTheLastTryWent() {
        let away = ConnectionState.unreachable(macName: "Mac", problem: ConnectionProblem(.timeout), attempt: 2, retryAt: t0)
        let trying = OverlayText.of(away, mac: "Mac", switching: nil, restart: .idle, launch: .idle, canStart: true, canRestart: false, trying: true)
        XCTAssertTrue(trying.busy)
        XCTAssertTrue(trying.title.hasPrefix("Trying"))
        let after = OverlayText.of(away, mac: "Mac", switching: nil, restart: .idle, launch: .idle, canStart: true, canRestart: false, triedJustNow: true)
        XCTAssertFalse(after.busy)
        XCTAssertTrue(after.start)
        XCTAssertEqual(after.title, "Can't reach Mac")
        XCTAssertTrue(after.note?.hasPrefix("Tried just now") == true)
        XCTAssertNil(OverlayText.of(away, mac: "Mac", switching: nil, restart: .idle, launch: .idle, canStart: true, canRestart: false).note)
    }

    func testStartingAndRestartingAreBusyAndTheirFailuresShowInTheCard() {
        let closed = ConnectionState.macClosed(macName: "Mac", canStart: true, declined: false, notAnswering: false)
        let starting = OverlayText.of(closed, mac: "Mac", switching: nil, restart: .idle, launch: .asking(macName: "Mac"), canStart: true, canRestart: false)
        XCTAssertTrue(starting.busy)
        XCTAssertEqual(starting.title, "Starting MindWheel on Mac…")
        let restarting = OverlayText.of(closed, mac: "Mac", switching: nil, restart: .restarting(macName: "Mac", since: t0), launch: .idle,
                                        canStart: true, canRestart: false)
        XCTAssertTrue(restarting.busy)
        let failed = OverlayText.of(closed, mac: "Mac", switching: nil, restart: .failed(macName: "Mac", message: "It didn't restart."), launch: .idle,
                                    canStart: true, canRestart: false, triedJustNow: true)
        XCTAssertFalse(failed.busy)
        XCTAssertEqual(failed.note, "It didn't restart.")
        XCTAssertEqual(failed.title, "MindWheel is closed on Mac")
        XCTAssertTrue(failed.start && failed.connect && !failed.restart)
        let unsaved = OverlayText.of(closed, mac: "Mac", switching: nil, restart: .unsaved(macName: "Mac", reason: "An entry is being edited."),
                                     launch: .idle, canStart: true, canRestart: false)
        XCTAssertEqual(unsaved.note, "MindWheel didn't restart: An entry is being edited.")
        let launchFailed = OverlayText.of(closed, mac: "Mac", switching: nil, restart: .idle, launch: .failed(macName: "Mac", result: .noAnswer),
                                          canStart: true, canRestart: false)
        XCTAssertEqual(launchFailed.note, LaunchResult.noAnswer.message("Mac"))
        let stuck = OverlayText.of(.macClosed(macName: "Mac", canStart: true, declined: false, notAnswering: true), mac: "Mac", switching: nil,
                                   restart: .idle, launch: .idle, canStart: true, canRestart: true)
        XCTAssertTrue(stuck.start && stuck.restart)
        XCTAssertEqual(OverlayText.of(.connecting(macName: "Mac", host: nil, attempt: 0, wasConnected: false), mac: "Mac", switching: nil,
                                      restart: .idle, launch: .idle, canStart: false, canRestart: false, everConnected: true).title,
                       "Reconnecting to Mac…")
        XCTAssertTrue(OverlayText.of(away(), mac: "Mac", switching: InstanceSwitch(id: "w", name: "Work", since: t0), restart: .idle, launch: .idle,
                                     canStart: false, canRestart: false).busy)
    }

    private func away() -> ConnectionState { .reconnecting(macName: "Mac", problem: ConnectionProblem(.dropped), attempt: 1, retryAt: t0, wasConnected: true) }
}

final class MacChoiceTests: XCTestCase {
    private func mac(_ fp: String, used: Double? = nil) -> StoredPairing {
        var p = StoredPairing(macName: fp.uppercased(), hosts: ["h"], port: 1, fingerprint: fp, token: "t")
        p.lastUsed = used
        return p
    }

    func testOnePairedConnectsWithoutAsking() {
        XCTAssertEqual(MacChoice.launch(Pairings(), remember: false, remembered: nil), .pair)
        XCTAssertEqual(MacChoice.launch(Pairings(macs: [mac("a")]), remember: false, remembered: nil), .connect("a"))
    }

    func testSeveralAskWithTheLastUsedPicked() {
        let p = Pairings(macs: [mac("a", used: 10), mac("b", used: 30), mac("c")], activeFingerprint: "a")
        XCTAssertEqual(MacChoice.launch(p, remember: false, remembered: "a"), .ask(preselected: "b"))
        XCTAssertEqual(MacChoice.ordered(p).map(\.fingerprint), ["b", "a", "c"])
        let never = Pairings(macs: [mac("a"), mac("b")], activeFingerprint: "b")
        XCTAssertEqual(MacChoice.launch(never, remember: false, remembered: nil), .ask(preselected: "b"))
    }

    func testARememberedChoiceIsUsedWhileItIsPaired() {
        let p = Pairings(macs: [mac("a", used: 10), mac("b", used: 30)])
        XCTAssertEqual(MacChoice.launch(p, remember: true, remembered: "a"), .connect("a"))
        XCTAssertEqual(MacChoice.launch(p, remember: true, remembered: "gone"), .ask(preselected: "b"))
        XCTAssertEqual(MacChoice.launch(p, remember: false, remembered: "a"), .ask(preselected: "b"))
    }

    func testAnUnreachableRememberedChoiceAsksAfterAll() {
        let at = Date()
        XCTAssertTrue(MacChoice.fallsBack(.unreachable(macName: "A", problem: ConnectionProblem(.timeout), attempt: 4, retryAt: at),
                                          connectedOnce: false, pairedCount: 2))
        XCTAssertTrue(MacChoice.fallsBack(.macClosed(macName: "A", canStart: true, declined: false, notAnswering: false),
                                          connectedOnce: false, pairedCount: 2))
        XCTAssertTrue(MacChoice.fallsBack(.reconnecting(macName: "A", problem: ConnectionProblem(.refused), attempt: 1, retryAt: at, wasConnected: false),
                                          connectedOnce: false, pairedCount: 3))
        XCTAssertFalse(MacChoice.fallsBack(.connecting(macName: "A", host: nil, attempt: 0, wasConnected: false), connectedOnce: false, pairedCount: 2))
        XCTAssertFalse(MacChoice.fallsBack(.unreachable(macName: "A", problem: ConnectionProblem(.timeout), attempt: 4, retryAt: at),
                                           connectedOnce: true, pairedCount: 2), "once connected, a drop is the overlay's")
        XCTAssertFalse(MacChoice.fallsBack(.unreachable(macName: "A", problem: ConnectionProblem(.timeout), attempt: 4, retryAt: at),
                                           connectedOnce: false, pairedCount: 1))
    }

    func testLastUsedIsKeptAndSetByHello() {
        let p = mac("a", used: 42)
        XCTAssertEqual(StoredPairing.from(p.json)?.lastUsed, 42)
        let after = p.afterHello(host: "h", name: nil, info: HelloInfo.parse(JSONObject()), now: Date(timeIntervalSince1970: 99))
        XCTAssertEqual(after.lastUsed, 99)
        XCTAssertEqual(MacChoice.lastUsedText(mac("x")), "Not used yet")
        var s = AppSettings()
        s.rememberMac = true
        s.rememberedMac = "a"
        XCTAssertEqual(AppSettings.from(s.json), s)
    }
}

final class AlwaysAllowTests: XCTestCase {
    func testPatternsInPlainWords() {
        XCTAssertEqual(AlwaysAllow.describe("Bash(git:*)"), "git commands")
        XCTAssertEqual(AlwaysAllow.describe("Bash(npm run:*)"), "npm run commands")
        XCTAssertEqual(AlwaysAllow.describe("Bash(npm test)"), "the command “npm test”")
        XCTAssertEqual(AlwaysAllow.describe("Bash"), "every command")
        XCTAssertEqual(AlwaysAllow.describe("WebFetch(domain:example.com)"), "WebFetch")
        XCTAssertEqual(AlwaysAllow.describe("Edit"), "Edit")
        XCTAssertEqual(AlwaysAllow.describe("mcp__github__create_issue"), "create_issue (github)")
        XCTAssertEqual(AlwaysAllow.removing("Edit", from: ["Bash(git:*)", "Edit"]), ["Bash(git:*)"])
    }

    func testAnOlderMacHidesTheButton() {
        XCTAssertTrue(AlwaysAllow.isUnknown(RemoteError(ErrorCode.unknownMethod, "")))
        XCTAssertTrue(AlwaysAllow.isUnknown(RemoteError("unknown_action", "")))
        XCTAssertTrue(AlwaysAllow.isUnknown(RemoteError(ErrorCode.badParams, "Unknown action session.allow_always")))
        XCTAssertFalse(AlwaysAllow.isUnknown(RemoteError("offline", "Can't reach")))
        XCTAssertTrue(AlwaysAllow.isUnknown(speech: "Unknown action: session.allow_always"))
        XCTAssertFalse(AlwaysAllow.isUnknown(speech: "Allowed."))
    }

    func testSessionsCarryTheQuestionTheyWaitOn() {
        let s = SessionInfo.parse(jsonOf(("id", "s"), ("question", jsonOf(("text", "Ship it?"), ("options", ["Yes", " ", "No"])))))
        XCTAssertEqual(s.question, SessionQuestion(text: "Ship it?", options: ["Yes", "No"]))
        XCTAssertNil(SessionInfo.parse(jsonOf(("id", "s"), ("question", jsonOf(("text", ""))))).question)
    }
}
