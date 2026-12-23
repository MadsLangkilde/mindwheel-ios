import XCTest
@testable import MindWheelCore

/// Reminders and test builds keep to the chosen scope (remote-api.md, Only the selected scope).
final class ScopedListsTests: XCTestCase {
    let scopes = [
        Scope(id: "everything", title: "Overview", project: "acme", projectTitle: "Acme", wide: true, all: true),
        Scope(id: "mobile", title: "Mobile", project: "acme", projectTitle: "Acme", shows: ["mobile", "android", "ios"]),
        Scope(id: "android", title: "Android", project: "acme", projectTitle: "Acme", shows: ["android"]),
        Scope(id: "web", title: "Web", project: "shop", projectTitle: "Shop", shows: ["web"]),
    ]

    let reminders = parseJSONObject("""
        {"reminders":[{"id":"reminders/a","title":"Ship the beta","scope":"android","due":"2026-12-24"},
                      {"id":"reminders/b","title":"Call the dentist","scope":null},
                      {"id":"reminders/c","title":"Renew the domain","scope":"web"}]}
        """)!

    func testAReminderShowsInItsScopeAndOneOfNoScopeOnlyWithEverything() {
        let all = reminders.objects("reminders")
        XCTAssertEqual(ScopedReminders.keep(all, visible: Scopes.visible("mobile", in: scopes)).map { $0.string("title") }, ["Ship the beta"])
        XCTAssertEqual(ScopedReminders.keep(all, visible: Scopes.visible("web", in: scopes)).map { $0.string("title") }, ["Renew the domain"])
        XCTAssertEqual(ScopedReminders.keep(all, visible: Scopes.visible("everything", in: scopes)).count, 3)
        XCTAssertEqual(ScopedReminders.keep(all, visible: nil).count, 3)
    }

    func testAnOlderMacsAnswerIsKeptToTheScopeAndCountedAgain() {
        let o = ActionOutcome(status: .done, speech: "3 reminders. The first: Call the dentist.", data: reminders, dataValue: .object(reminders))
        let kept = ScopedReminders.keep(o, visible: Scopes.visible("mobile", in: scopes))
        XCTAssertEqual(kept.speech, "1 reminder. The first: Ship the beta, due 2026-12-24.")
        XCTAssertEqual(kept.data.objects("reminders").map { $0.string("id") }, ["reminders/a"])
        XCTAssertEqual(kept.dataValue?.object?.objects("reminders").count, 1)
        XCTAssertEqual(ScopedReminders.keep(o, visible: nil), o)
        XCTAssertEqual(ScopedReminders.keep(o, visible: ["ios"]).speech, "No reminders in this scope.")
    }

    func testTheRemindersOfNoScopeAreInTheScopeThatShowsEverything() {
        XCTAssertEqual(ScopedReminders.elsewhere("android", scopes: scopes), "Overview")
        XCTAssertNil(ScopedReminders.elsewhere("everything", scopes: scopes))
        XCTAssertNil(ScopedReminders.elsewhere("android", scopes: Array(scopes.dropFirst())))
    }

    func testATargetSaysItsScopeAndTheAnswerWhoseBuildsItLists() {
        let status = parseJSONObject(#"{"targets":[{"id":"a1","scope":"android","type":"android"},{"id":"w1","type":"web"}],"scopes":["android","ios","mobile"],"all":false}"#)
        XCTAssertEqual(TestTarget.list(status).map(\.scope), ["android", nil])
        XCTAssertEqual(TestTarget.covers(status, scope: "mobile"), ["android", "ios", "mobile"])
        XCTAssertNil(TestTarget.covers(parseJSONObject(#"{"targets":[],"scopes":["web"],"all":true}"#), scope: "everything"))
        XCTAssertEqual(TestTarget.covers(parseJSONObject(#"{"targets":[]}"#), scope: "mobile"), ["mobile"])
        XCTAssertEqual(TestTarget.covers(parseJSONObject(#"{"targets":[]}"#), scope: nil), [])
    }

    func testTheBuildsOfTheScopesAnAnswerCoversFollowItAndOthersStay() {
        func build(_ id: String, _ scope: String) -> Delivery { Delivery(id: id, scope: scope, kind: "url", title: id) }
        let old = [build("gone", "android"), build("web", "web"), build("loose", ""), build("kept", "ios")]
        var list = DeliveryList(old)
        list.replaceShown(covers: ["android", "ios", "mobile"], [build("kept", "ios")])
        XCTAssertEqual(list.items.map(\.id), ["kept", "web"])
        list = DeliveryList(old)
        list.replaceShown(covers: nil, [build("kept", "ios")])
        XCTAssertEqual(list.items.map(\.id), ["kept"])
        list = DeliveryList(old)
        XCTAssertEqual(list.of(visible: Scopes.visible("mobile", in: scopes)).map(\.id), ["gone", "loose", "kept"])
    }
}
