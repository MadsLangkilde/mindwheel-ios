import Foundation

/// How much of the voice API's audio has played: pieces play one after another, so what has played follows from how
/// much was queued and when. Gaps in what arrives are gaps in what plays. Times in milliseconds.
public final class PlaybackClock {
    private let clock: () -> Double
    private var playsUntil: Double = 0
    private var started = false
    /// Milliseconds queued since `reset`.
    public private(set) var queuedMs: Double = 0

    public init(clock: @escaping () -> Double = { ProcessInfo.processInfo.systemUptime * 1000 }) {
        self.clock = clock
    }

    public static let bytesPerMs: Double = 48

    /// `bytes` of 24 kHz 16-bit mono audio were queued to play.
    public func queued(_ bytes: Int) {
        let now = clock()
        let ms = Double(bytes) / Self.bytesPerMs
        playsUntil = (started ? max(now, playsUntil) : now) + ms
        started = true
        queuedMs += ms
    }

    /// Milliseconds played since `reset`.
    public func playedMs() -> Double { started ? queuedMs - max(0, playsUntil - clock()) : 0 }

    /// Whether queued audio still plays.
    public func playing() -> Bool { started && clock() < playsUntil }

    /// The player was emptied: what was queued counts as played.
    public func cleared() { playsUntil = min(playsUntil, clock()) }

    public func reset() {
        playsUntil = 0
        started = false
        queuedMs = 0
    }
}

/// A reply's words appear as they are said: as far into the text as its audio has played, whole words at a time.
public enum SpokenReveal {
    /// The part of `text` heard after `playedMs` of the `audioMs` that came with it so far. The text and the audio
    /// arrive together, so the share of the audio played is about the share of the text said.
    public static func visible(_ text: String, playedMs: Double, audioMs: Double, done: Bool = false) -> String {
        if done && playedMs >= audioMs { return text }
        guard audioMs > 0, playedMs > 0 else { return "" }
        let share = min(1, max(0, playedMs / audioMs))
        return toWordEnd(text, Int((Double(text.count) * share).rounded(.up)))
    }

    /// The phone's own speech: `charsPerSecond` since it began, or the `rangeEnd` its voice reported.
    public static func byTime(_ text: String, elapsedMs: Double, charsPerSecond: Double, rangeEnd: Int? = nil) -> String {
        if let rangeEnd { return toWordEnd(text, rangeEnd) }
        return toWordEnd(text, Int(elapsedMs / 1000 * charsPerSecond))
    }

    /// `text` up to the end of the word at `chars`.
    public static func toWordEnd(_ text: String, _ chars: Int) -> String {
        guard chars > 0 else { return "" }
        let all = Array(text)
        guard chars < all.count else { return text }
        var end = chars
        while end < all.count, !all[end].isWhitespace { end += 1 }
        return String(all[..<end]).trimmingCharacters(in: .whitespaces)
    }

    /// About how fast the phone's voice speaks at `rate` (1 = normal), in characters per second.
    public static func phoneCharsPerSecond(_ rate: Double) -> Double { 14.5 * min(2, max(0.5, rate)) }
}

/// One line of the live transcript: what the user said, or what was said back, as people say it.
public struct LiveLine: Equatable, Sendable, Identifiable {
    public var user: Bool
    public var text: String
    public var live: Bool
    public var key: Int

    public init(user: Bool, text: String, live: Bool = false, key: Int = 0) {
        self.user = user
        self.text = text
        self.live = live
        self.key = key
    }

    public var id: String { "\(user ? "u" : "a")\(key)" }
}

/// The live voice overlay's transcript: only what was said out loud, the newest last.
public enum LiveTranscript {
    public static let keep = 8

    /// From live voice through the Mac's voice API: the user's words and the replies, without the phone's own notes,
    /// errors and cards. The reply being said shows as far as it has been heard (`heard`); the user's words still
    /// coming in (`partial`) close it.
    public static func of(_ bubbles: [VoiceBubble], partial: String, heard: (VoiceBubble) -> String = { $0.text }) -> [LiveLine] {
        var lines: [LiveLine] = bubbles.compactMap { b in
            if b.role == "user" { return LiveLine(user: true, text: b.text.trimmingCharacters(in: .whitespacesAndNewlines), live: !b.final, key: b.at) }
            if b.isAssistant { return LiveLine(user: false, text: heard(b).trimmingCharacters(in: .whitespacesAndNewlines), live: !b.final, key: b.at) }
            return nil
        }.filter { !$0.text.isEmpty }
        let talking = partial.trimmingCharacters(in: .whitespacesAndNewlines)
        if !talking.isEmpty, !lines.contains(where: { $0.user && $0.live }) {
            lines.append(LiveLine(user: true, text: talking, live: true, key: Int.max))
        }
        return Array(lines.suffix(keep))
    }

    /// The phone's own live chat: what was said, the sentence being said as far as it has got (`since` it began,
    /// `spokenTo` the end of the last word when the voice says), and the user's words still coming in (`talking`).
    public static func phone(_ lines: [LiveLine], saying: String?, since: Date?, spokenTo: Int?, rate: Double, talking: String,
                             now: Date = Date()) -> [LiveLine] {
        var out = lines
        if let saying {
            let said = SpokenReveal.byTime(saying, elapsedMs: now.timeIntervalSince(since ?? now) * 1000,
                                           charsPerSecond: SpokenReveal.phoneCharsPerSecond(rate), rangeEnd: spokenTo)
            if !said.isEmpty {
                out = add(out, user: false, said, key: Int.max - 1)
                out[out.count - 1].live = true
            }
        }
        let t = talking.trimmingCharacters(in: .whitespacesAndNewlines)
        if !t.isEmpty { out.append(LiveLine(user: true, text: t, live: true, key: Int.max)) }
        return Array(out.suffix(keep))
    }

    /// A line said, onto the `lines` of the phone's own live chat: what follows on the same side joins its line.
    public static func add(_ lines: [LiveLine], user: Bool, _ text: String, key: Int) -> [LiveLine] {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return lines }
        var out = lines
        if var last = out.last, last.user == user {
            last.text += " " + t
            out[out.count - 1] = last
        } else {
            out.append(LiveLine(user: user, text: t, key: key))
        }
        return Array(out.suffix(keep))
    }
}
