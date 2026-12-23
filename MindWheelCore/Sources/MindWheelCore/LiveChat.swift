import Foundation
import Observation

/// Where a message live chat sent stands, for the session's chat to show it at once.
public enum LiveDelivery: Equatable, Sendable { case sending, sent, failed }

/// Runs `fire` after `ms`; the closure it returns cancels it.
public typealias LiveTimer = @MainActor (_ ms: Int, _ fire: @escaping @MainActor () -> Void) -> () -> Void

public enum LiveTimers {
    public static let real: LiveTimer = { ms, fire in
        let task = Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(max(0, ms)) * 1_000_000)
            if !Task.isCancelled { fire() }
        }
        return { task.cancel() }
    }
}

/// Live chat in a session, on the phone: recognise speech until the user pauses, send it with `session.send` (or
/// `session.new` for a new session), say a short acknowledgement at once, keep listening while the session works
/// (more is sent and waits there for the turn under way, "stop" stops it), and speak every reply that comes, in order.
/// It follows the session's transcript itself (`log`), so what is said shows at once, stays to send again if it fails,
/// and what the phone says besides the replies shows as notes. The turn-taking is `LiveChatMachine`; this wires it to
/// the phone's speech and the Mac.
@MainActor
@Observable
public final class LiveChat: DeviceEvents {
    public typealias Call = @MainActor (_ method: String, _ params: JSONObject) async throws -> JSONObject

    public private(set) var active = false
    public private(set) var phase = LivePhase.idle
    /// The session it talks in; nil until a new one is made from the first thing said.
    public private(set) var session: String?
    /// Started from the new-session screen, which opens the session once it exists.
    public private(set) var fromNew = false
    /// What the recogniser has for the utterance in progress.
    public private(set) var partialText = ""
    /// Heard and not sent yet: sent after a pause, or with the send button.
    public private(set) var draft = ""
    /// What the phone is saying right now.
    public private(set) var speakingText: String?
    /// When it began saying `speakingText`, and how far in it is when the phone's voice says (the end of the last word).
    public private(set) var speakingSince: Date?
    public private(set) var spokenTo: Int?
    /// What was said out loud so far, both ways, the newest last.
    public private(set) var lines: [LiveLine] = []
    /// How fast the phone speaks (1 = normal).
    public private(set) var speechRate: Double = 1
    /// What the phone's voice has to say, in order; the first is being said.
    @ObservationIgnored private var saying: [(id: String, text: String)] = []
    @ObservationIgnored private var lineKey = 0
    /// How many turns were sent here: each one moves from the voice overlay into the chat.
    public private(set) var sentTurns = 0

    /// When the end-of-turn pause started counting down (the user stopped talking), and how long it lasts.
    public private(set) var pauseStarted: Date?
    public private(set) var pauseLength = LiveChatMachine.pauseMs
    /// The recogniser really listens (audio reaches it), so "Listening" can show.
    public private(set) var micReady = false
    /// How loud the microphone is now, 0…1, for the voice overlay.
    public private(set) var level: Double = 0
    /// The end-of-turn pause, from the phone's settings.
    @ObservationIgnored public var turnPauseMs: () -> Int = { LiveChatMachine.pauseMs }
    /// The locale to recognise and speak in, for the Mac's `voice.config` `language`.
    @ObservationIgnored public var speechLocale: (_ macLanguage: String) -> Locale = { VoiceConfig.locale(for: $0) }

    /// The session works, so it can be stopped, and what is said now waits for it.
    public private(set) var working = false
    public var notice: String?
    /// The session's transcript as live chat follows it, with what is on its way and the phone's notes.
    public private(set) var log = ChatLog()
    /// Notes said before the session existed, for its chat once it does.
    public private(set) var unplaced: [String] = []

    /// The first thing said, on its way to start a new session.
    public private(set) var starting: String?

    /// A session was just started here, so lists of sessions can show it.
    @ObservationIgnored public var onCreated: (String) -> Void = { _ in }
    /// A message to a session is on its way, arrived or failed: the session's chat shows it like a typed one.
    @ObservationIgnored public var onDelivery: (_ session: String, _ text: String, _ state: LiveDelivery) -> Void = { _, _, _ in }

    @ObservationIgnored private let call: Call
    @ObservationIgnored private let device: KeylessDevice
    @ObservationIgnored private let timer: LiveTimer
    @ObservationIgnored private let acknowledgements: Acknowledgements
    @ObservationIgnored private let follower = ReplyFollower()
    @ObservationIgnored private var attached: String?
    @ObservationIgnored private var newSpec = NewSessionSpec(space: "plan")
    @ObservationIgnored private var newScope: String?
    @ObservationIgnored private var started: ((String) -> Void)?
    @ObservationIgnored private var config = VoiceConfig()
    @ObservationIgnored private var cancelSend: (() -> Void)?
    @ObservationIgnored private var cancelConfirm: (() -> Void)?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var inFlight = 0
    @ObservationIgnored private var awaitingAnswer = false
    @ObservationIgnored private var sending: Task<Void, Never>?
    @ObservationIgnored private var fetching = false
    @ObservationIgnored private var fetchAgain = false
    @ObservationIgnored private lazy var effects = Effects(owner: self)
    @ObservationIgnored public private(set) lazy var machine = LiveChatMachine(fx: effects, acknowledgements: acknowledgements) { [weak self] p in
        guard let self else { return }
        self.phase = p
        if p != .listening && p != .waiting { self.partialText = "" }
    }

    public init(call: @escaping Call, device: KeylessDevice, timer: @escaping LiveTimer = LiveTimers.real,
                acknowledgements: Acknowledgements = Acknowledgements()) {
        self.call = call
        self.device = device
        self.timer = timer
        self.acknowledgements = acknowledgements
        device.events = self
    }

    /// What the phone shows below the session's messages: what was said and isn't in the Mac's transcript yet (on its
    /// way, or failed), and the phone's notes since the last message there.
    public var unconfirmed: [ChatItem] {
        if attached == nil {
            var out = unplaced.enumerated().map { ChatItem(id: $0.offset, role: "status", text: $0.element, local: true) }
            if let starting { out.append(ChatItem(id: out.count, role: "user", text: starting, pending: true, spoken: true)) }
            return out
        }
        var out: [ChatItem] = []
        for item in log.items.reversed() {
            guard item.local || item.pending else { break }
            out.insert(item, at: 0)
        }
        return out
    }

    /// Talks live in the session `id`.
    public func startInSession(_ id: String) {
        begin(session: id, fromNew: false)
    }

    /// Listens for the first thing to say, which starts a new session as `spec` says, in `scope`; `started` gets its id.
    public func startNew(_ spec: NewSessionSpec, scope: String?, started: ((String) -> Void)? = nil) {
        newSpec = spec
        newScope = scope
        begin(session: nil, fromNew: true)
        self.started = started
    }

    public func end() {
        guard active else { return }
        generation += 1
        machine.end()
        device.finish()
        follower.reset()
        cancelSend?()
        cancelConfirm?()
        cancelSend = nil
        cancelConfirm = nil
        attached = nil
        started = nil
        unplaced = []
        starting = nil
        active = false
        phase = .idle
        partialText = ""
        draft = ""
        working = false
        micReady = false
        pauseStarted = nil
        level = 0
        speakingText = nil
        speakingSince = nil
        spokenTo = nil
        saying = []
        lines = []
    }

    /// The new-session screen opened the session it made.
    public func handedOver() { fromNew = false }

    /// The stop button while it speaks: stop talking and listen.
    public func stopSpeaking() { machine.stopSpeaking(); sync() }

    /// Stop the session's work.
    public func stopWork() { machine.stopWork(); sync() }

    /// Carry on after another app had the audio.
    public func resume() { machine.resume(); sync() }

    /// Send what was heard now instead of waiting for the pause.
    public func sendHeard() {
        let p = partialText
        partialText = ""
        machine.sendNow(extra: p)
        sync()
    }

    /// Throw away what was heard and not sent.
    public func clearHeard() {
        guard !draft.isEmpty || !partialText.isEmpty else { return }
        machine.discardDraft()
        partialText = ""
        sync()
    }

    public func dismissNotice() { notice = nil }

    /// A message that failed goes again.
    public func resend(_ key: Int) {
        guard let id = attached, let again = log.retryPending(key: key) else { return }
        onDelivery(id, again.text, .sending)
        inFlight += 1
        awaitingAnswer = true
        queueDelivery(again.text, key: key, target: id)
    }

    /// A message that failed is dropped.
    public func discard(_ key: Int) { log.dropPending(key: key) }

    /// `session.changed` from the Mac.
    public func onSessionChanged(_ id: String?) {
        guard active, let a = attached, id == a else { return }
        Task { await fetch() }
    }

    // MARK: DeviceEvents

    public func partial(_ text: String) {
        partialText = text
        machine.partial(text)
    }

    public func heard(_ text: String) {
        partialText = ""
        machine.heard(text)
        sync()
    }

    public func heardNothing() {
        partialText = ""
        machine.heardNothing()
        sync()
    }

    public func utteranceDone(_ id: String) {
        said(id)
        machine.utteranceDone(id)
        if machine.queued == 0 { speakingText = nil }
        sync()
    }

    public func spokenTo(_ id: String, end: Int) {
        guard saying.first?.id == id else { return }
        if end == 0 {
            speakingSince = Date()
            spokenTo = nil
        } else {
            spokenTo = end
        }
    }

    /// Everything up to `id` has been said: it joins the transcript, and the next starts.
    private func said(_ id: String) {
        guard let at = saying.firstIndex(where: { $0.id == id }) else { return }
        let done = saying[...at].map(\.text)
        saying.removeFirst(at + 1)
        for t in done {
            lineKey += 1
            lines = LiveTranscript.add(lines, user: false, t, key: lineKey)
        }
        if let next = saying.first {
            speakingText = next.text
            speakingSince = Date()
        }
        spokenTo = nil
    }

    fileprivate func queueSaying(_ text: String, id: String) {
        saying.append((id, text))
        if saying.count == 1 {
            speakingText = text
            speakingSince = Date()
            spokenTo = nil
        }
    }

    /// The phone stopped speaking before the end: what was heard of the sentence stays, the rest wasn't said.
    fileprivate func cutSaying() {
        guard let first = saying.first else { speakingText = nil; return }
        saying = []
        let heard = speakingSince.map { since in
            SpokenReveal.byTime(first.text, elapsedMs: Date().timeIntervalSince(since) * 1000,
                                charsPerSecond: SpokenReveal.phoneCharsPerSecond(speechRate), rangeEnd: spokenTo)
        } ?? ""
        lineKey += 1
        lines = LiveTranscript.add(lines, user: false, !heard.isEmpty && heard.count < first.text.count ? heard + "…" : heard, key: lineKey)
        speakingText = nil
        speakingSince = nil
        spokenTo = nil
    }
    public func listeningReady(_ ready: Bool) { if micReady != ready { micReady = ready } }
    public func inputLevel(_ level: Double) { self.level = level }
    public func userStartedTalking() { machine.soundWhileSpeaking(); sync() }
    public func deviceProblem(_ message: String) { notice = message }
    public func focusLost() { machine.pause(); sync() }
    public func focusGained() { machine.resume(); sync() }

    // MARK: Private

    private func begin(session: String?, fromNew: Bool) {
        if active { end() }
        generation += 1
        let run = generation
        follower.reset()
        unplaced = []
        inFlight = 0
        awaitingAnswer = false
        attached = nil
        log = ChatLog()
        self.session = session
        self.fromNew = fromNew
        partialText = ""
        draft = ""
        working = false
        notice = nil
        saying = []
        lines = []
        active = true
        phase = .listening
        Task {
            let c = try? await call("voice.config", JSONObject())
            guard run == generation else { return }
            config = c.map { VoiceConfig.parse($0) } ?? VoiceConfig()
            let locale = speechLocale(config.language)
            machine.language = LiveLanguage.of(locale.identifier)
            machine.pauseMs = turnPauseMs()
            pauseLength = machine.pauseMs
            device.configure(rate: config.rate, locale: locale, voiceHint: config.voice)
            speechRate = config.rate
            do {
                try device.begin()
            } catch {
                let why = error.userMessage
                end()
                notice = why
                return
            }
            if let session { await attach(session, fromStart: false) }
            guard run == generation else { return }
            machine.start()
            chatChanged()
            sync()
        }
    }

    private func sync() {
        if draft != machine.draft { draft = machine.draft }
        if working != machine.working { working = machine.working }
    }

    private func attach(_ id: String, fromStart: Bool) async {
        attached = id
        log = ChatLog()
        await fetch()
        guard attached == id else { return }
        follower.start(fromStart ? 0 : log.confirmedItems.count)
        unplaced.forEach { log.note($0) }
        unplaced = []
        chatChanged()
    }

    private func fetch() async {
        guard let id = attached else { return }
        if fetching { fetchAgain = true; return }
        fetching = true
        defer { fetching = false }
        repeat {
            fetchAgain = false
            do {
                let since = log.since
                let r = try await call("session.get", jsonOf(("id", id), ("since", since)))
                guard attached == id else { return }
                if log.apply(r, askedSince: since) {
                    let all = try await call("session.get", jsonOf(("id", id), ("since", 0)))
                    guard attached == id else { return }
                    log.restart()
                    _ = log.apply(all, askedSince: 0)
                }
            } catch {
                continue
            }
        } while fetchAgain
        chatChanged()
    }

    /// Sends what was said, one at a time, so more said while a new session is being made goes to that session. In a
    /// session it shows at once, before it goes.
    fileprivate func send(_ text: String) {
        lineKey += 1
        lines = LiveTranscript.add(lines, user: true, text, key: lineKey)
        sentTurns += 1
        inFlight += 1
        awaitingAnswer = true
        let key = attached != nil ? log.addPending(text, spoken: true) : nil
        if let a = attached { onDelivery(a, text, .sending) }
        queueDelivery(text, key: key, target: attached)
    }

    private func queueDelivery(_ text: String, key: Int?, target: String?) {
        let previous = sending
        sending = Task {
            await previous?.value
            await deliver(text, key: key, target: target)
        }
    }

    private func deliver(_ text: String, key: Int?, target: String?) async {
        var key = key
        do {
            if let id = target ?? attached {
                if key == nil { key = log.addPending(text, spoken: true); onDelivery(id, text, .sending) }
                _ = try await call("session.send", jsonOf(("id", id), ("text", text), ("spoken", true)))
                if let key { log.markSent(key: key) }
                onDelivery(id, text, .sent)
                await fetch()
            } else {
                starting = text
                defer { starting = nil }
                try await startSession(text)
            }
        } catch {
            awaitingAnswer = false
            if active {
                notice = "Not sent: \(error.userMessage)"
                if let key, let a = attached { log.failPending(key: key); onDelivery(a, text, .failed) } else { machine.giveBack(text) }
                machine.failed(LivePhrases.notSent(machine.language))
            }
        }
        inFlight -= 1
        chatChanged()
        sync()
    }

    private func startSession(_ text: String) async throws {
        guard active else { return }
        let r = try await call("session.new", newSpec.sessionNew(message: text, scope: newScope))
        guard let made = r.text("id"), !made.isEmpty else { throw RemoteError(ErrorCode.failed, "The Mac didn't start a session.") }
        onCreated(made)
        guard active else { return }
        session = made
        started?(made)
        started = nil
        await attach(made, fromStart: true)
    }

    fileprivate func stopSession() {
        guard let id = attached ?? session else { return }
        Task {
            do {
                _ = try await call("session.stop", jsonOf(("id", id)))
            } catch {
                do {
                    let r = try await call("action.run", jsonOf(("name", "session.stop"), ("params", jsonOf(("id", id))), ("voice", true)))
                    if let token = r.text("token") { _ = try await call("action.confirm", jsonOf(("token", token))) }
                } catch {
                    notice = "Couldn't stop the session: \(error.userMessage)"
                }
            }
            if attached == id { await fetch() }
        }
    }

    /// The transcript changed: speak what is new, in order, and tell the machine whether the session works.
    private func chatChanged() {
        guard active else { return }
        guard attached != nil else {
            machine.sessionWorking(inFlight > 0)
            sync()
            return
        }
        guard follower.following else { return }
        let replies = follower.follow(log.confirmedItems)
        let language = machine.language
        for r in replies {
            let item = r.item
            let said: String
            if item.role == "error" {
                let first = item.body.components(separatedBy: "\n").first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                said = first.isEmpty ? LivePhrases.problem(language) : first
            } else {
                said = SpokenText.of(item.body, language: language)
            }
            let about = r.about.isEmpty ? "" : LivePhrases.about(r.about.map(\.name), language) + " "
            machine.reply(about + said)
        }
        if !replies.isEmpty { awaitingAnswer = false }
        let busy = inFlight > 0 || log.busy || log.queued > 0
        if !busy && awaitingAnswer {
            awaitingAnswer = false
            machine.notice(LivePhrases.noAnswer(language))
        }
        machine.sessionWorking(busy)
        sync()
    }

    fileprivate func note(_ text: String) {
        if attached != nil { log.note(text) } else { unplaced.append(text) }
    }

    fileprivate func startSendTimer(_ ms: Int) {
        pauseStarted = Date()
        pauseLength = ms
        cancelSend?()
        cancelSend = timer(ms) { [weak self] in
            guard let self else { return }
            self.cancelSend = nil
            self.pauseStarted = nil
            self.machine.pauseOver()
            self.sync()
        }
    }

    fileprivate func stopSendTimer() {
        pauseStarted = nil
        cancelSend?()
        cancelSend = nil
    }

    fileprivate func startConfirmTimer(_ ms: Int) {
        cancelConfirm?()
        cancelConfirm = timer(ms) { [weak self] in
            guard let self else { return }
            self.cancelConfirm = nil
            self.machine.confirmOver()
            self.sync()
        }
    }

    fileprivate func stopConfirmTimer() {
        cancelConfirm?()
        cancelConfirm = nil
    }

    fileprivate var keylessDevice: KeylessDevice { device }

    fileprivate func restartListening() {
        partialText = ""
        device.stopListening()
        device.startDictating()
    }

    @MainActor
    private final class Effects: LiveEffects {
        unowned let owner: LiveChat
        init(owner: LiveChat) { self.owner = owner }

        func startListening() { owner.keylessDevice.startDictating() }
        func stopListening() { owner.keylessDevice.stopListening() }
        func restartListening() { owner.restartListening() }
        func speak(_ text: String, id: String) { owner.queueSaying(text, id: id); owner.keylessDevice.speak(text, id: id) }
        func stopSpeaking() { owner.keylessDevice.stopSpeaking(); owner.cutSaying() }
        func startBargeInWatch(strict: Bool) { owner.keylessDevice.startBargeInWatch(strict: strict) }
        func stopBargeInWatch() { owner.keylessDevice.stopBargeInWatch() }
        func send(_ text: String) { owner.send(text) }
        func stopSession() { owner.stopSession() }
        func startSendTimer(ms: Int) { owner.startSendTimer(ms) }
        func cancelSendTimer() { owner.stopSendTimer() }
        func startConfirmTimer(ms: Int) { owner.startConfirmTimer(ms) }
        func cancelConfirmTimer() { owner.stopConfirmTimer() }
        func note(_ text: String) { owner.note(text) }
    }
}
