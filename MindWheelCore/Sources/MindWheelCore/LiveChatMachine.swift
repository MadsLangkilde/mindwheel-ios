import Foundation

/// The languages live chat speaks: Danish, else English.
public enum LiveLanguage: Equatable, Sendable {
    case en, da

    /// From `voice.config`'s `language` (`auto`, `da-DK`, `en-US`); `auto` follows the phone.
    public static func of(_ configLanguage: String?, device: Locale = .current) -> LiveLanguage {
        let tag = configLanguage.flatMap { $0.isEmpty || $0 == "auto" ? nil : $0 } ?? device.identifier
        return tag.lowercased().hasPrefix("da") ? .da : .en
    }
}

/// The short "I heard you" said the moment what the user said is on its way, before the real answer. Never the same
/// twice in a row.
public final class Acknowledgements {
    private let random: (Int) -> Int
    private var last: String?

    public init(random: @escaping (Int) -> Int = { Int.random(in: 0..<$0) }) {
        self.random = random
    }

    public func next(_ language: LiveLanguage) -> String { pick(Acknowledgements.phrases[language] ?? []) }

    /// Said when the user says more while the session works: it waits for the turn under way, and says so.
    public func waiting(_ language: LiveLanguage) -> String { pick(Acknowledgements.waitingPhrases[language] ?? []) }

    private func pick(_ all: [String]) -> String {
        let others = all.filter { $0 != last }
        let choices = others.isEmpty ? all : others
        guard !choices.isEmpty else { return "" }
        let chosen = choices[min(choices.count - 1, max(0, random(choices.count)))]
        last = chosen
        return chosen
    }

    public static let phrases: [LiveLanguage: [String]] = [
        .en: [
            "Got it. I'll get back to you shortly.",
            "Okay, give me a moment.",
            "Heard you. Working on it.",
            "Sure, one moment.",
            "Got it. I'll be right back with an answer.",
            "On it. Back shortly.",
        ],
        .da: [
            "Forstået. Jeg vender tilbage om lidt.",
            "Okay, giv mig et øjeblik.",
            "Jeg hørte dig. Jeg går i gang.",
            "Fint, et øjeblik.",
            "Modtaget. Jeg vender tilbage med et svar.",
            "Jeg er i gang. Tilbage om lidt.",
        ],
    ]

    public static let waitingPhrases: [LiveLanguage: [String]] = [
        .en: [
            "I'll get to that as soon as I've finished this.",
            "Noted. I'll do that right after what I'm on now.",
            "Got it. That's next, once I'm done with this.",
        ],
        .da: [
            "Det tager jeg, så snart jeg er færdig med det her.",
            "Noteret. Det gør jeg lige efter det, jeg er i gang med.",
            "Modtaget. Det er det næste, når jeg er færdig med det her.",
        ],
    ]
}

/// What live chat says besides acknowledgements and replies.
public enum LivePhrases {
    public static func noAnswer(_ l: LiveLanguage) -> String { l == .da ? "Der kom intet svar." : "No answer came back." }
    public static func notSent(_ l: LiveLanguage) -> String { l == .da ? "Det blev ikke sendt." : "That wasn't sent." }
    public static func options(_ l: LiveLanguage) -> String { l == .da ? "Muligheder" : "Options" }
    public static func or(_ l: LiveLanguage) -> String { l == .da ? "eller" : "or" }
    public static func and(_ l: LiveLanguage) -> String { l == .da ? "og" : "and" }
    public static func restOnScreen(_ l: LiveLanguage) -> String { l == .da ? "Resten står i chatten." : "The rest is in the chat." }
    public static func problem(_ l: LiveLanguage) -> String { l == .da ? "Der gik noget galt." : "Something went wrong." }
    public static func stopped(_ l: LiveLanguage) -> String { l == .da ? "Jeg stoppede. Hvad vil du nu?" : "Stopped. What now?" }
    public static func next(_ l: LiveLanguage) -> String { l == .da ? "Det tager jeg bagefter." : "I'll take that next." }

    /// Before a reply to messages that someone else sent the session: who.
    public static func about(_ names: [String], _ l: LiveLanguage) -> String {
        let list = names.count < 2 ? names.joined(separator: ", ")
            : names.dropLast().joined(separator: ", ") + " \(and(l)) " + names[names.count - 1]
        switch (l, names.count > 1) {
        case (.da, true): return "Om beskederne fra \(list):"
        case (.da, false): return "Om beskeden fra \(list):"
        case (.en, true): return "About the messages from \(list):"
        case (.en, false): return "About the message from \(list):"
        }
    }
}

/// A Claude reply made fit to say out loud: no Markdown, no code or tables, options read out briefly.
public enum SpokenText {
    public static let limit = 700

    public static func of(_ markdown: String, language: LiveLanguage, limit: Int = SpokenText.limit) -> String {
        var said: [String] = []
        for part in ReplyParts.parse(markdown) {
            switch part {
            case .text(let t): said.append(prose(t))
            case .choices(let c): said.append(options(c.options.map(\.label), language: language))
            case .capture: break
            case .meters(let meters): said.append(meters.map { "\($0.label): \($0.amount)" }.joined(separator: ". "))
            }
        }
        let text = said.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.joined(separator: " ")
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return shorten(text, limit: limit, language: language)
    }

    /// `text` cut into sentences, each spoken on its own, so speech that was cut off can go again from where a
    /// sentence starts.
    public static func sentences(_ text: String) -> [String] {
        var out: [String] = []
        var current = ""
        var afterEnd = false
        for c in text {
            if c.isWhitespace && afterEnd {
                let t = current.trimmingCharacters(in: .whitespacesAndNewlines)
                if !t.isEmpty { out.append(t) }
                current = ""
                afterEnd = false
                continue
            }
            if c.isWhitespace && current.isEmpty { continue }
            current.append(c)
            afterEnd = ".!?…".contains(c)
        }
        let t = current.trimmingCharacters(in: .whitespacesAndNewlines)
        if !t.isEmpty { out.append(t) }
        return out
    }

    public static func options(_ labels: [String], language: LiveLanguage) -> String {
        let clean = labels.map { trimDots(inline($0)) }.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        guard let last = clean.last else { return "" }
        let list = clean.count == 1 ? last : clean.dropLast().joined(separator: ", ") + " \(LivePhrases.or(language)) " + last
        return "\(LivePhrases.options(language)): \(list)."
    }

    private static func trimDots(_ s: String) -> String {
        var t = s
        while t.hasSuffix(".") { t.removeLast() }
        return t
    }

    private static func prose(_ markdown: String) -> String {
        var out: [String] = []
        var inCode = false
        for raw in markdown.components(separatedBy: "\n") {
            let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if t.hasPrefix("```") { inCode.toggle(); continue }
            if inCode || t.isEmpty || t.hasPrefix("|") || t == "---" || t == "***" || t == "___" { continue }
            var line = t.replacingOccurrences(of: "^#{1,6}\\s+", with: "", options: .regularExpression)
                .replacingOccurrences(of: "^>\\s?", with: "", options: .regularExpression)
            line = line.replacingOccurrences(of: "^([-*+•]|\\d{1,3}[.)])\\s+(\\[[ xX]\\]\\s+)?", with: "", options: .regularExpression)
            line = inline(line)
            guard let last = line.last, !line.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
            out.append(".!?:;".contains(last) ? line : line + ".")
        }
        return out.joined(separator: " ")
    }

    private static func inline(_ s: String) -> String {
        s.replacingOccurrences(of: "!?\\[([^\\]]*)\\]\\([^)]*\\)", with: "$1", options: .regularExpression)
            .replacingOccurrences(of: "https?://\\S+", with: "", options: .regularExpression)
            .replacingOccurrences(of: "`([^`]*)`", with: "$1", options: .regularExpression)
            .replacingOccurrences(of: "\\*\\*(.+?)\\*\\*|__(.+?)__", with: "$1$2", options: .regularExpression)
            .replacingOccurrences(of: "(?<![\\w*])\\*(?!\\s)(.+?)(?<!\\s)\\*(?![\\w*])", with: "$1", options: .regularExpression)
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
    }

    private static func shorten(_ text: String, limit: Int, language: LiveLanguage) -> String {
        let chars = Array(text)
        guard chars.count > limit else { return text }
        let cut = Array(chars.prefix(limit))
        var end: Int?
        for i in cut.indices where ".!?".contains(cut[i]) && (i == cut.count - 1 || cut[i + 1].isWhitespace) { end = i }
        let kept: String
        if let end, end > limit / 3 {
            kept = String(cut[0...end])
        } else if let space = cut.lastIndex(of: " ") {
            kept = String(cut[..<space]) + "…"
        } else {
            kept = String(cut) + "…"
        }
        return "\(kept) \(LivePhrases.restOnScreen(language))"
    }
}

/// Follows a session's transcript from where live chat joined it: every reply Claude adds, in order, whichever
/// message it answers, the user's or another's. Nothing is skipped when more is sent meanwhile. A reply to messages
/// that all came from someone else (another session, MindWheel, a factory) carries who they were from.
public final class ReplyFollower {
    private var next = -1

    public init() {}

    public var following: Bool { next >= 0 }

    /// Live chat joined with `count` messages there: only what comes after them is new.
    public func start(_ count: Int) { next = count }

    public func reset() { next = -1 }

    /// A reply to say; `about` names who sent the messages it answers when none of them was the user's.
    public struct Reply: Equatable {
        public var item: ChatItem
        public var about: [Sender]

        public init(item: ChatItem, about: [Sender] = []) {
            self.item = item
            self.about = about
        }
    }

    /// `items` is the whole transcript as the Mac has it.
    public func follow(_ items: [ChatItem]) -> [Reply] {
        guard next >= 0 else { return [] }
        if next > items.count { next = items.count }
        var out: [Reply] = []
        for i in next..<items.count where says(items[i]) {
            let previous = (0..<i).reversed().first { says(items[$0]) } ?? -1
            let asked = items[(previous + 1)..<i].filter { $0.role == "user" }
            var about: [Sender] = []
            if !asked.isEmpty && asked.allSatisfy({ $0.from != nil }) {
                for s in asked.compactMap(\.from) where !about.contains(s) { about.append(s) }
            }
            out.append(Reply(item: items[i], about: about))
        }
        next = items.count
        return out
    }

    private func says(_ item: ChatItem) -> Bool { (item.role == "assistant" && item.from == nil) || item.role == "error" }
}

/// What live chat asks of the phone and the Mac.
@MainActor
public protocol LiveEffects: AnyObject {
    /// Keeps recognising speech, utterance after utterance, until `stopListening`.
    func startListening()
    func stopListening()
    /// Drops the utterance being recognised (its words were taken) and goes on listening afresh.
    func restartListening()
    func speak(_ text: String, id: String)
    func stopSpeaking()
    /// Watches for the user talking over the phone; `strict` once the phone took something else for them.
    func startBargeInWatch(strict: Bool)
    func stopBargeInWatch()
    /// Sends what the user said to the session (or starts the session with it).
    func send(_ text: String)
    /// Stops what the session is doing.
    func stopSession()
    /// Calls `pauseOver` after `ms`, replacing any timer already running.
    func startSendTimer(ms: Int)
    func cancelSendTimer()
    /// Calls `confirmOver` after `ms`.
    func startConfirmTimer(ms: Int)
    func cancelConfirmTimer()
    /// What the phone says besides Claude's replies (acknowledgements, notes), for the chat to show.
    func note(_ text: String)
}

/// `listening`: nothing is being worked on; what the user says becomes the next message. `waiting`: the session works
/// and the microphone stays open, so the user can say more (it waits for the turn under way) or "stop". `speaking`: a
/// reply is read out; talking over it stops it. `paused`: another app has the audio.
public enum LivePhase: Equatable, Sendable { case idle, listening, waiting, speaking, paused }

/// A whole utterance that means "stop what you're doing", in English or Danish.
public enum StopCommand {
    static let phrases: Set<String> = [
        "stop", "stop it", "stop that", "stop now", "stop working", "please stop", "stop please", "cancel",
        "cancel that", "cancel it", "abort", "halt", "hold on stop",
        "stop det", "stop nu", "hold op", "hold så op", "annuller", "annullér", "afbryd", "afbryd det", "stop lige",
    ]

    public static func matches(_ text: String) -> Bool {
        var t = text.lowercased().replacingOccurrences(of: "[^\\p{L}\\p{N} ]", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        for prefix in ["mindwheel ", "mind wheel ", "okay ", "ok "] where t.hasPrefix(prefix) { t.removeFirst(prefix.count) }
        return phrases.contains(t.trimmingCharacters(in: .whitespaces))
    }
}

/// Talking live in a session. What the user says is collected until they pause: `pauseMs` of silence after the last
/// recognised words (noise without words neither starts nor ends a turn), so a pause to think mid-sentence doesn't
/// send half of it. Then it is sent, with a short acknowledgement; said while the session works, it is sent too and
/// waits there for the turn under way, which the acknowledgement says. Replies are read out sentence by sentence as
/// they come, each after what is being said, and held while the user is talking, until their turn has gone. While the
/// phone speaks the recogniser is off (it would hear the phone) and a detector watches for the user: a sound turns
/// the recogniser on without stopping the speech, and only recognised words within `confirmMs` make it a barge-in
/// (speech stops, the rest of that reply is left to the chat). Losing the audio to another app pauses and resumes
/// where it was.
@MainActor
public final class LiveChatMachine {
    /// The default end-of-turn pause: silence after the last words that sends the message.
    public nonisolated static let pauseMs = 2_500
    /// The end-of-turn pause the phone's settings allow.
    public nonisolated static let pauseRange = 1_000...5_000
    /// How long after a sound words have to come for it to be the user talking.
    public static let confirmMs = 1_500
    /// False alarms in one stretch of speech after which it stops watching (the stop button still works).
    public static let maxFalseAlarms = 2

    private unowned let fx: LiveEffects
    private let acknowledgements: Acknowledgements
    private let onPhase: (LivePhase) -> Void

    public private(set) var phase = LivePhase.idle {
        didSet { if oldValue != phase { onPhase(phase) } }
    }

    public var language = LiveLanguage.en

    /// Silence after the last words that ends the user's turn.
    public var pauseMs = LiveChatMachine.pauseMs {
        didSet { pauseMs = min(Self.pauseRange.upperBound, max(Self.pauseRange.lowerBound, pauseMs)) }
    }

    /// What has been heard and not sent yet, without the words still being recognised.
    public private(set) var draft = ""

    /// The words of the utterance in progress, not part of `draft` yet.
    public private(set) var partialWords = ""

    /// The session works (on something said here or not): what is said now waits for it.
    public private(set) var working = false

    /// The end-of-turn pause is counting down.
    public private(set) var timing = false

    private struct Line { var id: String; var text: String; var kind: String; var group: Int }

    private var checking = false
    private var muted = false
    private var watching = false
    private var listening = false
    private var falseAlarms = 0
    private var n = 0
    private var groups = 0
    private var lines: [Line] = []
    private var held: [Line] = []

    public init(fx: LiveEffects, acknowledgements: Acknowledgements = Acknowledgements(), onPhase: @escaping (LivePhase) -> Void = { _ in }) {
        self.fx = fx
        self.acknowledgements = acknowledgements
        self.onPhase = onPhase
    }

    /// Sentences handed to speech and not finished; the first is being said.
    public var queued: Int { lines.count }

    /// A sound came over the phone's speech, and it listens whether that is the user.
    public var checkingBargeIn: Bool { checking }

    /// The user is in the middle of their turn: words heard and not sent.
    public var userTalking: Bool { !partialWords.isEmpty || !draft.isEmpty }

    public func start() {
        reset()
        phase = .listening
        listen()
    }

    /// The recogniser has words for the utterance in progress: the pause starts again from them.
    public func partial(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if checking {
            guard !t.isEmpty else { return }
            confirmBargeIn()
        }
        guard collecting(), !t.isEmpty else { return }
        partialWords = t
        startTimer()
    }

    /// One utterance recognised.
    public func heard(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if checking {
            if t.isEmpty { falseAlarm(); return }
            confirmBargeIn()
        }
        guard collecting() else { return }
        partialWords = ""
        if t.isEmpty { heardNothing(); return }
        if draft.isEmpty && StopCommand.matches(t) {
            fx.cancelSendTimer()
            timing = false
            if working { stopWork() }
            return
        }
        draft = draft.isEmpty ? t : "\(draft) \(t)"
        if !timing { startTimer() }
    }

    /// The recogniser stopped without words (silence, or a noise it couldn't make out): nothing changes for the turn.
    public func heardNothing() {
        if checking { falseAlarm(); return }
        guard collecting() else { return }
        if !partialWords.isEmpty {
            draft = draft.isEmpty ? partialWords : "\(draft) \(partialWords)"
            partialWords = ""
        }
        if !draft.isEmpty { if !timing { startTimer() } } else { speakHeld() }
    }

    /// The pause after the last words is long enough: send what was heard, the words still in the recogniser too.
    public func pauseOver() {
        timing = false
        if checking || !collecting() { return }
        takePartial()
        sendDraft()
    }

    /// The send button: send what was heard now, with `extra` (the words still being recognised).
    public func sendNow(extra: String = "") {
        if checking { confirmBargeIn() }
        guard collecting() else { return }
        let e = extra.trimmingCharacters(in: .whitespacesAndNewlines)
        if !e.isEmpty { partialWords = e }
        takePartial()
        sendDraft()
    }

    /// The user threw away what was heard.
    public func discardDraft() {
        fx.cancelSendTimer()
        timing = false
        draft = ""
        if !partialWords.isEmpty {
            partialWords = ""
            fx.restartListening()
        }
        speakHeld()
    }

    /// What failed to go to the Mac's session (none yet), to send again with the rest.
    public func giveBack(_ text: String) {
        guard phase != .idle, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        draft = draft.isEmpty ? text : "\(text) \(draft)"
    }

    /// Something Claude said, ready to speak after whatever is being said. Held while the user talks.
    public func reply(_ text: String) {
        if muted || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || phase == .idle { return }
        groups += 1
        let group = groups
        let parts = SpokenText.sentences(text)
        let said = (parts.isEmpty ? [text] : parts).map { Line(id: id("reply"), text: $0, kind: "reply", group: group) }
        if phase == .paused || checking || userTalking {
            held += said
            return
        }
        said.forEach(speakLine)
    }

    /// A note of the phone's own, said and shown.
    public func notice(_ text: String) {
        if phase == .idle || phase == .paused || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return }
        if checking || userTalking {
            fx.note(text)
            groups += 1
            held.append(Line(id: id("note"), text: text, kind: "note", group: groups))
            return
        }
        say("note", text)
    }

    /// Whether the session works, as the Mac last said (or a message is on its way).
    public func sessionWorking(_ busy: Bool) {
        if busy {
            if working { return }
            working = true
            if phase == .listening { phase = .waiting }
            return
        }
        muted = false
        guard working else { return }
        working = false
        if phase == .waiting { phase = .listening }
    }

    /// Sending failed: say so; the message stays in the chat to send again.
    public func failed(_ message: String) {
        if phase == .idle || phase == .paused { return }
        say("note", message)
    }

    public func utteranceDone(_ utteranceId: String) {
        guard let at = lines.firstIndex(where: { $0.id == utteranceId }) else { return }
        lines.removeFirst(at + 1)
        if !lines.isEmpty { return }
        stopWatch()
        falseAlarms = 0
        if checking {
            endCheck()
            phase = working ? .waiting : .listening
            return
        }
        if phase == .speaking {
            phase = working ? .waiting : .listening
            listen()
        }
    }

    /// The stop button while it speaks: stop reading and listen. Later replies are read as usual.
    public func stopSpeaking() {
        guard phase == .speaking || checking else { return }
        fx.stopSpeaking()
        endCheck()
        lines.removeAll()
        stopWatch()
        falseAlarms = 0
        phase = working ? .waiting : .listening
        listen()
    }

    /// The detector heard something while the phone spoke: listen whether it is the user, still speaking.
    public func soundWhileSpeaking() {
        guard phase == .speaking, !checking else { return }
        checking = true
        stopWatch()
        listen()
        fx.startConfirmTimer(ms: Self.confirmMs)
    }

    /// No words came while checking: it was the phone's own voice or a noise.
    public func confirmOver() {
        if checking { falseAlarm() }
    }

    /// "Stop", said or tapped, while the session works: stop it and say so; nothing more of that turn is read.
    public func stopWork() {
        guard working, phase != .idle, phase != .paused else { return }
        fx.stopSession()
        working = false
        muted = true
        held.removeAll()
        fx.cancelSendTimer()
        timing = false
        endCheck()
        draft = ""
        partialWords = ""
        if !lines.isEmpty {
            fx.stopSpeaking()
            lines.removeAll()
        }
        phase = .waiting
        say("note", LivePhrases.stopped(language))
    }

    /// Another app took the audio: stop where it is, keeping what is left to say.
    public func pause() {
        if phase == .idle || phase == .paused { return }
        if !partialWords.isEmpty && !checking {
            draft = draft.isEmpty ? partialWords : "\(draft) \(partialWords)"
            partialWords = ""
        }
        fx.stopSpeaking()
        silence()
        stopWatch()
        fx.cancelSendTimer()
        timing = false
        endCheck()
        phase = .paused
    }

    /// The audio is back: say again from the start of the sentence that was cut, then the rest.
    public func resume() {
        guard phase == .paused else { return }
        phase = working ? .waiting : .listening
        falseAlarms = 0
        sayAgain()
        if lines.isEmpty { listen() }
        if !draft.isEmpty { startTimer() } else { speakHeld() }
    }

    public func end() {
        if phase == .idle { return }
        fx.stopSpeaking()
        silence()
        stopWatch()
        fx.cancelSendTimer()
        endCheck()
        reset()
        phase = .idle
    }

    private func collecting() -> Bool { phase == .listening || phase == .waiting }

    private func startTimer() {
        timing = true
        fx.startSendTimer(ms: pauseMs)
    }

    /// The words still in the recogniser join the draft, and it starts a fresh utterance so they aren't heard twice.
    private func takePartial() {
        guard !partialWords.isEmpty else { return }
        draft = draft.isEmpty ? partialWords : "\(draft) \(partialWords)"
        partialWords = ""
        fx.restartListening()
    }

    private func confirmBargeIn() {
        endCheck()
        falseAlarms = 0
        let cut = lines.first?.group
        if !lines.isEmpty { fx.stopSpeaking() }
        held.insert(contentsOf: lines.filter { $0.kind == "reply" && $0.group != cut }, at: 0)
        lines.removeAll()
        stopWatch()
        phase = working ? .waiting : .listening
    }

    private func falseAlarm() {
        endCheck()
        falseAlarms += 1
        partialWords = ""
        if lines.isEmpty {
            falseAlarms = 0
            phase = working ? .waiting : .listening
            listen()
            speakHeld()
            return
        }
        silence()
        if !watching && falseAlarms < Self.maxFalseAlarms {
            watching = true
            fx.startBargeInWatch(strict: true)
        }
    }

    private func endCheck() {
        guard checking else { return }
        checking = false
        fx.cancelConfirmTimer()
    }

    private func sayAgain() {
        let again = lines
        lines.removeAll()
        for var l in again {
            l.id = id(l.kind)
            speakLine(l)
        }
    }

    private func sendDraft() {
        fx.cancelSendTimer()
        timing = false
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        draft = ""
        if text.isEmpty { speakHeld(); return }
        if StopCommand.matches(text) {
            if working { stopWork() } else { speakHeld() }
            return
        }
        let waits = working
        working = true
        muted = false
        fx.send(text)
        if phase != .speaking { phase = .waiting }
        say("ack", waits ? acknowledgements.waiting(language) : acknowledgements.next(language))
        speakHeld()
    }

    private func speakHeld() {
        if held.isEmpty || phase == .paused || phase == .idle || checking || userTalking { return }
        let all = held
        held.removeAll()
        all.forEach(speakLine)
    }

    private func say(_ kind: String, _ text: String) {
        fx.note(text)
        groups += 1
        speakLine(Line(id: id(kind), text: text, kind: kind, group: groups))
    }

    private func speakLine(_ line: Line) {
        if checking {
            lines.append(line)
            return
        }
        if phase != .speaking {
            silence()
            phase = .speaking
        }
        if !watching && falseAlarms < Self.maxFalseAlarms {
            watching = true
            fx.startBargeInWatch(strict: falseAlarms > 0)
        }
        lines.append(line)
        fx.speak(line.text, id: line.id)
    }

    private func id(_ kind: String) -> String {
        defer { n += 1 }
        return "\(kind):\(n)"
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
        partialWords = ""
        fx.stopListening()
    }

    private func reset() {
        working = false
        muted = false
        checking = false
        listening = false
        timing = false
        falseAlarms = 0
        draft = ""
        partialWords = ""
        lines.removeAll()
        held.removeAll()
    }
}
