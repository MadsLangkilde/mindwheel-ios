import XCTest
@testable import MindWheelCore

final class TestingTests: XCTestCase {
    func d(_ kind: String, _ url: String? = nil, platform: String? = nil) -> Delivery {
        Delivery(id: "d1", kind: kind, title: "Build", url: url, platform: platform)
    }

    func testIPhonesInstallAdHocLinksAndOpenTestFlight() {
        let link = "itms-services://?action=download-manifest&url=https://mac.tail.ts.net/mindwheel/d1/manifest.plist"
        XCTAssertEqual(d("url", link).action, .installLink(URL(string: link)!))
        XCTAssertEqual(d("testflight").action, .testFlight(URL(string: "itms-beta://")!))
        XCTAssertEqual(d("url", "https://testflight.apple.com/join/abc").action, .testFlight(URL(string: "https://testflight.apple.com/join/abc")!))
        XCTAssertEqual(d("url", "https://example.com").action, .web(URL(string: "https://example.com")!))
        XCTAssertEqual(d("preview").action, .preview)
    }

    func testAndroidBuildsAreNotOffered() {
        guard case .otherPlatform = d("apk").action else { return XCTFail() }
        guard case .otherPlatform = d("url", "https://x", platform: "android").action else { return XCTFail() }
        XCTAssertFalse(d("url", "https://x", platform: "android").isForThisPhone)
        XCTAssertTrue(d("url", "https://x", platform: "ios").isForThisPhone)
        XCTAssertTrue(d("apk").isForThisPhone, "an older Mac doesn't say; the row says it's an Android build")
    }

    func testReviewCardsParse() {
        let c = ReviewCard.parse(parseJSONObject(#"""
        {"id":"c1","scope":"acme","title":"Apple Pay","summary":"Done","workItem":4211,"session":"b1",
         "tests":{"passed":12,"failed":1,"lines":["ok 1","not ok 2"]},
         "images":[{"title":"Checkout","path":"after.png","before":"before.png"},{"path":"x.png"}],
         "delivery":{"id":"d1","kind":"apk","title":"x"},"actions":["approve","install","change"]}
        """#)!)!
        XCTAssertEqual(c.testsText, "Tests: 12 passed, 1 failed")
        XCTAssertEqual(c.images.first?.before, "before.png")
        XCTAssertEqual(c.images.count, 2)
        XCTAssertFalse(c.canInstall, "an APK can't be installed on an iPhone")
        let plain = ReviewCard.parse(parseJSONObject(#"{"id":"c2","title":"t"}"#)!)!
        XCTAssertEqual(plain.actions, ["approve", "pause", "change"])
        XCTAssertNil(plain.testsText)
    }

    func testPreviewURLsRoundTripWithTheirQuery() {
        let u = PreviewURL.make(delivery: "d1")
        XCTAssertEqual(u.absoluteString, "mindwheel-preview://d1/index.html")
        XCTAssertEqual(PreviewURL.parse(u)?.path, "index.html")
        let call = URL(string: "mindwheel-preview://d1/try?method=GET&path=/x")!
        XCTAssertEqual(PreviewURL.parse(call)?.path, "try?method=GET&path=/x")
        XCTAssertEqual(PreviewURL.parse(URL(string: "mindwheel-preview://d1/")!)?.path, "index.html")
        XCTAssertNil(PreviewURL.parse(URL(string: "https://d1/x")!))
    }

    func testNotificationsLeadToTheirScreen() {
        XCTAssertEqual(NotificationRoute.route(["route": "test"]), .test)
        XCTAssertEqual(NotificationRoute.route(["route": "session", "id": "s1"]), .sessionChat(id: "s1", title: "Session"))
        XCTAssertEqual(NotificationRoute.route(["route": "factories"]), .factories)
        XCTAssertNil(NotificationRoute.route(["route": "session"]))
        XCTAssertNil(NotificationRoute.route([:]))
        XCTAssertEqual(PushEnvironment.name(debug: true), "sandbox")
    }
}

final class TestScreenLogicTests: XCTestCase {
    func testBuildIsLockedUntilBothAnswered() {
        XCTAssertTrue(BuildLock.locked(sourcesFresh: false, statusFresh: true))
        XCTAssertTrue(BuildLock.locked(sourcesFresh: true, statusFresh: false))
        XCTAssertFalse(BuildLock.locked(sourcesFresh: true, statusFresh: true))
    }

    func testTheLineSaysWhatWillBeBuilt() {
        let s = TestSources(localBranch: "main", sessions: [BuildSource(id: "s1", title: "Login fix", branch: "fix/login")],
                            localTitle: "The latest main", localLatest: true)
        XCTAssertEqual(BuildTargetLine.text(target: "MindWheel", picked: nil, sources: s), "Builds: MindWheel from the latest main")
        XCTAssertEqual(BuildTargetLine.text(target: "MindWheel", picked: BuildSource(id: "s1", title: "x"), sources: s),
                       "Builds: MindWheel from session “Login fix” on branch fix/login")
        XCTAssertEqual(BuildTargetLine.from(picked: BuildSource(id: "gone", title: "Old"), sources: s), "the latest main")
        XCTAssertEqual(BuildTargetLine.from(picked: nil, sources: TestSources(localBranch: "dev", sessions: [])), "the project's own copy on dev")
    }

    func testOlderBuildsNewestFirstAndBuildingOnesStay() {
        var a = Delivery(id: "a", target: "app", kind: "url", title: "A"); a.created = 100
        var b = Delivery(id: "b", target: "app", kind: "url", title: "B", state: "building"); b.created = 300
        var c = Delivery(id: "c", target: "app", kind: "url", title: "C"); c.created = 200
        let d = Delivery(id: "d", target: "web", kind: "url", title: "D")
        let older = OlderBuilds.of(target: "app", deliveries: [a, b, c, d], shown: "c")
        XCTAssertEqual(older.map(\.id), ["b", "a"])
        XCTAssertEqual(OlderBuilds.deletable(older).map(\.id), ["a"])
        XCTAssertEqual(OlderBuilds.title(2), "Previous builds · 2")
    }

    func testPreviousBuildsAreEveryTargetsOlderOnesThenThoseOfTargetsGone() {
        let a = Delivery(id: "a", target: "app", kind: "url", title: "A")
        let w = Delivery(id: "w", target: "web", kind: "url", title: "W")
        let gone = Delivery(id: "g", target: "old", kind: "url", title: "G")
        let previous = OlderBuilds.previous(targets: ["web", "app", "none"], older: ["app": [a], "web": [w]], earlier: [gone])
        XCTAssertEqual(previous.map(\.id), ["w", "a", "g"])
        XCTAssertTrue(OlderBuilds.previous(targets: [], older: [:], earlier: []).isEmpty)
    }
}
