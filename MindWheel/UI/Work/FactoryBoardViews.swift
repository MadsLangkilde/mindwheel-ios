import MindWheelCore
import SwiftUI

/// `factory.board` for one factory, kept by the app (`AppModel.board(_:)`) so every screen of that factory starts from
/// what was loaded last, wherever it was opened from, and loads again behind it. Loads asked for while one runs wait
/// for it and then run once.
@MainActor
@Observable
final class FactoryBoardSource {
    let id: String
    private(set) var board: FactoryBoard?
    private(set) var failure: String?
    /// Queue changes asked for that the board doesn't show yet (work item → queued).
    private(set) var queueing: [Int: Bool] = [:]
    /// Review decisions on their way, until the board has loaded again (work item → decision).
    private(set) var reviewing: [Int: FactoryReview.Decision] = [:]
    /// Cards being moved to Done by hand, shown there until the board says where they are.
    private(set) var finishing: Set<Int> = []
    @ObservationIgnored private let reloads = Reloads()
    @ObservationIgnored private var refreshNext = false
    @ObservationIgnored private let changes = Coalesce(every: 3, settle: Coalesce.burst)

    init(id: String) { self.id = id }

    /// The board with the queue changes on their way.
    var shown: FactoryBoard? { board.map { FactoryFinish.applying(finishing, to: FactoryQueue.applying(queueing, to: $0)) } }

    func load(_ app: AppModel, refresh: Bool = false) async {
        if refresh { refreshNext = true }
        await reloads.ask { [weak self] in await self?.fetch(app) }.value
    }

    private func fetch(_ app: AppModel) async {
        let refresh = refreshNext
        refreshNext = false
        do {
            let o = try await app.runAction("factory.board", jsonOf(("factory", id), ("refresh", refresh)))
            if o.ok {
                let b = FactoryBoard.parse(o.data)
                board = b
                queueing = FactoryQueue.unsettled(queueing, board: b)
                finishing = FactoryFinish.unsettled(finishing, board: b)
                failure = nil
            } else {
                failure = o.speech.isEmpty ? "The Mac couldn't show this factory's board." : o.speech
            }
        } catch is CancellationError {
        } catch {
            if board == nil { failure = error.userMessage } else { app.problem(error) }
        }
    }

    /// Loads now, then on `factory.changed` and `session.changed` (a burst of them is one load, at most every few
    /// seconds) and every minute.
    func follow(_ app: AppModel) async {
        defer { changes.cancel() }
        await load(app)
        await withTaskGroup(of: Void.self) { group in
            group.addTask { @MainActor in
                for await (name, _) in app.events.stream() where name == "factory.changed" || name == "session.changed" {
                    if Task.isCancelled { return }
                    self.changes.ask { [weak self] in await self?.load(app) }
                }
            }
            group.addTask { @MainActor in
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 60_000_000_000)
                    if Task.isCancelled { return }
                    await self.load(app)
                }
            }
        }
    }

    /// Queues `workItem` first, or takes it out of the queue: shown at once, said when it fails.
    func queue(_ app: AppModel, workItem: Int, remove: Bool) async {
        queueing[workItem] = !remove
        let o = await app.runAndReport("factory.queue", FactoryQueue.params(factory: id, workItem: workItem, remove: remove))
        if o?.ok != true { queueing[workItem] = nil }
        await load(app)
    }

    /// Moves a card stuck in In review or Needs you to Done (`factory.item.done`): it shows there at once, and what
    /// the Mac did goes in the notice line.
    func finish(_ app: AppModel, workItem: Int) async {
        finishing.insert(workItem)
        let o = await app.runAndReport(FactoryFinish.action, FactoryFinish.params(factory: id, workItem: workItem))
        if let o, o.ok {
            let text = o.data.string("text") ?? o.speech
            app.show(text.isEmpty ? "#\(workItem) is done." : text)
        } else {
            finishing.remove(workItem)
        }
        await load(app)
    }

    /// Answers a review request: what it is doing shows at once, then the Mac's answer in the notice bar.
    func review(_ app: AppModel, workItem: Int, decision: FactoryReview.Decision, note: String? = nil) async -> ActionOutcome? {
        guard let p = FactoryReview.params(factory: id, workItem: workItem, decision: decision, note: note) else { return nil }
        reviewing[workItem] = decision
        defer { reviewing[workItem] = nil }
        let o = await app.runAndReport(FactoryReview.action, p)
        if let o, o.ok { app.show(o.speech.isEmpty ? "Done." : o.speech) }
        await load(app)
        return o
    }
}

/// One factory as the Mac shows it: what it does now, what's in main, and its board, as lanes or as one list.
struct FactoryBoardView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.navigate) private var navigate
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let id: String
    let name: String
    @State private var pending: String?
    @Namespace private var cards

    private var source: FactoryBoardSource { app.board(id) }

    private var asList: Bool { app.settings.boardLayout == "list" }

    var body: some View {
        ScrollViewReader { reader in
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let b = source.shown {
                    header(b)
                    MainCard(board: b)
                    HowItWorks(board: b)
                    layoutPicker
                    Group {
                        if asList {
                            ForEach(b.lanes) { lane in
                                LaneBody(lane: lane, open: open(b), queue: queue, review: review, finish: finish, answer: answer(b), cards: cards)
                                    .id("lane-\(lane.id)")
                            }
                        } else {
                            lanes(b)
                        }
                    }
                    .animation(.motion(reduceMotion), value: b.lanes.map { $0.cards.map(\.workItem) })
                } else if let f = source.failure {
                    ErrorRetry(message: f) { Task { await source.load(app, refresh: true) } }
                } else {
                    ProgressView().frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding()
        }
        #if DEBUG
        .onChange(of: source.shown != nil) { _, shown in
            if shown, let lane = ProcessInfo.processInfo.environment["MINDWHEEL_BOARD_LANE"] { reader.scrollTo("lane-\(lane)", anchor: .top) }
        }
        #endif
        }
        .background(Brand.background)
        .refreshable { await source.load(app, refresh: true) }
        .navigationTitle(source.board?.name ?? name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let b = source.board { ToolbarItem(placement: .topBarTrailing) { menu(b) } }
        }
        .task(id: "\(id)#\(app.refresh)") { await source.follow(app) }
    }

    private func open(_ b: FactoryBoard) -> (FactoryBoard.Card) -> Void {
        { c in navigate(.factoryItem(factory: b.id, workItem: c.workItem, title: c.title)) }
    }

    private var queue: CardQueue {
        CardQueue(available: app.quickWork, pending: source.queueing) { c, choice in
            Task { await source.queue(app, workItem: c.workItem, remove: choice == .unqueue) }
        }
    }

    /// A factory's question answered from its card: `factory.answer`; a session's, sent to the session.
    private func answer(_ b: FactoryBoard) -> CardAnswer {
        CardAnswer { c, text in
            guard let w = c.waits else { return }
            if w.kind == "question", let q = w.question {
                run("factory.answer", jsonOf(("question", q), ("answer", text)))
            } else if let s = c.session {
                Task {
                    do { _ = try await app.call("session.send", jsonOf(("id", s), ("text", text))) } catch { app.notSent(error) }
                    await source.load(app)
                }
            }
        }
    }

    private var finish: CardFinish {
        CardFinish(pending: source.finishing) { c in Task { await source.finish(app, workItem: c.workItem) } }
    }

    private var review: CardReview {
        CardReview(features: app.features, pending: source.reviewing) { c, decision, note in
            let o = await source.review(app, workItem: c.workItem, decision: decision, note: note)
            if let o, let s = FactoryReview.session(o) { navigate(.sessionChat(id: s, title: "Review: \(c.title)")) }
            return o?.ok == true
        }
    }

    private func header(_ b: FactoryBoard) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Yours · runs on \(app.connection.pairedMacName ?? "your Mac")").font(.footnote).foregroundStyle(.secondary)
            StatusChip(text: factoryStatusTitle(b.status), status: factoryItemStatus(b.status))
            if !b.summary.isEmpty { Text(b.summary).fixedSize(horizontal: false, vertical: true) }
            FactoryControlButtons(status: b.status, pending: pending) { run($0, jsonOf(("factory", b.id))) } extra: {
                if app.quickWork {
                    Button { navigate(.newTask(factory: b.id)) } label: { Label("Add tasks", icon: "plus") }
                }
            }
            .modifier(FactoryApprovalsLine(factory: b.id, name: b.name))
        }
    }

    private func menu(_ b: FactoryBoard) -> some View {
        Menu {
            Button { navigate(.newSession(space: "build", factory: b.id, factoryName: b.name)) } label: { Label("New session about it", icon: "plus.bubble") }
            Button { navigate(.factoryEditor(id: b.id, duplicate: false)) } label: { Label("Edit", icon: "pencil") }
            Button { navigate(.factorySharing(id: b.id, name: b.name)) } label: { Label("Share…", icon: "person.2") }
            Button { run("factory.item.requeue", jsonOf(("factory", b.id), ("all", true))) } label: { Label("Move all back to Up next…", icon: "arrow.uturn.backward") }
            Button { navigate(.factoryEditor(id: b.id, duplicate: true)) } label: { Label("Duplicate", icon: "plus.square.on.square") }
        } label: {
            Image(icon: "ellipsis.circle")
        }
        .accessibilityLabel("More for \(b.name)")
    }

    private var layoutPicker: some View {
        HStack(alignment: .firstTextBaseline) {
            Text("Board").font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            Picker("Board", selection: Binding(get: { asList ? "list" : "lanes" }, set: { v in app.updateSettings { $0.boardLayout = v } })) {
                Text("Lanes").tag("lanes")
                Text("List").tag("list")
            }
            .pickerStyle(.segmented)
            .fixedSize()
        }
    }

    /// The lanes side by side, like the Mac's board: slide sideways between whole lanes and down along each.
    private func lanes(_ b: FactoryBoard) -> some View {
        ScrollView(.horizontal) {
            LazyHStack(alignment: .top, spacing: 12) {
                ForEach(b.lanes) { lane in
                    LaneBody(lane: lane, open: open(b), queue: queue, review: review, finish: finish, answer: answer(b), cards: cards)
                        .padding(10)
                        .background(Brand.card.opacity(0.6), in: RoundedRectangle(cornerRadius: 16))
                        .containerRelativeFrame(.horizontal) { w, _ in min(276, w - 24) }
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.viewAligned)
        .scrollIndicators(.hidden)
        .padding(.horizontal, -16)
        .contentMargins(.horizontal, 16, for: .scrollContent)
    }

    private func run(_ action: String, _ params: JSONObject) {
        if FactoryControls.actions.contains(action) { pending = action }
        Task {
            await app.runAndReport(action, params)
            pending = nil
            await source.load(app)
        }
    }
}

func factoryItemStatus(_ status: String) -> ItemStatus {
    switch status {
    case "running": return .running
    case "paused", "windingDown": return .needsYou
    default: return .idle
    }
}

/// Start, pause, resume and stop, as the factory's status allows. While it finishes up, Keep Running (the run goes
/// on) and Stop Now. `pending` is the action just asked for: until the Mac has answered, it shows in place of the buttons.
struct FactoryControlButtons<Extra: View>: View {
    let status: String
    let pending: String?
    let run: (String) -> Void
    @ViewBuilder var extra: Extra

    init(status: String, pending: String?, run: @escaping (String) -> Void, @ViewBuilder extra: () -> Extra) {
        self.status = status
        self.pending = pending
        self.run = run
        self.extra = extra()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if status == "windingDown" && pending == nil {
                Text("Finishing the steps it's on, then it stops. Keep it running, or stop it now.").font(.footnote).foregroundStyle(.secondary)
            }
            ButtonRow {
                if let pending {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text(FactoryControls.pendingText(pending)).foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 6)
                } else {
                    ForEach(Array(FactoryControls.buttons(status).enumerated()), id: \.offset) { _, b in
                        if b.prominent {
                            Button(b.title) { run(b.action) }.buttonStyle(.borderedProminent)
                        } else {
                            Button(b.title) { run(b.action) }
                        }
                    }
                }
                extra
            }
        }
    }
}

extension FactoryControlButtons where Extra == EmptyView {
    init(status: String, pending: String?, run: @escaping (String) -> Void) {
        self.init(status: status, pending: pending, run: run) { EmptyView() }
    }
}

/// What testing the default branch gives: the answer to "what's in main?".
private struct MainCard: View {
    let board: FactoryBoard

    var body: some View {
        let m = board.main
        if !m.text.trimmingCharacters(in: .whitespaces).isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("What's in \(m.branch)").font(.headline)
                FlowLayout {
                    StatusChip(text: "In \(m.branch): \(m.inMain.count)", status: m.inMain.isEmpty ? .idle : .done)
                    if !m.waiting.isEmpty { StatusChip(text: "Waiting to merge: \(m.waiting.count)", status: .running) }
                    if !m.branchOnly.isEmpty { StatusChip(text: "Only on a branch: \(m.branchOnly.count)", status: .idle) }
                }
                Text(m.text).font(.subheadline).fixedSize(horizontal: false, vertical: true)
            }
            .boardSection()
        }
    }
}

/// The lanes in words, and what happens to the code, for whoever wonders what the factory does.
private struct HowItWorks: View {
    let board: FactoryBoard

    var body: some View {
        DisclosureGroup("How this factory works") {
            VStack(alignment: .leading, spacing: 10) {
                Text("It takes work items from Up next, a few at a time, and starts a Claude session on each. \(board.delivers)")
                    .font(.subheadline).fixedSize(horizontal: false, vertical: true)
                ForEach(board.lanes) { lane in
                    HStack(alignment: .top, spacing: 10) {
                        Image(icon: laneIcon(lane.id)).foregroundStyle(laneColor(lane.id)).frame(width: 20)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(lane.title).font(.subheadline.weight(.semibold))
                            Text(lane.caption).font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .padding(.top, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .boardSection()
    }
}

/// Queueing Up next cards first: whether the Mac can, the changes on their way, and what to do when one is asked for.
private struct CardQueue {
    let available: Bool
    let pending: [Int: Bool]
    let run: (FactoryBoard.Card, FactoryQueue.Choice) -> Void
}

/// Answering review requests from the board: whether the Mac can, the decisions on their way, and what to do.
private struct CardReview {
    let features: Set<String>
    let pending: [Int: FactoryReview.Decision]
    /// True when the Mac took it.
    let run: (FactoryBoard.Card, FactoryReview.Decision, String?) async -> Bool
}

/// Answering a card's question with one of its options.
struct CardAnswer {
    var run: (FactoryBoard.Card, String) -> Void = { _, _ in }
}

private struct LaneBody: View {
    let lane: FactoryBoard.Lane
    let open: (FactoryBoard.Card) -> Void
    let queue: CardQueue
    let review: CardReview
    var finish = CardFinish()
    var answer = CardAnswer()
    let cards: Namespace.ID

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(icon: laneIcon(lane.id)).foregroundStyle(laneColor(lane.id))
                Text(lane.title).font(.headline).accessibilityAddTraits(.isHeader)
                Text(verbatim: "\(lane.count)").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
            }
            if !lane.caption.isEmpty { Text(lane.caption).font(.footnote).foregroundStyle(.secondary) }
            Capsule().fill(laneColor(lane.id).opacity(0.6)).frame(height: 2)
            if lane.cards.isEmpty {
                Text(lane.empty).font(.subheadline).foregroundStyle(.secondary).padding(.vertical, 4)
            }
            ForEach(lane.cards) { c in
                BoardCard(card: c, queue: queue, review: review, finish: finish, answer: answer) { open(c) }
                    .matchedGeometryEffect(id: c.workItem, in: cards)
                    .transition(.asymmetric(insertion: .move(edge: .top).combined(with: .opacity), removal: .opacity))
            }
            if lane.more > 0 { Text(verbatim: "and \(lane.more) more").font(.footnote).foregroundStyle(.secondary) }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }
}

/// Move to Done on a card stuck in In review or Needs you (`canFinish`), and which are on their way.
struct CardFinish {
    var pending: Set<Int> = []
    var run: (FactoryBoard.Card) -> Void = { _ in }
}

/// "Move to Done", with a spinner while the Mac moves it.
struct FinishButton: View {
    let card: FactoryBoard.Card
    let finish: CardFinish
    var compact = false

    var body: some View {
        if finish.pending.contains(card.workItem) {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Moving to Done…").font(.footnote).foregroundStyle(.secondary)
            }
        } else if card.offersFinish {
            Button { finish.run(card) } label: { Label("Move to Done", icon: "checkmark.circle") }
                .buttonStyle(.bordered)
                .controlSize(compact ? .small : .regular)
                .accessibilityHint("Its code is merged or nothing more is needed: the work item goes to Done.")
        }
    }
}

private struct BoardCard: View {
    private var hidden: HiddenWaits { HiddenWaits.shared }
    let card: FactoryBoard.Card
    let queue: CardQueue
    let review: CardReview
    var finish = CardFinish()
    var answer = CardAnswer()
    let open: () -> Void

    var body: some View {
        let c = card
        let needs = c.waits != nil
        let choice = FactoryQueue.choice(c, available: queue.available)
        VStack(alignment: .leading, spacing: 8) {
            Button(action: open) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 4) {
                        Image(icon: c.bug ? "ladybug" : "doc.text").foregroundStyle(c.bug ? Brand.error : Brand.accent)
                            .accessibilityLabel(c.bug ? "Bug" : "")
                        Text(verbatim: "#\(c.workItem)").font(.caption.weight(.medium)).foregroundStyle(.secondary)
                        Spacer(minLength: 4)
                        switch c.activity {
                        case .working?:
                            PulsingDot(color: Brand.running, size: 7)
                            Text("Working").font(.caption2.weight(.medium)).foregroundStyle(Brand.running)
                        case .waiting?:
                            StatusDot(color: Color.secondary.opacity(0.6), size: 7, glows: false)
                            Text("Waiting").font(.caption2).foregroundStyle(.secondary)
                        case nil:
                            EmptyView()
                        }
                    }
                    Text(c.title).font(.subheadline.weight(.medium)).foregroundStyle(.primary).lineLimit(4).multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    if case let .waiting(what)? = c.activity {
                        Text(what).font(.footnote).foregroundStyle(.secondary).lineLimit(3).multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                    } else if let line = c.line, !line.isEmpty {
                        Text(line).font(.footnote).foregroundStyle(needs ? Brand.attention : .secondary).lineLimit(3).multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    let chips = c.queued || c.starting || !(c.landing == nil && !c.unassigned && !c.continues && c.strategy == nil && c.helpers == 0)
                    if chips {
                        FlowLayout {
                            if c.starting { Chip(text: "Starting", color: Brand.done, systemImage: "arrow.right.circle.fill") }
                            if c.queued { Chip(text: "Queued", color: Brand.accent, systemImage: "arrow.up.to.line") }
                            if let l = c.landing { LandingChip(landing: l) }
                            if c.unassigned { Chip(text: "Unassigned") }
                            if c.continues { Chip(text: "Continues it") }
                            if let s = c.strategy { Chip(text: s) }
                            if c.helpers > 0 { Chip(text: "+\(c.helpers) session\(c.helpers == 1 ? "" : "s")") }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("#\(c.workItem) \(c.title)" + (needs ? ", needs you" : "") + (c.starting ? ", starting" : "") + (c.queued ? ", queued" : ""))
            if let w = c.waits, FactoryReview.answerable(w, features: review.features), !hidden.hides(card: c) {
                ReviewButtons(waits: w, pending: review.pending[c.workItem], compact: true) { await review.run(c, $0, $1) }
            }
            if let w = c.waits, !w.isReview, w.kind != "blocked", !hidden.hides(card: c) {
                let options = YesNo.options(w.text, given: w.options)
                if !options.isEmpty {
                    FlowLayout(spacing: 6) {
                        ForEach(Array(options.enumerated()), id: \.offset) { _, o in
                            Button(o) { answer.run(c, o) }.buttonStyle(.bordered).controlSize(.small)
                        }
                    }
                }
            }
            if let p = c.waits?.shownPreviews { PreviewsButton(previews: p).controlSize(.small) }
            if c.offersFinish || finish.pending.contains(c.workItem) { FinishButton(card: c, finish: finish, compact: true) }
            if let choice { QueueButton(choice: choice, pending: queue.pending[c.workItem]) { queue.run(c, choice) } }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(needs ? Brand.attention : Color.secondary.opacity(0.25), lineWidth: needs ? 2 : 1))
    }
}

/// Queue first or Unqueue; while the Mac hasn't answered, what it is doing instead.
private struct QueueButton: View {
    let choice: FactoryQueue.Choice
    /// What was asked for and isn't on the board yet: queued or not.
    let pending: Bool?
    let action: () -> Void

    var body: some View {
        if let pending {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text(FactoryQueue.pendingText(queued: pending)).font(.footnote).foregroundStyle(.secondary)
            }
        } else {
            Button(action: action) {
                Label(choice.title, icon: choice == .queueFirst ? "arrow.up.to.line" : "arrow.uturn.down")
                    .font(.footnote.weight(.medium))
            }
            .buttonStyle(.borderless)
        }
    }
}

/// Where an item's or a session's code is: in main green, a pull request in the accent, only on a branch slate, else
/// grey. Where it is wasn't worked out (`unknown`): no chip at all.
struct LandingChip: View {
    let landing: Landing

    var body: some View {
        switch landing.state {
        case "main": StatusChip(text: landing.title, status: .done)
        case "pullRequest": Chip(text: landing.title, color: Brand.accent)
        case "pushed", "local", "mergedElsewhere": StatusChip(text: landing.title, status: .waiting)
        default: StatusChip(text: landing.title, status: .idle)
        }
    }
}

private func laneIcon(_ id: String) -> String {
    switch id {
    case "upNext": return "tray"
    case "working": return "gearshape.2"
    case FactoryBoard.needsYouLane: return "hand.raised"
    case "review": return "eye"
    default: return "checkmark.circle"
    }
}

private func laneColor(_ id: String) -> Color {
    switch id {
    case "upNext": return Brand.accent
    case "working": return Brand.running
    case FactoryBoard.needsYouLane: return Brand.attention
    case "review": return .purple
    default: return Brand.done
    }
}

private func laneStatus(_ id: String) -> ItemStatus {
    switch id {
    case "working": return .running
    case FactoryBoard.needsYouLane: return .needsYou
    case "done": return .done
    default: return .idle
    }
}

private extension View {
    func boardSection() -> some View {
        padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
    }
}

/// One item on the board: why it needs you, where its code is and how to try it, and what you can do with it.
struct FactoryItemView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.navigate) private var navigate
    @Environment(\.openURL) private var openURL
    let factory: String
    let workItem: Int
    let title: String
    @State private var busy = false
    @State private var confirmMerge = false

    private var source: FactoryBoardSource { app.board(factory) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let b = source.shown, let c = b.card(workItem) {
                    content(b, c)
                } else if let b = source.shown {
                    ListEmptyState(text: "#\(workItem) isn't on \(b.name)'s board any more.")
                } else if let f = source.failure {
                    ErrorRetry(message: f) { Task { await source.load(app, refresh: true) } }
                } else {
                    ProgressView().frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding()
        }
        .background(Brand.background)
        .refreshable { await source.load(app, refresh: true) }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: "\(factory)#\(app.refresh)") { await source.follow(app) }
        .alert("Merge it into \(source.board?.card(workItem)?.landing?.main ?? "main")?", isPresented: $confirmMerge) {
            Button("Merge") { merge() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Its session merges pull request #\(source.board?.card(workItem)?.landing?.prNumber.map(String.init) ?? "?") with the repository's merge policy, if nothing blocks it, and tells you how it went.")
        }
    }

    @ViewBuilder
    private func content(_ b: FactoryBoard, _ c: FactoryBoard.Card) -> some View {
        let lane = b.lane(c.lane)
        let lock = app.sendLock
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: "#\(c.workItem) \(c.title)").font(.title3.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
            FlowLayout {
                if let lane { StatusChip(text: lane.title, status: laneStatus(lane.id)) }
                if c.starting { Chip(text: "Starting", color: Brand.done, systemImage: "arrow.right.circle.fill") }
                if c.queued { Chip(text: "Queued", color: Brand.accent, systemImage: "arrow.up.to.line") }
                if let l = c.landing { LandingChip(landing: l) }
                if c.bug { Chip(text: "Bug") }
                if let s = c.strategy { Chip(text: s) }
            }
            if let lane, !lane.caption.isEmpty { Text(lane.caption).font(.footnote).foregroundStyle(.secondary) }
            if busy { ProgressView().progressViewStyle(.linear) }
        }
        if let w = c.waits, w.isReview, !HiddenWaits.shared.hides(card: c) {
            ReviewCard(waits: w, answerable: FactoryReview.answerable(w, features: app.features),
                       notNow: { HiddenWaits.shared.hide(card: c) }) {
                ReviewButtons(waits: w, pending: source.reviewing[c.workItem]) { decision, note in
                    let o = await source.review(app, workItem: c.workItem, decision: decision, note: note)
                    if let o, let s = FactoryReview.session(o) { navigate(.sessionChat(id: s, title: "Review: \(c.title)")) }
                    return o?.ok == true
                }
            }
        } else if let w = c.waits, let ask = w.trackerAsk, let s = c.session {
            // Its session asks whether to move the work item on the board: the same card as in the session.
            TrackerAskCard(session: s, ask: ask) { await source.load(app) }
                .transition(.opacity.combined(with: .move(edge: .top)))
        } else if let w = c.waits, !w.isReview, !HiddenWaits.shared.hides(card: c) {
            WaitsCard(waits: w, card: c, busy: busy, lock: w.kind == "question" ? nil : lock,
                      answer: { a in
                          if w.kind == "question", let q = w.question { run("factory.answer", jsonOf(("question", q), ("answer", a))) }
                          else if let s = c.session { send(s, a) }
                      },
                      letItDecide: w.question.map { q in { run("factory.question.skip", jsonOf(("question", q))) } },
                      dismiss: dismissAction(w, c),
                      openSession: c.session.map { s in { navigate(.sessionChat(id: s, title: c.sessionTitle ?? c.title)) } })
        }
        if c.offersFinish || source.finishing.contains(c.workItem) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Already merged, or nothing more to do?").font(.subheadline.weight(.medium))
                FinishButton(card: c, finish: CardFinish(pending: source.finishing) { card in
                    Task { await source.finish(app, workItem: card.workItem) }
                })
            }
            .boardSection()
        }
        if let l = c.landing {
            VStack(alignment: .leading, spacing: 6) {
                Text("Where the work is").font(.headline)
                if !l.detail.isEmpty { Text(l.detail).font(.subheadline).fixedSize(horizontal: false, vertical: true) }
                if let br = l.branch { Text(verbatim: "Branch: \(br)").font(.footnote).foregroundStyle(.secondary).textSelection(.enabled) }
                if l.unpushed > 0 { Text(verbatim: "\(l.unpushed) commit\(l.unpushed == 1 ? "" : "s") not pushed yet.").font(.footnote) }
                ButtonRow {
                    if l.testOwnVersion, let s = c.session {
                        Button("Test this version") {
                            TestBuilds.shared.buildFrom.pick(app.currentScope, BuildSource(id: s, title: c.sessionTitle ?? c.title, branch: l.branch))
                            navigate(.test)
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    if let u = l.prUrl.flatMap(URL.init(string:)) {
                        Button { openURL(u) } label: { Text(verbatim: "Open pull request #\(l.prNumber.map(String.init) ?? "")") }
                    }
                    if l.state == "pullRequest", c.session != nil, !FactoryReview.answerable(c.waits, features: app.features) {
                        Button("Tell it to merge") { confirmMerge = true }.buttonStyle(.borderless).disabled(lock != nil || busy)
                    }
                }
                .padding(.top, 2)
            }
            .boardSection()
        }
        VStack(alignment: .leading, spacing: 6) {
            Text("What it does").font(.headline)
            Text(c.now ?? (c.isTask ? "Nothing to report yet." : "Not started: the factory takes it when a place is free."))
                .font(.subheadline).fixedSize(horizontal: false, vertical: true)
            ButtonRow {
                if let s = c.session { Button("Open session") { navigate(.sessionChat(id: s, title: c.sessionTitle ?? c.title)) } }
                Button("Open work item") { navigate(.workItem(id: c.workItem)) }.buttonStyle(.borderless)
            }
            .padding(.top, 2)
        }
        .boardSection()
        ButtonRow {
            if c.isTask {
                Button("Back to Up next") { run("factory.item.requeue", jsonOf(("factory", factory), ("work_items", [String(workItem)]))) }
            } else {
                Button("Skip this run") { run("factory.item.skip", jsonOf(("factory", b.id), ("work_item", c.workItem))) }
                if let choice = FactoryQueue.choice(c, available: app.quickWork) {
                    QueueButton(choice: choice, pending: source.queueing[c.workItem]) {
                        Task { await source.queue(app, workItem: c.workItem, remove: choice == .unqueue) }
                    }
                }
            }
        }
        .buttonStyle(.borderless)
        .disabled(busy)
    }

    private func run(_ action: String, _ params: JSONObject) {
        busy = true
        Task {
            await app.runAndReport(action, params)
            busy = false
            await source.load(app)
        }
    }

    /// The cross on a wait: a factory question is left to the factory, a session's question is dismissed, anything
    /// else is hidden here until it changes.
    private func dismissAction(_ w: FactoryBoard.Waits, _ c: FactoryBoard.Card) -> () -> Void {
        if w.kind == "question", let q = w.question {
            return {
                HiddenWaits.shared.hide(card: c)
                run("factory.question.skip", jsonOf(("question", q)))
            }
        }
        if w.kind == "session", let s = c.session {
            return {
                HiddenWaits.shared.hide(card: c)
                Task {
                    do { try await app.dismissQuestion(session: s) } catch {
                        HiddenWaits.shared.show(card: c)
                        app.notSent(error)
                    }
                    await source.load(app)
                }
            }
        }
        return { HiddenWaits.shared.hide(card: c) }
    }

    private func send(_ session: String, _ text: String) {
        busy = true
        Task {
            do {
                _ = try await app.call("session.send", jsonOf(("id", session), ("text", text)))
            } catch {
                app.notSent(error)
            }
            busy = false
            await source.load(app)
        }
    }

    private func merge() {
        guard let c = source.board?.card(workItem), let s = c.session else { return }
        send(s, FactoryControls.mergeMessage(pr: c.landing?.prNumber, main: c.landing?.main ?? "main"))
    }
}

/// Why an item needs the user: its question with its options and a box for an answer, or what it was refused. The
/// cross always dismisses it. What it shows to look at comes first, as a button and the titles; a long question folds.
private struct WaitsCard: View {
    let waits: FactoryBoard.Waits
    let card: FactoryBoard.Card
    let busy: Bool
    /// Why an answer to its session can't be sent now (a usage limit); nil when it can.
    let lock: String?
    let answer: (String) -> Void
    let letItDecide: (() -> Void)?
    let dismiss: () -> Void
    let openSession: (() -> Void)?
    @State private var text = ""

    var body: some View {
        let w = waits
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text("Needs you: \(w.title.lowercased())").font(.headline).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                DismissQuestionButton(action: dismiss)
            }
            if let p = w.shownPreviews { PreviewsBlock(previews: p) }
            FoldedQuestion(text: w.text, previews: w.shownPreviews)
            if w.kind == "blocked" {
                if let openSession { Button("Open the session", action: openSession).buttonStyle(.borderedProminent) }
            } else {
                ForEach(YesNo.options(w.text, given: w.options), id: \.self) { o in
                    Button { answer(o) } label: { Text(o).frame(maxWidth: .infinity) }
                        .buttonStyle(.bordered)
                        .disabled(busy || lock != nil)
                }
                if let lock { Label(lock, icon: "hourglass").font(.footnote).foregroundStyle(Brand.waiting) }
                TextField("Your answer", text: $text, axis: .vertical)
                    .lineLimit(2...6)
                    .textFieldStyle(.roundedBorder)
                ButtonRow {
                    Button("Answer") {
                        answer(text.trimmingCharacters(in: .whitespacesAndNewlines))
                        text = ""
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(busy || lock != nil || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    if let letItDecide { Button("Let it decide", action: letItDecide).buttonStyle(.borderless).disabled(busy) }
                    if let openSession { Button("Open session", action: openSession).buttonStyle(.borderless) }
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Brand.attention.opacity(0.1), in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Brand.attention.opacity(0.5), lineWidth: 1))
        .onChange(of: w.text) { text = "" }
    }
}

/// A factory's request to review the pull request it opened: what it says, the pull request, and the buttons that
/// answer it (none on a Mac without `factoryReview`).
private struct ReviewCard<Buttons: View>: View {
    let waits: FactoryBoard.Waits
    let answerable: Bool
    /// Hides it on the phone until it changes: a review has its own answers.
    let notNow: () -> Void
    @ViewBuilder let buttons: Buttons

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text("Needs you: \(waits.title.lowercased())").font(.headline).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                Button("Not now", action: notNow).buttonStyle(.borderless).font(.footnote)
                    .accessibilityHint("Hides it on this phone until it changes")
            }
            if let pr = waits.pr, !pr.title.isEmpty {
                Text(verbatim: "#\(pr.number) \(pr.title)").font(.subheadline.weight(.medium)).fixedSize(horizontal: false, vertical: true)
            }
            if !waits.text.isEmpty { Text(waits.text).fixedSize(horizontal: false, vertical: true).textSelection(.enabled) }
            if answerable { buttons }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Brand.attention.opacity(0.1), in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Brand.attention.opacity(0.5), lineWidth: 1))
    }
}

/// Approve and complete, Ask for changes (a line of text and Send), Review with Claude, Open and Someone else reviews
/// it. While the Mac hasn't answered, what it is doing shows in their place. `compact`: smaller, for a board card.
private struct ReviewButtons: View {
    @Environment(\.openURL) private var openURL
    let waits: FactoryBoard.Waits
    let pending: FactoryReview.Decision?
    var compact = false
    /// True when the Mac took it.
    let decide: (FactoryReview.Decision, String?) async -> Bool
    @State private var asking = false
    @State private var note = ""
    @State private var sent: FactoryReview.Decision?

    var body: some View {
        let shown = pending ?? sent
        VStack(alignment: .leading, spacing: 8) {
            if let shown {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text(shown.pendingText).font(compact ? .footnote : .subheadline).foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
            } else {
                ButtonRow {
                    Button(FactoryReview.Decision.approve.title) { run(.approve) }.buttonStyle(.borderedProminent)
                    Button(FactoryReview.Decision.changes.title) { asking.toggle() }
                        .tint(asking ? Brand.accent : nil)
                        .accessibilityAddTraits(asking ? .isSelected : [])
                    Button(FactoryReview.Decision.claude.title) { run(.claude) }
                    if let u = waits.pr?.url.flatMap(URL.init(string:)) {
                        Button { openURL(u) } label: { Label("Open", icon: "arrow.up.right.square") }
                            .accessibilityLabel("Open pull request \(waits.pr.map { String($0.number) } ?? "")")
                    }
                    Button(FactoryReview.Decision.others.title) { run(.others) }
                }
                .controlSize(compact ? .small : .regular)
                if asking {
                    TextField("What should change?", text: $note, axis: .vertical)
                        .lineLimit(2...6)
                        .textFieldStyle(.roundedBorder)
                        .font(compact ? .footnote : .body)
                    ButtonRow {
                        Button("Send") { run(.changes) }
                            .buttonStyle(.borderedProminent)
                            .disabled(!FactoryReview.canSend(note: note))
                        Button("Cancel") { asking = false }
                    }
                    .controlSize(compact ? .small : .regular)
                }
            }
        }
    }

    private func run(_ decision: FactoryReview.Decision) {
        sent = decision
        Task {
            let took = await decide(decision, decision == .changes ? note : nil)
            if took && decision == .changes {
                note = ""
                asking = false
            }
            sent = nil
        }
    }
}
