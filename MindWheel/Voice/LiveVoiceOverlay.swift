import MindWheelCore
import SwiftUI

/// What the live voice overlay shows, from either kind of live voice (the phone's own, or the Mac's voice API).
struct LiveOverlayState {
    enum Mode: Equatable { case starting, listening, thinking, speaking, paused }

    var mode: Mode
    /// Heard and kept for this turn.
    var heard: String
    /// The words still being recognised, the latest.
    var latest: String
    var level: Double
    var pauseStarted: Date?
    var pauseLength: Int
    var speaking: String?
    var notice: String?
    /// The phone decides when a turn ends (its own voice): Send now and Cancel work.
    var ownsTurns: Bool
    var working: Bool
    var engine: String
    /// What was said out loud, both ways, the newest last; the last lines may still be growing.
    var lines: [LiveLine] = []
    /// The user is talking right now.
    var hearing = false

    var words: String { [heard, latest].filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.joined(separator: " ") }

    static func turnId(_ text: String) -> String { "live:" + PendingMatch.normal(text) }

    /// One line under the state: what the user can do now.
    var hint: String {
        switch mode {
        case .starting: return "Getting the microphone ready…"
        case .listening:
            if hearing { return "I'm listening." }
            if pauseStarted != nil && !words.isEmpty { return "Sends when you pause." }
            return working ? "Still working. Say more any time." : "Go ahead, I'm listening."
        case .thinking: return "Say more any time."
        case .speaking: return "Talk any time to interrupt."
        case .paused: return "Another app has the audio."
        }
    }

    @MainActor static func of(_ chat: LiveChat, now: Date = Date()) -> LiveOverlayState {
        let mode: Mode = chat.phase == .paused ? .paused
            : chat.phase == .speaking && !chat.machine.checkingBargeIn ? .speaking
            : !chat.micReady ? .starting
            : chat.working && chat.draft.isEmpty && chat.partialText.isEmpty ? .thinking
            : .listening
        let saying = chat.phase == .speaking ? chat.speakingText : nil
        let talking = [chat.draft, chat.partialText].filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.joined(separator: " ")
        let lines = LiveTranscript.phone(chat.lines, saying: saying, since: chat.speakingSince, spokenTo: chat.spokenTo,
                                         rate: chat.speechRate, talking: talking, now: now)
        return LiveOverlayState(mode: mode, heard: chat.draft, latest: chat.partialText, level: chat.level, pauseStarted: chat.pauseStarted,
                                pauseLength: chat.pauseLength, speaking: chat.speakingText, notice: chat.notice, ownsTurns: true,
                                working: chat.working, engine: VoiceConfig.onPhone, lines: lines,
                                hearing: !chat.partialText.trimmingCharacters(in: .whitespaces).isEmpty)
    }

    @MainActor static func of(_ voice: VoiceConversation) -> LiveOverlayState {
        let kind = PhaseDisplay.kind(voice.phase)
        let speaking = voice.starting ? nil : voice.speaking
        let hearing = voice.userSpeaking || !voice.partialText.trimmingCharacters(in: .whitespaces).isEmpty
        let mode: Mode = voice.starting ? .starting
            : hearing ? .listening
            : voice.paused ? .paused
            : kind == .speaking || speaking != nil || voice.replyPlaying() ? .speaking
            : kind == .thinking ? .thinking
            : .listening
        return LiveOverlayState(mode: mode, heard: "", latest: voice.partialText, level: voice.level, pauseStarted: nil, pauseLength: 0,
                                speaking: speaking, notice: voice.notice, ownsTurns: false, working: kind == .thinking, engine: voice.engineLabel,
                                lines: LiveTranscript.of(voice.bubbles, partial: voice.partialText, heard: { voice.heard($0) }), hearing: hearing)
    }
}

/// The words move from the overlay into the chat in this namespace.
private struct LiveNamespaceKey: EnvironmentKey {
    static let defaultValue: Namespace.ID? = nil
}

extension EnvironmentValues {
    var liveNamespace: Namespace.ID? {
        get { self[LiveNamespaceKey.self] }
        set { self[LiveNamespaceKey.self] = newValue }
    }
}

extension View {
    /// The user's bubble of words said in live voice takes over from the overlay's words when the turn is sent.
    @ViewBuilder
    func liveTurnTarget(_ item: ChatItem, in ns: Namespace.ID?) -> some View {
        if let ns, item.spoken, item.pending {
            matchedGeometryEffect(id: LiveOverlayState.turnId(item.text), in: ns, isSource: false)
        } else {
            self
        }
    }
}

/// Live voice takes the whole screen: a pane of glass over the app, which blurs behind it, with what was said out loud
/// as a live transcript (the user's words as they talk, replies word by word as they are said), the glow that follows
/// the voice, and Stop speaking, Stop the work and End voice. Talking interrupts the reply at any time, and so does
/// tapping it. Placed where live voice runs; it presents itself over everything.
struct LiveVoiceOverlay: View {
    @Environment(AppModel.self) private var app
    let target: LiveChatTarget
    @State private var shown = false

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .onAppear { shown = true }
            .onDisappear { shown = false }
            .fullScreenCover(isPresented: $shown) {
                LiveStage(target: target)
                    .environment(app)
                    .presentationBackground(.ultraThinMaterial)
            }
    }
}

private struct LiveStage: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let target: LiveChatTarget

    var body: some View {
        // The transcript follows the speech: it is worked out again many times a second.
        TimelineView(.periodic(from: .now, by: 0.06)) { t in
            let live = app.live
            switch live.here(target) {
            case .phone:
                let chat = live.chat
                stage(LiveOverlayState.of(chat, now: t.date), send: { chat.sendHeard() }, cancel: { chat.clearHeard() },
                      stopSpeaking: { chat.stopSpeaking() }, stopWork: { chat.stopWork() }, resume: { chat.resume() },
                      dismissNotice: { chat.dismissNotice() })
            case .api:
                let voice = app.voice!
                stage(LiveOverlayState.of(voice), send: {}, cancel: {}, stopSpeaking: { voice.stopSpeaking() }, stopWork: nil,
                      resume: { voice.resume() }, dismissNotice: { voice.dismissNotice() })
            case nil:
                Color.clear.onAppear { dismiss() }
            }
        }
    }

    private func stage(_ s: LiveOverlayState, send: @escaping () -> Void, cancel: @escaping () -> Void, stopSpeaking: @escaping () -> Void,
                       stopWork: (() -> Void)?, resume: @escaping () -> Void, dismissNotice: @escaping () -> Void) -> some View {
        VStack(spacing: 0) {
            HStack {
                Text(s.engine).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button { app.live.end() } label: {
                    Image(icon: "xmark").font(.body.weight(.semibold)).padding(10)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("End voice")
            }
            if let n = s.notice { LiveNotice(text: n, dismiss: dismissNotice).padding(.bottom, 8) }
            transcript(s, stopSpeaking: stopSpeaking)
            VStack(spacing: 6) {
                VoiceOrb(level: s.level, mode: s.mode)
                    .frame(width: 64, height: 64)
                    .scaleEffect(1.7)
                    .frame(width: 120, height: 120)
                Text(title(s)).font(.headline).foregroundStyle(Brand.teal)
                    .animation(.easeInOut(duration: 0.2), value: s.mode)
                Text(s.hint).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                if s.ownsTurns, s.pauseStarted != nil, !s.words.isEmpty {
                    PauseRing(started: s.pauseStarted, length: s.pauseLength).frame(width: 22, height: 22).foregroundStyle(Brand.teal)
                }
                ButtonRow {
                    if s.ownsTurns && !s.words.isEmpty {
                        Button("Send now", action: send).buttonStyle(.borderedProminent)
                        Button("Cancel", action: cancel)
                    }
                    if s.mode == .speaking {
                        Button(action: stopSpeaking) { Label("Stop speaking", icon: "stop.circle") }
                    } else if s.mode == .paused {
                        Button("Resume", action: resume)
                    } else if s.working, let stopWork {
                        Button("Stop the work", action: stopWork)
                    }
                    Button(role: .destructive) { app.live.end() } label: { Label("End voice", icon: "xmark") }
                }
                .padding(.top, 8)
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 12)
            .padding(.bottom, 8)
        }
        .padding(.horizontal, 20)
        .background {
            LinearGradient(colors: [.clear, Brand.teal.opacity(0.12)], startPoint: .center, endPoint: .bottom)
                .ignoresSafeArea()
        }
    }

    /// What was said out loud, top down, the newest at full strength and kept in view; earlier lines fade back. The
    /// user's lines sit on the right, replies on the left.
    private func transcript(_ s: LiveOverlayState, stopSpeaking: @escaping () -> Void) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if s.lines.isEmpty {
                        Text(s.mode == .starting ? "Getting the microphone ready…" : "Go ahead, I'm listening.")
                            .font(.title2)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    ForEach(Array(s.lines.enumerated()), id: \.element.id) { i, line in
                        let current = i == s.lines.count - 1 || (line.live && !line.user)
                        Text(line.text)
                            .font(line.user ? .title3 : .title2)
                            .foregroundStyle(line.user ? Color.secondary : Color.primary)
                            .multilineTextAlignment(line.user ? .trailing : .leading)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: line.user ? .trailing : .leading)
                            .opacity(current ? 1 : 0.55)
                            .contentTransition(.opacity)
                            .transition(.opacity.combined(with: .offset(y: 14)))
                            .id(line.id)
                    }
                }
                .padding(.vertical, 8)
                .animation(.easeOut(duration: 0.25), value: s.lines)
            }
            .defaultScrollAnchor(.bottom)
            .onChange(of: s.lines.last?.text) { _, _ in
                if let last = s.lines.last?.id { withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo(last, anchor: .bottom) } }
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { if s.mode == .speaking { stopSpeaking() } }
        .accessibilityAction(named: "Stop speaking") { if s.mode == .speaking { stopSpeaking() } }
    }

    private func title(_ s: LiveOverlayState) -> String {
        switch s.mode {
        case .starting: return "Starting…"
        case .listening: return "Listening"
        case .thinking: return "Thinking…"
        case .speaking: return "Speaking"
        case .paused: return "Paused"
        }
    }
}

/// A soft brand-teal glow that grows with the voice, breathing while it waits, turning while it thinks.
struct VoiceOrb: View {
    let level: Double
    let mode: LiveOverlayState.Mode

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: mode == .paused)) { t in
            let time = t.date.timeIntervalSinceReferenceDate
            let breath = 0.5 + 0.5 * sin(time * 2)
            let voice = mode == .listening ? level : mode == .speaking ? 0.35 + 0.25 * breath : 0.15 * breath
            ZStack {
                Circle()
                    .fill(RadialGradient(colors: [Brand.teal.opacity(0.55), Brand.teal.opacity(0)], center: .center, startRadius: 4, endRadius: 34))
                    .scaleEffect(1 + 0.45 * voice)
                Circle()
                    .fill(LinearGradient(colors: [Brand.teal, Brand.accent], startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: 34, height: 34)
                    .scaleEffect(1 + 0.18 * voice)
                    .rotationEffect(.radians(mode == .thinking ? time * 2 : 0))
                if mode == .thinking {
                    Circle().trim(from: 0, to: 0.3).stroke(Brand.teal, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                        .frame(width: 50, height: 50)
                        .rotationEffect(.radians(time * 3))
                }
            }
            .animation(.easeOut(duration: 0.12), value: level)
        }
        .accessibilityHidden(true)
    }
}

/// Counts down the pause before the words go: full when it starts, empty when they are sent.
struct PauseRing: View {
    let started: Date?
    let length: Int

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: started == nil)) { t in
            let left: Double = started.map { s in max(0, 1 - t.date.timeIntervalSince(s) * 1000 / Double(max(1, length))) } ?? 0
            ZStack {
                Circle().stroke(Color.secondary.opacity(0.35), lineWidth: 2.5)
                Circle().trim(from: 0, to: left).stroke(style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
        }
        .accessibilityHidden(true)
    }
}
