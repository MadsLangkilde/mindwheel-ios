import XCTest
@testable import MindWheelCore

final class QuickWorkTests: XCTestCase {
    func testEachNonEmptyLineIsATaskWithListMarksDropped() {
        let text = "  Fix the login crash \n\n- Saved cards\n* Dark mode\n• Haptics\n1. Paging\n12) Receipts\n- [ ] Box\n-not a mark\n   \n"
        XCTAssertEqual(QuickWork.titles(text), ["Fix the login crash", "Saved cards", "Dark mode", "Haptics", "Paging", "Receipts", "Box", "-not a mark"])
        XCTAssertEqual(QuickWork.titles(" \n\n"), [])
    }

    func testADescriptionOnlyForOneTask() {
        XCTAssertTrue(QuickWork.takesDescription("One\n\n"))
        XCTAssertFalse(QuickWork.takesDescription("One\nTwo"))
        XCTAssertFalse(QuickWork.takesDescription("  "))
    }

    func testStartItOnlyForAFactoryThatIsntTakingWork() {
        XCTAssertFalse(QuickWork.offersStart(factoryStatus: nil))
        XCTAssertFalse(QuickWork.offersStart(factoryStatus: "running"))
        for s in ["paused", "stopped", "never", "windingDown"] { XCTAssertTrue(QuickWork.offersStart(factoryStatus: s), s) }
    }

    func testParamsForOneTaskWithADescriptionAndAFactoryToStart() {
        let p = QuickWork.params(scope: "acme", text: "- Fix it\n", kind: .bug, description: "  Steps: tap.  ",
                                 factory: (id: "f2", status: "paused"), start: true)
        XCTAssertEqual(p.text("scope"), "acme")
        XCTAssertEqual(p.strings("titles"), ["Fix it"])
        XCTAssertEqual(p.text("kind"), "bug")
        XCTAssertEqual(p.text("description"), "Steps: tap.")
        XCTAssertEqual(p.text("factory"), "f2")
        XCTAssertEqual(p.bool("start"), true)
    }

    func testParamsLeaveOutTheDescriptionForSeveralAndStartForARunningFactory() {
        let p = QuickWork.params(scope: nil, text: "One\nTwo", kind: .pbi, description: "Ignored", factory: (id: "f1", status: "running"), start: true)
        XCTAssertNil(p["scope"])
        XCTAssertEqual(p.strings("titles"), ["One", "Two"])
        XCTAssertEqual(p.text("kind"), "pbi")
        XCTAssertNil(p["description"])
        XCTAssertEqual(p.text("factory"), "f1")
        XCTAssertNil(p["start"])
        XCTAssertNil(QuickWork.params(scope: "a", text: "One", kind: .pbi)["factory"])
    }

    func testTheFormStartsInAProjectTheFactoryWorksIn() {
        let scopes = [Scope(id: "acme", title: "Acme", project: "acme", wide: true), Scope(id: "acme-ios", title: "iOS", project: "acme"),
                      Scope(id: "garden", title: "Garden", project: "garden", wide: true)]
        var f = Factory.parse(parseJSONObject(#"{"id": "f1", "name": "Night shift", "scopes": ["garden"]}"#)!)
        XCTAssertEqual(QuickWork.startScope(current: "acme-ios", factory: nil, scopes: scopes), "acme-ios")
        XCTAssertEqual(QuickWork.startScope(current: "acme-ios", factory: f, scopes: scopes), "garden")
        XCTAssertEqual(QuickWork.startScope(current: "garden", factory: f, scopes: scopes), "garden")
        f.scopes = ["acme"]
        XCTAssertEqual(QuickWork.startScope(current: "acme-ios", factory: f, scopes: scopes), "acme-ios")
        f.scopes = ["gone"]
        XCTAssertEqual(QuickWork.startScope(current: "acme-ios", factory: f, scopes: scopes), "acme-ios")
        f.scopes = []
        XCTAssertEqual(QuickWork.startScope(current: "acme-ios", factory: f, scopes: scopes), "acme-ios")
    }

    func testTheFactoryChoiceFollowsTheProject() {
        let scopes = [Scope(id: "acme", title: "Acme", project: "acme", wide: true), Scope(id: "garden", title: "Garden", project: "garden", wide: true)]
        let all = [Factory.parse(parseJSONObject(#"{"id": "f1", "name": "A", "scopes": ["acme"]}"#)!),
                   Factory.parse(parseJSONObject(#"{"id": "f2", "name": "G", "scopes": ["garden"]}"#)!)]
        let acme = QuickWork.factories(all, scope: "acme", scopes: scopes)
        XCTAssertEqual(acme.map(\.id), ["f1"])
        XCTAssertEqual(QuickWork.kept("f1", in: acme), "f1")
        XCTAssertNil(QuickWork.kept("f2", in: acme))
        XCTAssertNil(QuickWork.kept(nil, in: acme))
    }

    func testCreateTitleCountsTheTasks() {
        XCTAssertEqual(QuickWork.createTitle("", kind: .pbi), "Create task")
        XCTAssertEqual(QuickWork.createTitle("One", kind: .bug), "Create bug")
        XCTAssertEqual(QuickWork.createTitle("One\nTwo\n- Three", kind: .pbi), "Create 3 tasks")
    }

    func testAvailableOnlyWithTheFeature() {
        XCTAssertTrue(QuickWork.available(["queue", "quickWork"]))
        XCTAssertFalse(QuickWork.available(["queue"]))
        XCTAssertTrue(HelloInfo.parse(parseJSONObject(#"{"name": "Mac", "features": ["quickWork"]}"#)!).has(MacFeature.quickWork))
    }

    func testResultTextIsShownAsTheMacWroteIt() {
        let r = QuickWorkResult.parse(parseJSONObject(#"""
        {"created": [{"id": 4301, "title": "Fix it"}, {"title": "No id"}], "failed": [{"title": "Bad", "error": "Too long."}],
         "queuedIn": "Night shift", "started": true, "text": "Created #4301 and 1 more; queued them first in Night shift, which is starting."}
        """#)!)
        XCTAssertEqual(r.created, [.init(id: "4301", title: "Fix it"), .init(id: nil, title: "No id")])
        XCTAssertEqual(r.failed, [.init(title: "Bad", error: "Too long.")])
        XCTAssertEqual(r.queuedIn, "Night shift")
        XCTAssertTrue(r.started)
        XCTAssertEqual(r.text, "Created #4301 and 1 more; queued them first in Night shift, which is starting.")
        XCTAssertFalse(r.isProblem)
    }

    func testResultWithoutTextSaysWhatHappened() {
        let ok = QuickWorkResult.parse(parseJSONObject(#"{"created": [{"id": "7", "title": "A"}], "failed": [], "queuedIn": "Pixel", "started": false}"#)!)
        XCTAssertEqual(ok.text, "Created 1 task (#7). Queued first in Pixel.")
        let none = QuickWorkResult.parse(parseJSONObject(#"{"created": [], "failed": [{"title": "A", "error": "No tracker."}]}"#)!)
        XCTAssertTrue(none.isProblem)
        XCTAssertEqual(none.text, "Nothing was created. “A” failed: No tracker.")
    }
}

final class FactoryQueueTests: XCTestCase {
    private let board = FactoryBoard.parse(parseJSONObject(#"""
    {"factory": {"id": "f1", "name": "Pixel", "status": "running"},
     "lanes": [
       {"id": "upNext", "title": "Up next", "count": 3, "cards": [
         {"workItem": 1, "title": "Queued", "kind": "next", "lane": "upNext", "queued": true},
         {"workItem": 2, "title": "Picked", "kind": "next", "lane": "upNext"},
         {"workItem": 3, "title": "Also picked", "kind": "next", "lane": "upNext"}]},
       {"id": "working", "title": "Working", "count": 1, "cards": [{"workItem": 9, "title": "Busy", "kind": "task", "lane": "working"}]}
     ]}
    """#)!)

    func testStartingIsReadFromUpNextCardsAndMissingMeansNot() {
        let b = FactoryBoard.parse(parseJSONObject(#"""
        {"factory": {"id": "f1"}, "lanes": [{"id": "upNext", "cards": [
          {"workItem": 8, "title": "Next", "kind": "next", "lane": "upNext", "starting": true},
          {"workItem": 9, "title": "From an older Mac", "kind": "next", "lane": "upNext"}]}]}
        """#)!)
        XCTAssertEqual(b.lane("upNext")?.cards.map(\.starting), [true, false])
    }

    func testQueuedIsReadFromUpNextCards() {
        XCTAssertEqual(board.lane("upNext")?.cards.map(\.queued), [true, false, false])
    }

    func testUpNextCardsOfferQueueFirstOrUnqueueOthersNothing() {
        XCTAssertEqual(FactoryQueue.choice(board.card(1)!, available: true), .unqueue)
        XCTAssertEqual(FactoryQueue.choice(board.card(2)!, available: true), .queueFirst)
        XCTAssertNil(FactoryQueue.choice(board.card(9)!, available: true))
        XCTAssertNil(FactoryQueue.choice(board.card(2)!, available: false))
        XCTAssertEqual(FactoryQueue.pendingText(queued: true), "Queuing…")
        XCTAssertEqual(FactoryQueue.pendingText(queued: false), "Unqueuing…")
    }

    func testParamsSendTheWorkItemAsText() {
        let add = FactoryQueue.params(factory: "f1", workItem: 4211, remove: false)
        XCTAssertEqual(add.text("factory"), "f1")
        XCTAssertEqual(add.strings("work_items"), ["4211"])
        XCTAssertNil(add["remove"])
        XCTAssertEqual(FactoryQueue.params(factory: "f1", workItem: 1, remove: true).bool("remove"), true)
    }

    func testChangesOnTheirWayShowAtOnceWithQueuedFirst() {
        let shown = FactoryQueue.applying([3: true, 1: false], to: board)
        XCTAssertEqual(shown.lane("upNext")?.cards.map(\.workItem), [3, 1, 2])
        XCTAssertEqual(shown.lane("upNext")?.cards.map(\.queued), [true, false, false])
        XCTAssertEqual(shown.lane("working")?.cards.map(\.workItem), [9])
        XCTAssertEqual(FactoryQueue.applying([:], to: board), board)
    }

    func testChangesGoOnceTheBoardShowsThemOrTheCardLeftUpNext() {
        XCTAssertEqual(FactoryQueue.unsettled([1: true, 2: true, 9: true, 42: false], board: board), [2: true])
        XCTAssertEqual(FactoryQueue.unsettled([1: false], board: board), [1: false])
    }
}
