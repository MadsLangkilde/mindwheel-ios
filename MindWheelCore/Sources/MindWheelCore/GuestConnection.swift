import CryptoKit
import Foundation
import Observation

/// The phone's own MindWheel identity: a P-256 key and the name and email it goes by.
public protocol PersonSigner {
    /// SubjectPublicKeyInfo DER, base64.
    var publicKey: String { get }
    var name: String { get }
    var email: String { get }
    /// A DER ECDSA (SHA-256) signature, base64.
    func sign(_ data: Data) throws -> String
}

/// The phone's key, made once: in the Secure Enclave where there is one, else in software; kept in `secrets` (the
/// Keychain on the phone). It never leaves the phone; only its public half and signatures do.
public struct PersonKey {
    private enum Kind {
        case enclave(SecureEnclave.P256.Signing.PrivateKey)
        case software(P256.Signing.PrivateKey)
    }

    private let kind: Kind
    static let entry = "person.key"

    private init(_ kind: Kind) { self.kind = kind }

    /// The stored key, or a new one saved for next time; nil when no key can be made.
    public static func load(_ secrets: SecretStore, enclave: Bool = SecureEnclave.isAvailable) -> PersonKey? {
        if let data = secrets.read(entry), let text = String(data: data, encoding: .utf8) {
            let parts = text.split(separator: ":", maxSplits: 1).map(String.init)
            if parts.count == 2, let raw = Data(base64Encoded: parts[1]) {
                if parts[0] == "se", let k = try? SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: raw) { return PersonKey(.enclave(k)) }
                if parts[0] == "sw", let k = try? P256.Signing.PrivateKey(rawRepresentation: raw) { return PersonKey(.software(k)) }
            }
        }
        let made: PersonKey
        let stored: String
        if enclave, let k = try? SecureEnclave.P256.Signing.PrivateKey() {
            made = PersonKey(.enclave(k))
            stored = "se:" + k.dataRepresentation.base64EncodedString()
        } else {
            let k = P256.Signing.PrivateKey()
            made = PersonKey(.software(k))
            stored = "sw:" + k.rawRepresentation.base64EncodedString()
        }
        secrets.write(entry, Data(stored.utf8))
        return made
    }

    public var publicKey: String {
        switch kind {
        case .enclave(let k): return k.publicKey.derRepresentation.base64EncodedString()
        case .software(let k): return k.publicKey.derRepresentation.base64EncodedString()
        }
    }

    public func sign(_ data: Data) throws -> String {
        switch kind {
        case .enclave(let k): return try k.signature(for: data).derRepresentation.base64EncodedString()
        case .software(let k): return try k.signature(for: data).derRepresentation.base64EncodedString()
        }
    }

    /// The four words others see for this key.
    public var words: String { JoinProof.words(JoinProof.keyId(publicKeyBase64: publicKey)) }

    public func signer(name: String, email: String) -> PersonSigner { KeySigner(key: self, name: name, email: email) }

    struct KeySigner: PersonSigner {
        let key: PersonKey
        let name: String
        let email: String
        var publicKey: String { key.publicKey }
        func sign(_ data: Data) throws -> String { try key.sign(data) }
    }
}

public enum GuestState: Equatable, Sendable {
    case idle
    case connecting
    /// Waiting for the owner; `words` to compare with theirs.
    case pending(words: String)
    case admitted
    case denied(String)
    case failed(String)

    public var title: String {
        switch self {
        case .idle: return "Not connected"
        case .connecting: return "Connecting…"
        case .pending(let w): return "Waiting for the owner to let you in. Your words: \(w)"
        case .admitted: return "Connected"
        case .denied(let m), .failed(let m): return m
        }
    }

    public var isPending: Bool { if case .pending = self { return true }; return false }
    public var isFailed: Bool { if case .failed = self { return true }; return false }
    public var isDenied: Bool { if case .denied = self { return true }; return false }
    /// Connected or on its way: what Disconnect stops.
    public var isLive: Bool { self == .admitted || self == .connecting || isPending }
}

/// Who the owner is, as the MindWheel said when it let the phone in.
public struct GuestWelcome: Equatable, Sendable {
    public var ownerName: String
    public var ownerWords: String
    public var youAreOwner: Bool
    public var via: String
    /// What the phone's user is there (`you.role`); nil from MindWheels without roles.
    public var role: MemberRole? = nil

    /// "you're a Member", "you're the owner".
    public var roleLine: String? {
        if youAreOwner { return "you're the owner" }
        guard let role else { return nil }
        return role == .admin ? "you're an Admin" : "you're a \(role.title)"
    }

    public static func parse(_ o: JSONObject) -> GuestWelcome {
        GuestWelcome(ownerName: o.obj("owner").string("name") ?? "", ownerWords: NetworkInfo.words(o.obj("owner")),
                     youAreOwner: o.obj("you").bool("owner") ?? false, via: o.obj("you").string("via") ?? "",
                     role: o.obj("you").string("role").flatMap(MemberRole.init(rawValue:)))
    }
}

/// One connection to someone else's MindWheel, as a guest: it joins with the phone's key on every connection (no
/// token), keeps the factories shared with the phone, and reconnects while wanted.
@MainActor
@Observable
public final class GuestConnection {
    public static let platform = "ios"

    @ObservationIgnored public let rpc = RpcChannel()
    @ObservationIgnored public private(set) var actions: ActionRunner!

    public private(set) var link: MindWheelLink
    public private(set) var state: GuestState = .idle
    public private(set) var welcome: GuestWelcome?
    public private(set) var factories: [SharedFactory] = []
    /// Bumps on `factory.requests.changed`: lists of task requests load again.
    public private(set) var requestsTick = 0

    @ObservationIgnored private let signer: () -> PersonSigner?
    @ObservationIgnored private let deviceName: String
    @ObservationIgnored private let opener: SocketOpener
    @ObservationIgnored private let onLinkChanged: (MindWheelLink) -> Void
    @ObservationIgnored private let backoff: [TimeInterval]
    @ObservationIgnored private let hostTimeout: TimeInterval
    @ObservationIgnored private var loopTask: Task<Void, Never>?
    @ObservationIgnored private var socket: SocketLink?
    @ObservationIgnored private var closed: Signal?
    @ObservationIgnored private var wanted = false

    public init(link: MindWheelLink, signer: @escaping () -> PersonSigner?, deviceName: String, opener: SocketOpener = URLSessionSocketOpener(),
                onLinkChanged: @escaping (MindWheelLink) -> Void = { _ in }, ask: @escaping @MainActor (String) async -> Bool,
                backoff: [TimeInterval] = [2, 5, 10, 30, 60], hostTimeout: TimeInterval = 4) {
        self.link = link
        self.signer = signer
        self.deviceName = deviceName
        self.opener = opener
        self.onLinkChanged = onLinkChanged
        self.backoff = backoff
        self.hostTimeout = hostTimeout
        actions = ActionRunner(call: { [unowned self] m, p in try await self.rpc.call(m, p) }, ask: ask)
        rpc.onEvent { [weak self] name, data in
            guard let self else { return }
            switch name {
            case "join.decided": Task { await self.apply(data) }
            case "factory.changed", "factories.changed": Task { await self.refresh() }
            case TaskRequests.changed: Task { await self.requestsChanged() }
            default: break
            }
        }
    }

    public func update(_ l: MindWheelLink) { link = l }

    public func connect() {
        wanted = true
        if loopTask != nil { return }
        loopTask = Task { [weak self] in
            await self?.loop()
            self?.loopTask = nil
        }
    }

    public func disconnect() {
        wanted = false
        loopTask?.cancel()
        loopTask = nil
        close()
        state = .idle
    }

    private func loop() async {
        var attempt = 0
        while wanted && !Task.isCancelled {
            state = .connecting
            var error: Error?
            do { try await joinOnce() } catch let e { error = e }
            if state.isDenied || !wanted || Task.isCancelled { return }
            if error == nil && (state == .admitted || state.isPending) {
                attempt = 0
                await closed?.wait()
                if !wanted || Task.isCancelled { return }
                state = .failed("Lost the connection to \(link.name).")
            } else if !state.isFailed {
                state = .failed(error?.userMessage ?? "Couldn't reach \(link.shownName). It may be off, asleep or on another network.")
            }
            close()
            let wait = backoff.isEmpty ? 5 : backoff[min(attempt, backoff.count - 1)]
            try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
            attempt += 1
        }
    }

    private func joinOnce() async throws {
        guard let me = signer() else {
            state = .failed("This phone has no MindWheel key yet.")
            return
        }
        let l = link
        guard await open(l) else {
            state = .failed("Couldn't reach \(l.shownName). It may be off, asleep or on another network.")
            return
        }
        let challenge = try await rpc.call("join.challenge", JSONObject(), timeout: 8)
        if challenge.bool("joining") == false {
            wanted = false
            state = .denied("\(challenge.obj("owner").string("name") ?? l.shownName) doesn't take other people's MindWheels now.")
            close()
            return
        }
        let nonce = challenge.string("nonce") ?? ""
        let answer = try await rpc.call("join", jsonOf(
            ("person", jsonOf(("name", me.name), ("email", me.email), ("key", me.publicKey))),
            ("device", deviceName), ("platform", GuestConnection.platform),
            ("signature", try me.sign(JoinProof.message(nonce: nonce, fingerprint: l.fingerprint))),
            ("invite", l.invite)), timeout: 15)
        await apply(answer)
    }

    private func apply(_ a: JSONObject) async {
        switch a.string("status") {
        case "admitted":
            let w = GuestWelcome.parse(a)
            welcome = w
            state = .admitted
            let owner = w.ownerName.trimmingCharacters(in: .whitespaces)
            let title = MindWheelLink.titleOf(a.string("title")) ?? link.title
            if link.invite != nil || (!owner.isEmpty && owner != link.owner) || title != link.title {
                var next = link
                next.invite = nil
                next.title = title
                if !owner.isEmpty { next.owner = owner }
                link = next
                onLinkChanged(next)
            }
            await refresh()
        case "pending":
            state = .pending(words: a.string("words") ?? "")
        default:
            wanted = false
            state = .denied(a.string("message") ?? "\(link.shownName) didn't let you in.")
            close()
        }
    }

    private func requestsChanged() async {
        requestsTick += 1
        await refresh()
    }

    public func refresh() async {
        guard state == .admitted, let r = try? await rpc.call("factories.shared") else { return }
        factories = r.objects("factories").compactMap(SharedFactory.parse)
    }

    private func open(_ l: MindWheelLink) async -> Bool {
        for host in l.hosts {
            if Task.isCancelled { return false }
            let signal = Signal()
            do {
                let s = try await opener.open(host: host, port: l.port, pin: l.fingerprint, timeout: hostTimeout, events: SocketEvents(
                    text: { [weak self] t in if self?.closed === signal { self?.rpc.onText(t) } },
                    data: { _ in },
                    closed: { [weak self] _ in
                        if self?.closed === signal { self?.rpc.failAll("The connection to \(l.name) closed.") }
                        signal.fire()
                    }))
                socket = s
                closed = signal
                rpc.sender = { [weak s] text in s?.send(text) ?? false }
                return true
            } catch {
                continue
            }
        }
        return false
    }

    private func close() {
        rpc.sender = nil
        guard let s = socket else { closed?.fire(); return }
        socket = nil
        rpc.failAll("Disconnected.")
        s.close()
        closed?.fire()
    }

    /// Runs one of the owner's actions; a refusal or failure throws its sentence.
    @discardableResult
    public func run(_ name: String, _ params: JSONObject = JSONObject()) async throws -> ActionOutcome {
        let o = try await actions.run(name, params)
        if o.status == .failed { throw RemoteError(ErrorCode.failed, o.speech.isEmpty ? "That didn't work." : o.speech) }
        if name != "factory.board" { await refresh() }
        return o
    }

    public func factory(_ id: String) -> SharedFactory? { factories.first { $0.id == id } }
}
