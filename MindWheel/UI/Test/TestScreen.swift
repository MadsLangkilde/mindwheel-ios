import MindWheelCore
import SwiftUI

/// Fixing testing (`test.repair`), from a build's card or from Troubleshooting (`from`), and what the Mac said.
struct RepairNote: Equatable {
    static let troubleshooting = "troubleshooting"
    var from: String
    var text: String?
    var error = false
    var running = false
}

/// Test: one card per app this phone can try, each with its latest build step by step from the Mac to this phone,
/// what went wrong at its step and the one thing to do next; earlier builds folded below, the Mac's set-up and
/// troubleshooting at the end.
struct TestView: View {
    @Environment(AppModel.self) private var app
    @State private var builds = TestBuilds.shared
    @State private var sources: TestSources?
    @State private var sourcesLoading = false
    @State private var sourcesError: String?
    @State private var detecting = false
    @State private var rechecking = false
    @State private var repair: RepairNote?
    @State private var stopping: Set<String> = []
    /// The scope whose `test.status` / `test.sources` answered on this visit: until both have, Build stays locked.
    @State private var statusFresh: String?
    @State private var sourcesFresh: String?
    /// Locked for longer than a moment: the spinner and what it waits for show.
    @State private var showWait = false

    private var scope: String? { app.currentScope }
    private var mac: String { app.connection.pairedMacName ?? "the Mac" }

    var body: some View {
        let key = scope ?? ""
        let locked = BuildLock.locked(sourcesFresh: sourcesFresh == key, statusFresh: statusFresh == key)
        Loading(key: key) {
            let r = try await builds.status(app, scope: scope)
            statusFresh = key
            return r
        } content: { status, reload in
            content(status, reload: reload, locked: locked)
        }
        .navigationTitle("Test")
        .task(id: key) {
            if sources == nil || sourcesFresh != key { sources = builds.cachedSources(scope: scope) }
            await loadSources()
        }
        .task(id: locked) {
            showWait = false
            guard locked else { return }
            try? await Task.sleep(nanoseconds: UInt64(BuildLock.spinnerDelayMs) * 1_000_000)
            if !Task.isCancelled { showWait = true }
        }
        .task {
            for await (name, data) in app.events.stream() {
                if name == "test.removed", let id = data.text("id") { builds.removed(id) }
                if name == "test.delivery" { app.bumpRefresh() }
            }
        }
        .onAppear { builds.screenVisible = true }
        .onDisappear { builds.screenVisible = false }
    }

    @ViewBuilder
    private func content(_ status: JSONObject, reload: @escaping () async -> Void, locked: Bool) -> some View {
        let checking = status.bool("checking") == true
        let buildable = TestTarget.list(status).filter { TestTarget.forIPhone($0.type) }
        let here = builds.deliveries(visible: app.visibleScopes)
        let latest = Dictionary(uniqueKeysWithValues: buildable.map { ($0.id, BuildProgress.latest($0.id, here)) })
        let problem: [String: BuildProblem] = Dictionary(uniqueKeysWithValues: buildable.compactMap { t in
            builds.problems[t.id].flatMap { $0.appliesTo(latest[t.id] ?? nil) ? (t.id, $0) : nil }
        })
        let onCard: [String: Delivery] = Dictionary(uniqueKeysWithValues: buildable.compactMap { t in
            BuildProgress.onCard(latest[t.id] ?? nil, problem: problem[t.id], working: t.working).map { (t.id, $0) }
        })
        let shown = Set(onCard.values.map(\.id))
        let older: [String: [Delivery]] = Dictionary(uniqueKeysWithValues: buildable.map { t in
            (t.id, OlderBuilds.of(target: t.id, deliveries: here, shown: onCard[t.id]?.id))
        })
        let grouped = Set(older.values.flatMap { $0.map(\.id) })
        let earlier = here.filter { !shown.contains($0.id) && !grouped.contains($0.id) }
        let previous = OlderBuilds.previous(targets: buildable.map(\.id), older: older, earlier: earlier)
        let sourcesKnown = sources != nil || sourcesError != nil
        let picked = builds.buildFrom.of(scope)
        let polling = !builds.starting.isEmpty || here.contains { $0.isBuilding || $0.fix?.underway == true } || buildable.contains { $0.working != nil }
        let rawTargets = status.objects("targets").filter { TestTarget.forIPhone($0.string("type")) }
        let findings = status.obj("compatibility").objects("findings")
        List {
            WorkHeaderSections()
            Section("Test a new version") {
                if checking {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Checking what \(mac) can build…")
                        ProgressView().progressViewStyle(.linear)
                    }
                }
                if buildable.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(status.string("note") ?? "MindWheel hasn't found anything to build in this project yet.")
                        Button(detecting ? "Looking…" : "Look for what can be tested") { detect(reload) }
                            .buttonStyle(.bordered)
                            .disabled(detecting)
                    }
                    .padding(.vertical, 4)
                } else if !sourcesKnown {
                    TestLookingUp(mac: mac)
                } else {
                    if locked { WaitingForSources(spinner: showWait, cached: sources != nil) }
                    BuildFromPicker(sources: sources, loading: sourcesLoading, error: sourcesError, picked: picked) {
                        builds.buildFrom.pick(scope, $0)
                    } retry: {
                        Task { await loadSources() }
                    }
                    .disabled(locked)
                }
            }
            if sourcesKnown {
                ForEach(buildable) { t in
                    Section {
                        TargetBuildCard(
                            target: t, latest: onCard[t.id], asking: builds.starting.contains(t.id), problem: problem[t.id]?.message,
                            from: onCard[t.id].flatMap(fromLabel), checking: checking, stopping: stopping.contains(t.id),
                            repair: repair?.from == t.id ? repair : nil, locked: locked,
                            buildsLine: BuildTargetLine.text(target: t.title, picked: picked, sources: sources),
                            onBuild: { builds.request(app, target: t, scope: scope, session: TestSources.sessionToBuild(builds.buildFrom.of(scope), sources)) },
                            onStop: { stop(t, reload) }, onRepair: { fixTesting(from: t.id, reload) }, onChanged: { Task { await reload() } })
                    }
                }
                if !checking && buildable.contains(where: { $0.whyNot != nil }) {
                    Section {
                        Button(rechecking ? "Checking \(mac) again…" : "Check \(mac) again") { checkAgain(reload) }.disabled(rechecking)
                    }
                }
            }
            if !previous.isEmpty {
                Section { PreviousBuildsGroup(builds: previous, from: fromLabel) }
            }
            if !rawTargets.isEmpty || !findings.isEmpty {
                Section {
                    DisclosureGroup("Set-up on \(mac)") {
                        Text("Change it on \(mac).").font(.footnote).foregroundStyle(.secondary)
                        ForEach(Array(rawTargets.enumerated()), id: \.offset) { _, t in SetupTargetRow(target: t) }
                        ForEach(Array(findings.enumerated()), id: \.offset) { _, f in FindingRow(finding: f) }
                    }
                }
            }
            Section {
                TroubleshootingView(mac: mac, repair: repair?.from == RepairNote.troubleshooting ? repair : nil, rechecking: rechecking,
                                    onRepair: { fixTesting(from: RepairNote.troubleshooting, reload) }, onCheck: { checkAgain(reload) })
            }
        }
        .task(id: polling || checking) {
            guard polling || checking else { return }
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: checking ? 3_000_000_000 : 5_000_000_000)
                if Task.isCancelled { break }
                if app.connection.state.isConnected { await reload() }
            }
        }
    }

    private func fromLabel(_ d: Delivery) -> String? {
        d.session.map { id in sources?.find(id).map { "From \($0.label)" } ?? "From a session's version" }
    }

    private func loadSources() async {
        let key = scope ?? ""
        sourcesLoading = true
        sourcesError = nil
        defer { sourcesLoading = false }
        do {
            sources = try await builds.sources(app, scope: scope)
            sourcesFresh = key
        } catch is CancellationError {
        } catch {
            sourcesError = error.userMessage
            sourcesFresh = key
        }
    }

    private func detect(_ reload: @escaping () async -> Void) {
        detecting = true
        Task {
            await app.runAndReport("test.detect", jsonOf(("scope", scope)))
            detecting = false
            await reload()
        }
    }

    private func checkAgain(_ reload: @escaping () async -> Void) {
        rechecking = true
        Task {
            do { _ = try await app.call("action.run", jsonOf(("name", "test.check"), ("params", jsonOf(("scope", scope)))), timeout: 5 * 60) } catch {
                app.problem(error)
            }
            rechecking = false
            await reload()
        }
    }

    private func fixTesting(from: String, _ reload: @escaping () async -> Void) {
        if repair?.running == true { return }
        repair = RepairNote(from: from, running: true)
        Task {
            let runner = ActionRunner(call: { m, p in try await app.call(m, p, timeout: TestBuilds.repairTimeout) }, ask: { q in await app.confirmations.ask(q) })
            do {
                let o = try await runner.run("test.repair", jsonOf(("scope", scope)))
                if o.isMissingAction("test.repair") {
                    repair = RepairNote(from: from, text: "Update MindWheel on \(mac) to fix testing from the phone. Restarting MindWheel there does much the same.", error: true)
                } else {
                    switch o.status {
                    case .done: repair = RepairNote(from: from, text: o.speech.isEmpty ? "Testing on \(mac) is fixed. Build again." : o.speech)
                    case .cancelled: repair = nil
                    default: repair = RepairNote(from: from, text: o.speech.isEmpty ? "Fixing testing didn't work." : o.speech, error: true)
                    }
                }
            } catch {
                repair = RepairNote(from: from, text: error.userMessage, error: true)
            }
            await reload()
        }
    }

    private func stop(_ t: TestTarget, _ reload: @escaping () async -> Void) {
        stopping.insert(t.id)
        Task {
            do {
                let o = try await app.runAction("test.stop", jsonOf(("target", t.id), ("scope", t.scope ?? scope)))
                if o.isMissingAction("test.stop") {
                    app.problem("Update MindWheel on \(mac) to stop a build from the phone.")
                } else if o.status == .failed {
                    app.problem(o.speech.isEmpty ? "Couldn't stop building \(t.title)." : o.speech)
                }
            } catch {
                app.problem(error)
            }
            stopping.remove(t.id)
            await reload()
        }
    }
}

/// Which version Build builds: the project's own copy on the Mac, or the one a Build session works on in a copy of
/// its own (`test.sources`). A Mac without sessions' versions shows nothing here.
private struct BuildFromPicker: View {
    let sources: TestSources?
    let loading: Bool
    let error: String?
    let picked: BuildSource?
    let pick: (BuildSource?) -> Void
    let retry: () -> Void

    var body: some View {
        if sources?.supported != false {
            let current = sources == nil ? picked : picked.flatMap { sources?.find($0.id) }
            let label = current?.label ?? sources?.localLabel ?? TestSources.local
            let full: String? = current.map { $0.isShortened ? $0.fullLabel : nil } ?? (sources?.isLocalShortened == true ? sources?.localFullLabel : nil)
            let detail = loading ? "Looking for sessions' versions…"
                : full ?? (current == nil && sources?.localLatest == true ? "The Mac fetches the newest commit before it builds." : nil)
            VStack(alignment: .leading, spacing: 6) {
                Menu {
                    Button { pick(nil) } label: { item(sources?.localLabel ?? TestSources.local, sources?.isLocalShortened == true ? sources?.localFullLabel : nil, current == nil) }
                    ForEach(sources?.sessions ?? []) { s in
                        Button { pick(s) } label: { item(s.label, s.isShortened ? s.fullLabel : nil, current?.id == s.id) }
                    }
                    if sources == nil {
                        Text("Looking for sessions' versions…")
                    } else if sources?.sessions.isEmpty == true {
                        Text("No session has its own version of this project.")
                    }
                } label: {
                    HStack(alignment: .center, spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Build from").font(.caption).foregroundStyle(.secondary)
                            Text(label).foregroundStyle(.primary).multilineTextAlignment(.leading)
                            if let detail { Text(detail).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.leading) }
                        }
                        Spacer(minLength: 4)
                        if loading { ProgressView().controlSize(.small) }
                        Image(icon: "chevron.up.chevron.down").foregroundStyle(.secondary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                Text("Build the project's own copy, or the version a Build session works on in a copy of its own.")
                    .font(.footnote).foregroundStyle(.secondary)
                if let error {
                    VStack(alignment: .leading, spacing: 4) {
                        Label("Couldn't list the sessions' versions. \(error)", icon: "exclamationmark.triangle").foregroundStyle(Brand.error)
                        Button("Try again", action: retry).buttonStyle(.bordered)
                    }
                    .font(.footnote)
                }
            }
            .padding(.vertical, 4)
        }
    }

    @ViewBuilder
    private func item(_ label: String, _ full: String?, _ selected: Bool) -> some View {
        if selected { Label(label, icon: "checkmark") } else { Text(label) }
        if let full { Text(full) }
    }
}

/// One app to try, with its latest build from start to finish: built on the Mac, sent here and installed, each step
/// ticked off or saying what went wrong, and the one thing to do next. While it builds: what the Mac does and for how
/// long, Stop and its output so far. A failed build says why and offers what fixes it.
private struct TargetBuildCard: View {
    @Environment(AppModel.self) private var app
    @Environment(\.navigate) private var navigate
    @Environment(\.openURL) private var openURL
    let target: TestTarget
    let latest: Delivery?
    let asking: Bool
    let problem: String?
    let from: String?
    let checking: Bool
    let stopping: Bool
    let repair: RepairNote?
    /// The Mac hasn't said yet what can be built: nothing can be built until it has.
    var locked = false
    /// "Builds: <target> from <what>".
    var buildsLine: String?
    let onBuild: () -> Void
    let onStop: () -> Void
    let onRepair: () -> Void
    let onChanged: () -> Void
    @State private var fixing = false

    private var mac: String { app.connection.pairedMacName ?? "the Mac" }
    private var ticking: Bool { asking || target.working != nil || latest?.isBuilding == true }

    var body: some View {
        TimelineView(.periodic(from: .now, by: ticking ? 1 : 3600)) { tl in
            card(BuildProgress.of(kind: target.kind, app: target.isApp, mac: mac, latest: latest, asking: asking, askFailed: problem,
                                  working: target.working, now: tl.date))
        }
        .onChange(of: latest?.id) { fixing = false }
    }

    @ViewBuilder
    private func card(_ p: BuildProgress) -> some View {
        let blocked = target.whyNot
        let shownBuild = latest.flatMap { !asking || $0.isBuilding ? $0 : nil }
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(target.title).font(.headline)
                Text(verbatim: ([p.headline.rawValue] + [shownBuild?.label()].compactMap { $0 }).joined(separator: " · "))
                    .font(.subheadline).foregroundStyle(.secondary)
                if let v = shownBuild?.versionLabel { Text(verbatim: v).font(.subheadline) }
                if let from { Text(from).font(.footnote) }
            }
            if !p.steps.isEmpty {
                VStack(alignment: .leading, spacing: 6) { ForEach(Array(p.steps.enumerated()), id: \.offset) { StepRow(step: $0.element) } }
            }
            if let note = p.note { Label(note, icon: "exclamationmark.circle").font(.subheadline).foregroundStyle(Brand.error) }
            if let d = p.diagnosis {
                if let detail = d.detail { Text(detail).font(.subheadline) }
                if let m = latest?.message, !m.isEmpty, m != d.title, !(d.detail?.contains(m) ?? false) {
                    Text(m).font(.footnote).foregroundStyle(.secondary)
                }
            }
            if let blocked, !checking, p.next == .build {
                Text(target.unavailable != nil ? blocked : "\(blocked). Finish its set-up on \(mac).").font(.subheadline)
            }
            if let buildsLine, !p.isBuilding, blocked == nil {
                Label(buildsLine, icon: "hammer")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(locked ? .secondary : .primary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ButtonRow { buttons(p, blocked: blocked) }
            if fixing, let latest { FixComposer(delivery: latest, mac: mac) { fixing = false; onChanged() } }
            if let repair { RepairResult(repair: repair) }
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private func buttons(_ p: BuildProgress, blocked: String?) -> some View {
        if p.isBuilding {
            if target.working != nil || latest?.isBuilding == true {
                Button(stopping ? "Stopping…" : "Stop", action: onStop).disabled(stopping)
            }
            if let d = latest, d.isBuilding { Button("Show output") { navigate(.buildLog(delivery: d.id, title: d.title)) } }
        } else if !p.fixes.isEmpty {
            ForEach(Array(p.fixes.filter { $0 != .retry || blocked == nil }.enumerated()), id: \.offset) { i, fix in
                FixButton(fix: fix, primary: i == 0, repairing: repair?.running == true, onBuild: onBuild, onRepair: onRepair)
                    .disabled(locked && fix == .retry)
            }
        } else {
            switch p.next {
            case .build:
                if blocked == nil {
                    Button(latest == nil ? target.buildLabel : "Build again", action: onBuild).buttonStyle(.borderedProminent).disabled(locked)
                }
            case .install:
                if let d = latest { installButton(d, again: p.headline == .notInstalled) }
            case .open:
                if let d = latest { DeliveryButtons(delivery: d) }
            case .openSession:
                if let f = latest?.fix {
                    Button("Open the session") { navigate(.sessionChat(id: f.session, title: f.title ?? "Session")) }.buttonStyle(.borderedProminent)
                }
            case .wait:
                EmptyView()
            }
        }
        if p.offerFix, latest != nil, !fixing { Button("Have \(mac) fix it") { fixing = true } }
        if [.install, .open, .openSession].contains(p.next), blocked == nil {
            Button("Build again", action: onBuild).buttonStyle(.borderless).disabled(locked)
        }
        if let d = latest, d.hasLog, !d.isBuilding { Button("Show log") { navigate(.buildLog(delivery: d.id, title: d.title)) }.buttonStyle(.borderless) }
        if let f = latest?.fix, p.next != .openSession, f.pending || f.underway {
            Button("Open the session") { navigate(.sessionChat(id: f.session, title: f.title ?? "Session")) }.buttonStyle(.borderless)
        }
        if let d = latest, !d.isBuilding, !asking { RemoveBuildButton(delivery: d) }
    }

    @ViewBuilder
    private func installButton(_ d: Delivery, again: Bool) -> some View {
        switch d.action {
        case .installLink(let u):
            Button { openURL(u) } label: { Label(again ? "Try again" : "Install", icon: "arrow.down.app") }.buttonStyle(.borderedProminent)
        case .testFlight(let u):
            Button { openURL(u) } label: { Label("Open TestFlight", icon: "airplane") }.buttonStyle(.borderedProminent)
        default:
            DeliveryButtons(delivery: d)
        }
    }
}

private struct StepRow: View {
    let step: BuildProgress.Step

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Group {
                switch step.state {
                case .done: Image(icon: "checkmark.circle.fill").foregroundStyle(Brand.done).accessibilityLabel("Done")
                case .active: ProgressView().controlSize(.small)
                case .failed: Image(icon: "exclamationmark.circle").foregroundStyle(Brand.error).accessibilityLabel("Didn't work")
                case .todo: Image(icon: "circle").foregroundStyle(.tertiary).accessibilityLabel("Not yet")
                }
            }
            .frame(width: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(step.title).foregroundStyle(step.state == .todo ? .secondary : .primary)
                if let d = step.detail {
                    Text(d).font(.subheadline).foregroundStyle(step.state == .failed ? Brand.error : .secondary)
                        .textSelection(.enabled)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
    }
}

/// One fix a failed build offers: build again, fix testing on the Mac, or restart MindWheel there.
private struct FixButton: View {
    let fix: Diagnosis.Fix
    let primary: Bool
    let repairing: Bool
    let onBuild: () -> Void
    let onRepair: () -> Void

    var body: some View {
        switch fix {
        case .restart:
            RestartMindWheelButton(short: true, prominent: primary)
        case .repair:
            styled(Button(repairing ? "Fixing testing…" : fix.label, action: onRepair).disabled(repairing))
        case .retry:
            styled(Button(fix.label, action: onBuild))
        }
    }

    @ViewBuilder
    private func styled(_ b: some View) -> some View {
        if primary { b.buttonStyle(.borderedProminent) } else { b }
    }
}

/// "Restart MindWheel on <Mac>": quits MindWheel there and opens it again; the phone reconnects by itself.
struct RestartMindWheelButton: View {
    @Environment(AppModel.self) private var app
    var short = false
    var prominent = false
    @State private var busy = false

    var body: some View {
        let mac = app.connection.pairedMacName ?? "the Mac"
        let b = Button(busy ? "Restarting…" : short ? "Restart MindWheel" : "Restart MindWheel on \(mac)") {
            busy = true
            Task {
                await app.restartMindWheel()
                busy = false
            }
        }
        .disabled(busy)
        if prominent { b.buttonStyle(.borderedProminent) } else { b }
    }
}

/// Asking the Mac to fix a build: anything to add, and whether the build's own session goes on (the default) or a new
/// one starts. The Mac builds it again when the session is done and sends it here.
private struct FixComposer: View {
    @Environment(AppModel.self) private var app
    let delivery: Delivery
    let mac: String
    let done: () -> Void
    @State private var note = ""
    @State private var busy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text((delivery.session != nil ? "Its session on \(mac) is asked to fix it, with the build's log." : "A new session on \(mac) is asked to fix it, with the build's log.")
                 + " When it's done, \(mac) builds it again and sends it here.")
                .font(.subheadline)
            TextField("Anything to add (optional)", text: $note, axis: .vertical)
                .lineLimit(2...6)
                .textFieldStyle(.roundedBorder)
                .disabled(busy)
            ButtonRow {
                Button(busy ? "Asking \(mac)…" : "Fix it") { ask(newSession: false) }.buttonStyle(.borderedProminent)
                if delivery.session != nil { Button("In a new session") { ask(newSession: true) } }
                Button("Cancel", action: done).buttonStyle(.borderless)
            }
            .disabled(busy)
        }
    }

    private func ask(newSession: Bool) {
        busy = true
        Task {
            let asked = await TestBuilds.shared.fix(app, delivery, note: note, newSession: newSession)
            busy = false
            if asked != nil {
                note = ""
                done()
            }
        }
    }
}

private struct RepairResult: View {
    let repair: RepairNote

    var body: some View {
        if repair.running {
            ProgressView().progressViewStyle(.linear)
        } else if let t = repair.text {
            Label(t, icon: repair.error ? "exclamationmark.circle" : "checkmark.circle")
                .font(.subheadline)
                .foregroundStyle(repair.error ? Brand.error : Brand.done)
        }
    }
}

/// Deletes a build here and on the Mac, files and all, once confirmed; it goes at once.
private struct RemoveBuildButton: View {
    @Environment(AppModel.self) private var app
    let delivery: Delivery
    @State private var asking = false

    var body: some View {
        Button("Delete", role: .destructive) { asking = true }
            .buttonStyle(.borderless)
            .confirmationDialog("Delete this build?", isPresented: $asking, titleVisibility: .visible) {
                Button("Delete", role: .destructive) { Task { await TestBuilds.shared.remove(app, delivery) } }
            } message: {
                Text("It goes from this phone and the Mac, files and all.")
            }
    }
}

/// Previous builds, to install again: every target's older builds, then those of targets it no longer offers. Open
/// until folded: each with Delete, and Delete these builds for all of them that aren't building.
private struct PreviousBuildsGroup: View {
    @Environment(AppModel.self) private var app
    let builds: [Delivery]
    let from: (Delivery) -> String?
    @State private var open = true
    @State private var asking = false

    var body: some View {
        let deletable = OlderBuilds.deletable(builds)
        DisclosureGroup(isExpanded: $open) {
            ForEach(builds) { d in EarlierBuildRow(delivery: d, from: from(d)) }
            if !deletable.isEmpty {
                Button(deletable.count == builds.count ? "Delete these builds" : "Delete these builds (not those building)", role: .destructive) { asking = true }
                    .buttonStyle(.bordered)
                    .confirmationDialog(deletable.count == 1 ? "Delete 1 build?" : "Delete \(deletable.count) builds?",
                                        isPresented: $asking, titleVisibility: .visible) {
                        Button("Delete", role: .destructive) { Task { await TestBuilds.shared.remove(app, all: deletable) } }
                    } message: {
                        Text(deletable.count < builds.count ? "Builds still building stay: stop them first." : "They go from this phone and the Mac, files and all.")
                    }
            }
        } label: {
            Text(OlderBuilds.title(builds.count)).font(.headline).accessibilityAddTraits(.isHeader)
        }
    }
}

/// Until the Mac has said what it can build from: nothing to build with yet, and why.
private struct TestLookingUp: View {
    let mac: String

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            ProgressView()
            VStack(alignment: .leading, spacing: 2) {
                Text("Looking up the branches and sessions you can build…")
                Text("\(mac) checks what it can build and which sessions have a version of their own. Building waits until it knows.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
    }
}

/// While the Mac hasn't said what can be built: Build is locked, and after a moment a spinner says why.
private struct WaitingForSources: View {
    let spinner: Bool
    let cached: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            if spinner || !cached { ProgressView().controlSize(.small) }
            Text(cached ? BuildLock.checkingText : BuildLock.waitingText)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .opacity(spinner || cached ? 1 : 0)
        .animation(.easeInOut(duration: 0.2), value: spinner)
        .accessibilityElement(children: .combine)
    }
}

/// An older build: one line of what became of it, with its log, and opening or installing it after all.
private struct EarlierBuildRow: View {
    @Environment(\.navigate) private var navigate
    let delivery: Delivery
    let from: String?

    var body: some View {
        let d = delivery
        let s = BuildProgress.earlierStatus(d)
        VStack(alignment: .leading, spacing: 6) {
            Text(d.title)
            FlowLayout {
                StatusChip(text: s.words, status: s.failed ? .needsYou : s.running ? .running : s.done ? .done : .idle)
                if let v = d.versionLabel { Chip(text: v) }
                if let l = d.label() { Chip(text: l) }
                if let from { Chip(text: from) }
                if let f = d.fix { Chip(text: BuildProgress.fixWords(f)) }
            }
            if d.hasFailed, let why = d.diagnosis?.title ?? d.message { Text(why).font(.footnote).foregroundStyle(Brand.error) }
            ButtonRow {
                if !d.isBuilding && !d.hasFailed { DeliveryButtons(delivery: d) }
                if d.hasLog && !d.isBuilding { Button("Show log") { navigate(.buildLog(delivery: d.id, title: d.title)) }.buttonStyle(.borderless) }
                if !d.isBuilding { RemoveBuildButton(delivery: d) }
            }
        }
        .padding(.vertical, 4)
    }
}

/// For when testing misbehaves in a way the Mac can't tell: fix testing, restart MindWheel, look at the Mac's tools
/// again. Always on Test, folded away, and usable while the Mac doesn't answer.
private struct TroubleshootingView: View {
    @Environment(AppModel.self) private var app
    let mac: String
    let repair: RepairNote?
    let rechecking: Bool
    let onRepair: () -> Void
    let onCheck: () -> Void

    var body: some View {
        let connected = app.connection.state.isConnected
        DisclosureGroup("Troubleshooting") {
            VStack(alignment: .leading, spacing: 8) {
                Text("Builds hang, fail at once, or can't find their tools.")
                Button(repair?.running == true ? "Fixing testing…" : "Fix testing", action: onRepair)
                    .buttonStyle(.bordered).disabled(!connected || repair?.running == true)
                Text("Stops builds that hang, Xcode's and other build tools' background processes and dev servers on \(mac), then reads its shell settings and tools again.")
                    .font(.footnote).foregroundStyle(.secondary)
                if let repair { RepairResult(repair: repair) }
            }
            .padding(.vertical, 4)
            VStack(alignment: .leading, spacing: 8) {
                Text("Nothing else helps, or \(mac) stops answering.")
                RestartMindWheelButton().buttonStyle(.bordered)
                Text("Quits MindWheel on \(mac) and opens it again; the phone reconnects by itself. Builds under way stop.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            .padding(.vertical, 4)
            VStack(alignment: .leading, spacing: 8) {
                Text("A tool was installed or set up since.")
                Button(rechecking ? "Checking \(mac) again…" : "Check \(mac) again", action: onCheck)
                    .buttonStyle(.bordered).disabled(!connected || rechecking)
                Text("Looks at \(mac)'s tools and this project's set-up again.").font(.footnote).foregroundStyle(.secondary)
            }
            .padding(.vertical, 4)
        }
    }
}

private struct SetupTargetRow: View {
    let target: JSONObject

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(target.string("title") ?? target.text("id") ?? "").font(.subheadline.weight(.semibold))
            Text([target.string("methodTitle") ?? target.string("method"), target.bool("ready") == true ? "Ready" : "Not ready"].compactMap { $0 }.joined(separator: " · "))
                .font(.footnote).foregroundStyle(.secondary)
            ForEach(Array(target.objects("checklist").enumerated()), id: \.offset) { _, c in
                let status = c.string("status")
                VStack(alignment: .leading, spacing: 2) {
                    Label(c.string("title") ?? "", icon: status == "ok" ? "checkmark.circle" : status == "missing" ? "xmark.circle" : "questionmark.circle")
                        .foregroundStyle(status == "ok" ? Brand.done : status == "missing" ? Brand.error : .secondary)
                    if status != "ok", let help = c.string("help") { Text(help).font(.footnote).foregroundStyle(.secondary) }
                }
                .font(.subheadline)
            }
        }
        .padding(.vertical, 4)
    }
}

private struct FindingRow: View {
    let finding: JSONObject

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(finding.string("title") ?? "").font(.subheadline.weight(.medium))
            let lines = [finding.string("detail"), finding.string("canStill").map { "Can still: \($0)" }, finding.string("cannot").map { "Can't: \($0)" }].compactMap { $0 }
            if !lines.isEmpty { Text(lines.joined(separator: "\n")).font(.footnote).foregroundStyle(.secondary) }
        }
        .padding(.vertical, 2)
    }
}
