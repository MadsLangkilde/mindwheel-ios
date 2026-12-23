import MindWheelCore
import SwiftUI
import UIKit

/// The tab bar: a glass capsule floating above the content, inset from the edges. The selected tab's icon turns to
/// its filled variant with a soft glow of the mode's accent, and a liquid pill slides to it: the edge in front leads
/// and the one behind follows, so it stretches as it goes and settles round. With reduced motion it simply moves.
/// A long press on it offers Edit Tab Bar (`edit`).
struct GlassTabBar: View {
    let places: [PhonePlace]
    let selected: String
    let badges: [String: Int]
    let accent: Color
    var edit: (() -> Void)?
    let select: (String) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme
    @State private var lead: CGFloat = 0
    @State private var trail: CGFloat = 1
    @State private var ready = false

    static let height: CGFloat = 64
    /// What it takes above the safe area, with its margins.
    static let space: CGFloat = 76

    var body: some View {
        let index = CGFloat(places.firstIndex { $0.id == selected } ?? 0)
        GeometryReader { g in
            let n = CGFloat(max(places.count, 1))
            let slot = (g.size.width - 12) / n
            ZStack(alignment: .leading) {
                pill
                    .frame(width: max(slot * (trail - lead) - 4, 10), height: Self.height - 14)
                    .offset(x: 6 + slot * lead + 2)
                HStack(spacing: 0) {
                    ForEach(places) { p in item(p).frame(width: slot) }
                }
                .padding(.horizontal, 6)
            }
            .frame(height: Self.height)
            .onAppear {
                lead = index
                trail = index + 1
            }
            .onChange(of: index) { old, new in move(from: old, to: new) }
        }
        .frame(height: Self.height)
        .barGlass(Capsule())
        .contentShape(.contextMenuPreview, Capsule())
        .contextMenu {
            if let edit {
                Button(action: edit) { Label("Edit Tab Bar…", icon: "more") }
            }
        }
        .frame(maxWidth: 560)
        .padding(.horizontal, 16)
        .padding(.top, 6)
        .padding(.bottom, 2)
    }

    /// The selection: a capsule of the accent, lit from the top.
    private var pill: some View {
        let dark = scheme == .dark
        return Capsule()
            .fill(LinearGradient(colors: [accent.opacity(dark ? 0.30 : 0.16), accent.opacity(dark ? 0.18 : 0.09)], startPoint: .top, endPoint: .bottom))
            .overlay {
                Capsule().strokeBorder(LinearGradient(colors: [Color.white.opacity(dark ? 0.28 : 0.9), accent.opacity(0.18)],
                                                      startPoint: .top, endPoint: .bottom), lineWidth: 1)
            }
            .shadow(color: accent.opacity(dark ? 0.35 : 0.22), radius: 10)
            .allowsHitTesting(false)
    }

    private func move(from old: CGFloat, to new: CGFloat) {
        guard !reduceMotion else {
            lead = new
            trail = new + 1
            return
        }
        let fast = Animation.spring(response: 0.28, dampingFraction: 0.78)
        let slow = Animation.spring(response: 0.5, dampingFraction: 0.72)
        if new > old {
            withAnimation(fast) { trail = new + 1 }
            withAnimation(slow) { lead = new }
        } else {
            withAnimation(fast) { lead = new }
            withAnimation(slow) { trail = new + 1 }
        }
    }

    private func item(_ p: PhonePlace) -> some View {
        let on = p.id == selected
        return Button { select(p.id) } label: {
            VStack(spacing: 3) {
                Image(icon: p.symbol, filled: on)
                    .font(.system(size: 19, weight: .regular))
                    .foregroundStyle(on ? accent : Color.primary.opacity(0.72))
                    .shadow(color: on ? accent.opacity(0.55) : .clear, radius: on ? 6 : 0)
                    .scaleEffect(on && !reduceMotion ? 1.08 : 1)
                    .frame(height: 24)
                    .overlay(alignment: .topTrailing) {
                        if let n = badges[p.id], n > 0 { AttentionBadge(count: n).scaleEffect(0.82).offset(x: 12, y: -6) }
                    }
                Text(p.tabTitle)
                    .font(.system(size: 10.5, weight: on ? .semibold : .medium))
                    .foregroundStyle(on ? accent : Color.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .animation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.7), value: on)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(p.title + ((badges[p.id] ?? 0) > 0 ? ", \(badges[p.id]!) waiting for you" : ""))
        .accessibilityAddTraits(on ? [.isSelected, .isButton] : .isButton)
    }
}

/// Whether the keyboard is up: the tab bar steps aside for it, as the system's does.
@MainActor
@Observable
final class KeyboardWatch {
    var shown = false
    @ObservationIgnored private var tokens: [NSObjectProtocol] = []

    init() {
        let c = NotificationCenter.default
        tokens.append(c.addObserver(forName: UIResponder.keyboardWillShowNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.shown = true }
        })
        tokens.append(c.addObserver(forName: UIResponder.keyboardWillHideNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.shown = false }
        })
    }
}
