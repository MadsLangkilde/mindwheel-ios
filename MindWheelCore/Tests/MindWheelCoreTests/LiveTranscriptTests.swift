import XCTest
@testable import MindWheelCore

final class LiveTranscriptTests: XCTestCase {
    func testPlaybackFollowsWhatWasQueuedOneAfterAnother() {
        var now = 1_000.0
        let p = PlaybackClock { now }
        XCTAssertEqual(p.playedMs(), 0)
        p.queued(48_000)
        now += 400
        p.queued(48_000)
        XCTAssertEqual(p.queuedMs, 2_000)
        XCTAssertEqual(p.playedMs(), 400)
        XCTAssertTrue(p.playing())
        now += 2_000
        XCTAssertEqual(p.playedMs(), 2_000)
        XCTAssertFalse(p.playing())
        now += 5_000
        p.queued(4_800)
        now += 50
        XCTAssertEqual(p.playedMs(), 2_050)
        p.cleared()
        XCTAssertEqual(p.playedMs(), p.queuedMs)
        XCTAssertFalse(p.playing())
    }

    func testAReplyAppearsAsFarAsItsAudioHasPlayedWholeWordsAtATime() {
        let text = "I found the bug in the login flow"
        XCTAssertEqual(SpokenReveal.visible(text, playedMs: 0, audioMs: 1_000), "")
        XCTAssertEqual(SpokenReveal.visible(text, playedMs: 500, audioMs: 1_000), "I found the bug in")
        XCTAssertEqual(SpokenReveal.visible(text, playedMs: 1_000, audioMs: 1_000), text)
        XCTAssertEqual(SpokenReveal.visible(text, playedMs: 0, audioMs: 0, done: true), text)
        XCTAssertEqual(SpokenReveal.toWordEnd(text, 3), "I found")
        XCTAssertEqual(SpokenReveal.byTime(text, elapsedMs: 0, charsPerSecond: 14.5, rangeEnd: 7), "I found")
        XCTAssertEqual(SpokenReveal.byTime(text, elapsedMs: 700, charsPerSecond: 14.5), "I found the")
    }

    func testTheTranscriptShowsOnlyWhatWasSaidOutLoud() {
        let bubbles = [
            VoiceBubble(id: "1", role: "user", text: "fix the login bug", at: 1),
            VoiceBubble(id: "2", role: "status", text: "Connected", at: 2),
            VoiceBubble(id: "3", role: "assistant", text: "Let me look into that.", at: 3),
            VoiceBubble(id: "4", role: "error", text: "Something failed", at: 4),
            VoiceBubble(id: "5", role: "assistant", text: "I found it", final: false, at: 5),
        ]
        let lines = LiveTranscript.of(bubbles, partial: "and add a", heard: { $0.at == 5 ? "I found" : $0.text })
        XCTAssertEqual(lines.map(\.text), ["fix the login bug", "Let me look into that.", "I found", "and add a"])
        XCTAssertEqual(lines.map(\.user), [true, false, false, true])
        XCTAssertTrue(lines.last!.live)
    }

    func testThePhonesOwnLinesJoinWhileTheSameSideTalksAndTheSentenceBeingSaidGrows() {
        var lines = LiveTranscript.add([], user: true, "find the bug", key: 1)
        lines = LiveTranscript.add(lines, user: false, "Okay, one moment.", key: 2)
        lines = LiveTranscript.add(lines, user: false, "  ", key: 3)
        XCTAssertEqual(lines.map(\.text), ["find the bug", "Okay, one moment."])
        let start = Date(timeIntervalSince1970: 100)
        let shown = LiveTranscript.phone(lines, saying: "I found the bug.", since: start, spokenTo: nil, rate: 1, talking: "",
                                         now: start.addingTimeInterval(0.5))
        XCTAssertEqual(shown.map(\.text), ["find the bug", "Okay, one moment. I found"])
        XCTAssertTrue(shown.last!.live)
        let talking = LiveTranscript.phone(lines, saying: nil, since: nil, spokenTo: nil, rate: 1, talking: "and add")
        XCTAssertEqual(talking.last?.text, "and add")
        XCTAssertEqual(talking.last?.user, true)
    }

    func testWhatThePhoneSaysWhileItWorksIsInTheFirstPerson() {
        for phrases in Acknowledgements.waitingPhrases.values {
            for p in phrases { XCTAssertFalse(p.contains("it's done") || p.contains("når den er"), p) }
        }
    }
}

@MainActor
final class LiveVoiceRevealTests: XCTestCase {
    func testAReplyShowsAsItIsSaidAndACutOffOneKeepsWhatWasHeard() async {
        var now = 10_000.0
        let mac = FakeVoiceMac()
        var c = VoiceConfig()
        c.engine = .api
        mac.config = c
        mac.picked = .api
        let voice = VoiceConversation(remote: mac, device: FakeDevice(), apiAudio: FakeApiAudio(), clock: { now })
        await voice.begin(scope: nil, keylessOnly: false)
        voice.onEvent("voice.speech", jsonOf(("conversation", "conv1"), ("speaking", true)))
        XCTAssertTrue(voice.userSpeaking)
        voice.onEvent("voice.speech", jsonOf(("conversation", "conv1"), ("speaking", false)))
        XCTAssertFalse(voice.userSpeaking)
        voice.onFrame(BinaryFrame(header: jsonOf(("kind", "voice"), ("conversation", "conv1"), ("format", "pcm24k"), ("seq", 0)),
                                  payload: Data(count: 48_000)))
        voice.onEvent("voice.transcript", jsonOf(("conversation", "conv1"), ("role", "assistant"), ("text", "I found the bug in the login flow"),
                                                 ("final", false)))
        let reply = voice.bubbles.last!
        XCTAssertEqual(voice.heard(reply), "")
        now += 500
        XCTAssertEqual(voice.heard(reply), "I found the bug in")
        XCTAssertTrue(voice.replyPlaying())
        voice.onEvent("voice.clear", jsonOf(("conversation", "conv1")))
        XCTAssertEqual(voice.bubbles.last?.text, "I found the bug in…")
        XCTAssertEqual(voice.bubbles.last?.final, true)
        XCTAssertFalse(voice.replyPlaying())
    }
}

@MainActor
final class LiveChatLinesTests: XCTestCase {
    func settle() async { for _ in 0..<40 { await Task.yield() } }

    func testThePhonesLiveChatKeepsWhatWasSaidOutLoudAndACutOffSentenceKeepsWhatWasHeard() async {
        let mac = FakeLiveMac()
        let phone = FakeDevice()
        let timers = ManualTimers()
        let live = LiveChat(call: mac.call, device: phone, timer: timers.timer, acknowledgements: Acknowledgements(random: seededPicks(1)))
        live.startInSession("s1")
        await settle()
        phone.say("Fix the login bug")
        timers.fireAll()
        await settle()
        XCTAssertEqual(live.lines.map(\.text), ["Fix the login bug"])
        XCTAssertEqual(live.lines.first?.user, true)
        let ack = phone.spoken.last!
        XCTAssertEqual(live.speakingText, ack.text)
        phone.events?.spokenTo(ack.id, end: 0)
        phone.finishSpeaking()
        XCTAssertEqual(live.lines.map(\.text), ["Fix the login bug", ack.text])
        XCTAssertEqual(live.lines.last?.user, false)

        mac.claude("A long reply about the login.")
        mac.busy = false
        live.onSessionChanged("s1")
        await settle()
        let reply = phone.spoken.last!
        XCTAssertEqual(reply.text, "A long reply about the login.")
        phone.events?.spokenTo(reply.id, end: 6)
        live.stopSpeaking()
        XCTAssertEqual(live.lines.last?.text, ack.text + " A long…")
        XCTAssertNil(live.speakingText)
        live.end()
        XCTAssertTrue(live.lines.isEmpty)
    }
}
