import MindWheelCore
import SwiftUI

/// Every action of `actions.list`, by area and searchable. Never hard-coded: the Mac adds actions over time.
struct AllActionsView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.navigate) private var navigate
    let area: String?
    @State private var query = ""

    var body: some View {
        Loading {
            try await app.actionCatalog()
        } content: { catalog, _ in
            let filtered = catalog.actions.filter { $0.matches(query) && (area == nil || !query.isEmpty || $0.areaTitle == area || $0.area == area) }
            let groups = ActionInfo.grouped(filtered, order: catalog.areas)
            List {
                if area == nil && query.isEmpty {
                    Section("Every area of the Mac") {
                        FlowLayout {
                            ForEach(ActionInfo.grouped(catalog.actions, order: catalog.areas), id: \.area) { g in
                                Button(ActionInfo.areaTitle(g.area)) { navigate(.allActions(area: ActionInfo.areaTitle(g.area))) }
                                    .buttonStyle(.bordered)
                            }
                        }
                    }
                }
                if groups.isEmpty { ListEmptyState(text: query.isEmpty ? "No actions here." : "No action matches “\(query)”.") }
                ForEach(groups, id: \.area) { g in
                    Section(ActionInfo.areaTitle(g.area)) {
                        ForEach(g.actions) { a in
                            Button { navigate(.runAction(name: a.name, defaults: [:])) } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack {
                                        Text(a.title).foregroundStyle(.primary)
                                        if a.isRisky { Image(icon: "exclamationmark.shield").foregroundStyle(Brand.error).accessibilityLabel("Asks first") }
                                    }
                                    if !a.about.isEmpty { Text(a.about).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.leading) }
                                }
                            }
                        }
                    }
                }
            }
            .searchable(text: $query, prompt: "Find an action")
        }
        .navigationTitle(area ?? "All actions")
    }
}

/// A form made from an action's JSON schema; risky ones ask first (the Mac decides).
struct RunActionView: View {
    @Environment(AppModel.self) private var app
    let name: String
    let defaults: [String: String]
    @State private var values: [String: String]?
    @State private var running = false
    @State private var outcome: ActionOutcome?
    @State private var showProblems = false

    var body: some View {
        Loading {
            try await app.actionCatalog().actions.first { $0.name == name }
        } content: { info, _ in
            if let info {
                form(info)
            } else {
                List { ListEmptyState(text: "The Mac doesn't have this action.", detail: "Update MindWheel on the Mac.") }
            }
        }
        .navigationTitle(humanize(name.replacingOccurrences(of: ".", with: " ")))
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder private func form(_ info: ActionInfo) -> some View {
        let v = values ?? ActionForm.initial(info.params, defaults: defaults.merging(scopeDefault(info)) { a, _ in a })
        let problems = ActionForm.problems(info.params, v)
        Form {
            if !info.about.isEmpty { Section { Text(info.about) } }
            if !info.params.isEmpty {
                Section("Details") {
                    ForEach(info.params) { p in
                        ParamField(spec: p, value: Binding(get: { (values ?? v)[p.name] ?? "" }, set: { new in
                            var all = values ?? v
                            all[p.name] = new
                            values = all
                        }), problem: showProblems ? problems[p.name] : nil)
                    }
                }
            }
            Section {
                Button {
                    showProblems = true
                    guard problems.isEmpty else { return }
                    Task {
                        running = true
                        defer { running = false }
                        do { outcome = try await app.runAction(name, ActionForm.toParams(info.params, v)) } catch { app.problem(error) }
                    }
                } label: {
                    HStack { if running { ProgressView() }; Text(info.isRisky ? "Run (asks first)" : "Run") }
                }
                .disabled(running)
            }
            if let o = outcome {
                Section("Result") {
                    Label(o.speech.isEmpty ? statusText(o.status) : o.speech, icon: o.ok ? "checkmark.circle" : o.status == .cancelled ? "xmark.circle" : "exclamationmark.triangle")
                        .foregroundStyle(o.ok ? Brand.done : o.status == .cancelled ? .secondary : Brand.error)
                }
                DataBlocksView(blocks: DataView.blocks(o.dataValue))
            }
        }
        .onAppear { if values == nil { values = v } }
    }

    private func scopeDefault(_ info: ActionInfo) -> [String: String] {
        guard info.params.contains(where: { $0.name == "scope" }), let s = app.currentScope else { return [:] }
        return ["scope": s]
    }

    private func statusText(_ s: ActionOutcome.Status) -> String {
        switch s {
        case .done: return "Done."
        case .cancelled: return "Cancelled."
        case .failed: return "That didn't work."
        case .needsConfirmation: return "Waiting for your yes."
        }
    }
}

struct ParamField: View {
    let spec: ActionParamSpec
    @Binding var value: String
    let problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            switch spec.type {
            case .boolean:
                Toggle(label, isOn: Binding(get: { value == "true" }, set: { value = $0 ? "true" : "false" }))
            case _ where !spec.choices.isEmpty:
                Picker(label, selection: $value) {
                    if !spec.required { Text("—").tag("") }
                    ForEach(spec.choices, id: \.self) { Text(humanize($0)).tag($0) }
                }
            case .strings:
                Text(label).font(.subheadline)
                TextField("One per line", text: $value, axis: .vertical).lineLimit(2...6)
            case .integer, .number:
                Text(label).font(.subheadline)
                TextField(spec.label, text: $value).keyboardType(spec.type == .integer ? .numberPad : .decimalPad)
            case .string:
                Text(label).font(.subheadline)
                TextField(spec.label, text: $value, axis: .vertical).lineLimit(1...6)
            }
            if !spec.about.isEmpty { Text(spec.about).font(.caption).foregroundStyle(.secondary) }
            if let problem { Text(problem).font(.caption).foregroundStyle(Brand.error) }
        }
    }

    private var label: String { spec.required ? spec.label : "\(spec.label) (optional)" }
}

/// Any data from the Mac, shown as fields, text and rows; rows that are entries, sessions or work items open.
struct DataBlocksView: View {
    @Environment(\.navigate) private var navigate
    let blocks: [DataBlock]

    var body: some View {
        ForEach(Array(blocks.enumerated()), id: \.offset) { _, b in
            switch b {
            case let .text(label, text):
                Section(label ?? "") { Text(text).textSelection(.enabled) }
            case let .fields(label, fields):
                Section(label ?? "") {
                    ForEach(fields, id: \.self) { f in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(f.key).font(.caption).foregroundStyle(.secondary)
                            Text(f.value).textSelection(.enabled)
                        }
                    }
                }
            case let .rows(label, rows):
                Section(label ?? "") {
                    ForEach(rows) { r in
                        Button { if let l = r.link { open(l) } } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(r.title).foregroundStyle(.primary).multilineTextAlignment(.leading)
                                if !r.subtitle.isEmpty { Text(r.subtitle).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.leading) }
                                ForEach(r.details, id: \.self) { d in
                                    Text("\(d.key): \(d.value)").font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.leading)
                                }
                            }
                        }
                        .disabled(r.link == nil)
                    }
                }
            }
        }
    }

    private func open(_ l: DataRow.Link) {
        switch l {
        case .entry(let id): navigate(.entry(id: id))
        case .session(let id, let title): navigate(.sessionChat(id: id, title: title))
        case .workItem(let id): navigate(.workItem(id: id))
        }
    }
}

/// A section the phone shows from one of the Mac's actions (Today, Reminders, Strategies…), with the area's other
/// actions a tap away.
struct ActionDataView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.navigate) private var navigate
    let title: String
    let action: String
    let area: String
    let about: String

    /// Reminders keep to the current scope (`ScopedReminders`).
    private var reminders: Bool { action == "reminders.list" }

    private func load() async throws -> ActionOutcome {
        guard reminders else { return try await app.runAction(action, JSONObject()) }
        let visible = app.visibleScopes
        return ScopedReminders.keep(try await app.runAction(action, jsonOf(("scope", app.currentScope))), visible: visible)
    }

    var body: some View {
        Loading(key: "\(action)#\(app.currentScope ?? "")") {
            try await load()
        } content: { o, _ in
            List {
                Section {
                    Text(about).foregroundStyle(.secondary)
                    if reminders, let elsewhere = ScopedReminders.elsewhere(app.currentScope, scopes: app.connection.lastHello?.scopes) {
                        Text("Reminders of no scope show in \(elsewhere).").font(.footnote).foregroundStyle(.secondary)
                    }
                    Button { navigate(.allActions(area: area)) } label: { Label("\(area) actions", icon: "bolt") }
                }
                if !o.ok { Section { Label(o.speech, icon: "exclamationmark.triangle").foregroundStyle(Brand.error) } }
                let blocks = DataView.blocks(o.dataValue)
                if blocks.isEmpty && o.ok { Section { ListEmptyState(text: o.speech.isEmpty ? "Nothing here." : o.speech) } }
                DataBlocksView(blocks: blocks)
            }
        }
        .navigationTitle(title)
    }
}
