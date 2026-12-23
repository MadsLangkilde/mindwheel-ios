import MindWheelCore
import SwiftUI

/// The connection, said plainly, when it isn't fine: switching instances, restarting or starting MindWheel on the Mac,
/// MindWheel closed there, or the Mac out of reach. In Settings → Connection; with `onlyRestart`, just what came of a
/// restart.
struct ConnectionStatusBanner: View {
    var onlyRestart = false
    @Environment(AppModel.self) private var app
    @State private var now = Date()

    var body: some View {
        content
            .task(id: retryAt) {
                while retryAt != nil {
                    now = Date()
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                }
            }
    }

    private var retryAt: Date? {
        switch app.connection.state {
        case .reconnecting(_, _, _, let at, _), .unreachable(_, _, _, let at): return at
        default: return nil
        }
    }

    private var mac: String { app.connection.state.macName ?? app.connection.pairedMacName ?? "the Mac" }

    @ViewBuilder private var content: some View {
        let c = app.connection
        if onlyRestart {
            restartNotice
        } else if let s = c.switching {
            bar { ProgressLine(text: "Switching to \(s.name): MindWheel restarts on \(mac), and the phone reconnects by itself.") }
        } else if case .asking(let m) = c.restart {
            bar { ProgressLine(text: "Asking \(m) to restart MindWheel…") }
        } else if case .restarting(let m, _) = c.restart {
            bar { ProgressLine(text: "Restarting MindWheel on \(m). The phone reconnects by itself…") }
        } else {
            VStack(spacing: 0) {
                restartNotice
                if !c.state.isConnected { notConnected }
            }
        }
    }

    @ViewBuilder private var restartNotice: some View {
        switch app.connection.restart {
        case let .unsaved(m, reason):
            line(text: "MindWheel on \(m) didn't restart: \(Self.trimmed(reason)). Restarting anyway loses those changes.", error: false,
                 action: "Restart anyway", run: { app.connection.restartMac(force: true) }, close: app.connection.dismissRestart)
        case let .failed(_, message):
            line(text: message, error: true, close: app.connection.dismissRestart)
        case let .done(m):
            line(text: "MindWheel restarted on \(m).", error: false, close: app.connection.dismissRestart)
        default:
            EmptyView()
        }
    }

    @ViewBuilder private var notConnected: some View {
        switch app.connection.launch {
        case .asking(let m):
            bar { ProgressLine(text: "Starting MindWheel on \(m)…") }
        case let .starting(m, wasRunning, _):
            bar { ProgressLine(text: wasRunning ? "MindWheel is running on \(m). Connecting…" : "Starting MindWheel on \(m). It takes a few seconds…") }
        case let .failed(m, result):
            line(text: result.message(m), error: true, close: app.connection.dismissLaunch)
            state
        case .idle:
            state
        }
    }

    @ViewBuilder private var state: some View {
        switch app.connection.state {
        case let .connecting(m, _, attempt, was):
            bar { ProgressLine(text: attempt == 0 && !was ? "Connecting to \(m)…" : attempt == 0 ? "Reconnecting to \(m)…" : "Trying \(m) again…") }
        case let .reconnecting(m, p, _, at, _):
            let left = max(0, Int(at.timeIntervalSince(now).rounded(.up)))
            let stuck = canRestartMindWheel(app.connection.active, app.connection.state)
            line(text: p.message(m) + (left > 0 ? " Retrying in \(left)s." : " Retrying…"), error: false,
                 action: stuck ? "Restart MindWheel" : "Retry now", run: { stuck ? app.connection.restartMac() : app.connection.retryNow() })
        case let .unreachable(m, p, _, at):
            bar { UnreachableCard(mac: m, problem: p, retryAt: at, now: now) }
        case let .macClosed(m, canStart, declined, notAnswering):
            bar { MacClosedCard(mac: m, canStart: canStart, declined: declined, notAnswering: notAnswering) }
        default:
            EmptyView()
        }
    }

    static func trimmed(_ reason: String) -> String {
        var r = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        if r.hasSuffix(".") { r.removeLast() }
        return r
    }

    private func bar<C: View>(@ViewBuilder _ c: () -> C) -> some View {
        c()
            .font(.subheadline)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(.bar)
    }

    private func line(text: String, error: Bool, action: String? = nil, run: (() -> Void)? = nil, close: (() -> Void)? = nil) -> some View {
        bar {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(icon: error ? "exclamationmark.circle" : "info.circle").foregroundStyle(error ? Brand.error : .secondary)
                VStack(alignment: .leading, spacing: 6) {
                    Text(text).fixedSize(horizontal: false, vertical: true)
                    if let action, let run { Button(action, action: run).buttonStyle(.bordered) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if let close {
                    Button(action: close) { Image(icon: "xmark") }
                        .buttonStyle(.borderless)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("Dismiss")
                }
            }
        }
    }
}

struct ProgressLine: View {
    let text: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            ProgressView().controlSize(.small)
            Text(text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The Mac can't be reached: why, what to try, and starting or restarting MindWheel there when the Mac allows it.
struct UnreachableCard: View {
    @Environment(AppModel.self) private var app
    let mac: String
    let problem: ConnectionProblem
    let retryAt: Date
    let now: Date
    @State private var open = true

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button { open.toggle() } label: {
                HStack {
                    Label("Can't reach \(mac)", icon: "wifi.exclamationmark").font(.headline).foregroundStyle(Brand.error)
                    Spacer(minLength: 8)
                    Text(open ? "Less" : "Why?").font(.subheadline.weight(.medium))
                    Image(icon: open ? "chevron.up" : "chevron.down").imageScale(.small)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Text(problem.message(mac)).fixedSize(horizontal: false, vertical: true)
            if open {
                ForEach(problem.tips(mac), id: \.self) { Text("• \($0)").font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            }
            ButtonRow {
                if canRestartMindWheel(app.connection.active, app.connection.state) { RestartMindWheelButton(prominent: true) }
                StartMindWheelButton()
                Button("Retry") { app.connection.retryNow() }
            }
            let left = Int(retryAt.timeIntervalSince(now).rounded(.up))
            if left > 0 { Text("Trying again in \(left)s").font(.footnote).foregroundStyle(.secondary) }
        }
    }
}

/// MindWheel is closed on the Mac: not an error. First it asks whether to start it there; after "Not now" it is a plain
/// disconnected state, with starting it and connecting (for when it was opened by hand) still at hand.
struct MacClosedCard: View {
    @Environment(AppModel.self) private var app
    let mac: String
    let canStart: Bool
    let declined: Bool
    let notAnswering: Bool

    var body: some View {
        let asking: Bool = { if case .asking = app.connection.launch { return true }; return false }()
        let stuck = notAnswering && canStart
        VStack(alignment: .leading, spacing: 4) {
            Text(stuck ? "MindWheel doesn't answer on \(mac)" : declined || !canStart ? "Not connected to \(mac)" : "MindWheel is closed on \(mac)")
                .font(.headline)
            Text(stuck ? "It may be stuck, or closed. Restart it from here, or quit it on \(mac) and open it again."
                 : !canStart ? "MindWheel isn't running there. Open it on \(mac), and the phone connects by itself."
                 : declined ? "MindWheel is closed there. Start it from here, or open it on \(mac) and the phone connects by itself."
                 : "Start it on \(mac) from here?")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            ButtonRow {
                if stuck {
                    RestartMindWheelButton(short: true, prominent: true)
                    Button(asking ? "Starting…" : "Start MindWheel") { app.connection.startMac() }.disabled(asking)
                    Button("Connect") { app.connection.connectNow() }
                } else if canStart {
                    Button(asking ? "Starting…" : "Start MindWheel") { app.connection.startMac() }
                        .buttonStyle(.borderedProminent)
                        .disabled(asking)
                    if !declined { Button("Not now") { app.connection.declineStart() }.disabled(asking) }
                }
                if !stuck && (declined || !canStart) { Button("Connect") { app.connection.connectNow() } }
            }
            .padding(.top, 6)
        }
    }
}

/// "Start MindWheel on <Mac>", when the phone can't reach the Mac and the Mac said it has a launcher.
struct StartMindWheelButton: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        if let mac = app.connection.active, canStartMindWheel(mac, app.connection.state) {
            let launch = app.connection.launch
            let asking: Bool = { if case .asking = launch { return true }; return false }()
            Button(asking ? "Asking \(mac.macName)…" : "Start MindWheel on \(mac.macName)") { app.connection.startMac() }
                .disabled(launch.busy)
        }
    }
}
