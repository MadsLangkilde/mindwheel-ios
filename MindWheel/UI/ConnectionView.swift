import AVFoundation
import MindWheelCore
import SwiftUI

/// Your Macs (connected, switch, remove, pair another), and the phone's own options.
struct ConnectionView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.navigate) private var navigate
    @State private var removing: StoredPairing?

    var body: some View {
        Form {
            if !app.connection.state.isConnected && !app.connection.pairings.isEmpty {
                Section { ConnectionStatusBanner().listRowInsets(EdgeInsets()) }
            }
            Section("Macs") {
                ForEach(app.connection.pairings.macs) { m in
                    let active = app.connection.pairings.isActive(m)
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(m.shownName).font(.body.weight(.medium))
                            if let who = MacChoice.whoLine(m) { Text(who).font(.caption).foregroundStyle(.secondary) }
                            Text(active ? status : "Paired").font(.caption).foregroundStyle(active && app.connection.state.isConnected ? Brand.done : .secondary)
                            if active, case let .connected(_, host, hello) = app.connection.state {
                                Text("\(host) · MindWheel \(hello.appVersion ?? String(hello.version)) · \(hello.brain)").font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        if !active { Button("Switch") { app.switchMac(m.fingerprint) }.buttonStyle(.bordered) }
                    }
                    .swipeActions { Button("Remove", role: .destructive) { removing = m } }
                    .contextMenu { Button("Remove", role: .destructive) { removing = m } }
                }
                Button { navigate(.pairMac) } label: { Label("Pair another Mac", icon: "plus") }
                if !app.connection.state.isConnected {
                    Button("Retry now") { app.connection.retryNow() }
                }
            }
            Section {
                Toggle(isOn: Binding(get: { app.settings.rememberMac },
                                     set: { app.setRememberMac($0, current: app.connection.active?.fingerprint) })) {
                    Text("Remember which MindWheel")
                }
                Button { app.showingMacPicker = true } label: { Label("Choose another MindWheel…", icon: "laptopcomputer") }
            } header: {
                Text("Which MindWheel")
            } footer: {
                Text(app.connection.pairings.macs.count > 1
                     ? "With this off, the app asks which one to use when it starts. With it on, it connects to the one you use now, unless it can't be reached."
                     : "With more than one Mac paired, the app asks which one to use when it starts, unless you keep a choice.")
            }
            AlwaysAllowedSection()
            MacMindWheelSection()
            Section {
                Toggle("Switch the Mac's project too", isOn: Binding(get: { app.settings.alsoSwitchMac }, set: { v in app.updateSettings { $0.alsoSwitchMac = v } }))
            } footer: {
                Text("Picking a project on the phone also makes it current on the Mac.")
            }
            LinksSettingSection()
            Section {
                Button { navigate(.customise) } label: { Label("Customise…", icon: "slider.horizontal.3") }
            } footer: {
                Text("Each mode's tabs and Home, and the strips at the top of Factories and Work.")
            }
            Section("Notifications") {
                Button {
                    if let url = URL(string: UIApplication.openNotificationSettingsURLString) { UIApplication.shared.open(url) }
                } label: { Label("Notification settings", icon: "bell.badge") }
            }
            Section("Voice") {
                Toggle("Keyless only (never the API engine)", isOn: Binding(get: { app.settings.keylessOnly }, set: { v in app.updateSettings { $0.keylessOnly = v } }))
                Toggle("Loudspeaker when nothing is connected", isOn: Binding(get: { app.settings.speaker }, set: { v in app.updateSettings { $0.speaker = v } }))
                NavigationLink("Speaking voice") { VoicePickerView() }
                Button { navigate(.voiceSettings) } label: { Label("Voice API on the Mac", icon: "key") }
            }
        }
        .navigationTitle("Settings")
        .confirmationDialog("Remove \(removing?.macName ?? "this Mac")?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                            titleVisibility: .visible) {
            Button("Remove", role: .destructive) { if let m = removing { app.removeMac(m.fingerprint) }; removing = nil }
        } message: {
            Text("The phone forgets it. To use it again, pair again.")
        }
    }

    private var status: String {
        switch app.connection.state {
        case .connected: return "Connected"
        case .connecting: return "Connecting…"
        case .reconnecting: return "Reconnecting…"
        case .unreachable: return "Can't reach it"
        case .macClosed(_, _, _, true): return "MindWheel doesn't answer"
        case .macClosed: return "MindWheel is closed there"
        case .unauthorized: return "Needs pairing again"
        case .notPaired: return "Not paired"
        }
    }
}

/// The voices the keyless engine can speak with, enhanced and premium ones first.
struct VoicePickerView: View {
    @Environment(AppModel.self) private var app
    private let synth = AVSpeechSynthesizer()

    var body: some View {
        let voices = VoiceCatalog.voices()
        List {
            Section {
                Button { app.updateSettings { $0.voiceIdentifier = nil } } label: {
                    HStack { Text("Automatic").foregroundStyle(.primary); Spacer(); if app.settings.voiceIdentifier == nil { Image(icon: "checkmark") } }
                }
            } footer: {
                Text("Better voices: Settings → Accessibility → Spoken Content → Voices, then download an Enhanced or Premium voice.")
            }
            ForEach(VoiceCatalog.grouped(voices), id: \.language) { g in
                Section(g.title) {
                    ForEach(g.voices, id: \.identifier) { v in
                        Button {
                            app.updateSettings { $0.voiceIdentifier = v.identifier }
                            synth.stopSpeaking(at: .immediate)
                            let u = AVSpeechUtterance(string: "Hello, this is MindWheel.")
                            u.voice = v
                            synth.speak(u)
                        } label: {
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(v.name).foregroundStyle(.primary)
                                    Text(VoiceCatalog.qualityTitle(v.quality)).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if app.settings.voiceIdentifier == v.identifier { Image(icon: "checkmark") }
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("Speaking voice")
    }
}

enum VoiceCatalog {
    static func voices() -> [AVSpeechSynthesisVoice] {
        AVSpeechSynthesisVoice.speechVoices().filter { $0.language.hasPrefix("en") || $0.language.hasPrefix("da") }
    }

    static func grouped(_ voices: [AVSpeechSynthesisVoice]) -> [(language: String, title: String, voices: [AVSpeechSynthesisVoice])] {
        let langs = Array(Set(voices.map(\.language))).sorted { a, b in
            if a.hasPrefix("da") != b.hasPrefix("da") { return a.hasPrefix("da") }
            return a < b
        }
        return langs.map { l in
            (l, Locale.current.localizedString(forIdentifier: l) ?? l,
             voices.filter { $0.language == l }.sorted { ($0.quality.rawValue, $1.name) > ($1.quality.rawValue, $0.name) })
        }
    }

    static func qualityTitle(_ q: AVSpeechSynthesisVoiceQuality) -> String {
        switch q {
        case .premium: return "Premium"
        case .enhanced: return "Enhanced"
        default: return "Default"
        }
    }
}

/// Tools the user always allows, in plain words, each with a remove control (`tools.always_allowed`). Hidden on a
/// Mac that doesn't know it yet.
struct AlwaysAllowedSection: View {
    @Environment(AppModel.self) private var app
    @State private var tools: [String]?
    @State private var missing = false
    @State private var removing: String?

    var body: some View {
        if !missing {
            Section {
                if let tools {
                    if tools.isEmpty {
                        ListEmptyState(text: "Nothing is always allowed.", systemImage: "hand.raised",
                                       detail: "Use Always Allow when Claude asks to run something.")
                    }
                    ForEach(tools, id: \.self) { t in
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(AlwaysAllow.describe(t))
                                Text(verbatim: t).font(.caption.monospaced()).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 8)
                            if removing == t {
                                ProgressView().controlSize(.small)
                            } else {
                                Button { remove(t) } label: { Image(icon: "minus.circle.fill").foregroundStyle(Brand.error) }
                                    .buttonStyle(.borderless)
                                    .accessibilityLabel("Stop always allowing \(AlwaysAllow.describe(t))")
                            }
                        }
                    }
                } else {
                    HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Asking the Mac…").foregroundStyle(.secondary) }
                }
            } header: {
                Text("Always allowed")
            } footer: {
                Text("What Claude may run in every session without asking. Removing one makes it ask again.")
            }
            .task(id: app.connection.state.isConnected) { await load() }
        }
    }

    private func load() async {
        guard app.connection.state.isConnected else { return }
        do {
            let o = try await app.runAction("tools.always_allowed")
            if o.status == .failed {
                if AlwaysAllow.isUnknown(speech: o.speech) { missing = true }
                return
            }
            tools = o.data.strings("tools")
        } catch {
            if AlwaysAllow.isUnknown(error) { missing = true }
        }
    }

    private func remove(_ t: String) {
        guard let list = tools else { return }
        removing = t
        Task {
            let next = AlwaysAllow.removing(t, from: list)
            if let o = await app.runAndReport("tools.always_allowed", jsonOf(("set", next))), o.status != .failed {
                tools = o.data["tools"] == nil ? next : o.data.strings("tools")
            }
            removing = nil
        }
    }
}
