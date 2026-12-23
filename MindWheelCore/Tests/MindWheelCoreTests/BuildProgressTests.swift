import XCTest
@testable import MindWheelCore

final class BuildProgressTests: XCTestCase {
    private let link = "itms-services://?action=download-manifest&url=https://mac.example.ts.net/mindwheel/d1/manifest.plist"
    private lazy var built: Delivery = {
        var d = Delivery(id: "d1", scope: "s", target: "ios", kind: "url", title: "iPhone app", url: link, state: "sent")
        d.platform = "ios"
        return d
    }()
    private let now = Date(timeIntervalSince1970: 1_000)

    private func of(_ latest: Delivery?, asking: Bool = false, askFailed: String? = nil, working: TestTarget.Working? = nil) -> BuildProgress {
        BuildProgress.of(kind: "url", app: true, mac: "Mac", latest: latest, asking: asking, askFailed: askFailed, working: working, now: now)
    }

    private func with(_ d: Delivery, _ change: (inout Delivery) -> Void) -> Delivery {
        var c = d
        change(&c)
        return c
    }

    func testABuildGoesStepByStepFromTheMacToThisPhoneWithOneThingToDo() {
        let none = of(nil)
        XCTAssertEqual(none.headline, .none)
        XCTAssertTrue(none.steps.isEmpty)
        XCTAssertEqual(none.next, .build)

        let building = of(nil, asking: true)
        XCTAssertEqual(building.steps.map(\.state), [.active, .todo])
        XCTAssertEqual(building.steps[0].title, "Build on Mac")
        XCTAssertEqual(building.next, .wait)

        let ready = of(built)
        XCTAssertEqual(ready.headline, .ready)
        XCTAssertEqual(ready.next, .install)
        XCTAssertEqual(ready.steps.map(\.state), [.done, .todo])
        XCTAssertEqual(ready.steps[1].title, "Install it")
        XCTAssertEqual(of(with(built) { $0.state = "installed" }).headline, .installed)
    }

    func testATestFlightBuildIsInstalledFromTestFlight() {
        let tf = Delivery(id: "t", target: "ios", kind: "testflight", title: "App", state: "sent")
        let p = of(tf)
        XCTAssertEqual(p.steps.last?.title, "Install it from TestFlight")
        XCTAssertEqual(p.next, .install)
        XCTAssertTrue(tf.isAppBuild)
    }

    func testWhatWentWrongShowsAtTheStepItWentWrong() {
        let failed = of(with(built) { $0.state = "failed"; $0.message = "The build failed. Cannot find 'x' in scope" })
        XCTAssertEqual(failed.steps.map(\.state), [.failed])
        XCTAssertEqual(failed.steps[0].detail, "The build failed. Cannot find 'x' in scope")
        XCTAssertEqual(failed.headline, .buildFailed)
        XCTAssertEqual(failed.next, .build)

        let offline = of(nil, askFailed: "Can't reach the Mac right now.")
        XCTAssertEqual(offline.steps.map(\.state), [.failed])
        XCTAssertEqual(offline.headline, .buildFailed)

        let told = of(with(built) { $0.message = "The provisioning profile doesn't include this phone." })
        XCTAssertEqual(told.steps.last?.state, .failed)
        XCTAssertEqual(told.headline, .notInstalled)
        XCTAssertEqual(told.next, .install)
    }

    func testALinkOrPreviewIsOpenedNotInstalled() {
        let site = Delivery(id: "w", target: "web", kind: "url", title: "Site", url: "http://mac:3000/")
        let p = BuildProgress.of(kind: "url", app: false, mac: "Mac", latest: site, asking: false, askFailed: nil)
        XCTAssertEqual(p.steps.map(\.title), ["Start it on Mac"])
        XCTAssertEqual(p.next, .open)
        XCTAssertFalse(site.isAppBuild)
    }

    func testTheLatestBuildIsTheNewestOfItsTarget() {
        let old = with(built) { $0.id = "old"; $0.created = 100 }
        let new = with(built) { $0.id = "new"; $0.created = 200 }
        let other = with(built) { $0.id = "web"; $0.target = "web"; $0.created = 300 }
        XCTAssertEqual(BuildProgress.latest("ios", [old, other, new])?.id, "new")
        XCTAssertEqual(BuildProgress.latest("ios", [with(built) { $0.id = "a" }, with(built) { $0.id = "b" }])?.id, "a")
        XCTAssertNil(BuildProgress.latest("android", [old]))
    }

    func testABrokenBuildOffersAFixAndShowsItGoingOnUntilTheFixedVersionComes() {
        let failed = with(built) { $0.state = "failed"; $0.message = "The build failed." }
        XCTAssertTrue(of(failed).offerFix)
        XCTAssertTrue(of(with(built) { $0.message = "Not installed." }).offerFix)
        XCTAssertFalse(of(built).offerFix)

        let working = of(with(failed) { $0.fix = DeliveryFix(session: "s1", title: "Fix the App build", state: .working) })
        XCTAssertEqual(working.headline, .fixing)
        XCTAssertEqual(working.next, .wait)
        XCTAssertEqual(working.steps.map(\.state), [.failed, .active, .todo, .todo])
        XCTAssertEqual(working.steps[1].detail, "“Fix the App build” is working on it.")
        XCTAssertFalse(working.offerFix)

        let asks = of(with(failed) { $0.fix = DeliveryFix(session: "s1", state: .needsYou) })
        XCTAssertEqual(asks.headline, .fixWaits)
        XCTAssertEqual(asks.next, .openSession)
        XCTAssertEqual(of(with(failed) { $0.fix = DeliveryFix(session: "s1", state: .stopped) }).next, .openSession)

        let rebuilding = of(with(built) { $0.id = "d2"; $0.state = "building"; $0.fixes = "d1"; $0.step = "Archiving…" })
        XCTAssertEqual(rebuilding.steps[0].title, "Build the fixed version on Mac")
        XCTAssertEqual(rebuilding.steps[0].detail, "Archiving…")

        let fixedThenFailed = of(with(failed) { $0.fix = DeliveryFix(session: "s1", state: .failed, next: "d9") })
        XCTAssertEqual(fixedThenFailed.headline, .buildFailed)
        XCTAssertTrue(fixedThenFailed.offerFix)
        XCTAssertEqual(BuildProgress.fixWords(DeliveryFix(session: "s", state: .fixed)), "Fixed in a later build")
    }

    func testAFailedAskShowsOnTheCardEvenWithAnOlderBuild() {
        let older = with(built) { $0.id = "old"; $0.state = "installed"; $0.created = 100 }
        let problem = BuildProblem.of("Can't reach Mac right now.", latest: older)
        XCTAssertTrue(problem.appliesTo(older))
        let card = BuildProgress.onCard(older, problem: problem, working: nil)
        XCTAssertNil(card, "the older build goes with the earlier ones")
        let p = of(card, askFailed: problem.message)
        XCTAssertEqual(p.headline, .buildFailed)
        XCTAssertEqual(p.steps.first?.detail, "Can't reach Mac right now.")
        XCTAssertEqual(p.fixes, [.retry])

        let newer = with(built) { $0.id = "new"; $0.created = 200 }
        XCTAssertFalse(problem.appliesTo(newer), "a newer build takes the card back")
        XCTAssertEqual(BuildProgress.onCard(older, problem: nil, working: nil), older)
    }

    func testARefusalWhileTheMacBuildsShowsWithThatBuildUntilItEnds() {
        let busy = with(built) { $0.id = "busy"; $0.state = "building"; $0.created = 100 }
        let refused = BuildProblem(message: "iPhone app is already building.", latestThen: "old", at: 200)
        XCTAssertTrue(refused.appliesTo(busy))
        XCTAssertEqual(BuildProgress.onCard(busy, problem: refused, working: nil), busy)
        let p = of(busy, askFailed: refused.message)
        XCTAssertEqual(p.headline, .building)
        XCTAssertEqual(p.note, "iPhone app is already building.")
        XCTAssertFalse(refused.appliesTo(with(busy) { $0.state = "sent" }))
        XCTAssertFalse(refused.appliesTo(with(busy) { $0.created = 300 }), "a build started after the ask isn't the one it met")
        let known = BuildProblem.of("Already building.", latest: busy)
        XCTAssertTrue(known.appliesTo(busy))
        XCTAssertFalse(known.appliesTo(with(busy) { $0.state = "failed" }))
        XCTAssertTrue(BuildProblem.of("No connection.", latest: nil).appliesTo(nil))
    }

    func testAFailedBuildSaysWhyAndOffersItsFixesInOrder() throws {
        let d = try XCTUnwrap(Delivery.parse(parseJSONObject(#"""
        {"id":"d9","target":"ios","kind":"url","title":"iPhone app","state":"failed","message":"The build failed.",
         "diagnosis":{"title":"Another build is in the way","detail":"Xcode holds the build folder.","fixes":["repair","retry","restart","later","retry"]}}
        """#)!))
        let p = of(d)
        XCTAssertEqual(p.headline, .buildFailed)
        XCTAssertEqual(p.steps.first?.detail, "Another build is in the way")
        XCTAssertEqual(p.diagnosis?.detail, "Xcode holds the build folder.")
        XCTAssertEqual(p.fixes, [.repair, .retry, .restart])
        XCTAssertEqual(p.fixes.map(\.label), ["Fix testing", "Build again", "Restart MindWheel"])
        XCTAssertEqual(of(with(built) { $0.state = "failed"; $0.message = "x" }).fixes, [.retry])
        XCTAssertNil(Diagnosis.parse(parseJSONObject(#"{"detail":"no title"}"#)))
        XCTAssertTrue(of(built).fixes.isEmpty, "nothing to fix while it goes well")
    }

    func testWhileItBuildsItSaysWhatAndForHowLong() {
        let p = of(nil, working: TestTarget.Working(step: "Running the tests", since: 875))
        XCTAssertTrue(p.isBuilding)
        XCTAssertEqual(p.steps[0].detail, "Running the tests · for 2 min")
        XCTAssertEqual(of(with(built) { $0.state = "building"; $0.created = 975 }).steps[0].detail, "for 25 s")
        XCTAssertEqual(of(nil, asking: true).steps[0].detail, "This can take a few minutes.")
        XCTAssertEqual(of(nil, working: TestTarget.Working(step: "Compiling", since: nil)).steps[0].detail, "Compiling")
        XCTAssertEqual(BuildProgress.elapsed(45), "45 s")
        XCTAssertEqual(BuildProgress.elapsed(3_900), "1 h 5 min")
        XCTAssertEqual(BuildProgress.elapsed(7_200), "2 h")
        XCTAssertEqual(BuildProgress.elapsed(-3), "0 s")
    }

    func testABuildThePhoneWaitsOnThatTheMacDoesntListStopsStarting() {
        let t0 = Date(timeIntervalSince1970: 0)
        let asked = ["ios": t0, "web": t0.addingTimeInterval(15), "mac": t0]
        XCTAssertEqual(BuildsStarting.stale(asked: asked, building: ["mac"], macSaysStates: true, now: t0.addingTimeInterval(25)), ["ios"])
        XCTAssertTrue(BuildsStarting.stale(asked: asked, building: [], macSaysStates: false, now: t0.addingTimeInterval(99)).isEmpty)
        XCTAssertTrue(BuildsStarting.stale(asked: ["a": t0], building: [], macSaysStates: true, now: t0.addingTimeInterval(5)).isEmpty)
    }

    func testABuildIsNamedByItsNumberAndWhenItWasMade() throws {
        let zone = try XCTUnwrap(TimeZone(identifier: "Europe/Copenhagen"))
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = zone
        func at(_ y: Int, _ mo: Int, _ d: Int, _ h: Int, _ mi: Int) -> Double {
            cal.date(from: DateComponents(year: y, month: mo, day: d, hour: h, minute: mi))!.timeIntervalSince1970
        }
        let now = Date(timeIntervalSince1970: at(2026, 12, 1, 16, 0))
        func label(_ n: Int?, _ c: Double?) -> String? { BuildLabel.of(n, c, now: now, timeZone: zone) }
        XCTAssertEqual(label(12, at(2026, 12, 1, 14, 32)), "Build 12 · today 14:32")
        XCTAssertEqual(label(11, at(2026, 11, 30, 9, 5)), "Build 11 · 30 Nov 09:05")
        XCTAssertEqual(label(3, at(2025, 12, 1, 14, 32)), "Build 3 · 1 Dec 2025 14:32")
        XCTAssertEqual(label(nil, at(2026, 12, 1, 14, 32)), "today 14:32")
        XCTAssertEqual(label(4, nil), "Build 4")
        XCTAssertNil(label(nil, nil))
    }

    func testTheNumberAndVersionComeFromTheMac() throws {
        let d = try XCTUnwrap(Delivery.parse(jsonOf(("id", "d1"), ("kind", "testflight"), ("title", "App"),
                                                    ("number", 7), ("versionName", "1.4.0"), ("versionCode", 52))))
        XCTAssertEqual(d.number, 7)
        XCTAssertEqual(d.versionLabel, "Version 1.4.0 · code 52")
        XCTAssertEqual(BuildLabel.version(nil, "52"), "code 52")
        XCTAssertNil(Delivery.parse(jsonOf(("id", "d2"), ("kind", "preview"), ("versionName", "1")))?.versionLabel)
        XCTAssertNil(Delivery.parse(jsonOf(("id", "d3"), ("kind", "testflight")))?.number)
    }

    func testAnEventKeepsWhatTheListKnew() {
        var list = DeliveryList([with(built) { $0.number = 3; $0.created = 50; $0.state = "building"; $0.hasLog = true; $0.session = "s1" }])
        list.arrived(Delivery(id: "d1", target: "ios", kind: "url", title: "iPhone app", url: link), now: now)
        let d = list.items[0]
        XCTAssertEqual(d.number, 3)
        XCTAssertEqual(d.created, 50)
        XCTAssertNil(d.state, "it isn't building any more")
        XCTAssertTrue(d.hasLog)
        XCTAssertEqual(d.session, "s1")
        list.arrived(Delivery(id: "d2", kind: "preview", title: "P"), now: now)
        XCTAssertEqual(list.items.map(\.id), ["d2", "d1"])
        XCTAssertEqual(list.items[0].created, 1_000)
        list.removed("d1")
        XCTAssertEqual(list.items.map(\.id), ["d2"])

        var scoped = DeliveryList([Delivery(id: "a", scope: "x", kind: "url", title: "a"), Delivery(id: "b", scope: "y", kind: "url", title: "b")])
        scoped.replaceShown(covers: ["x"], [Delivery(id: "c", scope: "x", kind: "url", title: "c")])
        XCTAssertEqual(scoped.items.map(\.id), ["c", "b"])
        XCTAssertEqual(scoped.of(visible: ["y"]).map(\.id), ["b"])
    }
}
