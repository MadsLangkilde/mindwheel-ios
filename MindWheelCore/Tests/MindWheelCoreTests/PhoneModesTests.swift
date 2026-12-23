import XCTest
@testable import MindWheelCore

private func sec(_ id: String, needs: Int = 0, count: Int? = nil) -> NavSection {
    NavSection(id: id, title: NavSection.defaultTitle(id), count: count, needsYou: needs)
}

private let planSections = ["home", "today", "reminders", "goals", "project", "sessions", "inbox", "decisions", "meetings", "discussions",
                            "ideas", "research", "facts", "followups", "references", "backlog", "pullRequests", "architecture"].map { sec($0) }
private let buildSections = ["overview", "factories", "testing", "sessions"].map { sec($0) }

private final class MemoryStore: PlainStore {
    var values: [String: String] = [:]
    func string(_ name: String) -> String? { values[name] }
    func set(_ name: String, _ value: String?) { values[name] = value }
}

final class TabLayoutTests: XCTestCase {
    func testDefaultBars() {
        XCTAssertEqual(TabLayout.bar(nil, mode: .plan, sections: planSections).map(\.id), ["home", "section:backlog", "knowledge", "meetings", "more"])
        XCTAssertEqual(TabLayout.bar(nil, mode: .build, sections: buildSections).map(\.id), ["home", "factories", "work", "test", "more"])
        XCTAssertEqual(TabLayout.bar(nil, mode: .plan, sections: planSections).map { $0.root(mode: .plan) }[1], .backlog)
        XCTAssertEqual(TabLayout.bar(nil, mode: .build, sections: buildSections).map { $0.root(mode: .build) }[3], .test)
    }

    func testAPlanWithoutABacklogTakesVoice() {
        let noBacklog = planSections.filter { $0.id != "backlog" }
        XCTAssertEqual(TabLayout.bar(nil, mode: .plan, sections: noBacklog).map(\.id), ["home", "knowledge", "meetings", "voice", "more"])
    }

    func testSessionsAreNeverATabButTheirMenuCarriesWhatWaits() {
        XCTAssertFalse(TabLayout.bar(["sessions", "section:sessions", "voice"], mode: .plan, sections: planSections).map(\.id).contains { $0.contains("sessions") })
        XCTAssertFalse(TabLayout.pickable(.build, sections: buildSections).contains { $0.id.contains("sessions") })
        XCTAssertFalse(TabLayout.more(.plan, sections: planSections, bar: TabLayout.bar(nil, mode: .plan, sections: planSections))
            .contains { $0.id.contains("sessions") })
        XCTAssertNil(PhoneTab(rawValue: "sessions"))
        XCTAssertEqual(TabBadges.sessions(.plan, sections: [sec("sessions", needs: 2), sec("today", needs: 3)]), 2)
        XCTAssertEqual(TabBadges.sessions(.build, sections: [sec("sessions", needs: 3), sec("factories", needs: 1)]), 3)
    }

    func testTheUsersChoiceIsKeptAndToppedUp() {
        XCTAssertEqual(TabLayout.bar(["section:research", "voice", "sessions"], mode: .plan, sections: planSections).map(\.id),
                       ["home", "section:research", "voice", "section:backlog", "more"])
        XCTAssertEqual(TabLayout.slots(["voice", "voice", "gone", "section:nothere"], mode: .plan, sections: planSections).map(\.id),
                       ["voice", "section:backlog", "knowledge"])
        XCTAssertEqual(TabLayout.slots(["home", "more", "test"], mode: .build, sections: buildSections).map(\.id), ["test"])
    }

    func testAnyNumberOfTabsFromNoneToWhatFits() {
        XCTAssertEqual(TabLayout.bar([], mode: .build, sections: buildSections).map(\.id), ["home", "more"])
        XCTAssertEqual(TabLayout.bar(["work"], mode: .build, sections: buildSections).map(\.id), ["home", "work", "more"])
        let five = ["knowledge", "meetings", "voice", "section:research", "section:today"]
        XCTAssertEqual(TabLayout.bar(five, mode: .plan, sections: planSections).map(\.id), ["home"] + five + ["more"])
        XCTAssertEqual(TabLayout.bar(five, mode: .plan, sections: planSections, fits: 3).map(\.id), ["home", "knowledge", "meetings", "voice", "more"])
        XCTAssertEqual(TabLayout.bar(five, mode: .plan, sections: planSections, fits: 0).map(\.id), ["home", "more"])
        let bar = TabLayout.bar(five, mode: .plan, sections: planSections, fits: 3)
        XCTAssertTrue(TabLayout.more(.plan, sections: planSections, bar: bar).map(\.id).contains("section:research"))
        XCTAssertEqual(TabLayout.slots(["gone"], mode: .plan, sections: planSections).map(\.id), ["section:backlog"])
    }

    func testWhatFitsDependsOnTheWindowsWidth() {
        XCTAssertEqual(TabLayout.freeSlots(width: 375), 3)
        XCTAssertEqual(TabLayout.freeSlots(width: 393), 4)
        XCTAssertEqual(TabLayout.freeSlots(width: 100), 0)
        XCTAssertEqual(TabLayout.freeSlots(width: 1_024), TabLayout.mostFree)
    }

    func testHeldSectionsCannotBePickedTwice() {
        let ids = TabLayout.pickable(.plan, sections: planSections).map(\.id)
        XCTAssertTrue(ids.contains("section:research"))
        XCTAssertTrue(ids.contains("section:backlog"))
        XCTAssertFalse(ids.contains("section:facts"))
        XCTAssertFalse(ids.contains("section:meetings"))
        XCTAssertFalse(ids.contains("section:project"))
        XCTAssertFalse(TabLayout.pickable(.build, sections: buildSections + [sec("backlog")]).map(\.id).contains("section:backlog"))
        XCTAssertEqual(Array(ids.prefix(6)), ["knowledge", "meetings", "factories", "work", "test", "voice"])
    }

    func testWhatIsNotATabGoesToMoreInTheMacsOrder() {
        let bar = TabLayout.bar(nil, mode: .plan, sections: planSections)
        XCTAssertEqual(TabLayout.more(.plan, sections: planSections, bar: bar).map(\.id),
                       ["section:today", "section:reminders", "section:goals", "section:inbox", "section:discussions", "section:research",
                        "work", "section:architecture"])
        let buildBar = TabLayout.bar(nil, mode: .build, sections: buildSections)
        XCTAssertEqual(TabLayout.more(.build, sections: buildSections, bar: buildBar).map(\.id), [])
        let noFactories = TabLayout.bar(["voice", "test", "work"], mode: .build, sections: buildSections)
        XCTAssertEqual(TabLayout.more(.build, sections: buildSections, bar: noFactories).map(\.id), ["factories"])
        let noWork = TabLayout.bar(["voice", "factories", "section:strategies"], mode: .build, sections: buildSections + [sec("strategies")])
        XCTAssertEqual(TabLayout.more(.build, sections: buildSections + [sec("strategies")], bar: noWork).map(\.id), ["work", "test"])
    }

    func testAKnowledgeTabMovedAwaySendsItsSectionsToMore() {
        let bar = TabLayout.bar(["section:research", "meetings", "voice"], mode: .plan, sections: planSections)
        let more = TabLayout.more(.plan, sections: planSections, bar: bar).map(\.id)
        XCTAssertTrue(more.contains("knowledge"))
        XCTAssertEqual(more.filter { $0 == "knowledge" }.count, 1)
    }

    func testRoundTrip() {
        XCTAssertEqual(TabLayout.parse(TabLayout.serialize(["a", "section:b"])), ["a", "section:b"])
        XCTAssertNil(TabLayout.parse(""))
        XCTAssertEqual(TabLayout.parse(TabLayout.serialize([])), [])
        XCTAssertEqual(TabLayout.parse(TabLayout.serialize(["home", "a", "more"])), ["a"])
    }
}

final class TabBadgeTests: XCTestCase {
    func testBadgesGoOnTheTabThatHoldsTheSection() {
        let sections = [sec("sessions", needs: 2, count: 9), sec("today", needs: 3, count: 3), sec("inbox", count: 7), sec("research")]
        let bar = TabLayout.bar(nil, mode: .plan, sections: sections)
        let b = TabBadges.badges(.plan, sections: sections, bar: bar, extras: ["inbox": 4, "factsToApprove": 5])
        XCTAssertNil(b["sessions"])
        XCTAssertEqual(b["knowledge"], 5)
        XCTAssertEqual(b["more"], 4)
        XCTAssertNil(b["home"])
        XCTAssertEqual(TabBadges.sessions(.plan, sections: sections), 2)
    }

    func testBuildFactoriesAndOverviewWaits() {
        let sections = [sec("overview", needs: 1), sec("factories", needs: 2), sec("sessions", needs: 3)]
        let bar = TabLayout.bar(nil, mode: .build, sections: sections)
        let b = TabBadges.badges(.build, sections: sections, bar: bar)
        XCTAssertEqual(b, ["factories": 2, "work": 1])
        let without = TabLayout.bar(["voice", "test", "work"], mode: .build, sections: sections)
        XCTAssertEqual(TabBadges.badges(.build, sections: sections, bar: without)["more"], 2)
    }

    func testWhatWaitsIsOnATabTheSessionsMenuOrMore() {
        let sections = [sec("overview", needs: 1), sec("factories", needs: 2), sec("sessions", needs: 3), sec("testing", needs: 4)]
        for saved in [nil, ["voice", "test", "work"]] as [[String]?] {
            let bar = TabLayout.bar(saved, mode: .build, sections: sections)
            let onTabs = TabBadges.badges(.build, sections: sections, bar: bar).values.reduce(0, +)
            XCTAssertEqual(TabBadges.modeTotal(.build, sections: sections), onTabs + TabBadges.sessions(.build, sections: sections))
        }
    }

    func testTheOtherModeShowsWhatWaitsThere() {
        let s = AppStructure(modes: [ModeStructure(mode: .plan, title: "Plan", sections: [sec("sessions", needs: 1)]),
                                     ModeStructure(mode: .build, title: "Build", sections: [sec("sessions", needs: 2), sec("factories", needs: 1)])])
        XCTAssertEqual(TabBadges.otherMode(current: .plan, structure: s), [.build: 3])
        XCTAssertEqual(TabBadges.otherMode(current: .build, structure: s, extras: [.plan: ["factsToApprove": 2]]), [.plan: 3])
        let calm = AppStructure(modes: [ModeStructure(mode: .build, title: "Build", sections: [sec("testing", needs: 4)])])
        XCTAssertEqual(TabBadges.otherMode(current: .plan, structure: calm), [:])
    }
}

final class DeepLinkTests: XCTestCase {
    private let bars: [Mode: [String]] = [.plan: ["home", "section:backlog", "knowledge", "meetings", "more"],
                                          .build: ["home", "factories", "work", "test", "more"]]

    func testScreensOpenInTheirModeAndTab() {
        XCTAssertEqual(DeepLink.target(.factoryBoard(id: "f", name: "F"), current: .plan, bars: bars),
                       DeepTarget(mode: .build, tab: "factories", path: [.factoryBoard(id: "f", name: "F")]))
        XCTAssertEqual(DeepLink.target(.factories, current: .plan, bars: bars), DeepTarget(mode: .build, tab: "factories", path: []))
        XCTAssertEqual(DeepLink.target(.entry(id: "e"), current: .build, bars: bars), DeepTarget(mode: .plan, tab: "knowledge", path: [.entry(id: "e")]))
        XCTAssertEqual(DeepLink.target(.home, current: .build, bars: bars), DeepTarget(mode: .build, tab: "home", path: []))
        XCTAssertEqual(DeepLink.target(.test, current: .plan, bars: bars), DeepTarget(mode: .build, tab: "test", path: []))
    }

    func testASessionOpensOverHome() {
        XCTAssertEqual(DeepLink.target(.sessionChat(id: "s", title: "S"), current: .build, bars: bars),
                       DeepTarget(mode: .build, tab: "home", path: [.sessionChat(id: "s", title: "S")]))
        XCTAssertEqual(DeepLink.target(.sessions(space: "build"), current: .plan, bars: bars),
                       DeepTarget(mode: .build, tab: "home", path: [.sessions(space: "build")]))
        XCTAssertEqual(DeepLink.target(.newSession(space: "plan", ask: false), current: .build, bars: bars),
                       DeepTarget(mode: .plan, tab: "home", path: [.newSession(space: "plan", ask: false)]))
    }

    func testTestOpensInWorkWhenTestIsNoTab() {
        let noTest: [Mode: [String]] = [.plan: bars[.plan]!, .build: ["home", "factories", "work", "voice", "more"]]
        XCTAssertEqual(DeepLink.target(.test, current: .plan, bars: noTest), DeepTarget(mode: .build, tab: "work", path: [.test]))
    }

    func testAPlaceThatIsNoTabOpensFromMore() {
        XCTAssertEqual(DeepLink.target(.voice, current: .plan, bars: bars), DeepTarget(mode: .plan, tab: "more", path: [.voice]))
        XCTAssertEqual(DeepLink.target(.otherMindWheels(invite: "x"), current: .build, bars: bars),
                       DeepTarget(mode: .build, tab: "more", path: [.otherMindWheels(invite: "x")]))
        XCTAssertEqual(DeepLink.target(.more, current: .build, bars: bars), DeepTarget(mode: .build, tab: "more", path: []))
    }
}

final class TileGridTests: XCTestCase {
    func testPackingFillsHoles() {
        let p = TileGrid.pack([Tile(.facts, .small), Tile(.today, .wide), Tile(.followups, .small)], columns: 2)
        XCTAssertEqual(p.map { [$0.row, $0.col] }, [[0, 0], [1, 0], [0, 1]])
        XCTAssertEqual(TileGrid.rows(p), 2)
    }

    func testTheDefaultHomesPack() {
        let plan = TileGrid.pack(DashboardLayout.standard(.plan).tiles, columns: 2)
        XCTAssertEqual(plan.map { "\($0.tile.id.rawValue)@\($0.row),\($0.col)" },
                       ["needsYou@0,0", "today@2,0", "facts@3,0", "followups@3,1", "recentPlan@4,0", "statistics@5,0"])
        let wide = TileGrid.pack(DashboardLayout.standard(.build).tiles, columns: 4)
        XCTAssertEqual(wide.map { "\($0.tile.id.rawValue)@\($0.row),\($0.col)" },
                       ["needsYou@0,0", "working@0,2", "factories@1,2", "pullRequests@2,0", "latestBuild@2,1", "statistics@2,2"])
    }

    func testEveryTileComesInAllThreeSizes() {
        for id in TileId.allCases {
            XCTAssertEqual(id.sizes, [.small, .wide, .large], id.rawValue)
            XCTAssertTrue(id.sizes.contains(id.usual))
        }
        var l = DashboardLayout([Tile(.connection, .small), Tile(.ask, .wide)], mode: .plan)
        l.cycleSize(.connection)
        l.cycleSize(.ask)
        XCTAssertEqual(l.tiles, [Tile(.connection, .wide), Tile(.ask, .large)])
    }

    func testRowsAreSquareCellsWhateverTheTilesShow() {
        let placed = TileGrid.pack([Tile(.needsYou, .large), Tile(.facts, .small), Tile(.today, .wide), Tile(.usage, .small)], columns: 2)
        let f = TileMetrics.frames(placed, width: 362, columns: 2, spacing: 12)
        XCTAssertEqual(TileMetrics.columnWidth(width: 362, columns: 2, spacing: 12), 175)
        XCTAssertEqual(f[0], TileFrame(x: 0, y: 0, width: 362, height: 362))
        XCTAssertEqual(f[1], TileFrame(x: 0, y: 374, width: 175, height: 175))
        XCTAssertEqual(f[2], TileFrame(x: 0, y: 561, width: 362, height: 175))
        XCTAssertEqual(f[3], TileFrame(x: 187, y: 374, width: 175, height: 175))
        XCTAssertEqual(TileMetrics.height(placed, width: 362, columns: 2, spacing: 12), 736)
        XCTAssertEqual(TileMetrics.height([], width: 362, columns: 2, spacing: 12), 0)
    }

    func testOnlyAccessibilityTextGrowsRows() {
        XCTAssertEqual(TileMetrics.rowHeight(columnWidth: 160, textScale: 0.8), 160)
        XCTAssertEqual(TileMetrics.rowHeight(columnWidth: 160, textScale: 1.5), 240)
        let small = TileMetrics.size(.small, width: 362, columns: 2, spacing: 12)
        let wide = TileMetrics.size(.wide, width: 362, columns: 2, spacing: 12)
        let large = TileMetrics.size(.large, width: 362, columns: 2, spacing: 12)
        XCTAssertEqual(small.width, small.height)
        XCTAssertEqual(wide.height, small.height)
        XCTAssertEqual(large.width, large.height)
        XCTAssertNotEqual(wide.height, large.height)
    }

    func testWhatFitsInALargeTile() {
        XCTAssertEqual(TileMetrics.largeRows(height: 362), 6)
        XCTAssertEqual(TileMetrics.largeRows(height: 318), 5)
        XCTAssertEqual(TileMetrics.largeRows(height: 250), 4)
        XCTAssertEqual(TileMetrics.largeRows(height: 362, textScale: 2), 2)
        XCTAssertEqual(TileMetrics.largeRows(height: 10), 1)
        XCTAssertEqual(TileMetrics.more(total: 5, shown: 2), "+3 more")
        XCTAssertNil(TileMetrics.more(total: 2, shown: 2))
    }

    func testFourColumnsOnAWideScreen() {
        let placed = TileGrid.pack(DashboardLayout.standard(.build).tiles, columns: 4)
        let f = TileMetrics.frames(placed, width: 804, columns: 4, spacing: 12)
        XCTAssertEqual(f[0].width, f[0].height)
        XCTAssertEqual(f[1].x, 2 * (192 + 12))
        XCTAssertEqual(f[3].y, 2 * (192 + 12))
    }

    func testALargeTileWaitsForRoom() {
        let p = TileGrid.pack([Tile(.facts, .small), Tile(.needsYou, .large), Tile(.backlog, .small)], columns: 2)
        XCTAssertEqual(p.map { [$0.row, $0.col] }, [[0, 0], [1, 0], [0, 1]])
        XCTAssertEqual(TileGrid.columns(width: 390), 2)
        XCTAssertEqual(TileGrid.columns(width: 820), 4)
    }
}

final class DashboardLayoutTests: XCTestCase {
    func testDefaults() {
        XCTAssertEqual(DashboardLayout.standard(.plan).tiles.map(\.id), [.needsYou, .today, .facts, .followups, .recentPlan, .statistics])
        XCTAssertEqual(DashboardLayout.standard(.build).tiles.map(\.id), [.needsYou, .working, .factories, .pullRequests, .latestBuild, .statistics])
        XCTAssertEqual(DashboardLayout.standard(.plan).tiles.first?.size, .large)
    }

    func testMoveResizeHideAddReset() {
        var l = DashboardLayout.standard(.plan)
        l.move(.recentPlan, to: 0)
        XCTAssertEqual(l.tiles.first?.id, .recentPlan)
        l.move(.facts, onto: .recentPlan)
        XCTAssertEqual(l.tiles.prefix(2).map(\.id), [.facts, .recentPlan])
        l.resize(.facts, to: .wide)
        XCTAssertEqual(l.tiles[0].size, .wide)
        l.cycleSize(.facts)
        XCTAssertEqual(l.tiles[0].size, .large)
        l.cycleSize(.facts)
        XCTAssertEqual(l.tiles[0].size, .small)
        l.cycleSize(.facts)
        XCTAssertEqual(l.tiles[0].size, .wide)
        l.hide(.today)
        XCTAssertFalse(l.contains(.today))
        XCTAssertTrue(l.addable.contains(.today))
        l.add(.today)
        XCTAssertEqual(l.tiles.last, Tile(.today, .wide))
        l.add(.working)
        XCTAssertFalse(l.contains(.working))
        l.add(.usage, size: .wide)
        XCTAssertEqual(l.tiles.last, Tile(.usage, .wide))
        XCTAssertFalse(l.isStandard)
        l.reset()
        XCTAssertTrue(l.isStandard)
    }

    func testRoundTripAndUnknownTiles() {
        var l = DashboardLayout.standard(.build)
        l.hide(.factories)
        XCTAssertEqual(DashboardLayout.parse(l.serialized, mode: .build), l)
        let odd = DashboardLayout.parse("gone:wide,facts:small,usage:huge,usage:small,working:large,connection:large", mode: .build)!
        XCTAssertEqual(odd.tiles, [Tile(.usage, .small), Tile(.working, .large), Tile(.connection, .large)])
        XCTAssertNil(DashboardLayout.parse(nil, mode: .plan))
        XCTAssertEqual(DashboardLayout.parse("", mode: .plan)?.tiles, [])
    }

    func testTheOldHomeCardsBecomeTilesOnce() {
        var old = DashboardConfig.standard
        old.set(.today, on: true)
        old.set(.builds, on: true)
        old.set(.ask, on: false)
        old.move(from: IndexSet(integer: HomeCard.allCases.firstIndex(of: .today)!), to: 0)
        XCTAssertEqual(old.cards, [.today, .needsYou, .working, .recent, .factories, .builds])
        XCTAssertEqual(DashboardLayout.migrate(old, mode: .plan)?.tiles, [Tile(.today, .wide), Tile(.needsYou, .large), Tile(.recentPlan, .wide)])
        XCTAssertEqual(DashboardLayout.migrate(old, mode: .build)?.tiles,
                       [Tile(.needsYou, .large), Tile(.working, .wide), Tile(.factories, .wide), Tile(.latestBuild, .small)])
        XCTAssertNil(DashboardLayout.migrate(.standard, mode: .plan))
        XCTAssertEqual(DashboardLayout.migrate(DashboardConfig.parse("reminders"), mode: .build), .standard(.build))

        let store = MemoryStore()
        let layouts = PhoneLayouts(store: store)
        XCTAssertTrue(layouts.migrate(oldHomeCards: old.serialized))
        XCTAssertEqual(layouts.home(.plan, instance: "mac/work").tiles.first, Tile(.today, .wide))
        XCTAssertFalse(layouts.migrate(oldHomeCards: old.serialized))
        let fresh = PhoneLayouts(store: MemoryStore())
        XCTAssertFalse(fresh.migrate(oldHomeCards: ""))
        XCTAssertTrue(fresh.home(.plan, instance: nil).isStandard)
    }
}

final class PhoneLayoutStoreTests: XCTestCase {
    func testPerInstanceThenPerModeThenDefault() {
        let layouts = PhoneLayouts(store: MemoryStore())
        XCTAssertTrue(layouts.home(.build, instance: "a").isStandard)
        var l = DashboardLayout.standard(.build)
        l.hide(.latestBuild)
        layouts.save(.home, mode: .build, instance: "a", l.serialized)
        XCTAssertEqual(layouts.home(.build, instance: "a"), l)
        XCTAssertEqual(layouts.home(.build, instance: "b"), l)
        var other = l
        other.hide(.working)
        layouts.save(.home, mode: .build, instance: "b", other.serialized)
        XCTAssertEqual(layouts.home(.build, instance: "a"), l)
        XCTAssertEqual(layouts.home(.build, instance: "b"), other)
        XCTAssertTrue(layouts.home(.plan, instance: "a").isStandard)
        layouts.save(.tabs, mode: .plan, instance: "a", "voice,sessions")
        XCTAssertEqual(layouts.tabs(.plan, instance: "a"), ["voice", "sessions"])
        XCTAssertNil(layouts.tabs(.build, instance: "a"))
    }
}

final class StripLayoutTests: XCTestCase {
    func testOrderHideShowAndRows() {
        let available = ["f1", "f2", "f3"]
        var s = StripLayout()
        XCTAssertEqual(s.shown(available), available)
        XCTAssertEqual(s.visible(available, columns: 2), ["f1", "f2"])
        s.move("f3", to: 0, available: available)
        XCTAssertEqual(s.shown(available), ["f3", "f1", "f2"])
        s.hide("f1")
        XCTAssertEqual(s.shown(available), ["f3", "f2"])
        XCTAssertEqual(s.hiddenOf(available), ["f1"])
        s.setRows(2)
        XCTAssertEqual(s.visible(available + ["f4", "f5"], columns: 2), ["f3", "f2", "f4", "f5"])
        s.move("f2", onto: "f3", available: available)
        XCTAssertEqual(s.shown(available), ["f2", "f3"])
        XCTAssertEqual(StripLayout.parse(s.serialized), s)
        s.show("f1")
        XCTAssertEqual(s.shown(available), ["f2", "f3", "f1"])
        XCTAssertTrue(StripLayout.parse("").isStandard)
        XCTAssertEqual(StripLayout.parse("7|a").rows, 1)
    }
}
