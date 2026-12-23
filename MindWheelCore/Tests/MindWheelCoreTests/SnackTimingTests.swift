import XCTest
@testable import MindWheelCore

final class SnackTimingTests: XCTestCase {
    func testLongEnoughToReadLongerForErrorsAndActionsNeverForever() {
        XCTAssertEqual(SnackTiming.millis(text: "Saved.", error: false, hasAction: false), 4_500)
        XCTAssertEqual(SnackTiming.millis(text: "Not sent.", error: true, hasAction: false), 7_000)
        XCTAssertEqual(SnackTiming.millis(text: "New build to test", error: false, hasAction: true), 10_000)
        XCTAssertEqual(SnackTiming.millis(text: String(repeating: "a", count: 95), error: false, hasAction: false), 7_500)
        XCTAssertEqual(SnackTiming.millis(text: String(repeating: "a", count: 1_000), error: true, hasAction: true, expanded: true), 20_000)
        XCTAssertEqual(SnackTiming.seconds(text: "Saved.", error: false, hasAction: false), 4.5)
    }

    func testALongSnackIsTimedByTheTwoLinesItShowsUntilItIsOpened() {
        let long = String(repeating: "a", count: 600)
        XCTAssertEqual(SnackTiming.millis(text: long, error: true, hasAction: false),
                       SnackTiming.millis(text: String(repeating: "a", count: SnackText.twoLines), error: true, hasAction: false))
        XCTAssertLessThanOrEqual(SnackTiming.millis(text: long, error: true, hasAction: false), 14_000)
        XCTAssertGreaterThan(SnackTiming.millis(text: long, error: true, hasAction: false, expanded: true),
                             SnackTiming.millis(text: long, error: true, hasAction: false))
    }

    func testOnlyALongSnackOpensOnATap() {
        XCTAssertFalse(SnackText.isLong("Not sent: the Mac didn't answer in time."))
        XCTAssertTrue(SnackText.isLong(String(repeating: "a", count: SnackText.twoLines + 1)))
        XCTAssertTrue(SnackText.isLong("one\ntwo\nthree"))
    }
}
