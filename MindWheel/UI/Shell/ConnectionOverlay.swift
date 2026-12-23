import MindWheelCore
import SwiftUI

/// While the Mac has been gone a while: a full-screen message over the screen, with large centred text, the pulse and
/// the buttons. Everything under it stays exactly as it was (scroll, edit mode, text, sheets): its own buttons take
/// taps, nothing reaches the screen beneath, and back and the swipe back wait. It fades away when the Mac is back.
/// What the user asks for shows at once: Retry says "Trying…" until that try is over (`TryFeedback`), then that it
/// got no answer; starting and restarting MindWheel show a spinner, and the buttons wait; what failed is said in the
/// card.
struct ConnectionOverlay: View {
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme
    @State private var why = false
    @State private var feedback = TryFeedback()
    @State private var now = Date()

    private struct Tick: Equatable {
        let feedback: TryFeedback
        let tries: Int
    }

    var body: some View {
        let c = app.connection
        ZStack {
            if app.overlay.shown {
                ZStack {
                    Rectangle()
                        .fill(Brand.background.opacity(scheme == .dark ? 0.9 : 0.92))
                        .background(.ultraThinMaterial)
                        .ignoresSafeArea()
                        .contentShape(Rectangle())
                        .onTapGesture {}
                        .accessibilityHidden(true)
                    ScrollView {
                        message
                            .padding(.horizontal, 32)
                            .frame(maxWidth: 420)
                            .frame(maxWidth: .infinity)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    .defaultScrollAnchor(.center)
                }
                .transition(.opacity)
            }
        }
        .animation(reduceMotion ? .easeInOut(duration: 0.2) : .easeInOut(duration: 0.26), value: app.overlay.shown)
        .task(id: Tick(feedback: feedback, tries: c.tries)) { await followTry() }
        .onChange(of: c.state.isConnected) { _, connected in if connected { feedback = TryFeedback() } }
    }

    private var mac: String { app.connection.state.macName ?? app.connection.pairedMacName ?? "the Mac" }

    private var problem: ConnectionProblem? {
        switch app.connection.state {
        case let .reconnecting(_, p, _, _, _), let .unreachable(_, p, _, _): return p
        default: return nil
        }
    }

    private var text: OverlayText {
        let c = app.connection
        return OverlayText.of(c.state, mac: mac, switching: c.switching, restart: c.restart, launch: c.launch,
                              canStart: canStartMindWheel(c.active, c.state), canRestart: canRestartMindWheel(c.active, c.state),
                              everConnected: app.connectedOnce, trying: feedback.trying(at: now, tries: c.tries),
                              triedJustNow: feedback.saysNoAnswer(at: now))
    }

    /// Keeps "Trying…" and "Tried just now" in step with the clock and the connection's tries.
    private func followTry() async {
        while !Task.isCancelled {
            guard let wait = feedback.nextChange(at: Date(), tries: app.connection.tries) else { return }
            if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
            if Task.isCancelled { return }
            let at = Date()
            now = at
            if feedback.isOver(at: at, tries: app.connection.tries) { feedback = feedback.ended(at: at) }
        }
    }

    private func retry() {
        let at = Date()
        now = at
        feedback = feedback.tapped(at: at, tries: app.connection.tries)
        app.connection.connectNow()
    }

    private var message: some View {
        let c = app.connection
        let t = text
        return VStack(spacing: 16) {
            if t.busy {
                ProgressView()
                    .controlSize(.large)
                    .tint(Brand.accent(app.mode))
                    .frame(width: 80, height: 80)
            } else {
                Pulse(color: Brand.accent(app.mode))
            }
            if let m = c.active, let title = m.title {
                Text([title, MacChoice.whoLine(name: title, owner: m.owner, machine: nil)].compactMap { $0 }.joined(separator: " · "))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Brand.accent(app.mode))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(t.title)
                .font(Typeface.heading(28, relativeTo: .title))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            if let d = t.detail {
                if let p = problem, !t.busy {
                    Button { withAnimation(.mindwheel) { why.toggle() } } label: {
                        Text(d).font(.body).foregroundStyle(.secondary).multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .buttonStyle(.plain)
                    if why {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(p.tips(mac), id: \.self) { Text("• \($0)").font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                        }
                    }
                } else {
                    Text(d).font(.body).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if let n = t.note {
                Text(n).font(.body).foregroundStyle(Brand.error).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            VStack(spacing: 10) {
                if t.start {
                    Button { c.startMac() } label: { Text("Start MindWheel").frame(maxWidth: .infinity) }
                        .buttonStyle(.borderedProminent)
                        .disabled(t.busy)
                }
                if t.restart {
                    RestartMindWheelButton(short: true, prominent: !t.start).disabled(t.busy)
                }
                if t.start || t.restart {
                    Button(action: retry) { Text(t.busy ? "Trying…" : "Retry now").frame(maxWidth: .infinity) }
                        .buttonStyle(.bordered)
                        .disabled(t.busy)
                } else {
                    Button(action: retry) { Text(t.busy ? "Trying…" : "Retry now").frame(maxWidth: .infinity) }
                        .buttonStyle(.borderedProminent)
                        .disabled(t.busy)
                }
                Button { app.showingMacPicker = true } label: { Text("Choose another MindWheel").frame(maxWidth: .infinity) }
                    .buttonStyle(.borderless)
            }
            .controlSize(.large)
            .padding(.top, 12)
            Label("Your changes are kept", icon: "checkmark.shield")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .tint(Brand.accent(app.mode))
        .padding(.vertical, 40)
        .animation(.easeInOut(duration: 0.2), value: t)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
    }
}

/// A calm ring that breathes while it reconnects.
private struct Pulse: View {
    let color: Color
    @State private var on = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            Circle().fill(color.opacity(0.18)).frame(width: 72, height: 72)
                .scaleEffect(on ? 1 : 0.35).opacity(on ? 0 : 0.9)
            Circle().stroke(color.opacity(0.35), lineWidth: 2).frame(width: 52, height: 52)
                .scaleEffect(on ? 1.35 : 0.8).opacity(on ? 0 : 1)
            Circle().fill(color).frame(width: 16, height: 16).shadow(color: color.opacity(0.8), radius: 8)
        }
        .frame(width: 80, height: 80)
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeOut(duration: 1.6).repeatForever(autoreverses: false)) { on = true }
        }
        .accessibilityHidden(true)
    }
}
