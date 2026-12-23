import MindWheelCore
import SwiftUI

/// A session's conversation, kept in step with `session.get` and `session.changed`.
@MainActor
@Observable
final class ChatModel {
    private(set) var log = ChatLog()
    private(set) var loaded = false
    private(set) var error: String?
    /// The Mac no longer has this session (`SessionGone`): not a problem to retry, nothing more to fetch or send.
    private(set) var gone = false
    var id: String?
    /// The reply whose question the user dismissed here, hidden until the Mac says so too.
    var dismissedAt: Int?
    /// The overview question the user answered or dismissed here, hidden until the Mac drops it.
    var askSettled: SessionAsk?
    /// The user answered the session's ask to be archived here, hidden until the Mac drops it.
    var archiveAnswered = false
    /// A `session.trust` answer is on its way.
    var trustAnswering = false
    /// A `session.retry` is on its way.
    var retrying = false
    @ObservationIgnored private var fetching = false
    @ObservationIgnored private var again = false

    init(id: String? = nil) { self.id = id }

    func reset(_ id: String?) {
        self.id = id
        log = ChatLog()
        loaded = false
        error = nil
        gone = false
        dismissedAt = nil
        askSettled = nil
        archiveAnswered = false
        trustAnswering = false
        retrying = false
    }

    /// Where the user was in it when they left, when not at the end: the row on top, and how many messages there were.
    var position: (row: String, count: Int)?

    /// What the response cache kept of it (also from an earlier launch), shown at once before asking for what is new.
    func seed(_ app: AppModel) {
        guard let id, !loaded, log.since == 0,
              let kept = app.cache.peek("session.get", jsonOf(("id", id))) else { return }
        _ = log.apply(kept, askedSince: 0)
        loaded = !log.items.isEmpty
    }

    func fetch(_ app: AppModel) async {
        guard let id else { return }
        seed(app)
        if fetching { again = true; return }
        fetching = true
        defer { fetching = false }
        repeat {
            again = false
            do {
                let since = log.since
                let r = try await app.call("session.get", jsonOf(("id", id), ("since", since)))
                guard id == self.id else { return }
                if log.apply(r, askedSince: since) {
                    log.restart()
                    _ = log.apply(try await app.call("session.get", jsonOf(("id", id), ("since", 0))), askedSince: 0)
                }
                loaded = true
                error = nil
                gone = false
            } catch {
                if SessionGone.of(error) {
                    gone = true
                    self.error = nil
                    loaded = true
                } else {
                    self.error = error.userMessage
                }
            }
        } while again
    }

    /// Sends a message, shown at once as "Sending…". A usage limit takes it out again (the caller puts it back in the
    /// box); anything else leaves it as "Not sent", to send again or remove. Throws what went wrong.
    /// `display`: what the conversation shows instead of `text` (long pastes as "📋 Pasted text · N lines").
    func send(_ text: String, display: String? = nil, spoken: Bool = false, app: AppModel) async throws {
        guard let id else { return }
        let key = log.addPending(text, display: display, spoken: spoken)
        try await deliver(id, key: key, text: text, display: display, spoken: spoken, app: app)
    }

    func resend(key: Int, app: AppModel) async throws {
        guard let id, let m = log.retryPending(key: key) else { return }
        try await deliver(id, key: key, text: m.text, display: m.display, spoken: m.spoken, app: app)
    }

    private func deliver(_ id: String, key: Int, text: String, display: String?, spoken: Bool, app: AppModel) async throws {
        do {
            _ = try await app.call("session.send", jsonOf(("id", id), ("text", text), ("display", display), ("spoken", spoken ? true : nil)),
                                   timeout: 60)
            log.markSent(key: key)
            await fetch(app)
        } catch let e as RemoteError where e.mayHaveArrived {
            _ = await app.connection.awaitConnected(timeout: 20)
            await fetch(app)
            guard log.hasPending(key: key) else { return }
            log.failPending(key: key)
            throw e
        } catch {
            if SessionGone.of(error) { gone = true }
            if (error as? RemoteError)?.code == "limited" { log.dropPending(key: key) } else { log.failPending(key: key) }
            throw error
        }
    }

    func discard(key: Int) { log.dropPending(key: key) }

    /// A message live voice sent here, shown at once like a typed one and kept until the transcript has it.
    func adopt(_ text: String, state: LiveDelivery, spoken: Bool = true) {
        let key = log.pendingKey(text) ?? log.addPending(text, spoken: spoken)
        switch state {
        case .sending: break
        case .sent: log.markSent(key: key)
        case .failed: log.failPending(key: key)
        }
    }

    /// A line from the phone itself in the transcript (live chat's "Got it."), kept until the session is opened afresh.
    func note(_ text: String) { log.note(text) }

    /// `session.changed` for this session: fetch when the Mac has more than the phone.
    func changed(_ data: JSONObject, _ app: AppModel) async {
        guard data.text("id") == id else { return }
        if log.isBehind(count: data.int("count")) || data.bool("busy") != log.busy || data.string("state") != log.state { await fetch(app) }
    }
}

/// What the user was writing in each session, kept on the phone at once: leaving, losing the Mac or closing the app
/// never loses it.
enum Drafts {
    private static func key(_ id: String) -> String { "mindwheel.draft.\(id)" }
    static func text(_ id: String) -> String { UserDefaults.standard.string(forKey: key(id)) ?? "" }
    static func keep(_ id: String, _ text: String) {
        if text.isEmpty { UserDefaults.standard.removeObject(forKey: key(id)) } else { UserDefaults.standard.set(text, forKey: key(id)) }
    }
}

/// The session transcripts open on the phone: one `ChatModel` per session, shared by the chat screen and live chat,
/// so what one adds the other shows.
@MainActor
final class SessionChats {
    static let shared = SessionChats()
    private var models: [String: ChatModel] = [:]

    func model(_ id: String) -> ChatModel {
        if let m = models[id] { return m }
        let m = ChatModel(id: id)
        models[id] = m
        return m
    }

    func existing(_ id: String) -> ChatModel? { models[id] }

    func forget(_ id: String) { models[id] = nil }
}

/// The messages of a session and a box to answer in. Claude's steps fold into a line between messages; the reply
/// the session waits on gets its options as buttons and a cross that dismisses the question. Above the messages, where
/// the session is in its work. After them, as the conversation's last row: a refused tool, a question put to the
/// overview, the board question, how many messages wait; a card that comes up while the user is at the end scrolls into
/// view. Below, pinned: the box, or live voice over the conversation, which blurs behind it.
struct ChatPane<Header: View>: View {
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let chat: ChatModel
    var placeholder = "Message"
    var empty = "No messages yet."
    let header: (SessionInfo?) -> Header
    @State private var draft = ""
    @State private var pastes: [PastedText] = []
    @State private var openSteps: Set<String> = []
    /// Scrolled to (near) the end: new messages keep it there. Scrolled up, nothing moves it.
    @State private var atEnd = true
    /// The user is scrolling the conversation: nothing scrolls it for them meanwhile.
    @State private var userScrolling = false
    /// The row at the top of what shows, to come back to it.
    @State private var topRow: String?
    @Namespace private var liveNS

    init(chat: ChatModel, placeholder: String = "Message", empty: String = "No messages yet.", @ViewBuilder header: @escaping (SessionInfo?) -> Header) {
        self.chat = chat
        self.placeholder = placeholder
        self.empty = empty
        self.header = header
    }

    /// Opening a conversation shows its newest message, again once the rows above have their real heights.
    private func openAtEnd(_ proxy: ScrollViewProxy) {
        atEnd = true
        proxy.scrollTo("end", anchor: .bottom)
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(150))
            if !userScrolling { proxy.scrollTo("end", anchor: .bottom) }
            try? await Task.sleep(for: .milliseconds(400))
            if !userScrolling { proxy.scrollTo("end", anchor: .bottom) }
        }
    }

    /// Keeps the end in view while the user is there and not scrolling.
    private func follow(_ proxy: ScrollViewProxy) {
        guard atEnd && !userScrolling else { return }
        withAnimation { proxy.scrollTo("end", anchor: .bottom) }
    }

    var body: some View {
        let log = chat.log
        let items = log.items
        let rows = ChatRows.group(items)
        let days = ChatRows.days(rows)
        let session = log.session
        let busy = log.busy
        let locked = app.sendLock != nil
        let focus = QuestionFocus.of(items, session: session, busy: busy, features: app.features)
        let waiting = focus.waiting.flatMap { $0 == chat.dismissedAt ? nil : $0 }
        let active = focus.active.flatMap { $0 == chat.dismissedAt ? nil : $0 }
        let ask = session?.asks.flatMap { $0 == chat.askSettled || busy ? nil : $0 }
        let lastIsSteps: Bool = { if case .steps = rows.last { return true }; return false }()
        let retry = SessionRetry.of(items, session: session, busy: busy)
        let signInAt = ClaudeSignIn.errorIndex(items, session: session, busy: busy, shows: app.claudeSignIn?.shows == true)
        let liveTarget = session?.background == nil ? chat.id.map { LiveChatTarget.session($0) } : nil
        let liveHere = liveTarget.flatMap { app.live.here($0) } != nil
        let liveKey = app.live.chat.sentTurns + (app.voice?.bubbles.count ?? 0)
        let tracker = session?.trackerAsk
        let answerable = waiting != nil || active != nil || log.refused || session?.asksArchive == true || session?.trustAsk != nil
            || ask != nil || tracker != nil || session?.background != nil || session?.prOutcome?.asks == true || session?.foreignFolder != nil
        let lastReply = items.last { $0.role == "assistant" && $0.from == nil && !$0.local }?.text
        let fallback: (text: String, options: [String])? = {
            guard !locked, case let .question(t, o) = NeedsYouAnswer.of(session, answerable: answerable, lastReply: lastReply) else { return nil }
            return (t, o)
        }()
        let cards = [log.refused && !busy ? "refused" : "", session?.asksArchive == true && !chat.archiveAnswered && !busy ? "archive" : "",
                     session?.trustAsk != nil ? "trust" : "", ask != nil ? "ask" : "", tracker.map { "tracker\($0.workItem)\($0.event)" } ?? "",
                     fallback?.text ?? "", log.queued > 0 ? "queued" : "", session?.background != nil ? "background" : "",
                     chat.error != nil && chat.loaded ? "error" : ""].joined(separator: "|")
        VStack(spacing: 0) {
            if session?.incognito == true { IncognitoLine() }
            if let p = session?.progress, session?.role != "overseer" { SessionProgressLine(progress: p, busy: busy) }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        header(session)
                        if let e = chat.error, !chat.loaded {
                            ErrorRetry(message: e) { Task { await chat.fetch(app) } }
                        } else if !chat.loaded {
                            ProgressView().frame(maxWidth: .infinity, alignment: .leading)
                        } else if items.isEmpty {
                            ListEmptyState(text: empty, systemImage: "bubble.left")
                        }
                        ForEach(rows) { row in
                            if let day = days[row.id] { DaySeparator(text: day) }
                            rowView(row, last: row == rows.last, busy: busy, active: locked ? nil : active, waiting: locked ? nil : waiting,
                                    retry: retry, signInAt: signInAt)
                        }
                        if !log.suggestions.isEmpty {
                            SuggestionCards(suggestions: log.suggestions, title: "Suggested by this session") { await chat.fetch(app) }
                        }
                        if let folder = session?.foreignFolder, let id = chat.id {
                            ForeignFolderCard(session: id, folder: folder) { await chat.fetch(app) }
                        }
                        if busy && !lastIsSteps {
                            HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Working…").font(.subheadline).foregroundStyle(.secondary) }
                        }
                        answerCards(session: session, busy: busy, locked: locked, ask: ask, active: active, tracker: tracker, fallback: fallback)
                        Color.clear.frame(height: 1).id("end")
                    }
                    .scrollTargetLayout()
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .animation(.motion(reduceMotion), value: waiting)
                    .animation(.motion(reduceMotion), value: cards)
                }
                .onScrollTargetVisibilityChange(idType: String.self) { ids in topRow = ids.first { $0 != "end" } }
                .fadingEdges()
                .blur(radius: liveHere ? 14 : 0)
                .allowsHitTesting(!liveHere)
                .overlay {
                    if liveHere { LiveVeil().transition(.opacity) }
                }
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    if liveHere, let liveTarget { LiveVoiceOverlay(target: liveTarget) }
                }
                .defaultScrollAnchor(.bottom, for: .initialOffset)
                .defaultScrollAnchor(atEnd && !userScrolling ? .bottom : nil, for: .sizeChanges)
                .defaultScrollAnchor(.top, for: .alignment)
                .scrollDismissesKeyboard(.interactively)
                .onScrollGeometryChange(for: Double.self) { g in
                    g.contentSize.height + g.contentInsets.bottom - g.contentOffset.y - g.containerSize.height
                } action: { _, gap in
                    let now = ScrollEnd.atEnd(gap: gap, was: atEnd)
                    if now != atEnd { atEnd = now }
                }
                .onScrollPhaseChange { _, phase in
                    let now = phase == .tracking || phase == .interacting || phase == .decelerating
                    if now != userScrolling { userScrolling = now }
                }
                .onChange(of: userScrolling) { _, now in if !now { follow(proxy) } }
                .onChange(of: items.count) { old, new in
                    if old == 0 || items.last?.pending == true {
                        openAtEnd(proxy)
                    } else if new - old > 2 {
                        if atEnd && !userScrolling { openAtEnd(proxy) }
                    } else {
                        follow(proxy)
                    }
                }
                .onChange(of: busy) { _, _ in follow(proxy) }
                .onChange(of: cards) { _, now in
                    guard now.contains(where: { $0 != "|" }) else { return }
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(120))
                        follow(proxy)
                    }
                }
                .onChange(of: chat.loaded) { _, _ in openAtEnd(proxy) }
                .onChange(of: chat.id) { _, _ in openAtEnd(proxy) }
                .onChange(of: liveHere) { _, _ in openAtEnd(proxy) }
                .onAppear {
                    chat.seed(app)
                    if let p = chat.position, p.count == chat.log.items.count {
                        atEnd = false
                        proxy.scrollTo(p.row, anchor: .top)
                    } else {
                        openAtEnd(proxy)
                    }
                    if !chat.log.items.isEmpty { PerfLog.content("chat", from: "memory") }
                }
                .onDisappear { chat.position = atEnd ? nil : topRow.map { ($0, items.count) } }
                .onChange(of: items.isEmpty) { _, empty in if !empty { PerfLog.content("chat", from: "network") } }
            }
            if !liveHere {
                Composer(placeholder: placeholder, enabled: chat.id != nil, live: liveTarget,
                         slash: SlashSource(session: chat.id, scope: nil), draft: $draft, pastes: $pastes) { send(typed: $0, pastes: $1) }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
            }
        }
        .environment(\.liveNamespace, liveNS)
        .animation(.spring(response: 0.5, dampingFraction: 0.86), value: liveKey)
        .animation(.easeInOut(duration: 0.28), value: liveHere)
        .onAppear { if draft.isEmpty, let id = chat.id { draft = Drafts.text(id) } }
        .onChange(of: draft) { _, d in if let id = chat.id { Drafts.keep(id, d) } }
        .task(id: chat.id) {
            await chat.fetch(app)
            for await (name, data) in app.events.stream() where name == "session.changed" { await chat.changed(data, app) }
        }
        .task(id: app.refresh) { if chat.loaded { await chat.fetch(app) } }
    }

    /// What the session waits on from the user, as the conversation's last row: refusals, archiving, trust, a
    /// question, the board, how many messages wait, a background session, and a load that failed.
    @ViewBuilder
    private func answerCards(session: SessionInfo?, busy: Bool, locked: Bool, ask: SessionAsk?, active: Int?, tracker: TrackerAsk?,
                             fallback: (text: String, options: [String])?) -> some View {
        let log = chat.log
        if let e = chat.error, chat.loaded {
            ErrorRetry(message: e) { Task { await chat.fetch(app) } }
        }
        if log.refused && !busy && session?.background == nil, let id = chat.id {
            PermissionCard(session: id, denials: log.denials) { await chat.fetch(app) }
                .transition(.card)
        }
        if session?.asksArchive == true && !chat.archiveAnswered && !busy {
            ArchiveAskCard(enabled: !locked, answer: answerArchive)
                .transition(.card)
        }
        if let trust = session?.trustAsk {
            TrustAskCard(ask: trust, enabled: !chat.trustAnswering, answer: answerTrust)
                .transition(.card)
        }
        if let ask {
            SessionAskCard(ask: ask, enabled: !locked, answer: { send($0, settling: ask) },
                           dismiss: { dismissQuestion(at: active, ask: ask) })
                .transition(.card)
        }
        if let tracker, let id = chat.id {
            TrackerAskCard(session: id, ask: tracker) { await chat.fetch(app) }
                .transition(.card)
        }
        if let fallback {
            QuestionAnswerCard(text: fallback.text, options: fallback.options) { send($0) }
                .transition(.card)
        }
        if log.queued > 0 { QueuedLine(count: log.queued) }
        if let s = session, s.background != nil, let id = chat.id {
            BackgroundSessionCard(session: id, state: s.state.isEmpty ? log.state : s.state,
                                  prompt: s.background?.prompt) { await chat.fetch(app) }
        }
    }

    @ViewBuilder
    private func rowView(_ row: ChatRow, last: Bool, busy: Bool, active: Int?, waiting: Int?, retry: SessionRetry?,
                         signInAt: Int?) -> some View {
        switch row {
        case .steps(_, let steps):
            StepsRow(items: steps, running: busy && last, open: Binding(get: { openSteps.contains(row.id) },
                                                                         set: { if $0 { openSteps.insert(row.id) } else { openSteps.remove(row.id) } }))
        case .message(let index, let item):
            if item.local {
                Label(item.text, icon: "iphone").font(.caption).foregroundStyle(Brand.accent).fixedSize(horizontal: false, vertical: true)
            } else if item.fromOutside {
                UserMessage(item: item)
            } else if item.from != nil {
                SenderMessage(item: item)
            } else if item.role == "assistant" && (item.dismissed || index == chat.dismissedAt) {
                DismissedQuestion(text: item.text)
            } else if item.role == "assistant" {
                let answerable = index == active
                let above = ReplyPreviews.of(role: item.role, text: item.text, previewsId: item.previews?.id,
                                             titles: item.previews?.titles ?? [])?.showsAbove == true
                VStack(alignment: .leading, spacing: 6) {
                    if above { replyLinks(index, item, answerable: answerable) }
                    AssistantMessage(session: chat.id ?? "", index: index, item: item,
                                     answer: answerable ? { send($0) } : nil,
                                     dismiss: index == waiting ? { dismissQuestion(at: index, ask: nil) } : nil)
                    if !above { replyLinks(index, item, answerable: answerable) }
                    if index == waiting || answerable, ReplyParts.trailing(item.text) == nil,
                       YesNo.isYesNo(NeedsYouText.question(item.text)) {
                        ChoiceButtons(choices: ReplyChoices(options: ["Yes", "No"].map { ChoiceOption(label: $0) })) { send($0) }
                            .transition(.card)
                    }
                }
            } else if item.role == "user" {
                UserMessage(item: item, resend: resend, discard: { chat.discard(key: $0) })
            } else if item.role == "limit" {
                LimitLine(text: item.text)
            } else if item.role == "error" {
                VStack(alignment: .leading, spacing: 6) {
                    Label(item.text, icon: "exclamationmark.triangle").font(.subheadline).foregroundStyle(Brand.error)
                        .fixedSize(horizontal: false, vertical: true)
                    if signInAt == index {
                        ClaudeSignInCard()
                    } else if let retry, retry.index == index {
                        RetryUnderError(retrying: chat.retrying, retry: retrySession)
                    }
                }
            } else {
                Text(item.text).font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private func replyLinks(_ index: Int, _ item: ChatItem, answerable: Bool) -> some View {
        if let id = chat.id {
            ReplyLinksCard(session: id, reply: index, text: item.text, previewsId: item.previews?.id,
                           previewTitles: item.previews?.titles ?? [],
                           options: ReplyParts.trailing(item.text)?.options.map(\.label) ?? [],
                           canChoose: answerable, choose: { send($0) })
        }
    }

    private func send(typed: String, pastes: [PastedText]) {
        if pastes.isEmpty { return send(typed) }
        send(PastedText.message(withTokens: typed, pastes: pastes), back: (typed, pastes))
    }

    /// `back`: what goes back in the box when a usage limit stops it, when that isn't `text` itself.
    private func send(_ text: String, display: String? = nil, back: (typed: String, pastes: [PastedText])? = nil, settling ask: SessionAsk? = nil) {
        let asked = ask ?? chat.log.session?.asks
        if let asked { chat.askSettled = asked }
        Task {
            do {
                try await chat.send(text, display: display, app: app)
            } catch {
                if asked != nil { chat.askSettled = nil }
                if (error as? RemoteError)?.code == "limited" {
                    giveBack(back?.typed ?? text)
                    pastes = (back?.pastes ?? []) + pastes
                }
                notSent(error)
            }
        }
    }

    private func resend(_ key: Int) {
        Task {
            do { try await chat.resend(key: key, app: app) } catch { notSent(error) }
        }
    }

    /// Not sent, unless the session is gone: then its screen says so and nothing else does.
    private func notSent(_ error: Error) {
        if !SessionArchive.shared.goneIf(chat.id, error) { app.notSent(error) }
    }

    private func giveBack(_ text: String) {
        guard !text.isEmpty else { return }
        draft = draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? text : text + "\n" + draft
    }

    private func answerArchive(_ archive: Bool) {
        guard let id = chat.id else { return }
        chat.archiveAnswered = true
        Task {
            do {
                _ = try await app.call("session.archiveAnswer", jsonOf(("id", id), ("archive", archive)))
                await chat.fetch(app)
            } catch {
                chat.archiveAnswered = false
                notSent(error)
            }
        }
    }

    private func answerTrust(_ trust: Bool) {
        guard let id = chat.id else { return }
        chat.trustAnswering = true
        Task {
            defer { chat.trustAnswering = false }
            do {
                _ = try await app.call("session.trust", jsonOf(("id", id), ("trust", trust)))
                await chat.fetch(app)
            } catch let e as RemoteError where e.isUnknownMethod {
                app.problem("Update MindWheel on the Mac to answer this here.")
            } catch {
                if !SessionArchive.shared.goneIf(id, error) { app.problem(error) }
            }
        }
    }

    private func retrySession() {
        guard let id = chat.id, !chat.retrying else { return }
        chat.retrying = true
        Task {
            defer { chat.retrying = false }
            do {
                let o = try await app.runAction("session.retry", jsonOf(("id", id)))
                if SessionGone.of(o) {
                    SessionArchive.shared.markGone(id)
                } else if o.status == .failed {
                    app.problem(o.speech.isEmpty ? "Update MindWheel on the Mac to try again from here." : o.speech)
                }
                await chat.fetch(app)
            } catch {
                if !SessionArchive.shared.goneIf(id, error) { app.problem(error) }
            }
        }
    }

    /// A Mac from before dismissing is told in words instead, which settles the question all the same.
    private func dismissQuestion(at index: Int?, ask: SessionAsk?) {
        guard let id = chat.id else { return }
        chat.dismissedAt = index
        if let ask { chat.askSettled = ask }
        Task {
            do {
                if app.hasFeature(MacFeature.dismissQuestion) {
                    try await app.dismissQuestion(session: id)
                    await chat.fetch(app)
                } else {
                    try await chat.send(dismissWords, app: app)
                }
            } catch {
                chat.dismissedAt = nil
                chat.askSettled = nil
                notSent(error)
            }
        }
    }
}

extension ChatPane where Header == EmptyView {
    init(chat: ChatModel, placeholder: String = "Message", empty: String = "No messages yet.") {
        self.init(chat: chat, placeholder: placeholder, empty: empty) { _ in EmptyView() }
    }
}

/// Under a session's last error: Try Again, which shows it is on its way at once.
/// Over the conversation while live voice runs: a veil that deepens towards the voice panel, so the panel stands out
/// and what is behind reads as paused. It takes the taps meant for the blurred conversation.
struct LiveVeil: View {
    var body: some View {
        LinearGradient(colors: [Brand.background.opacity(0.25), Brand.background.opacity(0.75)], startPoint: .top, endPoint: .bottom)
            .contentShape(Rectangle())
            .onTapGesture {}
            .accessibilityHidden(true)
    }
}

struct RetryUnderError: View {
    let retrying: Bool
    let retry: () -> Void

    var body: some View {
        Button(action: retry) {
            HStack(spacing: 6) {
                if retrying { ProgressView().controlSize(.mini) } else { Image(icon: "arrow.clockwise") }
                Text("Try Again")
            }
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .disabled(retrying)
    }
}

/// One message on its own, as the chat shows it (voice's transcript uses it too).
struct MessageRow: View {
    let item: ChatItem

    var body: some View {
        if item.fromOutside {
            UserMessage(item: item)
        } else if item.from != nil {
            SenderMessage(item: item)
        } else {
            switch item.role {
            case "user":
                UserMessage(item: item)
            case "assistant":
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(ReplyParts.parse(item.text).enumerated()), id: \.offset) { _, part in
                        switch part {
                        case .text(let t):
                            MarkdownWithDiagrams(markdown: t, title: "Diagram").textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                        case .choices(let c): ChoiceList(choices: c)
                        case .capture(let urls): CaptureLinks(urls: urls)
                        case .meters(let meters): MetersCard(meters: meters)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            case "error":
                Label(item.text, icon: "exclamationmark.triangle").foregroundStyle(Brand.error).font(.subheadline)
            default:
                Text(item.text).font(.footnote).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

/// Where the message box's slash list comes from: a session's skills, or (no session yet) a scope's.
struct SlashSource: Equatable {
    var session: String?
    var scope: String?
}

/// A message box with dictation and send. Typing `/` lists the skills above it, in the layout; picking one puts its
/// command in the box. A long paste doesn't fill the box: it waits above it as a chip and goes after what was typed.
/// While a usage limit is reached nothing can be sent: what is typed stays, and a line above the box says until when.
/// While the box is empty its button starts live chat, when there is somewhere to talk to.
struct Composer: View {
    @Environment(AppModel.self) private var app
    var placeholder = "Message"
    var enabled = true
    var live: LiveChatTarget?
    var liveStarted: (String) -> Void = { _ in }
    var slash: SlashSource?
    @Binding var draft: String
    @Binding var pastes: [PastedText]
    /// What was typed (trimmed), with a `[Pasted text #1 · 23 lines]` token where each paste went, and the pastes.
    let send: (String, [PastedText]) -> Void
    @State private var dictation = Dictation()
    @State private var skills: [SkillInfo]?
    @State private var skillsTick = 0

    var body: some View {
        let lock = app.sendLock
        let query = slash == nil ? nil : SlashSkills.query(draft)
        let matches = query.map { SlashSkills.matches(skills ?? [], $0) } ?? []
        let empty = draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && pastes.isEmpty
        VStack(alignment: .leading, spacing: 6) {
            if !matches.isEmpty { slashList(matches) }
            if let lock { LimitLine(text: lock) }
            if dictation.listening {
                Text(dictation.partial.isEmpty ? "Listening…" : dictation.partial).font(.footnote).foregroundStyle(Brand.accent)
            }
            HStack(alignment: .bottom, spacing: 8) {
                TextField(placeholder, text: $draft, axis: .vertical)
                    .lineLimit(1...6)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .overlay { RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(Brand.hairline) }
                    .onChange(of: draft) { old, new in
                        if let made = PastedText.tokenize(old: old, new: new, after: pastes) {
                            pastes.append(made.paste)
                            draft = made.text
                        } else if let whole = PastedText.wholeTokens(old: old, new: new, pastes: pastes) {
                            draft = whole
                        } else {
                            let kept = PastedText.kept(pastes, in: new)
                            if kept.count != pastes.count { pastes = kept }
                        }
                    }
                Button { dictate() } label: {
                    Image(icon: dictation.listening ? "stop.circle.fill" : "mic")
                        .foregroundStyle(dictation.listening ? Brand.error : .secondary)
                }
                .accessibilityLabel(dictation.listening ? "Stop dictation" : "Dictate")
                if empty, let live, !dictation.listening {
                    LiveChatButton(target: live, enabled: enabled && lock == nil, started: liveStarted)
                } else {
                    Button {
                        let t = draft.trimmingCharacters(in: .whitespacesAndNewlines)
                        let p = pastes
                        guard !t.isEmpty || !p.isEmpty else { return }
                        draft = ""
                        pastes = []
                        send(t, p)
                    } label: { Image(icon: "arrow.up.circle.fill").font(.title2) }
                    .disabled(!enabled || lock != nil || empty)
                    .accessibilityLabel("Send")
                }
            }
        }
        // Read once when the box shows, so the first `/` lists them at once. A skill can appear in a repository at
        // any time: each new slash shows the list there is and asks again.
        .task(id: "\(query != nil)#\(skillsTick)") {
            guard let slash, query != nil || skills == nil else { return }
            let scope = slash.scope ?? (slash.session == nil ? app.currentScope : nil)
            if let r = try? await app.call("skills.list", jsonOf(("session", slash.session), ("scope", scope))) {
                skills = SkillInfo.list(r)
            }
        }
        .task { for await (name, _) in app.events.stream() where name == "skills.changed" { skills = nil; skillsTick += 1 } }
        .onDisappear { dictation.stop() }
    }

    private func slashList(_ list: [SkillInfo]) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(list, id: \.command) { s in
                    Button { draft = SlashSkills.insert(s) } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(alignment: .firstTextBaseline) {
                                Text(verbatim: s.command).font(.subheadline.monospaced().weight(.medium)).foregroundStyle(Brand.accent)
                                if let hint = s.argumentHint, hint.count <= 40 {
                                    Text(verbatim: hint).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1)
                                }
                                Spacer(minLength: 8)
                                Text(s.sourceLabel).font(.caption2).foregroundStyle(.secondary)
                            }
                            if !s.description.isEmpty {
                                Text(s.description).font(.caption).foregroundStyle(.secondary).lineLimit(2).multilineTextAlignment(.leading)
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Puts \(s.command) in the message box")
                    Divider()
                }
            }
        }
        .frame(maxHeight: min(232, CGFloat(list.count) * 64))
        .background(Brand.card, in: RoundedRectangle(cornerRadius: 14))
    }

    private func dictate() {
        if dictation.listening { dictation.stop() } else if app.voice.active {
            app.problem("End the voice conversation first: both need the microphone.")
        } else if LiveMeetingRecorder.shared.state.isLive {
            app.problem("A meeting is recording on this phone: it has the microphone.")
        } else {
            Task {
                await dictation.start(locale: app.speechLocale(mac: app.live.config?.language)) { said in
                    draft = [draft.trimmingCharacters(in: .whitespaces), said].filter { !$0.isEmpty }.joined(separator: " ")
                } problem: { app.problem($0) }
            }
        }
    }
}

/// A session's chat: its title (incognito marked), whether it is archived (with Bring Back), how a usage limit holds
/// it and where its code is, a merged or closed pull request's question, then the messages. The menu has Test's
/// deliveries for a Build session, archive, and Show on the Mac. A session the Mac no longer has says so, calmly.
struct SessionChatView: View {
    @Environment(AppModel.self) private var app
    let id: String
    let title: String

    var body: some View {
        let chat = app.chats.model(id)
        let shownTitle = chat.log.title ?? title
        let gone = chat.gone || SessionArchive.shared.gone.contains(id)
        Group {
            if gone {
                GoneSession(title: shownTitle)
            } else {
                pane(chat, title: shownTitle)
            }
        }
        .navigationTitle(shownTitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !gone {
                ToolbarItem(placement: .topBarTrailing) { SessionMenu(id: id, title: shownTitle, session: chat.log.session) }
            }
        }
        .modifier(KeepQuestion(id: id, chat: chat))
        .onChange(of: chat.gone) { _, now in if now { SessionArchive.shared.markGone(id) } }
    }

    private func pane(_ chat: ChatModel, title shownTitle: String) -> some View {
        ChatPane(chat: chat) { s in
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    if s?.incognito == true { Image(icon: "eye.slash").foregroundStyle(.secondary).accessibilityLabel("Incognito") }
                    Text(shownTitle).font(.headline).fixedSize(horizontal: false, vertical: true)
                }
                if let s, SessionArchive.shared.overrides[id] ?? s.archived {
                    ArchivedLine(id: id)
                }
                if let s {
                    let limit = s.limitText()
                    let landing = s.space == "build" ? s.landing : nil
                    if limit != nil || landing != nil {
                        FlowLayout {
                            if let limit { TintChip(text: limit, foreground: Brand.onWaitingContainer, background: Brand.waitingContainer) }
                            if let landing { TintChip.landing(landing) }
                        }
                    }
                    if let d = landing?.detail, !d.isEmpty {
                        Text(d).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    if s.space == "build", let o = s.prOutcome {
                        PROutcomeCard(session: id, outcome: o) { SessionArchive.shared.overrides[id] = true }
                    }
                }
            }
        }
    }
}

/// A session the Mac no longer has: what happened, and Close. Never an error with Retry.
private struct GoneSession: View {
    @Environment(Navigator.self) private var navigator
    let title: String

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                ListEmptyState(text: "“\(title)” is gone", systemImage: "archivebox",
                               detail: "It was deleted on the Mac, so there is nothing more in it to read or answer.")
                Button("Close") { navigator.back() }.buttonStyle(.bordered)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
    }
}

/// An archived session's line under its title: Archived, and Bring Back.
private struct ArchivedLine: View {
    @Environment(AppModel.self) private var app
    let id: String
    @State private var bringing = false

    var body: some View {
        HStack(spacing: 8) {
            Image(icon: "archivebox").foregroundStyle(.secondary).accessibilityHidden(true)
            Text("Archived").font(.subheadline).foregroundStyle(.secondary)
            Spacer(minLength: 8)
            Button(bringing ? "Bringing back…" : "Bring Back") { bringBack() }
                .buttonStyle(.borderless)
                .disabled(bringing)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: Radius.chip, style: .continuous))
    }

    private func bringBack() {
        bringing = true
        Task {
            defer { bringing = false }
            do {
                if case .restored = try await SessionArchive.shared.restore(app, id: id) { app.bumpRefresh() }
            } catch {
                if !SessionGone.of(error) { app.problem(error) }
            }
        }
    }
}

/// Leaving a conversation started from Ask MindWheel asks whether to keep it: in Plan or in Build (the Mac's guess
/// first), or not at all. Stay stays in it. Incognito ones, and those on a Mac that can't file them, are left
/// without asking.
struct KeepQuestion: ViewModifier {
    @Environment(AppModel.self) private var app
    @Environment(Navigator.self) private var navigator
    let id: String
    let chat: ChatModel
    @State private var asking = Asking()

    struct Leaving {
        let go: () -> Void
    }

    @MainActor
    @Observable
    final class Asking {
        var leaving: Leaving?
        @ObservationIgnored var held: LeaveGuard?
    }

    func body(content: Content) -> some View {
        let first: Mode = chat.log.fileGuess == Mode.build.rawValue ? .build : .plan
        let other: Mode = first == .build ? .plan : .build
        content
            .onAppear {
                let g = LeaveGuard { [chat, asking] leave in
                    guard !chat.gone, chat.log.fileGuess != nil, let s = chat.log.session, s.ask, !s.incognito else { return false }
                    asking.leaving = Leaving(go: leave)
                    return true
                }
                asking.held = g
                navigator.gate.hold(g)
            }
            .onDisappear {
                if let g = asking.held { navigator.gate.release(g) }
                asking.held = nil
            }
            .alert("Keep this conversation?", isPresented: Binding(get: { asking.leaving != nil }, set: { if !$0 { asking.leaving = nil } }),
                   presenting: asking.leaving) { l in
                Button("Keep in \(first.title)") { answer(first, l) }.keyboardShortcut(.defaultAction)
                Button("Keep in \(other.title)") { answer(other, l) }
                Button("Don't keep it") { answer(nil, l) }
                Button("Stay", role: .cancel) { asking.leaving = nil }
            } message: { _ in
                Text("You asked MindWheel this. Keep it with your \(first.title) sessions, or let it go.")
            }
    }

    private func answer(_ space: Mode?, _ l: Leaving) {
        asking.leaving = nil
        Task { @MainActor [app, id] in
            do {
                if let space {
                    _ = try await app.call("session.file", jsonOf(("id", id), ("space", space.rawValue)))
                } else {
                    _ = try await app.call("session.abandon", jsonOf(("id", id)))
                    SessionArchive.shared.markGone(id)
                }
                app.bumpRefresh()
            } catch {
                if !SessionArchive.shared.goneIf(id, error) { app.problem(error) }
            }
        }
        l.go()
    }
}

/// Ask MindWheel, from the home card: a new question in the mode the phone is in.
struct AssistantView: View {
    @Environment(AppModel.self) private var app

    var body: some View { NewSessionView(space: app.mode.rawValue) }
}
