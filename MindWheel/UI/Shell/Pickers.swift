import MindWheelCore
import SwiftUI

/// A session in a short list (the top of Sessions): its title (two lines at most) and what it is doing.
struct SessionNowRow: View {
    let session: SessionInfo
    let open: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Circle()
                    .fill(session.needsYou ? Brand.attention : session.working ? Brand.running : Color.secondary.opacity(0.45))
                    .frame(width: 8, height: 8)
                    .frame(width: 24)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        if session.incognito { Image(icon: "eye.slash").imageScale(.small).accessibilityLabel("Incognito") }
                        Text(session.title)
                            .font(.subheadline.weight(session.needsYou ? .semibold : .regular))
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }
                    Text(RecentSessions.stateLine(session)).font(.caption).lineLimit(1)
                        .foregroundStyle(session.needsYou ? Brand.attention : session.canBeArchived ? Brand.teal : .secondary)
                }
                Spacer(minLength: 0)
            }
            .foregroundStyle(open ? Brand.teal : .primary)
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
            .frame(minHeight: 48)
            .background(open ? Brand.teal.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 24))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(session.title + (session.needsYou ? ", needs you" : ""))
    }
}

/// Each limit window's title, how full it is, and when it resets; then when that was reported.
struct UsageSummary: View {
    let usage: Usage

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if usage.windows.isEmpty {
                Text("Nothing reported yet: it shows after \(usage.brain)'s next turn in any session.").font(.footnote).foregroundStyle(.secondary)
            } else {
                ForEach(usage.windows) { w in
                    let tone = w.nearlyFull ? Brand.waiting : Brand.teal
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(w.title).font(.subheadline)
                            Spacer()
                            Text(w.percent.map { "\($0)%" } ?? "–").font(.subheadline.weight(.semibold)).foregroundStyle(w.nearlyFull ? tone : .primary)
                        }
                        ProgressView(value: Double(min(max(w.percent ?? 0, 0), 100)), total: 100).tint(tone)
                        if let r = w.resetsAt {
                            Text("Resets \(TimeText.at(r))").font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
                if let c = usage.checked {
                    Text("As reported at \(TimeText.at(c)).").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
}

/// A row that opens a menu: the current project or Mac. Its text wraps rather than being cut off.
private struct PickerRowLabel: View {
    let symbol: String
    let heading: String
    let value: String
    var detail: String?
    /// Half of a row: the value only, beside the other picker.
    var compact = false

    var body: some View {
        if compact {
            HStack(spacing: 4) {
                Image(icon: symbol).imageScale(.small).foregroundStyle(.secondary)
                Text(value).font(.subheadline.weight(.medium)).foregroundStyle(.primary).lineLimit(2).multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                Image(icon: "chevron.up.chevron.down").imageScale(.small).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
            .contentShape(Rectangle())
        } else {
            full
        }
    }

    private var full: some View {
        HStack(spacing: 12) {
            Image(icon: symbol).foregroundStyle(.secondary).frame(width: 24)
            VStack(alignment: .leading, spacing: 1) {
                Text(heading).font(.caption).foregroundStyle(.secondary)
                Text(value).font(.subheadline.weight(.medium)).foregroundStyle(.primary)
                if let detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
            }
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Image(icon: "chevron.up.chevron.down").imageScale(.small).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .frame(minHeight: 56)
        .contentShape(Rectangle())
    }
}

/// The phone's own project and scope on this Mac, by project with the project-wide scope first. With "Switch the Mac
/// too" a pick also makes it the Mac's current one.
struct ScopePicker: View {
    @Environment(AppModel.self) private var app
    var compact = false
    let go: (Route) -> Void

    var body: some View {
        let scopes = app.scopes
        if !scopes.isEmpty || app.currentScope != nil {
            let label = scopes.first { $0.id == app.currentScope }.map(Scopes.label) ?? app.currentScope ?? "Pick a project"
            Menu {
                if scopes.isEmpty { Text("The projects show once the Mac is connected.") }
                ForEach(Scopes.grouped(scopes)) { g in
                    Section(g.title ?? "") {
                        ForEach(g.scopes) { s in
                            Button {
                                app.setScope(s.id, alsoOnMac: app.settings.alsoSwitchMac)
                            } label: {
                                let notes = [s.wide && g.title != nil ? "Whole project" : nil,
                                             s.id == app.connection.lastHello?.scope ? "Current on the Mac" : nil].compactMap { $0 }
                                if s.id == app.currentScope { Label(s.title, icon: "checkmark") } else { Text(s.title) }
                                if !notes.isEmpty { Text(notes.joined(separator: " · ")) }
                            }
                        }
                    }
                }
                Section {
                    Toggle(isOn: Binding(get: { app.settings.alsoSwitchMac }, set: { v in app.updateSettings { $0.alsoSwitchMac = v } })) {
                        Text("Switch the Mac too")
                        Text("Picking a project here also makes it the Mac's current one.")
                    }
                    if let id = app.currentScope, app.connection.lastHello != nil, id != app.connection.lastHello?.scope {
                        Button { app.setScope(id, alsoOnMac: true) } label: {
                            Label("Make \(app.currentScopeTitle) current on the Mac", icon: "laptopcomputer")
                        }
                    }
                    Button { go(.projects) } label: { Label("Manage projects…", icon: "gearshape") }
                    if let i = app.connection.lastHello?.instance {
                        Button { go(.instances) } label: {
                            Label("Instances…", icon: "square.stack.3d.up")
                            Text("Open: \(i.name)")
                        }
                    }
                }
            } label: {
                PickerRowLabel(symbol: "folder", heading: "Project", value: label, compact: compact)
            }
            .accessibilityLabel("Project: \(label). Change project")
        }
    }
}

/// The MindWheel the phone is on, beside the project on Home and More: its name, and (in full) whose it is and how it
/// is connected. Tapping opens "Which MindWheel?" to switch with one tap, add one or open someone else's.
struct MindWheelPicker: View {
    @Environment(AppModel.self) private var app
    var compact = false

    var body: some View {
        if let active = app.connection.pairings.active {
            let status = MacStatus.text(active, isActive: true, app.connection.state)
            let who = MacChoice.whoLine(active)
            Button { app.showingMacPicker = true } label: {
                PickerRowLabel(symbol: "laptopcomputer", heading: "MindWheel", value: active.shownName,
                               detail: [who, status].compactMap { $0 }.joined(separator: " · "), compact: compact)
            }
            .buttonStyle(.plain)
            .accessibilityLabel([ "MindWheel: \(active.shownName)", who, status].compactMap { $0 }.joined(separator: ", ") + ". Switch MindWheel")
        }
    }
}

enum MacStatus {
    static func text(_ mac: StoredPairing, isActive: Bool, _ state: ConnectionState) -> String {
        guard isActive else { return mac.lastHost.map { "Paired · last reached at \($0)" } ?? "Paired" }
        switch state {
        case .connected(_, let host, _): return "Connected at \(host)"
        case .connecting: return "Connecting…"
        case .reconnecting: return "Reconnecting…"
        case .unreachable: return "Can't reach it right now"
        case .unauthorized: return "Needs pairing again"
        case .macClosed: return "MindWheel is closed there"
        default: return "Not connected"
        }
    }
}
