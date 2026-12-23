import Foundation
import Network

/// The sign-in page's answer, caught on this phone (`ClaudeSignIn.oneTap`). Claude's sign-in page ends on
/// `http://localhost:<port>/callback`, `claude auth login`'s own listener on the Mac; while the phone shows that page
/// it listens on the same port itself (`SignInCallbackServer`). The answer (`code` and `state`) goes to the Mac as
/// `claude.signIn.callback`, and the page is sent on to `returnURL`, which ends the web sign-in sheet.
public enum SignInCallback {
    public static let scheme = "mindwheel"
    public static let returnHost = "signin"
    public static let returnURL = "mindwheel://signin"

    /// The query of a `GET /callback?…` request line, when it is the page's answer for `state`; nil otherwise.
    public static func query(requestLine: String, state: String) -> String? {
        let parts = requestLine.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: " ", omittingEmptySubsequences: false)
        guard parts.count >= 2, parts[0] == "GET", !state.isEmpty else { return nil }
        let target = String(parts[1])
        guard let q = target.firstIndex(of: "?"), target[..<q] == "/callback" else { return nil }
        let query = String(target[target.index(after: q)...].prefix { $0 != "#" })
        guard param(query, "state") == state else { return nil }
        guard !(param(query, "code") ?? "").isEmpty || !(param(query, "error") ?? "").isEmpty else { return nil }
        return query
    }

    /// One parameter of a query, decoded; nil when it isn't there.
    public static func param(_ query: String, _ name: String) -> String? {
        for pair in query.split(separator: "&") {
            let kv = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard kv.first.map(String.init) == name else { continue }
            let raw = kv.count > 1 ? String(kv[1]) : ""
            return raw.replacingOccurrences(of: "+", with: " ").removingPercentEncoding
        }
        return nil
    }

    /// The answer to the page: on to the app, with a link for a browser that doesn't go by itself.
    public static func redirect(to location: String = returnURL) -> Data {
        let body = Data("<!doctype html><meta charset=utf-8><title>MindWheel</title><p>Signed in. <a href=\"\(location)\">Back to MindWheel</a></p>".utf8)
        let head = "HTTP/1.1 302 Found\r\nLocation: \(location)\r\nContent-Type: text/html; charset=utf-8\r\n"
            + "Content-Length: \(body.count)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
        return Data(head.utf8) + body
    }

    public static let notFound = Data("HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8)

    /// A `mindwheel://signin` link: the end of a web sign-in, not an invite.
    public static func isReturn(_ url: URL) -> Bool {
        url.scheme?.lowercased() == scheme && url.host?.lowercased() == returnHost
    }
}

/// Listens on `localhost:<port>` for the sign-in page's answer, once: the first `GET /callback` with `state` is
/// answered with `SignInCallback.redirect`, handed to `onAnswer`, and ends it. Anything else gets a 404 while it goes
/// on listening, until `stop` or `timeout`.
public final class SignInCallbackServer: @unchecked Sendable {
    public let port: Int
    public let state: String
    private let onAnswer: @Sendable (String) -> Void
    private let timeout: TimeInterval
    private let queue = DispatchQueue(label: "mindwheel.signin")
    private let lock = NSLock()
    private var listeners: [NWListener] = []
    private var answered = false
    private var stopped = false

    public init(port: Int, state: String, timeout: TimeInterval = 600, onAnswer: @escaping @Sendable (String) -> Void) {
        self.port = port
        self.state = state
        self.timeout = timeout
        self.onAnswer = onAnswer
    }

    public var isListening: Bool { lock.withLock { !stopped && !listeners.isEmpty } }

    /// False when the port can't be taken on 127.0.0.1.
    public func start() async -> Bool {
        if isListening { return true }
        guard let v4 = await listen(on: "127.0.0.1") else { return false }
        let v6 = await listen(on: "::1")
        lock.withLock {
            stopped = false
            listeners = [v4] + (v6.map { [$0] } ?? [])
        }
        queue.asyncAfter(deadline: .now() + timeout) { [weak self] in self?.stop() }
        return true
    }

    public func stop() {
        let all = lock.withLock { () -> [NWListener] in
            stopped = true
            let all = listeners
            listeners = []
            return all
        }
        for l in all { l.cancel() }
    }

    private func listen(on host: String) async -> NWListener? {
        guard let p = NWEndpoint.Port(rawValue: UInt16(clamping: port)) else { return nil }
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: NWEndpoint.Host(host), port: p)
        guard let l = try? NWListener(using: params) else { return nil }
        l.newConnectionHandler = { [weak self] c in self?.handle(c) }
        let ready = await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
            let once = Once(c)
            l.stateUpdateHandler = { state in
                switch state {
                case .ready: once.resume(true)
                case .failed, .cancelled, .waiting: once.resume(false)
                default: break
                }
            }
            l.start(queue: queue)
            queue.asyncAfter(deadline: .now() + 3) { once.resume(false) }
        }
        guard ready else {
            l.cancel()
            return nil
        }
        l.stateUpdateHandler = nil
        return l
    }

    private func handle(_ c: NWConnection) {
        c.start(queue: queue)
        queue.asyncAfter(deadline: .now() + 10) { c.cancel() }
        receiveHead(c, Data())
    }

    private func receiveHead(_ c: NWConnection, _ sofar: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, done, error in
            guard let self else {
                c.cancel()
                return
            }
            var head = sofar
            if let data { head.append(data) }
            if head.range(of: Data("\r\n\r\n".utf8)) != nil || done || error != nil || head.count >= 16_384 {
                self.answer(c, head)
            } else {
                self.receiveHead(c, head)
            }
        }
    }

    private func answer(_ c: NWConnection, _ head: Data) {
        let line = String(decoding: head, as: UTF8.self).components(separatedBy: "\r\n").first ?? ""
        let query = SignInCallback.query(requestLine: line, state: state)
        let first = query != nil && lock.withLock { () -> Bool in
            guard !answered else { return false }
            answered = true
            return true
        }
        let reply = query == nil ? SignInCallback.notFound : SignInCallback.redirect()
        c.send(content: reply, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in c.cancel() })
        if first, let query {
            stop()
            onAnswer(query)
        }
    }
}
