import Foundation
import Network
import XCTest
@testable import MindWheelCore

final class SignInCallbackTests: XCTestCase {
    private let page = "https://claude.com/cai/oauth/authorize?code=true&client_id=client&response_type=code"
        + "&redirect_uri=http%3A%2F%2Flocalhost%3A57330%2Fcallback&scope=user%3Ainference&code_challenge=ch&state=st4te"

    func testReadsTheOneTapSignInFromTheMac() {
        let s = ClaudeSignIn.parse(parseJSONObject(#"{"needed": true, "phase": "waitingForCode", "url": "https://claude.ai/oauth/authorize?abc", "browserUrl": "\#(page)", "callbackPort": 57330}"#)!)
        XCTAssertEqual(s.browserURL?.absoluteString, page)
        XCTAssertEqual(s.callbackPort, 57330)
        XCTAssertEqual(s.state, "st4te")
        XCTAssertTrue(s.oneTap)
        let older = ClaudeSignIn.parse(parseJSONObject(#"{"needed": true, "phase": "waitingForCode", "url": "https://claude.ai/oauth/authorize?abc"}"#)!)
        XCTAssertFalse(older.oneTap)
        XCTAssertFalse(ClaudeSignIn.parse(parseJSONObject(#"{"phase": "waitingForCode", "browserUrl": "\#(page)", "callbackPort": 0}"#)!).oneTap)
        XCTAssertNil(ClaudeSignIn.parse(parseJSONObject(#"{"browserUrl": "http://localhost/x", "callbackPort": 1}"#)!).browserURL)
    }

    func testTakesOnlyThisSignInsAnswer() {
        XCTAssertEqual(SignInCallback.query(requestLine: "GET /callback?code=abc&state=st4te HTTP/1.1", state: "st4te"), "code=abc&state=st4te")
        XCTAssertEqual(SignInCallback.query(requestLine: "GET /callback?error=access_denied&state=st4te HTTP/1.1", state: "st4te"),
                       "error=access_denied&state=st4te")
        XCTAssertEqual(SignInCallback.query(requestLine: "GET /callback?code=a%2Bb&state=st4te#x HTTP/1.1", state: "st4te"), "code=a%2Bb&state=st4te")
        XCTAssertNil(SignInCallback.query(requestLine: "GET /callback?code=abc&state=other HTTP/1.1", state: "st4te"))
        XCTAssertNil(SignInCallback.query(requestLine: "GET /callback?state=st4te HTTP/1.1", state: "st4te"))
        XCTAssertNil(SignInCallback.query(requestLine: "GET /favicon.ico HTTP/1.1", state: "st4te"))
        XCTAssertNil(SignInCallback.query(requestLine: "POST /callback?code=abc&state=st4te HTTP/1.1", state: "st4te"))
        XCTAssertNil(SignInCallback.query(requestLine: "GET /callback HTTP/1.1", state: "st4te"))
        XCTAssertNil(SignInCallback.query(requestLine: "", state: "st4te"))
        XCTAssertEqual(SignInCallback.param("x=1&state=a%20b", "state"), "a b")
        XCTAssertTrue(SignInCallback.isReturn(URL(string: "mindwheel://signin")!))
        XCTAssertFalse(SignInCallback.isReturn(URL(string: "mindwheel://join?x=1")!))
    }

    func testSendsThePageBackToTheApp() {
        let answer = String(decoding: SignInCallback.redirect(), as: UTF8.self)
        XCTAssertTrue(answer.hasPrefix("HTTP/1.1 302 Found\r\n"))
        XCTAssertTrue(answer.contains("\r\nLocation: mindwheel://signin\r\n"))
        let body = answer.components(separatedBy: "\r\n\r\n").dropFirst().joined(separator: "\r\n\r\n")
        XCTAssertTrue(answer.contains("Content-Length: \(Data(body.utf8).count)\r\n"))
    }

    private func freePort() -> Int {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(fd) }
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        _ = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        var got = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &got) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) } }
        return Int(UInt16(bigEndian: got.sin_port))
    }

    /// A browser's request to the phone: the whole answer, or nil when nothing listens.
    private func get(_ port: Int, _ target: String) async -> String? {
        let c = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: UInt16(port))!, using: .tcp)
        let queue = DispatchQueue(label: "test.get")
        return await withCheckedContinuation { (k: CheckedContinuation<String?, Never>) in
            let once = Once(k)
            var got = Data()
            func read() {
                c.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, done, error in
                    if let data { got.append(data) }
                    if done || error != nil {
                        c.cancel()
                        once.resume(got.isEmpty ? nil : String(decoding: got, as: UTF8.self))
                    } else {
                        read()
                    }
                }
            }
            c.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    c.send(content: Data("GET \(target) HTTP/1.1\r\nHost: localhost:\(port)\r\nAccept: text/html\r\n\r\n".utf8),
                           completion: .contentProcessed { _ in read() })
                case .failed, .waiting:
                    c.cancel()
                    once.resume(nil)
                default: break
                }
            }
            c.start(queue: queue)
            queue.asyncAfter(deadline: .now() + 5) {
                c.cancel()
                once.resume(nil)
            }
        }
    }

    private final class Heard: @unchecked Sendable {
        private let lock = NSLock()
        private var _query: String?
        var query: String? { lock.withLock { _query } }
        func set(_ q: String) { lock.withLock { _query = q } }
    }

    func testListensOnceForTheAnswerAndStops() async throws {
        let port = freePort()
        let heard = Heard()
        let server = SignInCallbackServer(port: port, state: "st4te") { heard.set($0) }
        let started = await server.start()
        XCTAssertTrue(started)
        defer { server.stop() }
        let icon = await get(port, "/favicon.ico")
        XCTAssertTrue(icon?.hasPrefix("HTTP/1.1 404") == true)
        let old = await get(port, "/callback?code=abc&state=old")
        XCTAssertTrue(old?.hasPrefix("HTTP/1.1 404") == true)
        XCTAssertTrue(server.isListening)
        let answer = await get(port, "/callback?code=abc&state=st4te")
        XCTAssertTrue(answer?.hasPrefix("HTTP/1.1 302") == true)
        XCTAssertTrue(answer?.contains("Location: mindwheel://signin") == true)
        XCTAssertEqual(heard.query, "code=abc&state=st4te")
        XCTAssertFalse(server.isListening)
        try await Task.sleep(nanoseconds: 100_000_000)
        let after = await get(port, "/callback?code=abc&state=st4te")
        XCTAssertNil(after)
    }

    func testATakenPortLeavesTheCode() async {
        let port = freePort()
        let first = SignInCallbackServer(port: port, state: "a") { _ in }
        let firstStarted = await first.start()
        XCTAssertTrue(firstStarted)
        defer { first.stop() }
        let second = SignInCallbackServer(port: port, state: "b") { _ in }
        let secondStarted = await second.start()
        XCTAssertFalse(secondStarted)
        XCTAssertFalse(second.isListening)
    }

    func testStopsListeningAfterAWhile() async throws {
        let server = SignInCallbackServer(port: freePort(), state: "st4te", timeout: 0.1) { _ in }
        let started = await server.start()
        XCTAssertTrue(started)
        try await Task.sleep(nanoseconds: 400_000_000)
        XCTAssertFalse(server.isListening)
    }
}
