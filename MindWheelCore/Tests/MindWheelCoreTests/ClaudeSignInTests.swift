import XCTest
@testable import MindWheelCore

final class ClaudeSignInTests: XCTestCase {
    private func parse(_ json: String) -> ClaudeSignIn { ClaudeSignIn.parse(parseJSONObject(json)!) }

    func testReadsTheSignInTheMacNeeds() {
        let s = parse("""
        {"needed": true, "phase": "waitingForCode", "machine": "Mac", "headline": "Claude needs you to sign in again",
         "reason": "Failed to authenticate: this login reached its time limit and cannot be renewed.", "since": 1797000000,
         "sessions": [{"id": "s1", "title": "Fix the login", "factory": "Alpha"}, {"title": "no id: left out"}],
         "url": "https://claude.ai/oauth/authorize?abc", "startedFrom": "phone"}
        """)
        XCTAssertTrue(s.needed && s.running && s.shows)
        XCTAssertEqual(s.phase, .waitingForCode)
        XCTAssertEqual(s.url?.absoluteString, "https://claude.ai/oauth/authorize?abc")
        XCTAssertEqual(s.sessions.map(\.id), ["s1"])
        XCTAssertEqual(s.sessions.first?.factory, "Alpha")
        XCTAssertEqual(s.detail(), "1 session waits for it and carries on once you have: Fix the login.")
        XCTAssertEqual(s.startedFrom, "phone")
    }

    func testAnOlderOrQuietMacShowsNothing() {
        let s = parse(#"{"needed": false, "phase": "idle", "sessions": []}"#)
        XCTAssertFalse(s.shows)
        XCTAssertEqual(s.headline, "Claude needs you to sign in again")
        XCTAssertEqual(s.machine, "Mac")
        XCTAssertNil(s.detail())
        XCTAssertEqual(parse(#"{"phase": "something new"}"#).phase, .idle)
        XCTAssertNil(parse(#"{"url": "http://example.com"}"#).url)
    }

    func testAFailureShowsUntilItIsTriedAgain() {
        let s = parse(#"{"needed": true, "phase": "failed", "message": "That code wasn't accepted."}"#)
        XCTAssertTrue(s.shows)
        XCTAssertFalse(s.running)
        let many = parse("""
        {"needed": true, "phase": "idle", "sessions": [{"id": "a", "title": "A"}, {"id": "b", "title": "B"},
         {"id": "c", "title": "C"}, {"id": "d", "title": "D"}, {"id": "e", "title": "E"}]}
        """)
        XCTAssertEqual(many.detail(), "5 sessions wait for it and carry on once you have: A, B, C and 2 more.")
    }

    func testSaysWhoItSignedIn() {
        let s = parse(#"{"needed": false, "phase": "done", "account": "me@example.com", "sessions": []}"#)
        XCTAssertFalse(s.shows)
        XCTAssertEqual(s.doneLine(), "Claude is signed in again as me@example.com.")
    }

    func testCleansThePastedCodeAsTheMacDoes() {
        XCTAssertEqual(ClaudeSignIn.cleanCode("  abc123#state456 \n"), "abc123#state456")
        XCTAssertEqual(ClaudeSignIn.cleanCode("abc\n123#st ate"), "abc123#state")
        XCTAssertEqual(ClaudeSignIn.cleanCode("https://platform.claude.com/oauth/code/callback?code=abc&state=xyz"), "abc#xyz")
        XCTAssertEqual(ClaudeSignIn.cleanCode("https://platform.claude.com/oauth/code/callback?code=abc"), "abc")
        XCTAssertNil(ClaudeSignIn.cleanCode(" \n "))
    }

    func testSessionsSayWhenTheyWaitForIt() {
        let waits = SessionInfo.parse(parseJSONObject(#"{"id":"s1","needsSignIn":true,"canRetry":true}"#)!)
        XCTAssertTrue(waits.needsSignIn)
        XCTAssertFalse(SessionInfo.parse(parseJSONObject(#"{"id":"s1"}"#)!).needsSignIn)
        let items = [ChatItem(id: 0, role: "user", text: "Fix the login"),
                     ChatItem(id: 1, role: "error", text: "Claude's sign-in has run out, so this didn't run."),
                     ChatItem(id: 2, role: "status", text: "Stopped")]
        XCTAssertEqual(ClaudeSignIn.errorIndex(items, session: waits, busy: false, shows: true), 1)
        XCTAssertNil(ClaudeSignIn.errorIndex(items, session: waits, busy: true, shows: true))
        XCTAssertNil(ClaudeSignIn.errorIndex(items, session: waits, busy: false, shows: false), "an older Mac: Try Again as before")
    }
}
