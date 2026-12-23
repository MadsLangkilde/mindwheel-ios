import MindWheelCore
import SwiftUI

/// Ask MindWheel, or a new session: what it can do and some things to try. Nothing is made until the user writes or
/// says something; then `session.new` starts a session with it as the first message, in the mode's space and the
/// phone's project, and this screen becomes the session's own screen where it is, without sliding anything in (live
/// voice too). In Plan it is an assistant session, which can do anything MindWheel can; with `factory` (asked from a
/// factory's screen) a Build session about that factory, in its scope. `ask`: a question, listed apart from the work.
/// Incognito can be switched on before anything is written.
struct NewSessionView: View {
    @Environment(AppModel.self) private var app
    let space: String
    var ask = true
    var factory: String?
    var factoryName: String?
    @State private var incognito = false
    @State private var starting = false
    /// The first message, shown as sent while the session is being made.
    @State private var sending: String?
    @State private var draft = ""
    @State private var pastes: [PastedText] = []
    /// The session started here: the screen is its screen from then on.
    @State private var started: (id: String, title: String)?

    private static let planExamples = ["What needs me today?", "Start my next meeting on the Mac and transcribe it",
                                       "Make a factory for the bugs in this project", "What did we decide about login?"]
    private static let factoryExamples = ["Why is it stuck?", "What is it working on now?", "Add a work item for it"]
    private static let buildExamples = ["Find and fix the failing tests", "What changed in this project this week?", "Review my open pull request"]
    private static let buildQuestions = ["What changed in this project this week?", "How does signing in work in this code?",
                                         "Why might the tests be failing?"]

    private var plan: Bool { space != "build" }
    private var question: Bool { ask && factory == nil }
    private var spec: NewSessionSpec { NewSessionSpec(mode: plan ? "plan" : "build", ask: ask, factory: factory, incognito: incognito) }
    private var scope: String? { factory != nil ? nil : app.currentScope }

    var body: some View {
        if let started {
            SessionChatView(id: started.id, title: started.title)
        } else {
            starter
        }
    }

    private var title: String { factory != nil ? (factoryName ?? "Ask about the factory") : question ? "Ask MindWheel" : "New session" }

    @ViewBuilder private var starter: some View {
        let brain = app.connection.lastHello?.brain ?? "Claude"
        let locked = app.sendLock != nil
        let live = LiveChatTarget.newSession(params: spec.params(message: nil, scope: scope))
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text(description(brain)).font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Toggle(isOn: $incognito) {
                        VStack(alignment: .leading, spacing: 2) {
                            Label("Incognito", icon: "eye.slash")
                            Text("Never saved, nothing from it goes into the knowledge base, and it's gone when MindWheel closes on the Mac.")
                                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .disabled(starting)
                    SectionTitle(text: "Try")
                    FlowLayout {
                        ForEach(examples, id: \.self) { e in
                            Button { start(e) } label: { Text(e).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true) }
                                .buttonStyle(.bordered)
                                .disabled(starting || locked)
                        }
                    }
                    if let sending {
                        UserMessage(item: ChatItem(id: 0, role: "user", text: sending, pending: true))
                    }
                    LiveSaid(target: live)
                    if starting {
                        HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Starting the session…").font(.subheadline).foregroundStyle(.secondary) }
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if app.live.here(live) != nil { LiveVoiceOverlay(target: live) }
            }
            if app.live.here(live) == nil {
                Composer(placeholder: placeholder, enabled: !starting, live: live, liveStarted: { opened($0, "New session") },
                         slash: SlashSource(session: nil, scope: app.currentScope), draft: $draft, pastes: $pastes) { start($0, pastes: $1) }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(.bar)
            }
        }
        .animation(.easeInOut(duration: 0.28), value: app.live.here(live) != nil)
        .onAppear { takeHandoff(live) }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }

    private var examples: [String] {
        if factory != nil { return Self.factoryExamples }
        if plan { return Self.planExamples }
        return question ? Self.buildQuestions : Self.buildExamples
    }

    private var placeholder: String {
        if factory != nil { return "Ask about \(factoryName ?? "the factory")…" }
        if plan { return "Ask MindWheel…" }
        return question ? "Ask about the project…" : "What should it build or fix?"
    }

    private func description(_ brain: String) -> String {
        if factory != nil {
            return "Ask about \(factoryName ?? "this factory") or tell it what to change: its work items, how it runs, why something is stuck. "
                + "\(brain) works in the factory's project and asks before anything risky."
        }
        if plan {
            return "Ask for anything MindWheel can do: start a meeting, find a decision, change a factory, answer a question. "
                + "It asks before anything risky; answer it in the session."
        }
        if question {
            return "Ask about the project and its code. \(brain) looks in the code and answers; it is kept under Questions, apart from the work sessions."
        }
        return "Describe the work: a bug to fix, a feature to build, a question about the code. \(brain) works in the project's code and asks before anything leaves the Mac."
    }

    private func start(_ typed: String, pastes: [PastedText] = []) {
        let text = PastedText.message(withTokens: typed, pastes: pastes)
        guard !starting else { return }
        starting = true
        let shown = text
        sending = shown
        Task {
            defer { starting = false; sending = nil }
            do {
                let r = try await app.call("session.new", spec.params(message: text, scope: scope))
                guard let id = r.text("id") else { throw RemoteError(ErrorCode.failed, "The Mac didn't start a session.") }
                app.chats.model(id).adopt(shown, state: .sent, spoken: false)
                opened(id, String(PastedText.plain(text).split(separator: "\n", omittingEmptySubsequences: false).first ?? "").prefix(60).description)
            } catch {
                if !typed.isEmpty { draft = draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? typed : typed + "\n" + draft }
                self.pastes = pastes + self.pastes
                app.notSent(error)
            }
        }
    }

    /// What Home's Ask MindWheel card handed over: send it, or start talking.
    private func takeHandoff(_ live: LiveChatTarget) {
        guard let h = app.askHandoff else { return }
        app.askHandoff = nil
        switch h {
        case .text(let t): start(t)
        case .voice: app.live.start(live) { opened($0, "New session") }
        }
    }

    private func opened(_ id: String, _ title: String) {
        app.bumpRefresh()
        started = (id, title)
    }
}

/// What was said in live voice before its new session exists: the phone's own words on their way, or the voice
/// API's conversation so far.
struct LiveSaid: View {
    @Environment(AppModel.self) private var app
    let target: LiveChatTarget

    var body: some View {
        switch app.live.here(target) {
        case .phone:
            ForEach(app.live.chat.unconfirmed) { item in
                if item.role == "user" {
                    UserMessage(item: item)
                } else {
                    Text(item.text).font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        case .api:
            ForEach(app.voice.bubbles.filter { $0.final && ($0.role == "user" || $0.isAssistant) }) { b in
                SaidBubble(role: b.role == "user" ? "user" : "assistant", text: b.text)
            }
        case nil:
            EmptyView()
        }
    }
}
