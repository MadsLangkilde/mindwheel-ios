import AVFoundation
import MindWheelCore
import Speech

/// One audio engine for a voice conversation: the microphone with the system's echo cancellation (voice processing),
/// and a player that speech and the API engine's replies go through, so the echo canceller knows what is ours and
/// barge-in only hears the user. Works with the speaker, headsets, Bluetooth and the car (the audio session decides).
@MainActor
final class PhoneAudio {
    let engine = AVAudioEngine()
    let player = AVAudioPlayerNode()
    private(set) var running = false
    /// Gets every microphone buffer while running.
    var onInput: ((AVAudioPCMBuffer) -> Void)?

    private var playFormat: AVAudioFormat { engine.mainMixerNode.outputFormat(forBus: 0) }

    func start() throws {
        guard !running else { return }
        try? engine.inputNode.setVoiceProcessingEnabled(true)
        engine.attach(player)
        let mono = AVAudioFormat(standardFormatWithSampleRate: playFormat.sampleRate, channels: 1)
        engine.connect(player, to: engine.mainMixerNode, format: mono)
        let input = engine.inputNode
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 1024, format: input.outputFormat(forBus: 0)) { [weak self] buffer, _ in
            nonisolated(unsafe) let b = buffer
            Task { @MainActor [weak self] in self?.onInput?(b) }
        }
        engine.prepare()
        try engine.start()
        player.play()
        running = true
    }

    func stop() {
        guard running else { return }
        running = false
        engine.inputNode.removeTap(onBus: 0)
        player.stop()
        engine.stop()
        engine.detach(player)
    }

    /// Plays a buffer of any format, converted to the player's.
    func schedule(_ buffer: AVAudioPCMBuffer, done: (() -> Void)? = nil) {
        guard running, let out = convert(buffer, to: player.outputFormat(forBus: 0)) else { done?(); return }
        player.scheduleBuffer(out, completionCallbackType: .dataPlayedBack) { _ in
            Task { @MainActor in done?() }
        }
        if !player.isPlaying { player.play() }
    }

    /// Drops everything queued and carries on.
    func flush() {
        guard running else { return }
        player.stop()
        player.play()
    }

    func convert(_ buffer: AVAudioPCMBuffer, to format: AVAudioFormat) -> AVAudioPCMBuffer? {
        if buffer.format == format { return buffer }
        guard let c = AVAudioConverter(from: buffer.format, to: format) else { return nil }
        let ratio = format.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 64
        guard let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return nil }
        var fed = false
        var error: NSError?
        c.convert(to: out, error: &error) { _, status in
            if fed { status.pointee = .noDataNow; return nil }
            fed = true
            status.pointee = .haveData
            return buffer
        }
        return error == nil ? out : nil
    }
}

/// The keyless engine on the phone: Apple Speech in the one language it is configured with (never guessed), on the
/// device when that language can be, and AVSpeechSynthesizer, through `PhoneAudio`. One utterance at a time
/// (`startListening`, ending after the end-of-turn pause), or on and on until stopped (`startDictating`, for live
/// chat, whose own timer decides when the user is done). The microphone runs the whole conversation and the last
/// moment of it is kept, so the first words said just before the recogniser starts aren't lost.
@MainActor
final class PhoneKeylessDevice: NSObject, KeylessDevice {
    weak var events: DeviceEvents?
    let audio: PhoneAudio
    var voiceIdentifier: () -> String?

    private let synth = AVSpeechSynthesizer()
    private var recognizer: SFSpeechRecognizer?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var latest = ""
    private var silence: Task<Void, Never>?
    private var listening = false
    private var continuous = false
    private var watching = false
    private var vad = EnergyVad.overSpeech()
    private var rate: Double = 1
    private var locale = Locale.current
    private var voiceHint: String?
    private var speaking: [String] = []
    private var generation = 0

    /// The end-of-turn pause for one utterance at a time, in milliseconds.
    var turnPauseMs: () -> Int = { LiveChatMachine.pauseMs }
    /// The last moment of microphone audio, for the start of the next utterance.
    private var preroll: [AVAudioPCMBuffer] = []
    private var prerollFrames: AVAudioFrameCount = 0
    private var fed = false
    private var lastLevel: TimeInterval = 0

    init(audio: PhoneAudio, voiceIdentifier: @escaping () -> String?) {
        self.audio = audio
        self.voiceIdentifier = voiceIdentifier
        super.init()
    }

    func configure(rate: Double, locale: Locale, voiceHint: String?) {
        self.rate = rate
        self.locale = locale
        self.voiceHint = voiceHint
        recognizer = SFSpeechRecognizer(locale: locale) ?? SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
    }

    func begin() throws {
        try AudioSessionManager.shared.activate(for: .voice)
        AudioSessionManager.shared.onInterruption = { [weak self] began in
            if began { self?.events?.focusLost() } else { self?.events?.focusGained() }
        }
        audio.onInput = { [weak self] b in self?.input(b) }
        try audio.start()
    }

    func finish() {
        stopListening()
        stopSpeaking()
        watching = false
        audio.onInput = nil
        audio.stop()
        AudioSessionManager.shared.onInterruption = nil
        AudioSessionManager.shared.deactivate(for: .voice)
    }

    // MARK: Listening

    func startListening() {
        continuous = false
        recognize()
    }

    func startDictating() {
        continuous = true
        recognize()
    }

    func stopListening() {
        listening = false
        continuous = false
        stopRecognition()
    }

    private func recognize() {
        guard let recognizer, recognizer.isAvailable else {
            events?.deviceProblem("Speech recognition isn't available right now.")
            return
        }
        stopRecognition()
        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        req.taskHint = .dictation
        req.addsPunctuation = true
        if recognizer.supportsOnDeviceRecognition { req.requiresOnDeviceRecognition = true }
        if speaking.isEmpty { preroll.forEach(req.append) }
        preroll = []
        prerollFrames = 0
        request = req
        latest = ""
        listening = true
        fed = false
        let gen = generation
        task = recognizer.recognitionTask(with: req) { [weak self] result, error in
            let text = result?.bestTranscription.formattedString
            let isFinal = result?.isFinal == true
            let failed = error != nil
            Task { @MainActor [weak self] in
                guard let self, self.listening, gen == self.generation else { return }
                if let text, !text.isEmpty {
                    self.latest = text
                    self.events?.partial(text)
                    self.armSilence()
                }
                if isFinal || (failed && !self.latest.isEmpty) {
                    self.finishUtterance()
                } else if failed {
                    if self.continuous { self.events?.heardNothing() }
                    if self.listening { self.recognize() }
                }
            }
        }
    }

    private func stopRecognition() {
        if fed { events?.listeningReady(false) }
        fed = false
        generation += 1
        silence?.cancel()
        request?.endAudio()
        task?.cancel()
        task = nil
        request = nil
    }

    /// One utterance at a time ends after the end-of-turn pause; in dictation the conversation's own timer decides,
    /// and the recogniser keeps going.
    private func armSilence() {
        silence?.cancel()
        guard !continuous else { return }
        let wait = UInt64(max(800, turnPauseMs())) * 1_000_000
        silence = Task { [weak self] in
            try? await Task.sleep(nanoseconds: wait)
            guard !Task.isCancelled else { return }
            self?.finishUtterance()
        }
    }

    /// The utterance is over: say what was heard, and in dictation listen for the next one.
    private func finishUtterance() {
        guard listening else { return }
        let text = latest
        let dictating = continuous
        stopRecognition()
        listening = false
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { events?.heardNothing() } else { events?.heard(text) }
        if dictating && continuous && !listening { recognize() }
    }

    private func input(_ buffer: AVAudioPCMBuffer) {
        if listening, let request {
            request.append(buffer)
            if !fed {
                fed = true
                events?.listeningReady(true)
            }
        } else if speaking.isEmpty {
            keep(buffer)
        }
        guard let data = buffer.floatChannelData else { return }
        let db = EnergyVad.levelDb(UnsafeBufferPointer(start: data[0], count: Int(buffer.frameLength)))
        let now = ProcessInfo.processInfo.systemUptime
        if now - lastLevel > 0.06 {
            lastLevel = now
            events?.inputLevel(min(1, max(0, (db + 55) / 45)))
        }
        if watching {
            let ms = Double(buffer.frameLength) / max(1, buffer.format.sampleRate) * 1000
            if vad.feed(db: db, ms: ms) {
                watching = false
                events?.userStartedTalking()
            }
        }
    }

    /// Keeps about the last second of audio while nothing listens.
    private func keep(_ buffer: AVAudioPCMBuffer) {
        guard let copy = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: buffer.frameLength) else { return }
        copy.frameLength = buffer.frameLength
        if let src = buffer.floatChannelData, let dst = copy.floatChannelData {
            for ch in 0..<Int(buffer.format.channelCount) { memcpy(dst[ch], src[ch], Int(buffer.frameLength) * MemoryLayout<Float>.size) }
        } else {
            return
        }
        preroll.append(copy)
        prerollFrames += copy.frameLength
        let limit = AVAudioFrameCount(buffer.format.sampleRate)
        while prerollFrames > limit, let first = preroll.first {
            prerollFrames -= first.frameLength
            preroll.removeFirst()
        }
    }

    // MARK: Speaking

    func speak(_ text: String, id: String) {
        preroll = []
        prerollFrames = 0
        let u = AVSpeechUtterance(string: text)
        u.voice = pickVoice()
        u.rate = Float(Double(AVSpeechUtteranceDefaultSpeechRate) * rate)
        speaking.append(id)
        var buffers: [AVAudioPCMBuffer] = []
        synth.write(u) { [weak self] buffer in
            guard let pcm = buffer as? AVAudioPCMBuffer else { return }
            nonisolated(unsafe) let b = pcm
            Task { @MainActor [weak self] in
                guard let self, self.speaking.contains(id) else { return }
                if b.frameLength == 0 {
                    self.playAll(buffers, id: id)
                } else {
                    buffers.append(b)
                }
            }
        }
    }

    private func playAll(_ buffers: [AVAudioPCMBuffer], id: String) {
        guard !buffers.isEmpty else { done(id); return }
        events?.spokenTo(id, end: 0)
        for (i, b) in buffers.enumerated() {
            audio.schedule(b, done: i == buffers.count - 1 ? { [weak self] in self?.done(id) } : nil)
        }
    }

    private func done(_ id: String) {
        guard let i = speaking.firstIndex(of: id) else { return }
        speaking.remove(at: i)
        events?.utteranceDone(id)
    }

    func stopSpeaking() {
        speaking.removeAll()
        synth.stopSpeaking(at: .immediate)
        audio.flush()
    }

    func startBargeInWatch(strict: Bool) {
        vad = EnergyVad.overSpeech(strict: strict)
        watching = true
    }

    func stopBargeInWatch() { watching = false }

    private func pickVoice() -> AVSpeechSynthesisVoice? {
        if let id = voiceIdentifier(), let v = AVSpeechSynthesisVoice(identifier: id), v.language.prefix(2) == languagePrefix { return v }
        let lang = locale.identifier.replacingOccurrences(of: "_", with: "-")
        let voices = AVSpeechSynthesisVoice.speechVoices().filter { $0.language == lang || $0.language.hasPrefix(String(lang.prefix(2))) }
        if let hint = voiceHint, let v = voices.first(where: { $0.name.localizedCaseInsensitiveContains(hint) }) { return v }
        return voices.max { $0.quality.rawValue < $1.quality.rawValue } ?? AVSpeechSynthesisVoice(language: lang)
    }

    private var languagePrefix: Substring { locale.identifier.prefix(2) }
}

/// The API engine's audio: 16 kHz mono 16-bit PCM in 40 ms frames to the Mac, 24 kHz back to the speaker. While a
/// reply plays, `gate` keeps its echo and small noises from reaching the API.
@MainActor
final class PhoneApiAudio: ApiAudio {
    let audio: PhoneAudio
    private var send: ((Data) -> Void)?
    private var pending: [Int16] = []
    private let gate = PlaybackGate()
    private let outFormat = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true)!
    private let inFormat = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 24_000, channels: 1, interleaved: true)!
    private static let frameSamples = 16_000 / 25

    init(audio: PhoneAudio) { self.audio = audio }

    func startStreaming(_ onFrame: @escaping (Data) -> Void) throws {
        try AudioSessionManager.shared.activate(for: .voice)
        send = onFrame
        pending = []
        gate.reset()
        let previous = audio.onInput
        audio.onInput = { [weak self] b in
            previous?(b)
            self?.input(b)
        }
        try audio.start()
    }

    func stopStreaming() { send = nil }

    private func input(_ buffer: AVAudioPCMBuffer) {
        guard send != nil, let pcm = audio.convert(buffer, to: outFormat), let ch = pcm.int16ChannelData else { return }
        pending.append(contentsOf: UnsafeBufferPointer(start: ch[0], count: Int(pcm.frameLength)))
        while pending.count >= Self.frameSamples {
            let frame = Array(pending.prefix(Self.frameSamples))
            pending.removeFirst(Self.frameSamples)
            for out in gate.process(frame) {
                send?(out.withUnsafeBufferPointer { Data(buffer: $0) })
            }
        }
    }

    func play(_ pcm24k: Data) {
        let frames = AVAudioFrameCount(pcm24k.count / 2)
        guard frames > 0, let b = AVAudioPCMBuffer(pcmFormat: inFormat, frameCapacity: frames) else { return }
        b.frameLength = frames
        pcm24k.withUnsafeBytes { raw in
            if let src = raw.baseAddress { memcpy(b.int16ChannelData![0], src, Int(frames) * 2) }
        }
        gate.played(bytes: pcm24k.count)
        audio.schedule(b)
    }

    func clear() {
        gate.cleared()
        audio.flush()
    }
}

/// The Mac's side of voice, over the connection.
@MainActor
final class RpcVoiceRemote: VoiceRemote {
    unowned let app: AppModel
    init(app: AppModel) { self.app = app }

    func config() async throws -> VoiceConfig { VoiceConfig.parse(try await app.call("voice.config")) }

    func start(scope: String?, forceKeyless: Bool, session: String?, newSession: NewSessionSpec?) async throws -> (conversation: String, engine: VoiceEngine?) {
        let r = try await app.call("voice.start", jsonOf(("scope", scope), ("engine", forceKeyless ? "keyless" : nil), ("session", session),
                                                        ("newSession", newSession?.json)))
        guard let c = r.text("conversation") else { throw RemoteError(ErrorCode.failed, "The Mac didn't start a conversation.") }
        if newSession != nil && r.bool("newSession") != true {
            _ = try? await app.call("voice.end", jsonOf(("conversation", c)))
            throw RemoteError(ErrorCode.unavailable, "Update MindWheel on the Mac to talk live with its voice API in a new chat.")
        }
        return (c, VoiceEngine(rawValue: r.string("engine") ?? ""))
    }

    func say(_ conversation: String, _ text: String) async throws -> SayResult {
        let r = try await app.call("voice.say", jsonOf(("conversation", conversation), ("text", text)))
        return SayResult(turn: r.text("turn"), queued: r.bool("queued"))
    }

    func interrupt(_ conversation: String) async throws { _ = try await app.call("voice.interrupt", jsonOf(("conversation", conversation))) }
    func end(_ conversation: String) async throws { _ = try await app.call("voice.end", jsonOf(("conversation", conversation))) }
    func sendFrame(_ frame: BinaryFrame) -> Bool { app.connection.rpc.sendFrame(frame) }
}
