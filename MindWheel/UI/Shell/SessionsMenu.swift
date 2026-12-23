import MindWheelCore
import SwiftUI

/// The icon of the button that opens the sessions menu: two lines, the lower one shorter, as in Claude's app. Drawn
/// on the set's 24-unit grid.
struct SidebarIcon: Shape {
    func path(in rect: CGRect) -> Path {
        let s = min(rect.width, rect.height) / 24
        let x = rect.midX - 12 * s
        let y = rect.midY - 12 * s
        var p = Path()
        p.move(to: CGPoint(x: x + 4.25 * s, y: y + 8.25 * s))
        p.addLine(to: CGPoint(x: x + 19.75 * s, y: y + 8.25 * s))
        p.move(to: CGPoint(x: x + 4.25 * s, y: y + 15.75 * s))
        p.addLine(to: CGPoint(x: x + 13.25 * s, y: y + 15.75 * s))
        return p
    }
}

/// The top bar's first button, on a tab's root (deeper, back takes its place): the sessions menu, with how many of
/// the mode's sessions wait for the user.
struct SessionsMenuButton: View {
    @Environment(AppModel.self) private var app
    let mode: Mode
    let open: () -> Void

    var body: some View {
        let waiting = TabBadges.sessions(mode, sections: app.structure.sections(mode))
        Button(action: open) {
            SidebarIcon()
                .stroke(style: StrokeStyle(lineWidth: 1.75, lineCap: .round))
                .frame(width: 24, height: 24)
                .overlay(alignment: .topTrailing) {
                    if waiting > 0 { AttentionBadge(count: waiting).scaleEffect(0.82).offset(x: 10, y: -6) }
                }
        }
        .accessibilityLabel(waiting > 0 ? "Sessions, \(TabBadges.text(waiting)) waiting for you" : "Sessions")
    }
}

/// The sessions of the mode the user is in, from the left, over whatever screen is open: what needs them, what works,
/// the latest, then all of them as Sessions lists them. A new session from its header; opening one closes it, as do a
/// tap beside it and a swipe to the left. Its list is made the first time it opens and kept, so it opens at once after
/// that.
struct SessionsMenu: View {
    @Environment(Navigator.self) private var navigator
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let mode: Mode
    @State private var made = false
    @State private var drag: CGFloat = 0

    var body: some View {
        let open = navigator.sessionsOpen
        GeometryReader { geo in
            let width = min(geo.size.width * 0.88, 380)
            ZStack(alignment: .leading) {
                if open {
                    Color.black.opacity(0.28)
                        .ignoresSafeArea()
                        .contentShape(Rectangle())
                        .onTapGesture { navigator.closeSessions() }
                        .gesture(closing(width))
                        .transition(.opacity)
                        .accessibilityLabel("Close sessions")
                        .accessibilityAddTraits(.isButton)
                }
                panel
                    .frame(width: width)
                    .frame(maxHeight: .infinity)
                    .background {
                        ModeBackdrop(mode: mode)
                            .ignoresSafeArea()
                            .shadow(color: .black.opacity(open ? 0.22 : 0), radius: 24, x: 6)
                    }
                    .offset(x: open ? min(0, drag) : -(width + 32))
                    .simultaneousGesture(closing(width))
                    .accessibilityHidden(!open)
            }
        }
        .allowsHitTesting(open)
        .animation(reduceMotion ? .easeInOut(duration: 0.2) : .spring(response: 0.34, dampingFraction: 0.9), value: open)
        .animation(.interactiveSpring, value: drag)
        .onChange(of: open, initial: true) { _, now in
            if now { made = true }
            drag = 0
        }
    }

    private var go: (Route) -> Void {
        { r in
            navigator.closeSessions()
            navigator.go(r)
        }
    }

    private var panel: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 0) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Sessions").font(Typeface.heading(22, relativeTo: .title2)).accessibilityAddTraits(.isHeader)
                    Text(mode.title).font(.subheadline.weight(.medium)).foregroundStyle(Brand.accent(mode))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Button { go(.newSession(space: mode.rawValue, ask: false)) } label: {
                    Image(glyph: .newSession).imageScale(.large).frame(width: 44, height: 44)
                }
                .accessibilityLabel("New \(mode.title) session")
                Button { navigator.closeSessions() } label: {
                    Image(glyph: .close).imageScale(.large).frame(width: 44, height: 44)
                }
                .accessibilityLabel("Close sessions")
            }
            .padding(.leading, 20)
            .padding(.trailing, 6)
            .padding(.top, 8)
            .padding(.bottom, 4)
            if made {
                SessionsView(space: mode.rawValue)
                    .scrollContentBackground(.hidden)
                    .environment(\.navigate, go)
            } else {
                Spacer(minLength: 0)
            }
        }
        .labelStyle(.titleAndIcon)
        .tint(Brand.accent(mode))
        .environment(\.modeFill, Brand.fill(mode))
    }

    /// A swipe to the left closes the menu; up and down are the list's.
    private func closing(_ width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 16)
            .onChanged { v in
                guard abs(v.translation.width) > abs(v.translation.height) else { return }
                drag = min(0, v.translation.width)
            }
            .onEnded { v in
                let sideways = abs(v.translation.width) > abs(v.translation.height)
                if sideways && (v.translation.width < -width * 0.3 || v.predictedEndTranslation.width < -width * 0.5) {
                    navigator.closeSessions()
                }
                drag = 0
            }
    }
}
