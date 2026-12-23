import MindWheelCore
import SwiftUI

/// A message that comes up from the bottom for a while: what it says, and what tapping its action or close does.
struct Snack {
    let id: String
    let text: String
    var error = false
    var action: String?
    var onAction: (() -> Void)?
    let onDismiss: () -> Void
}

/// The one snack on screen: how a restart or start of MindWheel asked from the phone went, else the app's latest
/// notice (`AppModel.notice`: an error, a reached limit, a result). It goes by itself after `SnackTiming`, or with its
/// close button. `connection`: whether restarts and starts are said here too (not in sheets, which only say notices).
struct SnackbarHost: View {
    @Environment(AppModel.self) private var app
    var connection = true
    var go: (Route) -> Void = { _ in }

    /// The snack whose whole text shows, after a tap on a long one.
    @State private var expanded: String?

    var body: some View {
        let snack = current
        let open = snack != nil && expanded == snack?.id
        VStack(spacing: 0) {
            if let snack {
                SnackCard(snack: snack, expanded: open) { expanded = open ? nil : snack.id }
                    .id(snack.id)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .frame(maxWidth: .infinity)
        .animation(.easeInOut(duration: 0.24), value: snack?.id)
        // Every snack goes by itself, one with an action too; showing all of a long one gives it the time to read that.
        .task(id: "\(snack?.id ?? "")#\(open)") {
            guard let snack else { return }
            try? await Task.sleep(for: .seconds(SnackTiming.seconds(text: snack.text, error: snack.error, hasAction: snack.action != nil,
                                                                    expanded: open)))
            if !Task.isCancelled { snack.onDismiss() }
        }
    }

    private var current: Snack? {
        let c = app.connection
        if connection {
            switch c.restart {
            case let .unsaved(m, reason):
                return Snack(id: "restart-unsaved-\(m)-\(reason)",
                             text: "\(m) didn't restart: \(ConnectionStatusBanner.trimmed(reason)). Restarting anyway loses those changes.",
                             action: "Restart anyway", onAction: { c.restartMac(force: true) }, onDismiss: { c.dismissRestart() })
            case let .failed(m, message):
                return Snack(id: "restart-failed-\(m)-\(message)", text: message, error: true, onDismiss: { c.dismissRestart() })
            case let .done(m):
                return Snack(id: "restart-done-\(m)", text: "MindWheel restarted on \(m).", onDismiss: { c.dismissRestart() })
            default:
                break
            }
            if case let .failed(m, result) = c.launch, !c.state.isConnected {
                return Snack(id: "launch-failed-\(m)", text: result.message(m), error: true, onDismiss: { c.dismissLaunch() })
            }
        }
        guard let n = app.notice else { return nil }
        let follow: (() -> Void)? = n.route.map { r in { app.dismissNotice(); go(r) } }
        return Snack(id: n.id.uuidString, text: n.text, error: n.error, action: follow == nil ? nil : n.action, onAction: follow,
                     onDismiss: { app.dismissNotice() })
    }
}

/// Two lines at most; a tap on a longer one shows all of it, and another folds it again.
private struct SnackCard: View {
    let snack: Snack
    let expanded: Bool
    let toggle: () -> Void

    var body: some View {
        let long = SnackText.isLong(snack.text)
        HStack(alignment: .center, spacing: 12) {
            Image(icon: snack.error ? "exclamationmark.circle" : "info.circle")
                .foregroundStyle(snack.error ? Brand.error : Brand.accent)
                .accessibilityHidden(true)
            Text(snack.text)
                .font(.subheadline)
                .lineLimit(expanded ? nil : 2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .contentShape(Rectangle())
                .onTapGesture { if long { toggle() } }
                .accessibilityAction(named: expanded ? "Show less" : "Show all") { if long { toggle() } }
            if let a = snack.action, let run = snack.onAction {
                Button(a, action: run)
                    .buttonStyle(.borderless)
                    .fontWeight(.semibold)
            }
            Button(action: snack.onDismiss) { Image(icon: "xmark") }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .accessibilityLabel("Close")
        }
        .padding(.leading, 16)
        .padding(.trailing, 14)
        .padding(.vertical, 12)
        .barGlass(RoundedRectangle(cornerRadius: 18, style: .continuous), tint: snack.error ? Brand.error : nil)
        .frame(maxWidth: 560)
        .padding(.horizontal, 12)
        .accessibilityElement(children: .contain)
    }
}
