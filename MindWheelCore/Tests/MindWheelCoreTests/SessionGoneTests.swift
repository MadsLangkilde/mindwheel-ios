import XCTest
@testable import MindWheelCore

final class SessionGoneTests: XCTestCase {
    func testOnlyTheMacsNoSuchSessionMeansGone() {
        XCTAssertTrue(SessionGone.of(RemoteError(ErrorCode.notFound, "No such session")))
        XCTAssertTrue(SessionGone.of(RemoteError(ErrorCode.failed, "No such session.")))
        XCTAssertFalse(SessionGone.of(RemoteError(ErrorCode.timeout, "The Mac didn't answer in time.")))
        XCTAssertFalse(SessionGone.of(CancellationError()))
        XCTAssertTrue(SessionGone.of(ActionOutcome(status: .failed, speech: "No such session.")))
        XCTAssertFalse(SessionGone.of(ActionOutcome(status: .done, speech: "No such session.")))
        XCTAssertFalse(SessionGone.of(ActionOutcome(status: .failed, speech: "That didn't work.")))
    }
}
