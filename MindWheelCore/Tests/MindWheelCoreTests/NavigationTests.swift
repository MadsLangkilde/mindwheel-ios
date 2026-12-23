import XCTest
@testable import MindWheelCore

final class NavigationTests: XCTestCase {
    private let meetings = PhoneTab.meetings.rawValue
    private let work = PhoneTab.work.rawValue

    func testAGoneSessionLeavesEveryStackButTheScreenOnTop() {
        let gone = Route.sessionChat(id: "gone", title: "G")
        var n = NavState(mode: .plan)
        n.select("section:backlog", root: .backlog)
        n.go(gone)
        n.go(.linkViewer(session: "gone", reply: 1))
        n.select(meetings, root: .meetings)
        n.go(gone)
        n.go(.entry(id: "e"))
        n.switchMode(.build)
        n.go(.sessionChat(id: "kept", title: "K"))
        n.go(gone)
        n.dropSessions(["gone"])
        XCTAssertEqual(n.top, gone)
        XCTAssertEqual(n.place.path, [.sessionChat(id: "kept", title: "K"), gone])
        XCTAssertEqual(n.path(meetings, in: .plan), [.entry(id: "e")])
        XCTAssertEqual(n.path("section:backlog", in: .plan), [])
        n.back()
        n.dropSessions(["gone"])
        XCTAssertEqual(n.top, .sessionChat(id: "kept", title: "K"))
        let before = n
        n.dropSessions([])
        XCTAssertEqual(n, before)
    }

    func testAGoneSessionIsDroppedOnceTheUserIsOnAnotherTab() {
        var n = NavState(mode: .plan)
        n.select("section:backlog", root: .backlog)
        n.go(.sessionChat(id: "gone", title: "G"))
        n.select(meetings, root: .meetings)
        n.dropSessions(["gone"])
        n.select("section:backlog", root: .backlog)
        XCTAssertEqual(n.top, .backlog)
    }

    func testStartsOnHome() {
        XCTAssertEqual(NavState(mode: .plan).top, .home)
        XCTAssertEqual(NavState(mode: .build).top, .home)
        XCTAssertEqual(NavState(mode: .build).tab, "home")
        XCTAssertFalse(NavState(mode: .plan).canGoUp)
    }

    func testGoPushesOnTheCurrentTabOnce() {
        var n = NavState(mode: .plan)
        n.go(.backlog)
        n.go(.backlog)
        XCTAssertEqual(n.place.path, [.backlog])
        XCTAssertTrue(n.canGoUp)
        XCTAssertEqual(n.place.root, .home)
    }

    func testEachTabKeepsItsStack() {
        var n = NavState(mode: .plan)
        XCTAssertEqual(n.select(meetings, root: .meetings), .switched)
        n.go(.meetingDetail(id: "m", title: "M"))
        n.select("section:backlog", root: .backlog)
        n.go(.workItem(id: 4))
        n.select(meetings, root: .meetings)
        XCTAssertEqual(n.top, .meetingDetail(id: "m", title: "M"))
        n.select("section:backlog", root: .backlog)
        XCTAssertEqual(n.top, .workItem(id: 4))
        XCTAssertEqual(n.path(meetings), [.meetingDetail(id: "m", title: "M")])
    }

    func testTappingTheShownTabPopsToItsRootThenScrollsUp() {
        var n = NavState(mode: .plan)
        n.select(meetings, root: .meetings)
        n.go(.macMeeting)
        n.go(.meetingDetail(id: "m", title: "M"))
        XCTAssertEqual(n.select(meetings, root: .meetings), .poppedToRoot)
        XCTAssertEqual(n.top, .meetings)
        XCTAssertEqual(n.select(meetings, root: .meetings), .scrollToTop)
    }

    func testModesKeepTheirOwnTabsAndStacks() {
        var n = NavState(mode: .plan)
        n.select(meetings, root: .meetings)
        n.go(.macMeeting)
        n.switchMode(.build)
        XCTAssertEqual(n.top, .home)
        n.select(work, root: .work)
        n.go(.pullRequests)
        n.switchMode(.plan)
        XCTAssertEqual(n.tab, meetings)
        XCTAssertEqual(n.top, .macMeeting)
        n.switchMode(.build)
        XCTAssertEqual(n.top, .pullRequests)
        XCTAssertEqual(n.tab(in: .plan), meetings)
    }

    func testBackRules() {
        var n = NavState(mode: .plan)
        n.select(meetings, root: .meetings)
        n.go(.macMeeting)
        XCTAssertTrue(n.back())
        XCTAssertEqual(n.top, .meetings)
        XCTAssertTrue(n.back())
        XCTAssertEqual(n.top, .home)
        XCTAssertTrue(n.atHome)
        XCTAssertFalse(n.back())
    }

    func testBackFromHomesStackThenLeaves() {
        var n = NavState(mode: .build)
        n.go(.factsToApprove)
        XCTAssertTrue(n.back())
        XCTAssertFalse(n.back())
        XCTAssertEqual(n.mode, .build)
    }

    func testReplaceAndSetPath() {
        var n = NavState(mode: .plan)
        n.replace(.liveMeeting)
        XCTAssertEqual(n.place.path, [.liveMeeting])
        n.replace(.meetingDetail(id: "x", title: "X"))
        XCTAssertEqual(n.place.path, [.meetingDetail(id: "x", title: "X")])
        n.setPath([])
        XCTAssertFalse(n.canGoUp)
    }

    func testRestartForgetsEverythingButTheMode() {
        var n = NavState(mode: .build)
        n.select(work, root: .work)
        n.go(.test)
        n.restart()
        XCTAssertEqual(n.mode, .build)
        XCTAssertEqual(n.top, .home)
        XCTAssertTrue(n.atHome)
    }

    func testTabsThatGoAreForgotten() {
        var n = NavState(mode: .plan)
        n.select(meetings, root: .meetings)
        n.go(.macMeeting)
        n.keep(["sessions", "knowledge", "voice"], in: .plan)
        XCTAssertTrue(n.atHome)
        XCTAssertEqual(n.path(meetings), [])
    }

    func testADeepLinkOpensItsModeAndTab() {
        var n = NavState(mode: .plan)
        n.open(DeepTarget(mode: .build, tab: work, path: [.pullRequest(id: 3, title: "P")]), root: .work)
        XCTAssertEqual(n.mode, .build)
        XCTAssertEqual(n.tab, work)
        XCTAssertEqual(n.history, [.home, .work, .pullRequest(id: 3, title: "P")])
    }
}

final class NewSessionFromTests: XCTestCase {
    func testFactoryScreensStartASessionAboutTheFactory() {
        XCTAssertEqual(Route.factoryBoard(id: "f1", name: "Bugs").newSessionFrom(mode: .plan),
                       .newSession(space: "build", ask: true, factory: "f1", factoryName: "Bugs"))
        XCTAssertEqual(Route.factoryItem(factory: "f1", workItem: 3, title: "x").newSessionFrom(mode: .plan),
                       .newSession(space: "build", ask: true, factory: "f1"))
        XCTAssertEqual(Route.factoryEditor(id: "f1", duplicate: false).newSessionFrom(mode: .plan),
                       .newSession(space: "build", ask: true, factory: "f1"))
        XCTAssertEqual(Route.factoryEditor(id: "f1", duplicate: true).newSessionFrom(mode: .plan), .newSession(space: "plan", ask: true))
    }

    func testElsewhereInTheMode() {
        XCTAssertEqual(Route.backlog.newSessionFrom(mode: .build, ask: false), .newSession(space: "build", ask: false))
    }

    func testHistoryIsTheWayBack() {
        var n = NavState(mode: .plan)
        n.go(.sessionChat(id: "a", title: "A"))
        n.select("section:backlog", root: .backlog)
        n.go(.workItem(id: 4))
        XCTAssertEqual(n.history, [.home, .sessionChat(id: "a", title: "A"), .backlog, .workItem(id: 4)])
        n.switchMode(.build)
        XCTAssertEqual(n.history, [.home])
        n.go(.test)
        XCTAssertEqual(n.history, [.home, .test])
    }

    func testLiveVoiceKeepsTalkingWhileItsSessionIsOnTheWayBack() {
        var n = NavState(mode: .plan)
        n.go(.sessionChat(id: "a", title: "A"))
        XCTAssertTrue(n.keepsLive(talking: "a", startingNew: false))
        n.go(.entry(id: "e"))
        XCTAssertTrue(n.keepsLive(talking: "a", startingNew: false))
        n.back()
        n.back()
        XCTAssertFalse(n.keepsLive(talking: "a", startingNew: false))
        XCTAssertTrue(n.keepsLive(talking: nil, startingNew: false))
    }

    func testANewLiveChatKeepsTalkingOnlyOnNewSession() {
        var n = NavState(mode: .plan)
        n.go(.newSession(space: "plan"))
        XCTAssertTrue(n.keepsLive(talking: nil, startingNew: true))
        XCTAssertTrue(n.keepsLive(talking: "b", startingNew: false))
        n.replace(.sessionChat(id: "b", title: "B"))
        XCTAssertTrue(n.keepsLive(talking: "b", startingNew: false))
        n.back()
        XCTAssertFalse(n.keepsLive(talking: "b", startingNew: false))
        n.go(.newSession(space: "plan"))
        n.back()
        XCTAssertFalse(n.keepsLive(talking: nil, startingNew: true))
    }

    func testAGuardedScreenIsLeftOnlyOnceAnswered() {
        var n = NavState(mode: .plan)
        n.go(.sessionChat(id: "s1", title: "Question"))
        let gate = LeaveGate()
        var pending: (() -> Void)?
        let g = LeaveGuard { leave in pending = leave; return true }
        gate.hold(g)
        gate.leave { n.back() }
        XCTAssertEqual(n.top, .sessionChat(id: "s1", title: "Question"))
        pending?()
        XCTAssertEqual(n.top, .home)
        XCTAssertNil(gate.held)
    }

    func testAGuardThatDoesNotAskLetsTheUserLeave() {
        var n = NavState(mode: .plan)
        n.go(.sessionChat(id: "s1", title: "Question"))
        let gate = LeaveGate()
        let g = LeaveGuard { _ in false }
        gate.hold(g)
        gate.leave { n.select("work", root: .backlog) }
        XCTAssertEqual(n.top, .backlog)
        XCTAssertNotNil(gate.held)
        gate.release(LeaveGuard { _ in true })
        XCTAssertNotNil(gate.held)
        gate.release(g)
        XCTAssertNil(gate.held)
    }
}
