import Foundation
import Observation

public enum VoiceEngine: String, Sendable, Equatable {
    case keyless, api
}

/// What `voice.config` says, reduced to the fields the phone uses. Any other field the Mac might send is dropped:
/// the phone has nowhere to keep a key and never sees one.
public struct VoiceConfig: Equatable, Sendable {
    public static let onPhone = "On this phone"

    public var engine: VoiceEngine = .keyless
    public var provider: String?
    public var providerName: String?
    public var model: String?
    public var rate: Double = 1
    public var voice: String?
    public var confirmsRisky = true
    public var language = "auto"

    public init() {}

    public static let fields: Set<String> = ["engine", "provider", "providerName", "model", "rate", "voice", "confirmsRisky", "language"]

    public static func parse(_ o: JSONObject?) -> VoiceConfig {
        var c = VoiceConfig()
        c.engine = VoiceEngine(rawValue: o.string("engine") ?? "") ?? .keyless
        c.provider = o.string("provider")
        c.providerName = o.string("providerName")
        c.model = o.string("model")
        c.rate = min(2, max(0.5, o?.double("rate") ?? 1))
        c.voice = o.string("voice")
        c.confirmsRisky = o.bool("confirmsRisky") ?? true
        c.language = o.string("language") ?? "auto"
        return c
    }

    public var json: JSONObject {
        jsonOf(("engine", engine.rawValue), ("provider", provider), ("providerName", providerName), ("model", model), ("rate", rate),
               ("voice", voice), ("confirmsRisky", confirmsRisky), ("language", language))
    }

    /// The language follows the phone (`auto`).
    public var followsPhone: Bool { language.isEmpty || language == "auto" }

    public func locale(device: Locale = .current) -> Locale {
        followsPhone ? device : Locale(identifier: language)
    }

    public static func locale(for language: String) -> Locale {
        var c = VoiceConfig()
        c.language = language
        return c.locale()
    }

    public var apiLabel: String { "\(providerName ?? provider ?? "Voice API") via the Mac" }

    /// Which voice a conversation uses: the Mac's voice API ("Google Gemini Live via the Mac") or the phone's own.
    public func engineLabel(keylessOnly: Bool = false) -> String {
        engine == .api && !keylessOnly ? apiLabel : VoiceConfig.onPhone
    }

    /// The engine to talk with: keyless when the phone is set to keyless only, else what the Mac picked for this
    /// conversation, else what it's set to.
    public static func engine(config: VoiceConfig, picked: VoiceEngine?, keylessOnly: Bool) -> VoiceEngine {
        keylessOnly ? .keyless : picked ?? config.engine
    }
}

// MARK: Keyless turn-taking

/// What the keyless conversation asks of the phone and the Mac.
@MainActor
public protocol KeylessEffects: AnyObject {
    func startListening()
    func stopListening()
    func speak(_ text: String, id: String)
    /// Stops speech at once and drops everything queued.
    func stopSpeech()
    /// Watches for the user talking over the phone; `strict` once the phone took something else for them.
    func startBargeInWatch(strict: Bool)
    func stopBargeInWatch()
    /// Sends what the user said with `voice.say`; its answer comes back to `turnStarted` with `request`.
    func say(_ text: String, request: Int)
    func interrupt()
    /// Calls `confirmOver` after `ms`.
    func startConfirmTimer(ms: Int)
    func cancelConfirmTimer()
    /// Something the phone says of its own (that a request waits its turn), for the conversation to show.
    func note(_ text: String)
}

/// `checking`: speech stopped for a sound, and it listens whether that was the user.
public enum KeylessState: Equatable, Sendable { case idle, listening, sending, speaking, checking, paused }

/// The keyless engine's turn-taking. What the user says goes with `voice.say`, also while an answer is on its way:
/// the recogniser listens whenever the phone isn't speaking, and the Mac keeps what comes meanwhile for after the
/// answer under way. Each turn's `voice.sentence`s are spoken in order, and a turn only after the one before it, so
/// nothing new cuts off what is being said, nor the user, whose words in progress hold it back. A sound over the
/// phone's speech stops it and listens: words within `confirmMs` make it a barge-in (`voice.interrupt`, the rest of
/// that answer dropped); none, and the cut sentence is said again from its start. The stop button stops everything
/// at once.
@MainActor
public final class KeylessVoiceMachine {
    public static let confirmMs = LiveChatMachine.confirmMs
    public static let maxFalseAlarms = LiveChatMachine.maxFalseAlarms

    private unowned let fx: KeylessEffects
    private let onState: (KeylessState) -> Void

    public private(set) var state = KeylessState.idle {
        didSet { if oldValue != state { onState(state) } }
    }

    public var language = LiveLanguage.en

    private struct Line { var id: String; var text: String; var turn: String? }

    private var order: [String] = []
    private var finished: [String: String] = [:]
    private var spokeIn = Set<String>()
    private var buffered: [String: [Int: String]] = [:]
    private var nextIndex: [String: Int] = [:]
    private var over = Set<String>()
    private var asking = Set<Int>()
    private var stale = Set<Int>()
    private var lines: [Line] = []
    private var requests = 0
    private var n = 0
    private var listening = false
    private var hearing = false
    private var watching = false
    private var falseAlarms = 0

    public init(fx: KeylessEffects, onState: @escaping (KeylessState) -> Void = { _ in }) {
        self.fx = fx
        self.onState = onState
    }

    /// The turn being answered now, if any.
    public var currentTurn: String? { order.first }
    public var queuedUtterances: Int { lines.count }

    public func start() {
        reset()
        state = .listening
        listen()
    }

    /// The recogniser has words for what is being said: nothing is spoken over them until they are done.
    public func partial(_ text: String) {
        guard !text.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        if state == .checking { confirmBargeIn() }
        if state == .listening || state == .sending { hearing = true }
    }

    /// One utterance recognised; true when it goes to the Mac.
    @discardableResult
    public func heard(_ text: String) -> Bool {
        listening = false
        hearing = false
        switch state {
        case .checking:
            if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { falseAlarm(); return false }
            confirmBargeIn()
        case .listening, .sending: break
        default: return false
        }
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty {
            drain()
            settle()
            return false
        }
        let request = requests
        requests += 1
        asking.insert(request)
        if state == .listening { state = .sending }
        fx.say(t, request: request)
        drain()
        settle()
        return true
    }

    /// The recogniser heard no words.
    public func heardNothing() {
        if state == .checking { falseAlarm(); return }
        guard hearing else { return }
        hearing = false
        drain()
        settle()
    }

    /// The `voice.say` answer for `request`: the `turn` its answer comes under, and `queued` when it waits for the
    /// answer under way (nil from an older Mac, which stopped that answer instead).
    public func turnStarted(request: Int, turn: String?, queued: Bool?) {
        asking.remove(request)
        if stale.remove(request) != nil {
            if let turn { drop(turn) }
            settle()
            return
        }
        guard let turn, !over.contains(turn), state != .idle else {
            settle()
            return
        }
        if queued == nil { order.filter { $0 != turn && finished[$0] == nil }.forEach(drop) }
        let behind = order.contains { $0 != turn }
        if !order.contains(turn) { order.append(turn) }
        if queued == true && behind {
            let text = LivePhrases.next(language)
            fx.note(text)
            if state == .sending && !hearing { speakLine(Line(id: id(), text: text, turn: nil)) }
        }
        drain()
        settle()
    }

    /// `voice.say` failed: say why.
    public func sayFailed(request: Int, message: String) {
        asking.remove(request)
        stale.remove(request)
        announce(message)
    }

    public func sentence(_ turn: String, index: Int, text: String) {
        guard !over.contains(turn), state != .idle else { return }
        buffered[turn, default: [:]][index] = text
        if !order.contains(turn) {
            guard stale.isEmpty else { return }
            order.append(turn)
        }
        drain()
        settle()
    }

    public func done(_ turn: String, _ text: String) {
        guard !over.contains(turn), state != .idle else { return }
        finished[turn] = text
        if !order.contains(turn) {
            guard stale.isEmpty else { return }
            order.append(turn)
        }
        drain()
        settle()
    }

    /// Says something that isn't part of an answer (an error, why the voice changed); it ends the answer under way.
    public func announce(_ text: String) {
        guard state != .idle, state != .paused, !text.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        if let first = order.first, finished[first] == nil { finished[first] = "" }
        asking.removeAll()
        speakLine(Line(id: id(), text: text, turn: nil))
        drain()
        settle()
    }

    public func utteranceDone(_ utteranceId: String) {
        guard let at = lines.firstIndex(where: { $0.id == utteranceId }) else { return }
        lines.removeFirst(at + 1)
        settle()
    }

    /// The stop button: stop speaking, stop the answer and what was asked meanwhile, and listen.
    public func stopSpeaking() {
        guard state == .speaking || state == .sending || state == .checking else { return }
        fx.stopSpeech()
        fx.cancelConfirmTimer()
        lines.removeAll()
        stopWatch()
        order.forEach(drop)
        stale.formUnion(asking)
        falseAlarms = 0
        fx.interrupt()
        state = .listening
        listen()
    }

    /// The detector heard something while the phone spoke: listen whether it is the user, still speaking. A noise
    /// never interrupts; only recognised words do.
    public func soundWhileSpeaking() {
        guard state == .speaking else { return }
        stopWatch()
        state = .checking
        listen()
        fx.startConfirmTimer(ms: Self.confirmMs)
    }

    /// No words came while checking: it was the phone's own voice or a noise.
    public func confirmOver() {
        if state == .checking { falseAlarm() }
    }

    /// Another app took the audio: stop where it is, keeping what is left to say.
    public func pause() {
        guard state != .idle, state != .paused else { return }
        fx.stopSpeech()
        silence()
        hearing = false
        stopWatch()
        fx.cancelConfirmTimer()
        state = .paused
    }

    /// The audio is back: say again from the start of the sentence that was cut, then the rest.
    public func resume() {
        guard state == .paused else { return }
        falseAlarms = 0
        state = .speaking
        sayAgain()
        drain()
        settle()
    }

    public func end() {
        guard state != .idle else { return }
        fx.stopSpeech()
        fx.stopListening()
        fx.stopBargeInWatch()
        fx.cancelConfirmTimer()
        reset()
        state = .idle
    }

    private func confirmBargeIn() {
        fx.cancelConfirmTimer()
        if !lines.isEmpty { fx.stopSpeech() }
        stopWatch()
        if let t = lines.first?.turn { drop(t) }
        lines.removeAll()
        if let t = order.first(where: { finished[$0] == nil }) { drop(t) }
        falseAlarms = 0
        fx.interrupt()
        state = order.isEmpty && asking.isEmpty ? .listening : .sending
    }

    private func falseAlarm() {
        fx.cancelConfirmTimer()
        falseAlarms += 1
        silence()
        state = .speaking
        if !lines.isEmpty && !watching && falseAlarms < Self.maxFalseAlarms {
            watching = true
            fx.startBargeInWatch(strict: true)
        }
        drain()
        settle()
    }

    private func sayAgain() {
        let again = lines
        lines.removeAll()
        for var l in again {
            l.id = id()
            speakLine(l)
        }
    }

    /// Speaks what can be spoken: the current turn's sentences in order, and the next turn once it is finished.
    private func drain() {
        if hearing || state == .paused || state == .checking || state == .idle { return }
        while let turn = order.first {
            var next = nextIndex[turn] ?? 0
            while let text = buffered[turn]?.removeValue(forKey: next) {
                speakLine(Line(id: id(), text: text, turn: turn))
                next += 1
            }
            nextIndex[turn] = next
            guard let whole = finished[turn] else { break }
            if let rest = buffered.removeValue(forKey: turn) {
                for (_, t) in rest.sorted(by: { $0.key < $1.key }) { speakLine(Line(id: id(), text: t, turn: turn)) }
            }
            if !spokeIn.contains(turn) && !whole.trimmingCharacters(in: .whitespaces).isEmpty {
                speakLine(Line(id: id(), text: whole, turn: turn))
            }
            drop(turn)
        }
    }

    /// Nothing left to say: listen, thinking while an answer is still to come.
    private func settle() {
        guard lines.isEmpty else { return }
        guard state == .speaking || state == .sending || state == .listening else { return }
        if state == .speaking {
            stopWatch()
            falseAlarms = 0
        }
        state = order.isEmpty && asking.isEmpty ? .listening : .sending
        listen()
    }

    private func speakLine(_ line: Line) {
        if state == .paused {
            lines.append(line)
            return
        }
        if state == .checking {
            lines.append(line)
            if let t = line.turn { spokeIn.insert(t) }
            fx.speak(line.text, id: line.id)
            return
        }
        if state != .speaking {
            silence()
            hearing = false
            state = .speaking
        }
        if !watching && falseAlarms < Self.maxFalseAlarms {
            watching = true
            fx.startBargeInWatch(strict: falseAlarms > 0)
        }
        lines.append(line)
        if let t = line.turn { spokeIn.insert(t) }
        fx.speak(line.text, id: line.id)
    }

    private func drop(_ turn: String) {
        order.removeAll { $0 == turn }
        buffered[turn] = nil
        nextIndex[turn] = nil
        finished[turn] = nil
        spokeIn.remove(turn)
        over.insert(turn)
    }

    private func id() -> String {
        defer { n += 1 }
        return "u\(n)"
    }

    private func stopWatch() {
        if watching { watching = false; fx.stopBargeInWatch() }
    }

    private func listen() {
        guard !listening else { return }
        listening = true
        fx.startListening()
    }

    private func silence() {
        guard listening else { return }
        listening = false
        fx.stopListening()
    }

    private func reset() {
        order.removeAll()
        finished.removeAll()
        spokeIn.removeAll()
        buffered.removeAll()
        nextIndex.removeAll()
        over.removeAll()
        asking.removeAll()
        stale.removeAll()
        lines.removeAll()
        listening = false
        hearing = false
        watching = false
        falseAlarms = 0
    }
}

/// A plain energy voice detector for barge-in: speech is a run of frames clearly louder than the room's noise floor
/// (which it learns as it goes), held for a short while so a cough or a clink doesn't count.
public struct EnergyVad: Sendable {
    var frameMs: Double
    var holdMs: Double
    var marginDb: Double
    var minDb: Double
    var warmupMs: Double
    /// A quieter stretch this short inside a run, the dip between syllables, keeps the run going.
    var gapMs: Double
    private var floorDb: Double = -60
    private var loudMs: Double = 0
    private var quietMs: Double = 0
    private var elapsedMs: Double = 0

    public init(frameMs: Double = 20, holdMs: Double = 180, marginDb: Double = 12, minDb: Double = -45, warmupMs: Double = 250, gapMs: Double = 0) {
        self.frameMs = frameMs
        self.holdMs = holdMs
        self.marginDb = marginDb
        self.minDb = minDb
        self.warmupMs = warmupMs
        self.gapMs = gapMs
    }

    /// For the user talking over the phone's own speech, which may come back through the microphone: longer and
    /// louder than a word of echo, with room for the dips between syllables; `strict` after a false alarm.
    public static func overSpeech(strict: Bool = false) -> EnergyVad {
        strict ? EnergyVad(frameMs: 20, holdMs: 560, marginDb: 20, minDb: -36, warmupMs: 300, gapMs: 100)
            : EnergyVad(frameMs: 20, holdMs: 340, marginDb: 15, minDb: -42, warmupMs: 300, gapMs: 80)
    }

    public mutating func reset() {
        loudMs = 0
        quietMs = 0
        elapsedMs = 0
    }

    /// Feeds one frame's level in dB; true once the user is talking. `ms` overrides the frame length.
    public mutating func feed(db: Double, ms: Double? = nil) -> Bool {
        let step = ms ?? frameMs
        elapsedMs += step
        let threshold = max(minDb, floorDb + marginDb)
        if db > threshold && elapsedMs > warmupMs {
            loudMs += step
            quietMs = 0
        } else if loudMs > 0 && quietMs + step <= gapMs {
            quietMs += step
        } else {
            loudMs = 0
            quietMs = 0
            floorDb = db < floorDb ? db : floorDb * 0.95 + db * 0.05
        }
        return loudMs >= holdMs
    }

    public static func levelDb(_ samples: UnsafeBufferPointer<Float>) -> Double {
        guard !samples.isEmpty else { return -96 }
        var sum: Double = 0
        for s in samples { sum += Double(s) * Double(s) }
        let rms = (sum / Double(samples.count)).squareRoot()
        return rms <= 1e-6 ? -96 : 20 * log10(rms)
    }

    public static func levelDb(_ samples: [Int16]) -> Double {
        guard !samples.isEmpty else { return -96 }
        var sum: Double = 0
        for s in samples {
            let v = Double(s) / 32768
            sum += v * v
        }
        let rms = (sum / Double(samples.count)).squareRoot()
        return rms <= 1e-6 ? -96 : 20 * log10(rms)
    }
}

// MARK: The conversation

/// Live voice for a new session: the session starts with the first thing the user asks (`voice.start` `newSession`, or
/// `session.new` on the phone).
public extension NewSessionSpec {
    init(space: String, assistant: Bool = false, ask: Bool = false, incognito: Bool = false, factory: String? = nil) {
        self.init(mode: space, ask: ask, factory: factory, incognito: incognito)
        self.space = space
        self.assistant = assistant
        self.ask = ask
    }

    /// From `session.new`'s params (`space`, `assistant`, `ask`, `incognito`, `factory`).
    static func parse(_ o: JSONObject) -> NewSessionSpec {
        NewSessionSpec(space: o.string("space") ?? "plan", assistant: o.bool("assistant") == true, ask: o.bool("ask") == true,
                       incognito: o.bool("incognito") == true, factory: o.text("factory").flatMap { $0.isEmpty ? nil : $0 })
    }

    /// `voice.start`'s `newSession`.
    var json: JSONObject {
        jsonOf(("space", space), ("assistant", assistant), ("ask", ask ? true : nil), ("incognito", incognito ? true : nil), ("factory", factory))
    }

    /// `session.new` with the first thing said.
    func sessionNew(message: String, scope: String?) -> JSONObject {
        var p = params(message: message, scope: scope)
        p["spoken"] = .bool(true)
        return p
    }
}

/// What `voice.say` answered: the `turn` the reply comes under, and `queued` when it waits for the answer under way
/// (nil from older Macs).
public struct SayResult: Equatable, Sendable {
    public var turn: String?
    public var queued: Bool?

    public init(turn: String?, queued: Bool? = nil) {
        self.turn = turn
        self.queued = queued
    }
}

/// The Mac's side of a voice conversation.
@MainActor
public protocol VoiceRemote: AnyObject {
    func config() async throws -> VoiceConfig
    /// The conversation id and the engine the Mac picked (nil when it didn't say). With `session`, live voice in that
    /// work session through the voice API; with `newSession`, the same for a session the first request starts.
    func start(scope: String?, forceKeyless: Bool, session: String?, newSession: NewSessionSpec?) async throws -> (conversation: String, engine: VoiceEngine?)
    func say(_ conversation: String, _ text: String) async throws -> SayResult
    func interrupt(_ conversation: String) async throws
    func end(_ conversation: String) async throws
    func sendFrame(_ frame: BinaryFrame) -> Bool
}

/// What the phone's speech recognition and text-to-speech tell the conversation.
@MainActor
public protocol DeviceEvents: AnyObject {
    func partial(_ text: String)
    func heard(_ text: String)
    /// The recogniser really gets the microphone's audio now (or no longer).
    func listeningReady(_ ready: Bool)
    /// How loud the microphone is, 0…1.
    func inputLevel(_ level: Double)
    /// An utterance ended without words.
    func heardNothing()
    func utteranceDone(_ id: String)
    /// How far the phone's voice has got in an utterance: 0 as it starts, then the end of each word said.
    func spokenTo(_ id: String, end: Int)
    func userStartedTalking()
    func deviceProblem(_ message: String)
    func focusLost()
    func focusGained()
}

public extension DeviceEvents {
    func listeningReady(_ ready: Bool) {}
    func inputLevel(_ level: Double) {}
    func spokenTo(_ id: String, end: Int) {}
}

/// The phone's microphone and voice for the keyless engine.
@MainActor
public protocol KeylessDevice: AnyObject {
    var events: DeviceEvents? { get set }
    func configure(rate: Double, locale: Locale, voiceHint: String?)
    /// Recognises one utterance.
    func startListening()
    /// Recognises utterance after utterance until `stopListening`.
    func startDictating()
    func stopListening()
    func speak(_ text: String, id: String)
    func stopSpeaking()
    func startBargeInWatch(strict: Bool)
    func stopBargeInWatch()
    func begin() throws
    func finish()
}

/// Audio for the API engine: 16 kHz PCM out to the Mac, 24 kHz PCM back.
@MainActor
public protocol ApiAudio: AnyObject {
    func startStreaming(_ onFrame: @escaping (Data) -> Void) throws
    func stopStreaming()
    func play(_ pcm24k: Data)
    func clear()
}

/// Something said in a voice conversation: `user`, `assistant` (`assistant:<turn>` for a keyless reply), `status`
/// (the phone's own note) or `error`. `at` orders it among the action cards.
public struct VoiceBubble: Equatable, Sendable, Identifiable {
    public var id: String
    public var role: String
    public var text: String
    public var final: Bool
    public var at: Int

    public init(id: String, role: String, text: String, final: Bool = true, at: Int = 0) {
        self.id = id
        self.role = role
        self.text = text
        self.final = final
        self.at = at
    }

    public var isAssistant: Bool { role.hasPrefix("assistant") }
}

public struct VoiceActionCard: Equatable, Sendable, Identifiable {
    public var id = UUID()
    public var name: String
    public var status: String
    public var speech: String
    public var token: String?
    public var data: JSON?
    public var at: Int = 0

    public var needsConfirmation: Bool { status == "needs_confirmation" && token != nil }
}

/// The conversation in the order it happened: what was said, and the cards of what was done.
public enum VoiceEntry: Equatable, Sendable, Identifiable {
    case said(VoiceBubble)
    case done(VoiceActionCard)

    public var at: Int {
        switch self {
        case .said(let b): return b.at
        case .done(let c): return c.at
        }
    }

    public var id: String {
        switch self {
        case .said(let b): return "b:\(b.id)"
        case .done(let c): return "c:\(c.id.uuidString)"
        }
    }
}

/// One voice conversation with the Mac. Picks the engine (`api` streams audio through the Mac's relay, `keyless`
/// listens and speaks on the phone), routes `voice.*` events, and on `voice.fallback` carries on keyless in the same
/// conversation; live voice in a session hands over to the phone's own live chat instead.
@MainActor
@Observable
public final class VoiceConversation: DeviceEvents, KeylessEffects {
    public private(set) var active = false
    public private(set) var starting = false
    public private(set) var engine = VoiceEngine.keyless
    public private(set) var engineLabel = VoiceConfig.onPhone
    public private(set) var phase = "Not talking"
    public private(set) var partialText = ""
    public private(set) var bubbles: [VoiceBubble] = []
    public private(set) var cards: [VoiceActionCard] = []
    public var notice: String?
    public private(set) var conversation: String?
    public private(set) var paused = false
    public private(set) var config = VoiceConfig()
    /// How loud the microphone is now, 0…1, for the voice overlay.
    public private(set) var level: Double = 0
    /// The locale to recognise and speak in, for the Mac's `voice.config` `language`.
    @ObservationIgnored public var speechLocale: (_ macLanguage: String) -> Locale = { VoiceConfig.locale(for: $0) }
    /// Live voice in this work session: the voice API talks, the session works.
    public private(set) var session: String?
    /// Live voice for a new session: `session` is nil until the first request starts it (`voice.session`).
    public private(set) var newSession: NewSessionSpec?
    /// The voice API hears the user talking (`voice.speech`).
    public private(set) var userSpeaking = false

    /// Live voice in a session lost its voice API: the app carries on with on-phone live chat there, and shows why.
    @ObservationIgnored public var onSessionFallback: ((_ session: String, _ why: String) -> Void)?
    /// The same for live voice whose new session hadn't started yet: on-phone live chat starts it instead.
    @ObservationIgnored public var onNewSessionFallback: ((_ spec: NewSessionSpec, _ why: String) -> Void)?
    /// Live voice for a new session started it (`voice.session`).
    @ObservationIgnored public var onSessionStarted: ((String) -> Void)?
    /// The user's words, final, in a session's live voice: the Mac writes them into its transcript, and the session's
    /// chat shows them at once until it has.
    @ObservationIgnored public var onUserSaid: ((_ session: String, _ text: String) -> Void)?

    @ObservationIgnored private let remote: VoiceRemote
    @ObservationIgnored private let device: KeylessDevice
    @ObservationIgnored private let apiAudio: ApiAudio
    @ObservationIgnored private var seq = 0
    @ObservationIgnored private var order = 0
    @ObservationIgnored private var replies: [String: String] = [:]
    @ObservationIgnored private var confirmTimer: Task<Void, Never>?
    @ObservationIgnored private let playback: PlaybackClock
    /// Where the reply being heard starts in `playback`, and whether there is one.
    @ObservationIgnored private var replyFrom: Double = 0
    @ObservationIgnored private var replyOpen = false
    /// Audio that came before the text of its reply.
    @ObservationIgnored private var unclaimedFrom: Double?
    @ObservationIgnored public private(set) lazy var machine = KeylessVoiceMachine(fx: self) { [weak self] s in
        guard let self, self.engine == .keyless else { return }
        self.phase = VoiceConversation.title(s)
        self.paused = s == .paused
    }

    public init(remote: VoiceRemote, device: KeylessDevice, apiAudio: ApiAudio,
                clock: @escaping () -> Double = { ProcessInfo.processInfo.systemUptime * 1000 }) {
        self.remote = remote
        self.device = device
        self.apiAudio = apiAudio
        self.playback = PlaybackClock(clock: clock)
        device.events = self
    }

    /// The conversation in the order it happened.
    public var timeline: [VoiceEntry] {
        (bubbles.map(VoiceEntry.said) + cards.map(VoiceEntry.done)).sorted { $0.at < $1.at }
    }

    /// What the voice API is saying right now, as far as it has got.
    public var speaking: String? { bubbles.last { $0.role == "assistant" && !$0.final }?.text }

    public func begin(scope: String?, keylessOnly: Bool, session: String? = nil, newSession: NewSessionSpec? = nil) async {
        guard !active, !starting else { return }
        starting = true
        phase = "Starting…"
        notice = nil
        bubbles = []
        cards = []
        partialText = ""
        paused = false
        userSpeaking = false
        resetPlayback()
        self.session = session
        self.newSession = newSession
        do {
            config = try await remote.config()
            engineLabel = config.engineLabel(keylessOnly: keylessOnly)
            let (conv, picked) = try await remote.start(scope: scope, forceKeyless: keylessOnly, session: session, newSession: newSession)
            conversation = conv
            engine = VoiceConfig.engine(config: config, picked: picked, keylessOnly: keylessOnly)
            engineLabel = engine == .api ? config.apiLabel : VoiceConfig.onPhone
            let locale = speechLocale(config.language)
            machine.language = LiveLanguage.of(locale.identifier)
            device.configure(rate: config.rate, locale: locale, voiceHint: config.voice)
            try device.begin()
            starting = false
            active = true
            switch engine {
            case .api: startApi(conv)
            case .keyless: machine.start()
            }
        } catch {
            starting = false
            if let c = conversation { conversation = nil; Task { try? await remote.end(c) } }
            phase = "Not talking"
            notice = error.userMessage
        }
    }

    public func end() {
        guard let conv = conversation else { starting = false; return }
        conversation = nil
        machine.end()
        confirmTimer?.cancel()
        apiAudio.stopStreaming()
        apiAudio.clear()
        resetPlayback()
        device.finish()
        active = false
        starting = false
        phase = "Not talking"
        partialText = ""
        userSpeaking = false
        Task { try? await remote.end(conv) }
    }

    /// The stop button: barge in without saying anything.
    public func stopSpeaking() {
        switch engine {
        case .keyless: machine.stopSpeaking()
        case .api: apiAudio.clear(); cutReply(); sendInterrupt()
        }
    }

    /// Whether the voice API's reply still plays.
    public func replyPlaying() -> Bool { engine == .api && playback.playing() }

    /// The part of reply `b` the user has heard so far: the reply being said grows with its audio.
    public func heard(_ b: VoiceBubble) -> String {
        guard replyOpen, let last = bubbles.last(where: { $0.role == "assistant" }), last.id == b.id, last.text == b.text else { return b.text }
        return SpokenReveal.visible(b.text, playedMs: playback.playedMs() - replyFrom, audioMs: playback.queuedMs - replyFrom, done: b.final)
    }

    private func resetPlayback() {
        playback.reset()
        replyFrom = 0
        replyOpen = false
        unclaimedFrom = nil
    }

    /// The reply stopped where the user cut in: it keeps what they heard.
    private func cutReply() {
        if replyOpen, let i = bubbles.lastIndex(where: { $0.role == "assistant" }), !bubbles[i].final {
            let b = bubbles[i]
            // With no audio for it yet, how far it got can't be told: it stays as it was.
            let said = playback.queuedMs - replyFrom <= 0 ? b.text : heard(b)
            if said.trimmingCharacters(in: .whitespaces).isEmpty {
                bubbles.remove(at: i)
            } else {
                bubbles[i].text = said.count < b.text.count ? said + "…" : said
                bubbles[i].final = true
            }
        }
        bubbles = bubbles.map { b in
            var c = b
            if c.role == "assistant" && !c.final { c.final = true }
            return c
        }
        replyOpen = false
        unclaimedFrom = nil
        playback.cleared()
    }

    public func resume() {
        switch engine {
        case .keyless: machine.resume()
        case .api: if paused, let c = conversation { paused = false; startApi(c) }
        }
    }

    public func dropCard(_ id: UUID) { cards.removeAll { $0.id == id } }

    public func dismissNotice() { notice = nil }

    /// The Mac's voice settings changed (`voice.changed`): the next conversation uses them; one going on keeps its engine.
    public func configChanged(_ c: VoiceConfig) {
        if conversation == nil { config = c }
    }

    public func onEvent(_ name: String, _ data: JSONObject) {
        guard name.hasPrefix("voice."), let conv = conversation else { return }
        if let c = data.string("conversation"), c != conv { return }
        switch name {
        case "voice.session":
            if newSession != nil, session == nil, let id = data.text("session") {
                session = id
                onSessionStarted?(id)
            }
        case "voice.sentence":
            guard let turn = data.text("turn"), let text = data.string("text") else { return }
            let sofar = replies[turn].map { $0 + " " + text } ?? text
            replies[turn] = sofar
            showReply(turn, sofar, final: false)
            if engine == .keyless { machine.sentence(turn, index: data.int("index") ?? 0, text: text) }
        case "voice.done":
            guard let turn = data.text("turn") else { return }
            let text = data.string("text") ?? replies[turn] ?? ""
            replies[turn] = nil
            if !text.trimmingCharacters(in: .whitespaces).isEmpty { showReply(turn, text, final: true) }
            if engine == .keyless { machine.done(turn, text) }
        case "voice.action":
            let d = data.obj("data")
            order += 1
            cards.append(VoiceActionCard(name: data.string("name") ?? "action", status: data.string("status") ?? "done",
                                         speech: data.string("speech") ?? "", token: data.string("token") ?? d.string("token"),
                                         data: data["data"].flatMap { $0.isNull ? nil : $0 }, at: order))
        case "voice.error":
            let m = data.string("message") ?? "Something went wrong."
            if engine == .keyless {
                add("error", m)
                machine.announce(m)
            } else {
                notice = m
            }
        case "voice.transcript":
            guard let text = data.string("text") else { return }
            let role = data.string("role") ?? "assistant"
            let final = data.bool("final") ?? true
            if role == "assistant", !bubbles.contains(where: { $0.role == "assistant" && !$0.final }) {
                replyFrom = unclaimedFrom ?? playback.queuedMs
                unclaimedFrom = nil
                replyOpen = true
            }
            if role == "user" && !final {
                partialText = text
            } else {
                bubbles = transcribed(bubbles, role: role, text: text, final: final)
                if role == "user" {
                    partialText = ""
                    if final, let s = session, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { onUserSaid?(s, text) }
                }
            }
        case "voice.state":
            if engine == .api {
                let s = data.string("state") ?? ""
                phase = s.prefix(1).uppercased() + s.dropFirst()
            }
        case "voice.clear":
            if engine == .api {
                apiAudio.clear()
                cutReply()
            }
        case "voice.speech":
            if engine == .api, let on = data.bool("speaking") { userSpeaking = on }
        case "voice.fallback":
            fallBack(speech: data.string("speech") ?? "",
                     notice: VoiceConversation.fallbackNotice(reason: data.string("reason"), message: data.string("message")))
        default:
            break
        }
    }

    public func onFrame(_ frame: BinaryFrame) {
        guard engine == .api, frame.kind == "voice", frame.format == "pcm24k", let conv = conversation else { return }
        if let c = frame.header.string("conversation"), c != conv { return }
        // Audio after its reply's last words belongs to the next reply, whose words haven't come yet.
        if unclaimedFrom == nil, !replyOpen || bubbles.last(where: { $0.role == "assistant" })?.final != false {
            unclaimedFrom = playback.queuedMs
        }
        playback.queued(frame.payload.count)
        apiAudio.play(frame.payload)
    }

    /// Yes or no to an action card that waits for confirmation, tapped instead of said.
    public func answered(_ card: VoiceActionCard, speech: String) {
        cards.removeAll { $0.id == card.id }
        if engine == .keyless, !speech.isEmpty { machine.announce(speech) }
    }

    /// What `voice.fallback` shows: the Mac's own `message` (why, and what to do), else a sentence for its `reason`.
    public static func fallbackNotice(reason: String?, message: String?) -> String {
        if let m = message?.trimmingCharacters(in: .whitespacesAndNewlines), !m.isEmpty { return m }
        switch reason {
        case "badKey": return "The voice API refused the Mac's key, so the phone's own voice took over. Check the key in the voice settings."
        case "quota": return "The voice API's quota or credit ran out, so the phone's own voice took over."
        case "network": return "The Mac lost its connection to the voice API, so the phone's own voice took over."
        case "keyLocked":
            return "The Mac couldn't read its voice API key: macOS is asking for your login password there. Enter it on the Mac, "
                + "or send the key again from the voice settings. The phone's own voice took over meanwhile."
        default: return "The voice API stopped working, so the phone's own voice took over."
        }
    }

    // MARK: DeviceEvents

    public func partial(_ text: String) {
        partialText = text
        if engine == .keyless { machine.partial(text) }
    }

    public func heard(_ text: String) {
        partialText = ""
        machine.heard(text)
    }

    public func heardNothing() { machine.heardNothing() }
    public func inputLevel(_ level: Double) { self.level = level }
    public func utteranceDone(_ id: String) { machine.utteranceDone(id) }
    public func userStartedTalking() { machine.soundWhileSpeaking() }
    public func deviceProblem(_ message: String) { notice = message }

    public func focusLost() {
        switch engine {
        case .keyless: machine.pause()
        case .api:
            apiAudio.clear()
            apiAudio.stopStreaming()
            paused = true
            phase = "Paused"
        }
    }

    public func focusGained() {
        guard let conv = conversation else { return }
        switch engine {
        case .keyless: machine.resume()
        case .api: if paused { paused = false; startApi(conv) }
        }
    }

    // MARK: KeylessEffects

    public func startListening() { device.startListening() }
    public func stopListening() { device.stopListening() }
    public func speak(_ text: String, id: String) { device.speak(text, id: id) }
    public func stopSpeech() { device.stopSpeaking() }
    public func startBargeInWatch(strict: Bool) { device.startBargeInWatch(strict: strict) }
    public func stopBargeInWatch() { device.stopBargeInWatch() }

    public func say(_ text: String, request: Int) {
        add("user", text)
        guard let conv = conversation else { return }
        Task {
            do {
                let r = try await remote.say(conv, text)
                if conversation == conv { machine.turnStarted(request: request, turn: r.turn, queued: r.queued) }
            } catch {
                if conversation == conv { machine.sayFailed(request: request, message: error.userMessage) }
            }
        }
    }

    public func interrupt() { sendInterrupt() }

    public func startConfirmTimer(ms: Int) {
        confirmTimer?.cancel()
        confirmTimer = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(ms) * 1_000_000)
            guard !Task.isCancelled else { return }
            self?.machine.confirmOver()
        }
    }

    public func cancelConfirmTimer() {
        confirmTimer?.cancel()
        confirmTimer = nil
    }

    public func note(_ text: String) { add("status", text) }

    // MARK: Private

    private func fallBack(speech: String, notice: String) {
        guard conversation != nil else { return }
        if let id = session {
            end()
            onSessionFallback?(id, notice)
            return
        }
        if let spec = newSession {
            end()
            onNewSessionFallback?(spec, notice)
            return
        }
        if engine == .api {
            apiAudio.stopStreaming()
            apiAudio.clear()
        }
        engine = .keyless
        engineLabel = VoiceConfig.onPhone
        paused = false
        machine.language = LiveLanguage.of(speechLocale(config.language).identifier)
        self.notice = notice
        if machine.state == .idle || machine.state == .paused { machine.start() }
        if !speech.isEmpty { machine.announce(speech) }
    }

    private func startApi(_ conv: String) {
        phase = "Listening"
        do {
            try apiAudio.startStreaming { [weak self] pcm in
                guard let self else { return }
                _ = self.remote.sendFrame(BinaryFrame.voice(conversation: conv, seq: self.seq, pcm16k: pcm))
                self.seq += 1
            }
        } catch {
            fallBack(speech: "", notice: "The microphone couldn't stream (\(error.localizedDescription)), so the phone's own voice took over.")
        }
    }

    private func sendInterrupt() {
        guard let conv = conversation else { return }
        Task { try? await remote.interrupt(conv) }
    }

    private func add(_ role: String, _ text: String) {
        order += 1
        bubbles.append(VoiceBubble(id: "\(role)\(order)", role: role, text: text, final: true, at: order))
    }

    private func showReply(_ turn: String, _ text: String, final: Bool) {
        let role = "assistant:\(turn)"
        if let i = bubbles.lastIndex(where: { $0.role == role }) {
            bubbles[i].text = text
            bubbles[i].final = final
        } else {
            order += 1
            bubbles.append(VoiceBubble(id: role, role: role, text: text, final: final, at: order))
        }
    }

    /// A `voice.transcript` into the bubbles: a reply in progress grows in its own bubble until it is final (or cut
    /// off by `voice.clear`); the user's final words that arrive once the reply to them has begun go before it.
    private func transcribed(_ list: [VoiceBubble], role: String, text: String, final: Bool) -> [VoiceBubble] {
        var list = list
        if let open = list.lastIndex(where: { $0.role == role && !$0.final }) {
            list[open].text = text
            list[open].final = final
            return list
        }
        order += 1
        let answering = role == "user" ? list.firstIndex { $0.role == "assistant" && !$0.final } : nil
        guard let answering else {
            list.append(VoiceBubble(id: "t\(order)", role: role, text: text, final: final, at: order))
            return list
        }
        var reply = list[answering]
        list[answering] = VoiceBubble(id: "t\(order)", role: role, text: text, final: final, at: reply.at)
        reply.at = order
        list.insert(reply, at: answering + 1)
        return list
    }

    static func title(_ s: KeylessState) -> String {
        switch s {
        case .idle: return "Not talking"
        case .listening, .checking: return "Listening"
        case .sending: return "Thinking"
        case .speaking: return "Speaking"
        case .paused: return "Paused"
        }
    }
}
