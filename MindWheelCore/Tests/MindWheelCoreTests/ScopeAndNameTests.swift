import XCTest
@testable import MindWheelCore

final class ScopeAndNameTests: XCTestCase {
    private let fp = String(repeating: "ab", count: 32)

    private func hello(_ json: String) -> HelloInfo { HelloInfo.parse(parseJSONObject(json)!) }

    private var newer: HelloInfo {
        hello("""
        {"name": "Studio", "title": "Anna's MindWheel", "owner": {"name": "Anna Berg"}, "scope": "mobile",
         "scopes": [
           {"id": "acme", "title": "Overview", "project": "acme", "wide": true, "all": true},
           {"id": "android", "title": "Android", "project": "acme", "shows": ["android"]},
           {"id": "ios", "title": "iOS", "project": "acme", "shows": ["ios"]},
           {"id": "mobile", "title": "Mobile", "project": "acme", "shows": ["android", "ios", "mobile"]}
         ]}
        """)
    }

    func testHelloSaysWhatEachScopeShowsAndWhoseMindWheelItIs() {
        let h = newer
        XCTAssertEqual(h.title, "Anna's MindWheel")
        XCTAssertEqual(h.shownName, "Anna's MindWheel")
        XCTAssertEqual(h.scopes[3].shows, ["android", "ios", "mobile"])
        XCTAssertTrue(h.scopes[0].all)
        let old = hello(#"{"name": "Studio", "scopes": [{"id": "a", "title": "A"}]}"#)
        XCTAssertNil(old.title)
        XCTAssertEqual(old.shownName, "Studio")
        XCTAssertNil(old.scopes[0].shows)
        XCTAssertTrue(Scopes.filteredOnMac(h.scopes))
        XCTAssertFalse(Scopes.filteredOnMac(old.scopes))
    }

    func testACombinedScopeShowsItsPartsAndTheOverviewShowsEverything() {
        let s = newer.scopes
        XCTAssertEqual(Scopes.visible("mobile", in: s), ["android", "ios", "mobile"])
        XCTAssertEqual(Scopes.visible("android", in: s), ["android"])
        XCTAssertNil(Scopes.visible("acme", in: s))
        XCTAssertNil(Scopes.visible(nil, in: s))
        XCTAssertEqual(Scopes.visible("gone", in: s), ["gone"])
    }

    func testAnOlderMacsProjectWideScopeShowsItsProject() {
        let s = [Scope(id: "acme", title: "Acme", project: "acme", wide: true), Scope(id: "android", title: "Android", project: "acme"),
                 Scope(id: "home", title: "Home", project: "home", wide: true)]
        XCTAssertEqual(Scopes.visible("acme", in: s), ["acme", "android"])
        XCTAssertEqual(Scopes.visible("android", in: s), ["android"])
        XCTAssertNil(Scopes.visible("x", in: [Scope(id: "x", title: "All", wide: true)]))
    }

    func testOnlyWhatTheScopeShowsIsKept() {
        let v: Set<String> = ["android", "ios"]
        XCTAssertTrue(Scopes.shows(v, "android"))
        XCTAssertFalse(Scopes.shows(v, "web"))
        XCTAssertFalse(Scopes.shows(v, nil))
        XCTAssertTrue(Scopes.shows(v, nil, unscoped: true))
        XCTAssertTrue(Scopes.shows(nil, "web"))
        XCTAssertTrue(Scopes.showsAny(v, ["web", "ios"]))
        XCTAssertFalse(Scopes.showsAny(v, ["web"]))
    }

    func testHelloKeepsTheNameOwnerAndEachInstancesScope() {
        let studio = StoredPairing(macName: "Studio", hosts: ["h"], port: 7878, fingerprint: fp, token: "t", scope: "android")
        let on = studio.afterHello(host: "h", name: "Studio", info: hello(#"{"title": "Build server", "owner": {"name": "Anna"}, "instance": {"id": "main", "name": "Main"}, "scopes": [{"id": "android"}]}"#))
        XCTAssertEqual(on.title, "Build server")
        XCTAssertEqual(on.owner, "Anna")
        XCTAssertEqual(on.shownName, "Build server")
        XCTAssertEqual(studio.shownName, "Studio")
        XCTAssertEqual(MacChoice.whoLine(on), "Anna's · on Studio")
        var client = on.afterHello(host: "h", name: nil, info: hello(#"{"instance": {"id": "client-a", "name": "Client A"}, "scopes": [{"id": "client-a"}]}"#))
        XCTAssertNil(client.scope)
        XCTAssertEqual(client.instanceScopes, ["main": "android"])
        XCTAssertEqual(client.title, "Build server", "an older answer keeps the name")
        client.scope = "client-a"
        let back = client.afterHello(host: "h", name: nil, info: hello(#"{"instance": {"id": "main", "name": "Main"}, "scopes": [{"id": "android"}]}"#))
        XCTAssertEqual(back.scope, "android")
        XCTAssertEqual(back.instanceScopes["client-a"], "client-a")
        XCTAssertEqual(StoredPairing.from(back.json), back)
    }

    func testAMindWheelSaysWhoseItIsAndOnWhichComputer() {
        XCTAssertEqual(MacChoice.whoLine(name: "Build server", owner: "Anna Berg", machine: "Studio"), "Anna's · on Studio")
        XCTAssertEqual(MacChoice.whoLine(name: "Anna's MindWheel", owner: "Anna", machine: "Studio"), "on Studio")
        XCTAssertNil(MacChoice.whoLine(name: "Studio", owner: nil, machine: "Studio"))
        XCTAssertEqual(MacChoice.possessive("Mads Langkilde"), "Mads'")
        XCTAssertEqual(MacChoice.possessive("Anna"), "Anna's")
    }

    func testAMindWheelsNameComesFromItsInviteAnnouncementAndList() {
        let l = MindWheelLink.parseInvite("mindwheel://join?v=1&hosts=10.0.0.2&port=7979&fp=\(fp)&name=Studio&owner=Anna&title=Anna%27s%20MindWheel")!
        XCTAssertEqual(l.title, "Anna's MindWheel")
        XCTAssertEqual(l.shownName, "Anna's MindWheel")
        XCTAssertEqual(MindWheelLink.from(l.json), l)
        let old = MindWheelLink.parseInvite("mindwheel://join?v=1&hosts=10.0.0.2&fp=\(fp)&name=Studio")!
        XCTAssertNil(old.title)
        XCTAssertEqual(old.shownName, "Studio")
        XCTAssertEqual(old.merged(l).title, "Anna's MindWheel")
        XCTAssertEqual(l.merged(old).title, "Anna's MindWheel")
        XCTAssertEqual(MindWheelLink.nearby(service: "Studio", txt: ["fp": fp, "title": " Build "], host: "10.0.0.2", port: 7878)?.title, "Build")
        XCTAssertNil(MindWheelLink.nearby(service: "Studio", txt: ["fp": fp, "title": ""], host: "10.0.0.2", port: 7878)?.title)
    }

    func testARequestIsForTheMacAndInstanceItWasMadeFor() {
        XCTAssertTrue(ServerTag.same("aaaa/main", "aaaa/main"))
        XCTAssertTrue(ServerTag.same("aaaa/", "aaaa/main"))
        XCTAssertFalse(ServerTag.same("aaaa/main", "aaaa/client-a"))
        XCTAssertFalse(ServerTag.same("aaaa/main", "bbbb/main"))
        XCTAssertFalse(ServerTag.same("aaaa/main", nil))
        var p = StoredPairing(macName: "Studio", hosts: ["h"], port: 7878, fingerprint: fp.uppercased(), token: "t")
        XCTAssertEqual(ServerTag.of(p), "\(fp)/")
        p.instance = "main"
        XCTAssertEqual(ServerTag.of(p), "\(fp)/main")
    }

    func testATapOnAnotherMindWheelsNotificationSwitchesToItAndItsScope() {
        let a = StoredPairing(macName: "A", hosts: ["a"], port: 7878, fingerprint: fp, token: "t")
        let b = StoredPairing(macName: "B", hosts: ["b"], port: 7878, fingerprint: String(repeating: "cd", count: 32), token: "u")
        let pairings = Pairings(macs: [a, b], activeFingerprint: a.fingerprint)
        XCTAssertEqual(NotificationRoute.otherMindWheel(["mindwheel": MindWheelLink.idOf(b.fingerprint)], in: pairings)?.macName, "B")
        XCTAssertNil(NotificationRoute.otherMindWheel(["mindwheel": MindWheelLink.idOf(a.fingerprint)], in: pairings))
        XCTAssertNil(NotificationRoute.otherMindWheel([:], in: pairings))
        XCTAssertEqual(NotificationRoute.scope(["scope": "web"], visible: ["android"]), "web")
        XCTAssertNil(NotificationRoute.scope(["scope": "android"], visible: ["android"]))
        XCTAssertNil(NotificationRoute.scope(["scope": "web"], visible: nil))
    }

    func testFactsKeepToTheScopeOnAnOlderMac() async throws {
        let all = #"{"entries": [{"id": "a", "title": "A", "scope": "android"}, {"id": "w", "title": "W", "scope": "web"}, {"id": "s", "title": "S", "scope": ""}]}"#
        var asked: JSONObject?
        let kept = try await PendingFacts.load(scope: "mobile", visible: ["android", "ios"], macFilters: false) { _, p in
            asked = p
            return parseJSONObject(all)!
        }
        XCTAssertEqual(asked?.string("scope"), "mobile")
        XCTAssertEqual(kept.entries.map(\.id), ["a", "s"])
        let fromMac = try await PendingFacts.load(scope: "mobile", visible: ["android", "ios"]) { _, _ in parseJSONObject(all)! }
        XCTAssertEqual(fromMac.entries.count, 3)
    }
}
