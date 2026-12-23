import MindWheelCore
import Network
import SwiftUI

/// Whether a paired Mac answers on its port right now: a plain TCP knock, nothing sent, for the dots in Which
/// MindWheel?. The Mac the phone is connected to says so through the connection instead.
@MainActor
@Observable
final class MacReachability {
    enum Status { case checking, online, offline }

    private(set) var status: [String: Status] = [:]

    func check(_ macs: [StoredPairing]) {
        for m in macs {
            status[m.fingerprint] = .checking
            Task { [weak self] in
                let ok = await Self.knock(hosts: m.orderedHosts, port: m.port)
                self?.status[m.fingerprint] = ok ? .online : .offline
            }
        }
    }

    private static func knock(hosts: [String], port: Int) async -> Bool {
        for h in hosts where await knock(host: h, port: port) { return true }
        return false
    }

    private static func knock(host: String, port: Int) async -> Bool {
        guard let p = NWEndpoint.Port(rawValue: UInt16(clamping: port)) else { return false }
        let c = NWConnection(host: NWEndpoint.Host(host), port: p, using: .tcp)
        return await withCheckedContinuation { (k: CheckedContinuation<Bool, Never>) in
            let once = Once()
            c.stateUpdateHandler = { s in
                switch s {
                case .ready: once.run { k.resume(returning: true) }; c.cancel()
                case .failed, .cancelled: once.run { k.resume(returning: false) }
                case .waiting: once.run { k.resume(returning: false) }; c.cancel()
                default: break
                }
            }
            c.start(queue: .global(qos: .utility))
            DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
                once.run { k.resume(returning: false) }
                c.cancel()
            }
        }
    }

    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var done = false
        func run(_ f: () -> Void) {
            lock.lock()
            defer { lock.unlock() }
            guard !done else { return }
            done = true
            f()
        }
    }
}

/// "Which MindWheel?": the paired Macs as cards (name, whose it is and on which computer, online or not, when last
/// used; the one the phone is on says so), and "Remember this choice". One tap switches. Out of the top bar it lists
/// the other people's MindWheels joined before too. At launch with several paired, and as a sheet from the top bar or
/// the overlay.
struct MacChooser: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    /// Shown at launch, before anything connects (no Cancel).
    var atLaunch = false
    /// Opens someone else's MindWheel joined before; nil leaves them out.
    var openGuest: ((MindWheelLink) -> Void)? = nil
    @State private var reach = MacReachability()
    @State private var pairing = false
    @State private var managing = false

    var body: some View {
        let pairings = app.connection.pairings
        let macs = MacChoice.ordered(pairings)
        let selected = atLaunch ? MacChoice.preselected(pairings) : pairings.active?.fingerprint
        let shared: [MindWheelLink] = openGuest == nil ? [] : app.guests.saved.filter { g in !pairings.macs.contains { $0.isMac(g.fingerprint) } }
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 6) {
                    BrandMark(size: 34)
                    Text("Which MindWheel?").font(Typeface.heading(30, relativeTo: .largeTitle)).tracking(-0.6)
                    Text(atLaunch ? "You're paired with more than one. Pick the one to use now; you can switch any time from the top bar."
                                  : "Tap one to switch to it. Each keeps its own projects, screens and layouts.")
                        .font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                .padding(.bottom, 4)
                if !shared.isEmpty { heading("Yours") }
                ForEach(macs) { m in card(m, selected: m.fingerprint == selected) }
                if !shared.isEmpty, let openGuest {
                    heading("Shared with you").padding(.top, 6)
                    ForEach(shared) { l in guestCard(l, open: openGuest) }
                }
                Toggle(isOn: Binding(get: { app.settings.rememberMac }, set: { app.setRememberMac($0, current: selected) })) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Remember this choice").font(.subheadline.weight(.medium))
                        Text("Skip this next time, unless it can't be reached.").font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(14)
                .glass(radius: 18)
                ButtonRow {
                    Button { pairing = true } label: { Label("Add another MindWheel…", icon: "plus") }
                    if !atLaunch { Button { managing = true } label: { Label("Manage…", icon: "gearshape") } }
                }
            }
            .padding(20)
        }
        .fadingEdges()
        .background(ModeBackdrop(mode: app.mode))
        .onAppear { reach.check(macs.filter { !(pairings.isActive($0) && app.connection.state.isConnected) }) }
        .sheet(isPresented: $pairing) { NavigationStack { PairingView(firstTime: false) } }
        .sheet(isPresented: $managing) { NavigationStack { ScreenView(route: .connection) } }
        .toolbar {
            if !atLaunch { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
    }

    private func status(_ m: StoredPairing) -> (Color, String) {
        if app.connection.pairings.isActive(m) && app.connection.state.isConnected { return (Brand.done, "Online · connected") }
        switch reach.status[m.fingerprint] {
        case .online?: return (Brand.done, "Online")
        case .offline?: return (Color.secondary, "Offline")
        default: return (Color.secondary.opacity(0.5), "Checking…")
        }
    }

    private func heading(_ text: String) -> some View {
        Text(text).font(.subheadline.weight(.semibold)).foregroundStyle(Brand.accent(app.mode)).accessibilityAddTraits(.isHeader)
    }

    private func pick(_ m: StoredPairing) {
        app.chooseMac(m.fingerprint)
        if !atLaunch { dismiss() }
    }

    private func guestCard(_ l: MindWheelLink, open: @escaping (MindWheelLink) -> Void) -> some View {
        let st = app.guests.connection(id: l.id)?.state
        let color: Color = st == .admitted ? Brand.done : Color.secondary
        let who = MacChoice.whoLine(name: l.shownName, owner: l.owner, machine: l.name)
        return Button {
            dismiss()
            open(l)
        } label: {
            HStack(alignment: .center, spacing: 14) {
                Image(icon: "desktopcomputer")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .frame(width: 44, height: 44)
                    .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                VStack(alignment: .leading, spacing: 3) {
                    Text(l.shownName).font(Typeface.heading(18, relativeTo: .headline)).foregroundStyle(.primary)
                        .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                    if let who { Text(who).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.leading) }
                    HStack(spacing: 6) {
                        StatusDot(color: color, glows: st == .admitted)
                        Text(st?.title ?? "Not connected").font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.leading)
                    }
                }
                Spacer(minLength: 0)
                Image(icon: "chevron.right").foregroundStyle(.tertiary)
            }
            .padding(14)
            .contentShape(Rectangle())
            .glass(radius: 20)
        }
        .buttonStyle(.plain)
        .accessibilityLabel([l.shownName, who, st?.title ?? "Not connected"].compactMap { $0 }.joined(separator: ", "))
    }

    private func card(_ m: StoredPairing, selected: Bool) -> some View {
        let (color, text) = status(m)
        let who = MacChoice.whoLine(m)
        let onIt = !atLaunch && app.connection.pairings.isActive(m)
        return Button { pick(m) } label: {
            HStack(alignment: .center, spacing: 14) {
                Image(icon: "laptopcomputer")
                    .font(.title3)
                    .foregroundStyle(Brand.accent(app.mode))
                    .frame(width: 44, height: 44)
                    .background(Brand.accent(app.mode).opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                VStack(alignment: .leading, spacing: 3) {
                    Text(m.shownName).font(Typeface.heading(18, relativeTo: .headline)).foregroundStyle(.primary)
                        .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                    if let who { Text(who).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.leading) }
                    HStack(spacing: 6) {
                        StatusDot(color: color, glows: color == Brand.done)
                        Text(text).font(.caption).foregroundStyle(.secondary)
                    }
                    Text(MacChoice.lastUsedText(m)).font(.caption).foregroundStyle(.secondary)
                    if onIt { Text("You're on it").font(.caption.weight(.semibold)).foregroundStyle(Brand.accent(app.mode)) }
                }
                Spacer(minLength: 0)
                Image(icon: selected ? "checkmark.circle.fill" : "circle")
                    .font(.title2)
                    .foregroundStyle(selected ? Brand.accent(app.mode) : Color.secondary.opacity(0.4))
            }
            .padding(14)
            .contentShape(Rectangle())
            .glass(radius: 20, accent: Brand.accent(app.mode), glow: selected)
        }
        .buttonStyle(.plain)
        .accessibilityLabel([m.shownName, who, text, MacChoice.lastUsedText(m), onIt ? "you're on it" : nil].compactMap { $0 }.joined(separator: ", "))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// The Mac the phone uses, as a compact chip beside Plan | Build on every tab's root: its status dot and a laptop;
/// tapping it opens Which MindWheel?.
struct MacChip: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let on = app.connection.state.isConnected
        let name = app.connection.active?.shownName ?? "Mac"
        Button { app.showingMacPicker = true } label: {
            ZStack(alignment: .bottomTrailing) {
                Image(icon: "laptopcomputer")
                StatusDot(color: on ? Brand.done : Color.secondary, size: 6, glows: on)
                    .offset(x: 3, y: 2)
            }
        }
        .accessibilityLabel("MindWheel: \(name), \(on ? "online" : "offline"). Choose another MindWheel")
    }
}
