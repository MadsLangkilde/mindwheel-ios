import MindWheelCore
import SwiftUI

/// Waits the user put off with "Not now" (or dismissed while the Mac catches up), hidden on this phone until they
/// change. Kept across launches.
@MainActor
@Observable
final class HiddenWaits {
    static let shared = HiddenWaits()
    private static let key = "mindwheel.hiddenWaits"
    private(set) var keys: Set<String>

    private init() {
        keys = Set(UserDefaults.standard.stringArray(forKey: Self.key) ?? [])
    }

    private func key(_ c: FactoryBoard.Card) -> String? { c.waits.map { "\(c.workItem)#\($0.signature)" } }

    func hides(card c: FactoryBoard.Card) -> Bool { key(c).map(keys.contains) ?? false }

    func hide(card c: FactoryBoard.Card) {
        guard let k = key(c) else { return }
        keys.insert(k)
        save()
    }

    func show(card c: FactoryBoard.Card) {
        guard let k = key(c) else { return }
        keys.remove(k)
        save()
    }

    private func save() { UserDefaults.standard.set(Array(keys.suffix(200)), forKey: Self.key) }
}

/// What a waiting question shows to look at, first and prominent: "Review options (n)" that opens the previews,
/// and their titles.
struct PreviewsBlock: View {
    @Environment(\.navigate) private var navigate
    let previews: ChatPreviews

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button { open() } label: {
                Label(previews.heading, icon: "rectangle.on.rectangle.angled")
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .buttonStyle(.borderedProminent)
            if !previews.titles.isEmpty {
                FlowLayout {
                    ForEach(Array(previews.titles.enumerated()), id: \.offset) { _, t in
                        Button { open() } label: {
                            Text(t).font(.caption.weight(.medium)).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
            }
        }
    }

    private func open() {
        navigate(.web(title: "Options", url: PreviewURL.make(delivery: previews.id).absoluteString, preview: true))
    }
}

/// A waiting question: Markdown with tappable links (pictures and pages among the previews open the previews),
/// folded to a few lines with Show more when long.
struct FoldedQuestion: View {
    @Environment(\.navigate) private var navigate
    let text: String
    var previews: ChatPreviews?
    @State private var all = false

    var body: some View {
        let long = NeedsYouText.isLong(text)
        VStack(alignment: .leading, spacing: 4) {
            Text(attributed)
                .lineLimit(long && !all ? NeedsYouText.foldedLines : nil)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .environment(\.openURL, OpenURLAction { url in
                    guard let p = previews, NeedsYouText.opensPreviews(url, hasPreviews: true) else { return .systemAction }
                    navigate(.web(title: "Options", url: PreviewURL.make(delivery: p.id).absoluteString, preview: true))
                    return .handled
                })
            if long {
                Button(all ? "Show less" : "Show more") { withAnimation { all.toggle() } }
                    .buttonStyle(.borderless)
                    .font(.footnote)
            }
        }
    }

    private var attributed: AttributedString {
        (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text)
    }
}

/// A session that waits for the user, as a card: what it asks (folded when long), what it shows to look at, its
/// options as buttons, and a cross that always dismisses it. It goes as soon as the session stops waiting, and at once
/// when dismissed or answered here.
struct SessionNeedsYouCard: View {
    @Environment(AppModel.self) private var app
    @Environment(\.navigate) private var navigate
    let session: SessionInfo
    @State private var reply: (index: Int, item: ChatItem)?
    @State private var dismissing = false
    @State private var answering: String?
    @State private var gone: Double?
    @State private var own = ""

    var body: some View {
        if gone != session.updated {
            card
                .opacity(dismissing ? 0.55 : 1)
                .transition(.opacity.combined(with: .move(edge: .trailing)))
        }
    }

    private var card: some View {
        let question = reply.map { NeedsYouText.question($0.item.text) } ?? ""
        let options = reply.flatMap { ReplyParts.trailing($0.item.text) }
        let asks = session.asks
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                Button { navigate(.sessionChat(id: session.id, title: session.title)) } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(session.title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary).multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(source).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if dismissing {
                    ProgressView().controlSize(.small).frame(minWidth: 28, minHeight: 28)
                } else {
                    DismissQuestionButton(enabled: answering == nil) { dismiss() }
                }
            }
            if let tracker = session.trackerAsk {
                TrackerAskCard(session: session.id, ask: tracker) { withAnimation { gone = session.updated } }
            } else {
                if let p = reply?.item.previews { PreviewsBlock(previews: p) }
                let shown = !question.isEmpty ? question : (asks?.question ?? session.question?.text ?? session.waitsFor ?? "")
                if !shown.isEmpty {
                    FoldedQuestion(text: shown, previews: reply?.item.previews)
                        .font(.subheadline)
                }
                if app.sendLock == nil {
                    if let answering {
                        HStack(spacing: 6) { ProgressView().controlSize(.small); Text("Sending “\(answering)”…").font(.footnote).foregroundStyle(.secondary) }
                    } else if session.state == "blocked" {
                        Button("Open to allow or dismiss") { navigate(.sessionChat(id: session.id, title: session.title)) }.buttonStyle(.bordered)
                    } else {
                        if let options {
                            ChoiceButtons(choices: options, answer: answer)
                        } else if let asks, !asks.options.isEmpty {
                            ChoiceButtons(choices: ReplyChoices(options: asks.options), answer: answer)
                        } else {
                            let simple = YesNo.options(shown, given: session.question?.options ?? [])
                            if !simple.isEmpty {
                                ChoiceButtons(choices: ReplyChoices(options: simple.map { ChoiceOption(label: $0) }), answer: answer)
                            }
                        }
                        ownAnswer
                    }
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Brand.attention.opacity(0.08), in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Brand.attention.opacity(0.35), lineWidth: 1))
        .disabled(dismissing)
        .task(id: "\(session.id)#\(session.updated)") { await load() }
    }

    /// A box for an answer of one's own, under the options or alone for a question in prose.
    private var ownAnswer: some View {
        HStack(alignment: .bottom, spacing: 8) {
            TextField("Your answer", text: $own, axis: .vertical)
                .lineLimit(1...3)
                .textFieldStyle(.roundedBorder)
                .submitLabel(.send)
                .onSubmit(sendOwn)
            Button(action: sendOwn) { Image(icon: "arrow.up.circle.fill").font(.title2) }
                .disabled(own.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .accessibilityLabel("Send your answer")
        }
    }

    private func sendOwn() {
        let t = own.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        own = ""
        answer(t)
    }

    private var source: String {
        [session.factoryText.map { "Factory: \($0)" } ?? (session.ask ? "Question" : session.space.prefix(1).uppercased() + session.space.dropFirst()),
         session.updatedDate.map { MessageTimes.label($0) } ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// The reply the session waits on: at `asking` when the Mac says, else its latest reply. A tracker ask needs none.
    private func load() async {
        guard session.trackerAsk == nil else { return }
        let since = max(0, session.asking ?? (session.count - 4))
        guard let r = try? await app.call("session.get", jsonOf(("id", session.id), ("since", since))) else { return }
        let items = r.objects("items").enumerated().map { ChatItem.parse($0.element, id: since + $0.offset) }
        let pick = session.asking.flatMap { a in items.first { $0.id == a && $0.role == "assistant" } }
            ?? items.last { $0.role == "assistant" && $0.from == nil }
        reply = pick.map { ($0.id, $0) }
    }

    private func dismiss() {
        dismissing = true
        Task {
            do {
                try await app.dismissQuestion(session: session.id)
                withAnimation { gone = session.updated }
                app.bumpRefresh()
            } catch {
                if !SessionArchive.shared.goneIf(session.id, error) { app.notSent(error) }
            }
            dismissing = false
        }
    }

    private func answer(_ text: String) {
        answering = text
        Task {
            do {
                _ = try await app.call("session.send", jsonOf(("id", session.id), ("text", text)))
                withAnimation { gone = session.updated }
                app.bumpRefresh()
            } catch {
                if !SessionArchive.shared.goneIf(session.id, error) { app.notSent(error) }
            }
            answering = nil
        }
    }
}
