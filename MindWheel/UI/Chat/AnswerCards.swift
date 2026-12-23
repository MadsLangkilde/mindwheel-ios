import MindWheelCore
import SwiftUI

/// A question to answer here: its text, its options as buttons (Yes and No for a yes-or-no question), and a box for an
/// answer of one's own. What a "needs you" opens onto when nothing else on the screen answers it.
struct QuestionAnswerCard: View {
    let text: String
    let options: [String]
    var title = "It waits for you"
    var enabled = true
    let answer: (String) -> Void
    @State private var own = ""
    @FocusState private var typing: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(title, icon: "questionmark.bubble").font(.caption.weight(.semibold)).foregroundStyle(Brand.attention)
            FoldedQuestion(text: text).font(.subheadline)
            if !options.isEmpty {
                FlowLayout {
                    ForEach(Array(options.enumerated()), id: \.offset) { i, o in
                        if i == 0 {
                            Button(o) { answer(o) }.buttonStyle(.borderedProminent)
                        } else {
                            Button(o) { answer(o) }.buttonStyle(.bordered)
                        }
                    }
                }
            }
            HStack(alignment: .bottom, spacing: 8) {
                TextField(options.isEmpty ? "Your answer" : "Or your own answer", text: $own, axis: .vertical)
                    .lineLimit(1...4)
                    .textFieldStyle(.roundedBorder)
                    .focused($typing)
                    .submitLabel(.send)
                    .onSubmit(sendOwn)
                Button(action: sendOwn) { Image(icon: "arrow.up.circle.fill").font(.title2) }
                    .disabled(own.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityLabel("Send your answer")
            }
        }
        .disabled(!enabled)
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Brand.attention.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Brand.attention.opacity(0.3), lineWidth: 1))
    }

    private func sendOwn() {
        let t = own.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        own = ""
        typing = false
        answer(t)
    }
}

/// A session asks whether to move its work item on the board (`trackerAsk`), laid out calmly: "Move #N on the board?"
/// with an X that closes it, the item and what happened, then Move to <column> (or Set to <state>), Another column or
/// state…, Leave It, and a small Remember row. Answered with the `session.tracker` action.
struct TrackerAskCard: View {
    @Environment(AppModel.self) private var app
    @Environment(\.modeFill) private var fill
    let session: String
    let ask: TrackerAsk
    var answered: () async -> Void = {}
    @State private var choice = 0
    @State private var working: String?
    @State private var other = ""
    @State private var typingOther = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 8) {
                Image(icon: "rectangle.3.group").font(.subheadline).foregroundStyle(fill)
                Text(ask.header).font(Typeface.heading(15, relativeTo: .subheadline))
                Spacer(minLength: 4)
                Button { send(nil, dismiss: true) } label: {
                    Image(icon: "xmark").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                        .frame(width: 32, height: 32).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(working != nil)
                .accessibilityLabel("Close without moving")
            }
            VStack(alignment: .leading, spacing: 3) {
                if !ask.title.isEmpty { Text(ask.title).font(.subheadline.weight(.medium)).lineLimit(2).fixedSize(horizontal: false, vertical: true) }
                if !ask.context.isEmpty { Text(ask.context).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                Text(ask.happened).font(.caption).foregroundStyle(.secondary)
                if let r = ask.reason { Text(r).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(ask.question)
            if let working {
                HStack(spacing: 6) { ProgressView().controlSize(.small); Text(working).font(.footnote).foregroundStyle(.secondary) }
            } else {
                FlowLayout(spacing: 8) {
                    if let p = ask.primary {
                        Button { send(p) } label: { Text(ask.title(p)).multilineTextAlignment(.leading) }.buttonStyle(.borderedProminent)
                    }
                    if ask.otherColumns.isEmpty && ask.otherStates.isEmpty {
                        Button("Another column or state…") { withAnimation(.mindwheel) { typingOther.toggle() } }.buttonStyle(.bordered)
                    } else {
                        Menu("Another column or state…") {
                            if !ask.otherColumns.isEmpty {
                                Section("Columns") {
                                    ForEach(ask.otherColumns.filter { $0 != ask.suggestedColumn }, id: \.self) { c in Button(ask.title(.column(c))) { send(.column(c)) } }
                                }
                            }
                            if !ask.otherStates.isEmpty {
                                Section("States") {
                                    ForEach(ask.otherStates.filter { ask.suggestedColumn != nil || $0 != ask.suggested }, id: \.self) { st in
                                        Button(ask.title(.state(st))) { send(.state(st)) }
                                    }
                                }
                            }
                        }
                        .buttonStyle(.bordered)
                    }
                    Button("Leave It") { send(nil) }.buttonStyle(.bordered)
                }
                if typingOther {
                    HStack(spacing: 8) {
                        TextField("Column or state on the board", text: $other).textFieldStyle(.roundedBorder).onSubmit { answerOther() }
                        Button("Move") { answerOther() }.disabled(other.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                    .transition(.opacity.combined(with: .move(edge: .top)))
                }
                if ask.rememberChoices.count > 1 {
                    FlowLayout(spacing: 6) {
                        Text("Remember:").font(.caption).foregroundStyle(.secondary).padding(.vertical, 5)
                        ForEach(Array(ask.rememberChoices.enumerated()), id: \.offset) { i, t in
                            Button { choice = i } label: {
                                Label(t, icon: choice == i ? "checkmark.circle.fill" : "circle")
                                    .font(.caption)
                                    .multilineTextAlignment(.leading)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .tint(choice == i ? fill : nil)
                            .accessibilityAddTraits(choice == i ? .isSelected : [])
                        }
                    }
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(fill.opacity(0.06), in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(fill.opacity(0.25), lineWidth: 1))
    }

    private func answerOther() {
        let s = other.trimmingCharacters(in: .whitespaces)
        guard !s.isEmpty else { return }
        send(ask.columns.contains { $0.name.caseInsensitiveCompare(s) == .orderedSame } ? .column(s) : .state(s))
    }

    private func send(_ target: TrackerAsk.Target?, dismiss: Bool = false) {
        switch target {
        case .column(let c): working = "Moving it to \(c)…"
        case .state(let st): working = "Setting it to \(st)…"
        case nil: working = dismiss ? "Closing…" : "Leaving it where it is…"
        }
        Task {
            do {
                let params = dismiss ? TrackerAsk.dismiss(session: session) : TrackerAsk.params(session: session, target: target, choice: choice, ask: ask)
                let o = try await app.runAction("session.tracker", params)
                if o.ok {
                    await answered()
                    app.bumpRefresh()
                } else {
                    app.problem(o.speech.isEmpty ? "The board wasn't changed." : o.speech)
                }
            } catch {
                app.notSent(error)
            }
            working = nil
        }
    }
}

/// A green dot that breathes gently (about 1.6 s a breath) while something runs; still with reduced motion.
struct PulsingDot: View {
    var color: Color = Brand.running
    var size: CGFloat = 8
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var on = false

    var body: some View {
        ZStack {
            Circle().fill(color.opacity(0.35)).frame(width: size, height: size)
                .scaleEffect(on ? 2.2 : 1).opacity(on ? 0 : 0.8)
            Circle().fill(color).frame(width: size, height: size)
                .shadow(color: color.opacity(on ? 0.9 : 0.4), radius: on ? 5 : 2)
        }
        .frame(width: size * 2.4, height: size * 2.4)
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 1.6).repeatForever(autoreverses: false)) { on = true }
        }
        .accessibilityHidden(true)
    }
}

extension Animation {
    /// Things appearing, leaving and moving: a subtle spring, or a short fade with reduced motion.
    static func motion(_ reduce: Bool) -> Animation {
        reduce ? .easeInOut(duration: 0.15) : .spring(response: 0.35, dampingFraction: 0.86)
    }
}

extension AnyTransition {
    /// A card coming in from below and collapsing away when it is answered.
    static var card: AnyTransition {
        .asymmetric(insertion: .move(edge: .bottom).combined(with: .opacity),
                    removal: .scale(scale: 0.96, anchor: .top).combined(with: .opacity))
    }
}
