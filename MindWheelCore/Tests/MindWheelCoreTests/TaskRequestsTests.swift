import XCTest
@testable import MindWheelCore

final class TaskRequestsTests: XCTestCase {
    func request(_ id: String, status: String = "pending", canDecide: Bool = true, mine: Bool = false) -> JSONObject {
        let decidedBy: String? = status == "pending" ? nil : "Mads"
        let note: String? = status == "declined" ? "Next sprint" : nil
        return jsonOf(
            ("id", id), ("factory", "f1"), ("factoryName", "API"),
            ("by", jsonOf(("id", "k-anna"), ("name", "Anna"), ("email", "anna@x.dk"), ("device", "Anna's iPhone"), ("role", "member"), ("words", "a b c d"))),
            ("titles", ["Add search", "Fix paging"]), ("items", [Int]()), ("kind", "pbi"), ("scope", "alpha"), ("start", true),
            ("at", 1_766_000_000.0), ("status", status), ("headline", "Anna wants to add 2 tasks to API"),
            ("created", status == "approved" ? [41, 42] : [Int]()), ("decidedBy", decidedBy), ("note", note),
            ("mine", mine), ("canDecide", canDecide))
    }

    func testRequestsParseWithWhoAndWhat() {
        let r = TaskRequest.parse(request("r1"))!
        XCTAssertEqual(r.headline, "Anna wants to add 2 tasks to API")
        XCTAssertEqual(r.who, "Anna · Member · Anna's iPhone")
        XCTAssertEqual(r.what, ["Add search", "Fix paging"])
        XCTAssertTrue(r.isPending && r.start && r.canDecide)

        let queued = TaskRequest.parse(jsonOf(("id", "r2"), ("items", [12, 14]), ("status", "approved"), ("created", [12, 14]),
                                              ("decidedBy", "Bo"), ("by", jsonOf(("name", "Anna"), ("role", "viewer")))))!
        XCTAssertEqual(queued.what, ["#12", "#14"])
        XCTAssertEqual(queued.outcome, "Approved by Bo · #12, #14")
        XCTAssertEqual(queued.byRole, .viewer)
        XCTAssertEqual(queued.headline, "Anna wants to add 2 tasks to a factory")

        XCTAssertEqual(TaskRequest.parse(request("r3", status: "declined"))!.outcome, "Declined by Mads: Next sprint")
        XCTAssertEqual(TaskRequest.parse(jsonOf(("id", "x"), ("status", "something new")))?.status, .pending)
        XCTAssertNil(TaskRequest.parse(jsonOf(("factory", "f1"))))
    }

    func testOnlyPendingOnesThisConnectionMayDecideNeedYou() {
        let list = TaskRequest.list(jsonOf(("requests", [request("done", status: "approved"), request("mine", canDecide: false, mine: true), request("yours")])))
        XCTAssertEqual(TaskRequests.needsYou(list).map(\.id), ["yours"])
        XCTAssertEqual(TaskRequests.ordered(list).map(\.id), ["mine", "yours", "done"])
        XCTAssertTrue(TaskRequests.available(["approvals", "quickWork"]))
        XCTAssertFalse(TaskRequests.available(["quickWork"]))
    }

    func testParamsSayOnlyWhatIsNeeded() {
        XCTAssertEqual(TaskRequests.listParams(pendingOnly: true), jsonOf(("status", "pending")))
        XCTAssertEqual(TaskRequests.listParams(factory: "f1"), jsonOf(("factory", "f1")))
        XCTAssertEqual(TaskRequests.decideParams("r", approve: true, note: "  "), jsonOf(("id", "r"), ("decision", "approve")))
        XCTAssertEqual(TaskRequests.decideParams("r", approve: false, note: " Later "), jsonOf(("id", "r"), ("decision", "decline"), ("note", "Later")))
        XCTAssertEqual(TaskRequests.addParams(factory: "f1", text: "A\nB"), jsonOf(("factory", "f1"), ("text", "A\nB")))
    }

    func testAddingToSomeoneElsesFactorySaysWhetherItWaits() {
        let pending = TaskRequests.added(jsonOf(("status", "pending"), ("created", [Int]()), ("text", "Sent to Mads for approval: 2 tasks for API."),
                                                ("request", request("r1", canDecide: false, mine: true))))
        XCTAssertTrue(pending.pending)
        XCTAssertEqual(pending.text, "Sent to Mads for approval: 2 tasks for API.")
        XCTAssertEqual(pending.request?.id, "r1")
        let added = TaskRequests.added(jsonOf(("status", "added"), ("created", [jsonOf(("id", 41), ("title", "A"))]), ("text", "")))
        XCTAssertFalse(added.pending)
        XCTAssertEqual(added.text, "Created 1 task (#41).")
    }

    func testAddingRulesRoundTripAndKeepDefaults() {
        let a = FactoryAdding.parse(jsonOf(("roles", jsonOf(("member", "direct"), ("owner", "never"), ("viewer", "sometimes"))),
                                           ("people", jsonOf(("k1", "never"), ("k2", "?")))))!
        XCTAssertEqual(a.mode(.member), .direct)
        XCTAssertEqual(a.mode(.admin), .direct)
        XCTAssertEqual(a.mode(.viewer), .never)
        XCTAssertEqual(a.people, ["k1": .never])
        XCTAssertEqual(FactoryAdding.parse(a.json), a)
        let b = a.with(.viewer, .approval).with(person: "k3", .direct).with(person: "k1", nil)
        XCTAssertEqual(b.mode(.viewer), .approval)
        XCTAssertEqual(b.people, ["k3": .direct])
        XCTAssertNil(FactoryAdding.parse(nil))
    }

    func testSharingSendsAddingBackOnlyWhenTheMacGaveIt() {
        let old = FactorySharing.parse(jsonOf(("visibility", "private"), ("rules", [JSONObject]())))
        XCTAssertNil(old.adding)
        XCTAssertNil(old.json["adding"])
        let new = FactorySharing.parse(jsonOf(("visibility", "network"), ("rules", [JSONObject]()),
                                              ("adding", jsonOf(("roles", jsonOf(("admin", "direct"), ("member", "approval"), ("viewer", "never"))),
                                                                ("people", jsonOf(("k", "direct")))))))
        XCTAssertEqual(new.adding?.people["k"], .direct)
        XCTAssertEqual(FactorySharing.parse(new.json), new)
    }

    func testRolesAndAddingComeWithPeopleAndSharedFactories() {
        let n = NetworkInfo.parse(jsonOf(("settings", jsonOf(("joining", "ask"))), ("memberRoles", [jsonOf(("id", "admin"))]), ("pendingRequests", 2),
                                         ("people", [jsonOf(("id", "k"), ("name", "Anna"), ("role", "admin")), jsonOf(("id", "j"), ("name", "Bo"))])))
        XCTAssertTrue(n.hasRoles)
        XCTAssertEqual(n.pendingRequests, 2)
        XCTAssertEqual(n.people.map(\.role), [.admin, .member])
        XCTAssertFalse(NetworkInfo.parse(jsonOf(("settings", jsonOf(("joining", "ask"))))).hasRoles)

        let f = SharedFactory.parse(jsonOf(("id", "f"), ("can", ["see", "view"]), ("adding", "approval"), ("requestsPending", 1)))!
        XCTAssertTrue(f.mayAdd)
        XCTAssertEqual(f.requestsPending, 1)
        XCTAssertFalse(SharedFactory.parse(jsonOf(("id", "f"), ("adding", "never")))!.mayAdd)
        XCTAssertFalse(SharedFactory.parse(jsonOf(("id", "f"), ("can", ["see", "view", "answer", "control"])))!.mayAdd)

        XCTAssertEqual(GuestWelcome.parse(jsonOf(("owner", jsonOf(("name", "Mads"))), ("you", jsonOf(("owner", false), ("role", "admin"))))).roleLine, "you're an Admin")
        XCTAssertNil(GuestWelcome.parse(jsonOf(("owner", jsonOf(("name", "Mads"))), ("you", jsonOf(("owner", false))))).roleLine)
        XCTAssertEqual(GuestWelcome.parse(jsonOf(("you", jsonOf(("role", "viewer"))))).roleLine, "you're a Viewer")
    }
}
