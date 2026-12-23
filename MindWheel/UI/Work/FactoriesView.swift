import MindWheelCore
import SwiftUI

func factoryStatusTitle(_ status: String) -> String {
    switch status {
    case "never": return "Hasn't run"
    case "windingDown": return "Finishing up"
    default: return status.prefix(1).uppercased() + status.dropFirst()
    }
}

/// Deletes a factory after the user said yes, and says how it went.
@MainActor
func deleteFactory(_ app: AppModel, id: String, name: String) async -> Bool {
    do {
        _ = try await app.call("factory.config.delete", jsonOf(("id", id)))
        app.bumpRefresh()
        return true
    } catch {
        app.problem("Couldn't delete \(name): \(error.userMessage)")
        return false
    }
}

let factoryDeleteMessage = "The factory and its settings go away. If it is running, it stops first; sessions it started keep their work."

/// The software factories of the phone's project: how each runs, what's on its board and what's in main; a tap opens
/// its board, its options start, pause, resume and stop it. `filter` keeps only those running or those with questions.
struct FactoriesView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.navigate) private var navigate
    var filter: String?
    @State private var tick = 0
    @State private var deleting: Factory?
    @State private var settingsFor: Factory?
    @State private var pending: (factory: String, action: String)?

    var body: some View {
        let scope = app.currentScope
        Loading(key: scope ?? "", trigger: tick) {
            let all = try await app.workData("factories.status", jsonOf(("scope", scope))).objects("factories").map(Factory.parse)
            return Factory.relevant(all, scope: scope, allScopes: app.scopes)
        } content: { all, _ in
            let factories = FactoryControls.filtered(all, filter)
            List {
                Section {
                    Text("A factory takes work items, builds them in sessions and opens pull requests, asking you when it needs to.")
                        .foregroundStyle(.secondary)
                    ButtonRow {
                        Button { navigate(.factoryEditor(id: nil, duplicate: false)) } label: { Label("New factory", icon: "plus") }
                            .buttonStyle(.borderedProminent)
                        Button { navigate(.allActions(area: "Factories")) } label: { Label("Factory actions", icon: "bolt") }
                    }
                }
                if factories.isEmpty {
                    if let filter {
                        ListEmptyState(text: filter == "running" ? "No factory is running right now." : "No factory asks you anything right now.",
                                       systemImage: "gearshape.2")
                    } else {
                        VStack(alignment: .leading, spacing: 8) {
                            ListEmptyState(text: scope == nil ? "No factories yet." : "No factory works in this project yet.", systemImage: "gearshape.2")
                            Button("Create one") { navigate(.factoryEditor(id: nil, duplicate: false)) }.buttonStyle(.bordered)
                        }
                    }
                }
                ForEach(factories) { f in
                    FactoryCard(factory: f, pending: pending?.factory == f.id ? pending?.action : nil, run: run,
                                settings: { settingsFor = f }, delete: { deleting = f })
                }
            }
        }
        .navigationTitle("Software Factories")
        .reload(on: ["factory.changed"], tick: $tick)
        .sheet(item: $settingsFor) { f in FactorySettingsSheet(factory: f) { tick += 1 } }
        .confirmationDialog("Delete \(deleting?.name ?? "the factory")?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible, presenting: deleting) { f in
            Button("Delete", role: .destructive) { Task { if await deleteFactory(app, id: f.id, name: f.name) { tick += 1 } } }
        } message: { _ in
            Text(factoryDeleteMessage)
        }
    }

    private func run(_ action: String, _ params: JSONObject) {
        if let id = params.text("factory"), FactoryControls.actions.contains(action) { pending = (id, action) }
        Task {
            await app.runAndReport(action, params)
            pending = nil
            tick += 1
        }
    }
}

/// A factory in the list: its name, its state where the eye lands first (Running, Paused, Hasn't run…) with what needs
/// the user and what works, then what's in main. Tapping it opens its board; the options button holds starting,
/// pausing or stopping it, and Edit, Run settings, Duplicate and Delete.
private struct FactoryCard: View {
    @Environment(\.navigate) private var navigate
    let factory: Factory
    let pending: String?
    let run: (String, JSONObject) -> Void
    let settings: () -> Void
    let delete: () -> Void

    var body: some View {
        let f = factory
        let counts = FactoryControls.counts(f)
        let open = { navigate(.factoryBoard(id: f.id, name: f.name)) }
        Section {
            HStack(alignment: .top, spacing: 8) {
                Button(action: open) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(f.name).font(.headline).foregroundStyle(.primary).multilineTextAlignment(.leading)
                        FlowLayout {
                            if let pending {
                                HStack(spacing: 6) {
                                    ProgressView().controlSize(.small)
                                    Text(FactoryControls.pendingText(pending)).font(.subheadline).foregroundStyle(.secondary)
                                }
                            } else {
                                StatusChip(text: factoryStatusTitle(f.status), status: factoryItemStatus(f.status))
                            }
                            if let n = counts.needsYou { StatusChip(text: n, status: .needsYou) }
                            ForEach(counts.others, id: \.self) { Chip(text: $0) }
                        }
                        if f.status == "windingDown" && pending == nil {
                            Text("Finishing the steps it's on, then it stops.").font(.footnote).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        if let m = f.mainText { Text(m).font(.footnote).foregroundStyle(.secondary).lineLimit(3) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                Menu {
                    ForEach(Array(FactoryControls.buttons(f.status).enumerated()), id: \.offset) { _, b in
                        Button(b.title) { run(b.action, jsonOf(("factory", f.id))) }
                    }
                    Divider()
                    Button(action: open) { Label("Open the board", glyph: .boardColumn) }
                    Button { navigate(.factoryEditor(id: f.id, duplicate: false)) } label: { Label("Edit", icon: "pencil") }
                    Button(action: settings) { Label("Run settings", icon: "slider.horizontal.3") }
                    Button { navigate(.factoryEditor(id: f.id, duplicate: true)) } label: { Label("Duplicate", icon: "plus.square.on.square") }
                    Button(role: .destructive, action: delete) { Label("Delete", icon: "trash") }
                } label: {
                    Image(icon: "ellipsis.circle").imageScale(.large)
                }
                .buttonStyle(.borderless)
                .disabled(pending != nil)
                .accessibilityLabel("Options for \(f.name)")
            }
            .padding(.vertical, 4)
        }
    }
}

/// How a factory runs (`factory.settings`): work items at once, when it asks, and how long it runs.
private struct FactorySettingsSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let factory: Factory
    var saved: () -> Void
    @State private var maxParallel: Int
    @State private var questions: String
    @State private var runs = "keep"
    @State private var hours = "4"
    @State private var busy = false

    init(factory: Factory, saved: @escaping () -> Void) {
        self.factory = factory
        self.saved = saved
        _maxParallel = State(initialValue: factory.maxParallel)
        _questions = State(initialValue: factory.questionsMode.isEmpty ? "whenUnsure" : factory.questionsMode)
    }

    private var hoursValue: Double? { Double(hours.replacingOccurrences(of: ",", with: ".").trimmingCharacters(in: .whitespaces)) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    WorkChoice(label: "Work items at once", selection: String(maxParallel),
                               choices: FactoryChoices.parallel.map { (String($0), String($0)) }) { maxParallel = Int($0) ?? maxParallel }
                    WorkChoice(label: "Questions", selection: questions, choices: FactoryChoices.questions.map { ($0.0, $0.1) }) { questions = $0 }
                }
                Section {
                    WorkChoice(label: "Runs", selection: runs, choices: [("keep", "As it is set now"), ("untilStopped", "Until I stop it"), ("hours", "For a number of hours")]) { runs = $0 }
                    if runs == "hours" {
                        TextField("Hours", text: $hours).keyboardType(.decimalPad)
                        if (hoursValue ?? 0) <= 0 { Text("The number of hours must be more than 0.").font(.caption).foregroundStyle(Brand.error) }
                    }
                } footer: {
                    Text("For everything else, edit the factory.")
                }
            }
            .navigationTitle(factory.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { Task { await save() } }.disabled(busy || (runs == "hours" && (hoursValue ?? 0) <= 0))
                }
            }
        }
        .workSheetChrome()
    }

    private func save() async {
        busy = true
        defer { busy = false }
        var p = jsonOf(("factory", factory.id), ("max_parallel", maxParallel), ("questions", questions))
        if runs == "untilStopped" { p["hours"] = .number(0) }
        if runs == "hours", let h = hoursValue { p["hours"] = .number(h) }
        if await app.runAndReport("factory.settings", p)?.ok == true {
            saved()
            dismiss()
        }
    }
}
