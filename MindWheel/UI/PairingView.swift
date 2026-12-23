import MindWheelCore
import SwiftUI
import UIKit
import VisionKit

/// What went wrong pairing, with what to do next.
private struct PairingProblem: Equatable {
    var title: String
    var text: String
    var tips: [String] = []
    var scanAgain = false

    static func of(_ error: Error, mac: String) -> PairingProblem {
        if let e = error as? PairingFailed {
            return PairingProblem(title: "Can't reach \(mac)", text: e.problem.message(mac), tips: e.problem.tips(mac))
        }
        if let e = error as? RemoteError, e.code == ErrorCode.badCode || e.isUnauthorized {
            let parts = [e.message.trimmingCharacters(in: .whitespaces).isEmpty ? nil : e.message,
                         "A code lasts 10 minutes, works for one phone and stops after five wrong tries. On the Mac, show a new pairing code and scan it."]
            return PairingProblem(title: "That code didn't work", text: parts.compactMap { $0 }.joined(separator: " "), scanAgain: true)
        }
        return PairingProblem(title: "Pairing didn't work", text: error.userMessage)
    }
}

/// The ways to pair, one shown at a time.
private enum PairWay: String, CaseIterable {
    case find = "Find"
    case qr = "QR code"
    case name = "Name or link"
}

/// Pairs with a Mac: found nearby or on the tailnet, by its QR code, or by its name or an invite; then the 6-digit code
/// it shows. Full screen while the phone has no Mac it can use (`problem` says why, and the other paired Macs are
/// offered); from inside the app the Macs already paired stay, and the new one becomes the active one.
struct PairingView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let firstTime: Bool
    var problem: String?
    var start: PairingInvite?

    @State private var invite: PairingInvite?
    @State private var started = false
    @State private var code = ""
    @State private var pasted = ""
    @State private var way: PairWay = .find
    @State private var scanning = false
    @State private var busy = false
    @State private var failure: PairingProblem?
    @State private var scanProblem: String?

    private var embedded: Bool { !firstTime && problem == nil }

    var body: some View {
        Form {
            if !embedded {
                Section {
                    Text("Pair with your Mac").font(.title2.bold())
                    if let problem { Label(problem, icon: "exclamationmark.triangle").foregroundStyle(Brand.error) }
                }
                OtherMacsSection()
            }
            if let found = invite {
                codeSections(found)
            } else {
                Section {
                    Text(embedded
                         ? "Pair this phone with another Mac. The Macs you've paired stay; switch between them from the top bar or Connection."
                         : "The phone works through MindWheel on your Mac. Pair them once; after that it connects by itself on the same Wi-Fi or over Tailscale.")
                        .foregroundStyle(.secondary)
                    FlowLayout {
                        ForEach(PairWay.allCases, id: \.self) { w in
                            Button(w.rawValue) {
                                way = w
                                if w != .qr { scanning = false }
                            }
                            .buttonStyle(.bordered)
                            .tint(way == w ? Brand.teal : .secondary)
                            .fontWeight(way == w ? .semibold : .regular)
                        }
                    }
                }
                switch way {
                case .find: FindMacsSection(pick: pick)
                case .qr: qrSections
                case .name: nameSections
                }
            }
        }
        .navigationTitle(embedded ? "Pair a Mac" : "MindWheel")
        .sheet(isPresented: $scanning) {
            NavigationStack {
                VStack(spacing: 0) {
                    Text("Point the camera at the QR code.").padding()
                    QRScanner { text in
                        if accept(text) { scanning = false } else { scanProblem = "That QR code isn't a MindWheel pairing code." }
                    }
                    .ignoresSafeArea(edges: .bottom)
                }
                .navigationTitle("Scan the QR code")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Stop scanning") { scanning = false } } }
            }
        }
        .onAppear {
            if !started, let start {
                started = true
                invite = start
                code = start.code
            }
            if let link = app.pendingInvite { app.pendingInvite = nil; _ = accept(link) }
        }
        .onChange(of: app.pendingInvite) { _, link in
            if let link { app.pendingInvite = nil; _ = accept(link) }
        }
    }

    @ViewBuilder private var qrSections: some View {
        Section("On the Mac") {
            Text("1. Open MindWheel → Settings → Remote and turn Remote on.")
            Text("2. Click Show Pairing Code.")
            Text("3. Scan the QR code it shows.")
        }
        Section {
            if let scanProblem { Label(scanProblem, icon: "exclamationmark.circle").foregroundStyle(Brand.error) }
            Button { scanAgain() } label: { Label("Scan the QR code", icon: "qrcode.viewfinder") }
                .disabled(!scannerAvailable)
            if !scannerAvailable {
                Text("This device can't scan codes. Use the Mac's name or paste the invite instead.").font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private var nameSections: some View {
        Section {
            FindByName(button: "Find the Mac", found: pick)
        } header: {
            Text("The Mac's name")
        } footer: {
            Text("Its Tailscale name (like studio-mac) or address. You type the code the Mac shows next.")
        }
        Section("Or an invite") {
            TextField("kb://pair?…", text: $pasted, axis: .vertical)
                .lineLimit(2...5)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            if let scanProblem { Text(scanProblem).font(.footnote).foregroundStyle(Brand.error) }
            ButtonRow {
                Button("Paste") { if let s = UIPasteboard.general.string { pasted = s } }
                Button("Use this invite") { if !accept(pasted) { scanProblem = "That isn't a MindWheel invite. It starts with kb://pair?" } }
                    .buttonStyle(.borderedProminent)
                    .disabled(pasted.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }

    @ViewBuilder private func codeSections(_ found: PairingInvite) -> some View {
        Section("Pairing with \(found.name)") {
            Text(found.code.isEmpty
                 ? "On \(found.name), open MindWheel → Settings → Remote and click Show Pairing Code. Type the 6-digit code it shows, then tap Pair."
                 : "Check that the 6-digit code matches the one the Mac shows, then tap Pair.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            TextField("Pairing code", text: Binding(get: { code }, set: { code = String($0.filter(\.isNumber).prefix(6)) }))
                .keyboardType(.numberPad)
                .textContentType(.oneTimeCode)
                .font(.title3.monospacedDigit())
                .disabled(busy)
            if busy {
                ProgressLine(text: "Pairing with \(found.name)…")
            } else {
                Button("Pair") { pair(found) }
                    .buttonStyle(.borderedProminent)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .disabled(code.count != 6)
            }
        }
        if let p = failure {
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Text(p.title).font(.headline).foregroundStyle(Brand.error)
                    Text(p.text).fixedSize(horizontal: false, vertical: true)
                    ForEach(p.tips, id: \.self) { Text("• \($0)").font(.footnote).foregroundStyle(.secondary) }
                    ButtonRow {
                        if p.scanAgain {
                            Button("Scan again") { scanAgain() }.buttonStyle(.borderedProminent)
                        } else {
                            Button("Try again") { pair(found) }.buttonStyle(.borderedProminent).disabled(busy)
                            Button("Scan again") { scanAgain() }
                        }
                    }
                }
            }
        }
        Section {
            if failure == nil && !busy {
                Button("Scan a different code") { scanAgain() }
            }
            Button("Start over", role: .cancel) { reset() }.disabled(busy)
            DisclosureGroup("Details") {
                Text(verbatim: "Addresses: \(found.hosts.joined(separator: ", ")), port \(found.port)").font(.caption)
                Text(verbatim: "Certificate: \(Self.groups(found.fingerprint))").font(.caption.monospaced())
            }
        }
    }

    static func groups(_ fingerprint: String) -> String {
        stride(from: 0, to: fingerprint.count, by: 4).map { i -> String in
            let a = fingerprint.index(fingerprint.startIndex, offsetBy: i)
            let b = fingerprint.index(a, offsetBy: 4, limitedBy: fingerprint.endIndex) ?? fingerprint.endIndex
            return String(fingerprint[a..<b])
        }.joined(separator: " ")
    }

    private var scannerAvailable: Bool { DataScannerViewController.isSupported && DataScannerViewController.isAvailable }

    private func accept(_ text: String) -> Bool {
        guard let i = PairingInvite.parse(text) else { return false }
        invite = i
        code = i.code
        failure = nil
        scanProblem = nil
        return true
    }

    private func pick(_ l: MindWheelLink) {
        let i = PairingInvite(hosts: l.hosts, port: l.port, fingerprint: l.fingerprint, code: "", name: l.name)
        invite = i
        code = ""
        failure = nil
        scanProblem = nil
        scanning = false
        if l.pairsWithoutCode { pair(i) }
    }

    private func scanAgain() {
        invite = nil
        failure = nil
        way = .qr
        scanning = scannerAvailable
    }

    private func reset() {
        invite = nil
        code = ""
        pasted = ""
        failure = nil
        scanProblem = nil
    }

    private func pair(_ found: PairingInvite) {
        busy = true
        failure = nil
        Task {
            defer { busy = false }
            do {
                try await app.connection.pair(found, code: code, deviceName: app.deviceName)
                if embedded { dismiss() }
            } catch {
                failure = PairingProblem.of(error, mac: found.name)
            }
        }
    }
}

/// Macs found without typing anything: on the same Wi-Fi (Bonjour), offering to pair over Tailscale while their code
/// shows, or found on the tailnet computers the phone knows. Paired Macs are left out.
struct FindMacsSection: View {
    @Environment(AppModel.self) private var app
    let pick: (MindWheelLink) -> Void
    @State private var startedAt = Date()
    @State private var now = Date()

    private static let look: TimeInterval = 12

    var body: some View {
        let pairings = app.connection.pairings
        let live = Set(app.finder.offers.filter { $0.live(now) }.map(\.link.id))
        let list = NearbyMindWheel.of(app.guests.found, paired: Set(pairings.macs.map(\.fingerprint)), active: pairings.active?.fingerprint,
                                     offering: live).filter { $0.kind == .new }
        let looking = app.finder.searching || now.timeIntervalSince(startedAt) < Self.look
        Section {
            HStack(alignment: .firstTextBaseline) {
                if looking { ProgressView().controlSize(.small) }
                Text(looking ? "Looking on Wi-Fi and Tailscale…" : "Still looking on Wi-Fi and Tailscale").foregroundStyle(.secondary)
                Spacer(minLength: 8)
                if !looking {
                    Button("Look again") {
                        startedAt = Date()
                        now = startedAt
                        Task {
                            await app.lookViaMac(refresh: true)
                            await app.finder.search(force: true)
                        }
                    }
                    .buttonStyle(.borderless)
                }
            }
            if !list.isEmpty {
                ForEach(list) { n in
                    Button { pick(n.link) } label: { row(n) }
                }
            } else if looking {
                HStack(spacing: 12) {
                    ProgressView()
                    Text("Searching for Macs with MindWheel…")
                }
            } else {
                ListEmptyState(text: "No Mac found yet", systemImage: "desktopcomputer",
                               detail: "On the Mac, open MindWheel → Settings → Remote and click Show Pairing Code, or let phones pair without a code. "
                                   + "A Mac on the same Wi-Fi or on Tailscale then shows up here by itself; keep this screen open.")
            }
        } footer: {
            if !list.isEmpty {
                Text(list.allSatisfy(\.link.pairsWithoutCode) ? "Tap a Mac to pair with it." : "Tap a Mac, then type the 6-digit code it shows.")
            }
        }
        .onAppear {
            app.guestsShown()
            app.finder.shown()
        }
        .task {
            await app.finder.search()
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                now = Date()
            }
        }
        .task(id: app.connection.state.isConnected) {
            while app.connection.state.isConnected && !Task.isCancelled {
                await app.lookViaMac()
                try? await Task.sleep(nanoseconds: 60_000_000_000)
            }
        }
    }

    private func row(_ n: NearbyMindWheel) -> some View {
        let l = n.link
        let subtitle = [l.owner.trimmingCharacters(in: .whitespaces).isEmpty ? nil : "\(l.owner)'s MindWheel",
                        l.pairsWithoutCode ? "pairs without a code" : n.offering ? "showing its pairing code" : nil].compactMap { $0 }
        return HStack(spacing: 12) {
            Image(icon: "laptopcomputer").foregroundStyle(Brand.teal)
            VStack(alignment: .leading, spacing: 2) {
                Text(l.name).foregroundStyle(.primary)
                if !subtitle.isEmpty { Text(subtitle.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary) }
            }
            Spacer(minLength: 8)
            if l.pairsWithoutCode {
                Text("Pair").fontWeight(.semibold).foregroundStyle(Brand.teal)
            } else if n.offering {
                Chip(text: "Ready", color: Brand.running)
            } else {
                Text("Pair").foregroundStyle(Brand.teal)
            }
        }
    }
}

/// Finding a MindWheel by its Tailscale name or address, where nothing is announced: the phone asks that machine
/// directly and hands back what it found.
struct FindByName: View {
    let button: String
    let found: (MindWheelLink) -> Void
    @State private var text = ""
    @State private var busy = false
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Tailscale name or address").font(.caption).foregroundStyle(.secondary)
            TextField("studio-mac", text: $text)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
                .disabled(busy)
                .onChange(of: text) { _, _ in problem = nil }
            if let problem { Text(problem).font(.footnote).foregroundStyle(Brand.error).fixedSize(horizontal: false, vertical: true) }
            ButtonRow {
                Button(busy ? "Looking…" : button, action: find)
                    .buttonStyle(.borderedProminent)
                    .disabled(busy || text.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
    }

    private func find() {
        guard let target = MindWheelTarget.parse(text) else {
            problem = "Type a machine name like studio-mac, or an address like 100.101.102.103."
            return
        }
        busy = true
        Task {
            defer { busy = false }
            switch await MindWheelProbe.ask(host: target.host, port: target.port) {
            case .success(let l): found(l)
            case .failure(let e): problem = e.message.isEmpty ? "Nothing answered." : e.message
            }
        }
    }
}

/// While the active Mac needs pairing again: the other paired Macs to use instead, and removing this one.
private struct OtherMacsSection: View {
    @Environment(AppModel.self) private var app
    @State private var confirmRemove = false

    var body: some View {
        let pairings = app.connection.pairings
        if let active = pairings.active {
            let others = pairings.macs.filter { !pairings.isActive($0) }
            if !others.isEmpty {
                Section("Or use another Mac") {
                    ForEach(others) { mac in
                        VStack(alignment: .leading, spacing: 6) {
                            Label(mac.shownName, icon: "laptopcomputer")
                            if let who = MacChoice.whoLine(mac) { Text(who).font(.caption).foregroundStyle(.secondary) }
                            if let h = mac.lastHost { Text(verbatim: "Last reached at \(h)").font(.caption).foregroundStyle(.secondary) }
                            ButtonRow { Button("Switch to \(mac.shownName)") { app.switchMac(mac.fingerprint) } }
                        }
                    }
                    Button("Remove \(active.macName) from this phone", role: .destructive) { confirmRemove = true }
                }
                .confirmationDialog("Remove \(active.macName)?", isPresented: $confirmRemove, titleVisibility: .visible) {
                    Button("Remove", role: .destructive) { app.removeMac(active.fingerprint) }
                } message: {
                    Text("The phone forgets \(active.macName). To use it again, pair with a new code from that Mac."
                         + (others.first.map { " The phone switches to \($0.macName)." } ?? ""))
                }
            }
        }
    }
}

/// The camera, reading QR codes with VisionKit.
struct QRScanner: UIViewControllerRepresentable {
    let found: (String) -> Void

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let vc = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])], qualityLevel: .balanced,
                                           isHighlightingEnabled: true)
        vc.delegate = context.coordinator
        try? vc.startScanning()
        return vc
    }

    func updateUIViewController(_ vc: DataScannerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(found: found) }

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        let found: (String) -> Void
        private var seen = Set<String>()

        init(found: @escaping (String) -> Void) { self.found = found }

        func dataScanner(_ scanner: DataScannerViewController, didAdd items: [RecognizedItem], allItems: [RecognizedItem]) {
            for item in items {
                if case .barcode(let b) = item, let text = b.payloadStringValue, seen.insert(text).inserted {
                    found(text)
                    return
                }
            }
        }
    }
}
