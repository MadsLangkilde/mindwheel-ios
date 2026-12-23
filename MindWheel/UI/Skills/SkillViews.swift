import MindWheelCore
import SwiftUI

private let draftTimeout: TimeInterval = 180
private let pluginTimeout: TimeInterval = 120

/// `plugins.list`, or why there are none: the brain has no plugins (`unavailable`).
private struct PluginsLoad {
    var plugins: Plugins?
    var unavailable: String?
}

/// What the session's AI can use, as on the Mac: its skills (the user's own open in an editor), its plugins, and its
/// tools (MCP servers). Everything loads again on `skills.changed`.
struct SkillsToolsView: View {
    @Environment(AppModel.self) private var app
    var tab = "skills"
    @State private var picked: String?
    @State private var version = 0
    @State private var noPlugins: String?

    private var shownTab: String {
        let t = picked ?? tab
        return t == "plugins" && noPlugins != nil ? "skills" : t
    }

    /// Skills | Plugins | Tools, as the first row of the part's list: it scrolls away with it.
    private var choice: some View {
        VStack(alignment: .leading, spacing: 4) {
            FlowLayout {
                ChoicePill("Skills", selected: shownTab == "skills") { picked = "skills" }
                if noPlugins == nil { ChoicePill("Plugins", selected: shownTab == "plugins") { picked = "plugins" } }
                ChoicePill("Tools", selected: shownTab == "tools") { picked = "tools" }
            }
            if let noPlugins {
                Text(noPlugins).font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .listRowBackground(Color.clear)
        .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
    }

    var body: some View {
        Group {
            switch shownTab {
            case "plugins": PluginsPart(version: version) { noPlugins = $0 }
            case "tools": ToolsPart(version: version)
            default: SkillsPart(version: version)
            }
        }
        .environment(\.listHeader, AnyView(choice))
        .frame(maxHeight: .infinity, alignment: .top)
        .navigationTitle("Skills and tools")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            for await (name, _) in app.events.stream() where name == "skills.changed" { version += 1 }
        }
    }
}

private struct SkillsPart: View {
    @Environment(AppModel.self) private var app
    @Environment(\.navigate) private var navigate
    let version: Int

    var body: some View {
        Loading(key: app.currentScope ?? "", trigger: version) {
            SkillInfo.list(try await app.call("skills.list", jsonOf(("scope", app.currentScope))))
        } content: { skills, _ in
            let groups = SkillGroups.of(skills)
            List {
                ListHeaderSection()
                Section {
                    Text("Type / in a session's message box to use one.").font(.footnote).foregroundStyle(.secondary)
                    ButtonRow {
                        Button { navigate(.skillEditor(name: nil, location: "user", scope: app.currentScope)) } label: { Label("Add skill", icon: "plus") }
                    }
                    if groups.isEmpty { ListEmptyState(text: "No skills yet.", systemImage: "wand.and.stars") }
                }
                ForEach(groups) { g in
                    Section {
                        ForEach(g.skills) { s in SkillRow(skill: s) }
                    } header: {
                        Text("\(g.title) · \(g.skills.count)")
                    }
                }
            }
        }
    }
}

private struct SkillRow: View {
    @Environment(\.navigate) private var navigate
    let skill: SkillInfo

    private var opens: Bool { skill.isOwn && (skill.editable || skill.location != nil) }

    var body: some View {
        Button {
            if opens { navigate(.skillEditor(name: skill.name, location: skill.location ?? skill.source, scope: skill.scope)) }
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                Text(skill.command).foregroundStyle(.primary).font(.body.monospaced()).multilineTextAlignment(.leading)
                if !skill.description.isEmpty {
                    Text(skill.description).font(.footnote).foregroundStyle(.secondary).lineLimit(2).multilineTextAlignment(.leading)
                }
                Text(skill.sourceLabel).font(.caption.weight(.medium)).foregroundStyle(Brand.accent)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .allowsHitTesting(opens)
    }
}

private struct PluginsPart: View {
    @Environment(AppModel.self) private var app
    let version: Int
    let unavailable: (String?) -> Void
    @State private var query = ""
    @State private var searched = ""
    @State private var busy: Set<String> = []
    @State private var enabled: [String: Bool] = [:]
    @State private var uninstalling: PluginInfo?
    @State private var tick = 0

    var body: some View {
        Loading(key: searched, trigger: "\(version)#\(tick)") {
            try await load()
        } content: { loaded, _ in
            List {
                ListHeaderSection()
                Section {
                    Text("New plugins work in sessions started after they're installed.").font(.footnote).foregroundStyle(.secondary)
                }
                if let p = loaded.plugins {
                    Section {
                        if p.installed.isEmpty { ListEmptyState(text: "No plugins installed.", systemImage: "puzzlepiece") }
                        ForEach(p.installed) { installedRow($0) }
                    } header: {
                        Text("Installed · \(p.installed.count)")
                    }
                    Section("Available") {
                        TextField("Search plugins", text: $query)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .onSubmit { searched = query.trimmingCharacters(in: .whitespaces) }
                        if p.available.isEmpty {
                            ListEmptyState(text: searched.isEmpty ? "The marketplaces offer nothing more." : "No plugin matches “\(searched)”.",
                                           systemImage: "magnifyingglass")
                        }
                        ForEach(p.available) { availableRow($0) }
                    }
                } else if let u = loaded.unavailable {
                    ListEmptyState(text: u, systemImage: "puzzlepiece")
                }
            }
        }
        .task(id: query) {
            let q = query.trimmingCharacters(in: .whitespaces)
            guard q != searched else { return }
            try? await Task.sleep(nanoseconds: 400_000_000)
            if !Task.isCancelled { searched = q }
        }
        .alert("Uninstall \(uninstalling?.name ?? "")?", isPresented: Binding(get: { uninstalling != nil }, set: { if !$0 { uninstalling = nil } }),
               presenting: uninstalling) { pl in
            Button("Uninstall", role: .destructive) { run(pl.id, "plugin.uninstall", jsonOf(("id", pl.id))) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in Text("Its skills and tools go away for new sessions.") }
    }

    private func load() async throws -> PluginsLoad {
        do {
            let r = try await app.call("plugins.list", jsonOf(("available", true), ("query", searched.isEmpty ? nil : searched)), timeout: pluginTimeout)
            unavailable(nil)
            return PluginsLoad(plugins: Plugins.parse(r))
        } catch let e as RemoteError where e.code == ErrorCode.unavailable {
            let m = e.message.isEmpty ? "\(app.connection.lastHello?.brain ?? "This AI") has no plugins." : e.message
            unavailable(m)
            return PluginsLoad(unavailable: m)
        }
    }

    private func installedRow(_ pl: PluginInfo) -> some View {
        let on = enabled[pl.id] ?? pl.enabled
        return VStack(alignment: .leading, spacing: 4) {
            Toggle(isOn: Binding(get: { on }, set: { v in
                enabled[pl.id] = v
                run(pl.id, "plugin.set", jsonOf(("id", pl.id), ("enabled", v)))
            })) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(pl.name)
                    let sub = [pl.marketplace, pl.version.isEmpty ? "" : "v\(pl.version)", pl.scope].filter { !$0.isEmpty }.joined(separator: " · ")
                    if !sub.isEmpty { Text(sub).font(.footnote).foregroundStyle(.secondary) }
                }
            }
            .disabled(busy.contains(pl.id))
            if !pl.description.isEmpty { Text(pl.description).font(.footnote).fixedSize(horizontal: false, vertical: true) }
            Button("Uninstall", role: .destructive) { uninstalling = pl }
                .buttonStyle(.borderless)
                .disabled(busy.contains(pl.id))
        }
    }

    private func availableRow(_ a: AvailablePlugin) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(a.name)
            let sub = [a.marketplace, a.installs.map { "\($0) installs" } ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
            if !sub.isEmpty { Text(sub).font(.footnote).foregroundStyle(.secondary) }
            if !a.description.isEmpty { Text(a.description).font(.footnote).fixedSize(horizontal: false, vertical: true) }
            Button(busy.contains(a.id) ? "Installing…" : "Install") {
                run(a.id, "plugin.install", jsonOf(("id", a.id)))
            }
            .buttonStyle(.bordered)
            .disabled(busy.contains(a.id))
        }
    }

    private func run(_ id: String, _ method: String, _ params: JSONObject) {
        busy.insert(id)
        Task {
            do {
                _ = try await app.call(method, params, timeout: pluginTimeout)
            } catch {
                app.problem(error)
                enabled[id] = nil
            }
            busy.remove(id)
            tick += 1
        }
    }
}

private struct ToolsPart: View {
    @Environment(AppModel.self) private var app
    @Environment(\.openURL) private var openURL
    let version: Int
    @State private var tick = 0
    @State private var removing: McpServer?
    @State private var adding = false
    @State private var name = ""
    @State private var url = ""
    @State private var transport = "http"
    @State private var busy = false
    @State private var problem: String?

    var body: some View {
        Loading(trigger: "\(version)#\(tick)") {
            McpServers.parse(try await app.call("mcp.list"))
        } content: { servers, _ in
            List {
                ListHeaderSection()
                Section {
                    Text("Tools are MCP servers the AI can call.").font(.footnote).foregroundStyle(.secondary)
                    ButtonRow {
                        if !adding { Button { adding = true } label: { Label("Add a server", icon: "plus") } }
                        if let link = servers.connectorsURL, let u = URL(string: link) {
                            Button { openURL(u) } label: { Label("Manage connectors", icon: "arrow.up.right.square") }
                        }
                    }
                }
                if adding { addForm }
                Section {
                    if servers.servers.isEmpty { ListEmptyState(text: "No tools yet.", systemImage: "wrench.and.screwdriver") }
                    ForEach(servers.servers) { serverRow($0) }
                }
            }
        }
        .alert("Remove \(removing?.name ?? "")?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
               presenting: removing) { s in
            Button("Remove", role: .destructive) { remove(s) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in Text("The AI can't use its tools any more.") }
    }

    private var addForm: some View {
        Section("Add a server") {
            TextField("Name", text: $name).textInputAutocapitalization(.never).autocorrectionDisabled()
            TextField("Address (https://…)", text: $url).textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
            FlowLayout {
                ChoicePill("HTTP", selected: transport == "http") { transport = "http" }
                ChoicePill("SSE", selected: transport == "sse") { transport = "sse" }
            }
            if let problem { Text(problem).font(.footnote).foregroundStyle(Brand.error) }
            FlowLayout {
                Button(busy ? "Adding…" : "Add") { add() }.buttonStyle(.borderedProminent).disabled(busy)
                Button("Cancel") { adding = false; problem = nil }.buttonStyle(.bordered)
            }
        }
    }

    private func serverRow(_ s: McpServer) -> some View {
        let status: ItemStatus = s.status == "connected" ? .done : s.status == "needsAuth" ? .needsYou : s.status == "failed" ? .needsYou : .idle
        return VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Circle().fill(status.color).frame(width: 9, height: 9)
                Text(s.name)
            }
            if !s.target.isEmpty { Text(s.target).font(.footnote).foregroundStyle(.secondary).textSelection(.enabled) }
            FlowLayout {
                StatusChip(text: s.statusTitle, status: status)
                if !s.originTitle.isEmpty { Chip(text: s.originTitle) }
                if s.removable {
                    Button("Remove", role: .destructive) { removing = s }.buttonStyle(.borderless).font(.caption)
                }
            }
        }
    }

    private func add() {
        problem = McpServers.problem(name: name, url: url)
        if problem != nil { return }
        busy = true
        let n = name.trimmingCharacters(in: .whitespaces)
        Task {
            do {
                _ = try await app.call("mcp.add", jsonOf(("name", n), ("url", url.trimmingCharacters(in: .whitespaces)), ("transport", transport)),
                                       timeout: pluginTimeout)
                name = ""
                url = ""
                adding = false
            } catch {
                problem = error.userMessage
            }
            busy = false
            tick += 1
        }
    }

    private func remove(_ s: McpServer) {
        Task {
            do {
                _ = try await app.call("mcp.remove", jsonOf(("name", s.name)))
            } catch {
                app.problem(error)
            }
            tick += 1
        }
    }
}

/// One of the user's own skills: its SKILL.md to edit and save, delete, or have the AI change as described. A new one
/// starts from what it should do: the AI writes it (`skill.draft`), the user reviews and saves it.
struct SkillEditorView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let name: String?
    var location = "user"
    var scope: String?
    @State private var place: String?
    @State private var skillName = ""
    @State private var content = ""
    @State private var filled = false
    @State private var loadError: String?
    @State private var wanted = ""
    @State private var changing = false
    @State private var proposal: String?
    @State private var busy: String?
    @State private var problem: String?
    @State private var deleting = false

    private var isNew: Bool { name == nil }
    private var placeNow: String { place ?? location }
    private var scopeId: String? { scope ?? app.currentScope }
    private var scopeTitle: String { app.scopes.first { $0.id == scopeId }?.title ?? scopeId ?? "" }

    var body: some View {
        Form {
            if !isNew, let loadError {
                Section { ErrorRetry(message: loadError) { Task { await load() } } }
            } else if !isNew, !filled {
                Section { ProgressView().frame(maxWidth: .infinity, alignment: .leading) }
            }
            if isNew {
                newHead
            } else {
                Section {
                    Text(placeNow == "project" ? "Only in \(scopeTitle)" : "For you, in every project").font(.footnote).foregroundStyle(.secondary)
                }
            }
            if let problem {
                Section { Label(problem, icon: "exclamationmark.triangle").foregroundStyle(Brand.error) }
            }
            if filled && (!isNew || !content.isEmpty) {
                Section("SKILL.md") {
                    TextField("SKILL.md", text: $content, axis: .vertical)
                        .lineLimit(10...60)
                        .font(.footnote.monospaced())
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
                Section {
                    FlowLayout {
                        Button(busy == "save" ? "Saving…" : "Save") { save(content) }
                            .buttonStyle(.borderedProminent)
                            .disabled(busy != nil || skillName.trimmingCharacters(in: .whitespaces).isEmpty
                                      || content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        if !isNew {
                            Button("Change it…") { changing.toggle() }.buttonStyle(.bordered).disabled(busy != nil)
                            Button("Delete", role: .destructive) { deleting = true }.buttonStyle(.bordered).disabled(busy != nil)
                        }
                        Button("Cancel") { dismiss() }.buttonStyle(.bordered)
                    }
                }
            }
            if changing && !isNew {
                Section("Change it") {
                    TextField("What should change?", text: $wanted, axis: .vertical).lineLimit(3...8)
                    FlowLayout {
                        Button(busy == "draft" ? "Writing it…" : "Write the change") { draft() }
                            .buttonStyle(.borderedProminent)
                            .disabled(busy != nil || wanted.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        Button("Cancel") { changing = false }.buttonStyle(.bordered)
                    }
                }
            }
            if let p = proposal {
                Section("The changed version") {
                    Text("Check it, then save it or keep the one you have.").font(.footnote)
                    TextField("", text: Binding(get: { proposal ?? p }, set: { proposal = $0 }), axis: .vertical)
                        .lineLimit(10...60)
                        .font(.footnote.monospaced())
                    FlowLayout {
                        Button("Save this version") {
                            let v = proposal ?? p
                            content = v
                            proposal = nil
                            save(v)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(busy != nil)
                        Button("Keep mine") { proposal = nil }.buttonStyle(.bordered)
                    }
                }
            }
        }
        .navigationTitle(isNew ? "New skill" : "/\(name ?? "")")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            if isNew {
                filled = true
            } else if !filled {
                skillName = name ?? ""
                await load()
            }
        }
        .alert("Delete /\(name ?? "")?", isPresented: $deleting) {
            Button("Delete", role: .destructive) { delete() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("It's removed " + (placeNow == "project" ? "from \(scopeTitle)'s repository" : "from every project") + ". Sessions can't use it any more.")
        }
    }

    @ViewBuilder private var newHead: some View {
        Section {
            TextField("Name (optional)", text: Binding(get: { skillName }, set: { skillName = $0.replacingOccurrences(of: " ", with: "-") }))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Text("Left empty, the AI names it.").font(.footnote).foregroundStyle(.secondary)
        }
        Section("Where") {
            FlowLayout {
                ChoicePill("For me in every project", selected: placeNow == "user") { place = "user" }
                if scopeId != nil { ChoicePill("Only in \(scopeTitle)", selected: placeNow == "project") { place = "project" } }
            }
        }
        Section("What should it do?") {
            TextField("What should it do?", text: $wanted, axis: .vertical).lineLimit(3...8)
            Button(busy == "draft" ? "Writing it…" : content.isEmpty ? "Write it" : "Write it again") { draft() }
                .buttonStyle(.borderedProminent)
                .disabled(busy != nil || wanted.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    private func params(_ extra: [(String, JSONConvertible?)]) -> JSONObject {
        var o = JSONObject()
        let place: [(String, JSONConvertible?)] = [("location", placeNow), ("scope", placeNow == "project" ? scopeId : nil)]
        for (k, v) in extra + place {
            if let v { o[k] = v.json }
        }
        return o
    }

    private func load() async {
        guard let name else { return }
        loadError = nil
        do {
            let r = try await app.call("skill.get", params([("name", name)]))
            content = r.string("content") ?? ""
            filled = true
        } catch {
            loadError = error.userMessage
        }
    }

    private func draft() {
        busy = "draft"
        problem = nil
        let n = skillName.trimmingCharacters(in: .whitespaces)
        Task {
            do {
                let r = try await app.call("skill.draft", params([("description", wanted.trimmingCharacters(in: .whitespacesAndNewlines)),
                                                                  ("name", n.isEmpty ? nil : n), ("content", isNew ? nil : content)]),
                                           timeout: draftTimeout)
                let text = r.string("content") ?? ""
                if isNew {
                    content = text
                    if skillName.trimmingCharacters(in: .whitespaces).isEmpty { skillName = r.string("name") ?? "" }
                } else {
                    proposal = text
                }
                wanted = ""
                changing = false
            } catch {
                problem = error.userMessage
            }
            busy = nil
        }
    }

    private func save(_ text: String) {
        busy = "save"
        problem = nil
        let n = skillName.trimmingCharacters(in: .whitespaces)
        Task {
            do {
                _ = try await app.call("skill.save", params([("name", n), ("content", text)]))
                dismiss()
            } catch {
                problem = error.userMessage
            }
            busy = nil
        }
    }

    private func delete() {
        guard let name else { return }
        Task {
            do {
                _ = try await app.call("skill.delete", params([("name", name)]))
                dismiss()
            } catch {
                problem = error.userMessage
            }
        }
    }
}
