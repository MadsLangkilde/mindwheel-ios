import MindWheelCore
import SwiftUI

// Task requests (remote-api.md, "Task requests"): on the phone's own Mac, others' tasks that wait for the user's
// word; on someone else's MindWheel, adding tasks to a factory shared with the phone and the phone's own requests.

extension TaskRequest.Status {
    var itemStatus: ItemStatus {
        switch self {
        case .pending: return .waiting
        case .approved: return .done
        case .declined, .failed: return .needsYou
        case .withdrawn: return .idle
        }
    }
}

/// What a request adds, a line each, the first few with "and N more".
private struct RequestWhat: View {
    let request: TaskRequest

    private var shown: [String] { Array(request.what.prefix(5)) }

    private var description: String? {
        guard let d = request.description, !d.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, request.titles.count == 1 else { return nil }
        return d
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(shown.enumerated()), id: \.offset) { _, t in
                Text(verbatim: "• \(t)").fixedSize(horizontal: false, vertical: true)
            }
            if request.what.count > shown.count {
                Text(verbatim: "and \(request.what.count - shown.count) more").font(.footnote).foregroundStyle(.secondary)
            }
            if let description {
                Text(description).font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// One request that waits for the user's word: who wants to add what to which factory, a note to send with the
/// answer, Approve and Decline. `decide` answers it and throws the Mac's sentence when that fails. In a list it shows
/// as a row (`framed` false), elsewhere as a card of its own.
struct ApprovalCard: View {
    let request: TaskRequest
    var framed = true
    let decide: (Bool, String?) async throws -> Void
    @State private var note = ""
    @State private var noting = false
    @State private var busy: Bool?
    @State private var problem: String?

    var body: some View {
        if framed {
            content
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Brand.attention.opacity(0.08), in: RoundedRectangle(cornerRadius: 16))
                .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Brand.attention.opacity(0.35), lineWidth: 1))
        } else {
            content.padding(.vertical, 4)
        }
    }

    private var approveTitle: String { busy == true ? "Approving…" : "Approve" }
    private var declineTitle: String { busy == false ? "Declining…" : "Decline" }

    private var noteLabel: String { "Note to \(request.byName.isEmpty ? "them" : request.byName) (optional)" }

    private var content: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(request.headline).font(.headline).fixedSize(horizontal: false, vertical: true)
            Text(request.who).font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            RequestWhat(request: request)
            if noting {
                TextField(noteLabel, text: $note, axis: .vertical)
                    .lineLimit(1...4)
                    .textFieldStyle(.roundedBorder)
            }
            if let problem { Text(problem).font(.footnote).foregroundStyle(Brand.error) }
            ButtonRow {
                Button(approveTitle) { go(true) }.buttonStyle(.borderedProminent)
                Button(declineTitle) { go(false) }
                if !noting { Button("Add a note") { noting = true }.buttonStyle(.borderless) }
            }
            .disabled(busy != nil)
            .padding(.top, 2)
        }
    }

    private func go(_ approve: Bool) {
        busy = approve
        problem = nil
        let n = note
        Task {
            do {
                try await decide(approve, n)
            } catch {
                if !error.isCancellation { problem = error.userMessage }
            }
            busy = nil
        }
    }
}

/// A decided (or own) request in a list: what it was, how it went and the approver's note, with Withdraw for the
/// phone's own while they wait.
struct RequestRow: View {
    let request: TaskRequest
    var withdraw: (() async throws -> Void)?
    @State private var busy = false
    @State private var problem: String?

    private var title: String {
        guard request.mine, !request.what.isEmpty else { return request.headline }
        return request.what.joined(separator: ", ")
    }

    private var subtitle: String {
        let parts: [String?] = [request.mine ? request.factoryName : request.who, request.isPending ? nil : request.outcome, problem]
        return parts.compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private var withdrawTitle: String { busy ? "Withdrawing…" : "Withdraw" }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.body.weight(.medium)).fixedSize(horizontal: false, vertical: true)
            if !subtitle.isEmpty {
                Text(subtitle).font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            FlowLayout {
                StatusChip(text: request.status.title, status: request.status.itemStatus)
                if let withdraw, request.isPending, request.mine {
                    Button(withdrawTitle) {
                        busy = true
                        problem = nil
                        Task {
                            do {
                                try await withdraw()
                            } catch {
                                if !error.isCancellation { problem = error.userMessage }
                            }
                            busy = false
                        }
                    }
                    .buttonStyle(.borderless)
                    .disabled(busy)
                }
            }
        }
        .padding(.vertical, 2)
    }
}

/// On Home, under the header: task requests from other people that wait for the user's word, answerable right here.
/// Nothing shows while none wait, or on a Mac without approvals. A modifier, so that it loads while it shows nothing.
struct ApprovalsOnHome: ViewModifier {
    @Environment(AppModel.self) private var app
    @Environment(\.navigate) private var navigate
    @State private var waiting: [TaskRequest] = []
    @State private var tick = 0

    private var on: Bool { app.hasFeature(TaskRequests.feature) }

    func body(content: Content) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            content
            if on && !waiting.isEmpty { requests }
        }
        .task(id: "\(tick)#\(on)") { await load(on) }
        .reload(on: [TaskRequests.changed], tick: $tick)
    }

    private var requests: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(verbatim: "Waiting for your approval · \(waiting.count)").font(.headline).accessibilityAddTraits(.isHeader)
            ForEach(Array(waiting.prefix(2))) { r in
                ApprovalCard(request: r) { approve, note in
                    _ = try await app.call("factory.request.decide", TaskRequests.decideParams(r.id, approve: approve, note: note))
                    await load(true)
                }
            }
            if waiting.count > 2 {
                ButtonRow { Button("See all") { navigate(.approvals()) } }
            }
        }
    }

    private func load(_ on: Bool) async {
        guard on else {
            waiting = []
            return
        }
        guard let r = try? await app.call("factory.requests", TaskRequests.listParams(pendingOnly: true)) else { return }
        waiting = TaskRequests.needsYou(TaskRequest.list(r))
    }
}

/// On the phone's own factory, under its controls: how many task requests wait on it, opening them. A modifier, so
/// that it loads while it shows nothing.
struct FactoryApprovalsLine: ViewModifier {
    @Environment(AppModel.self) private var app
    @Environment(\.navigate) private var navigate
    let factory: String
    let name: String
    @State private var count = 0
    @State private var tick = 0

    private var on: Bool { app.hasFeature(TaskRequests.feature) }

    private var line: String { count == 1 ? "1 request waiting for approval" : "\(count) requests waiting for approval" }

    func body(content: Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            content
            if on && count > 0 {
                ButtonRow {
                    Button(line) {
                        navigate(.approvals(factory: factory, name: name))
                    }
                }
            }
        }
        .task(id: "\(factory)#\(tick)#\(on)") {
            guard on, let r = try? await app.call("factory.requests", TaskRequests.listParams(factory: factory, pendingOnly: true)) else { return }
            count = TaskRequests.needsYou(TaskRequest.list(r)).count
        }
        .reload(on: [TaskRequests.changed], tick: $tick)
    }
}

/// Every task request on the phone's Mac (or one factory's): the waiting ones to answer, then what was decided.
struct ApprovalsView: View {
    @Environment(AppModel.self) private var app
    let factory: String?
    let name: String?
    @State private var tick = 0

    var body: some View {
        Loading(key: "approvals/\(factory ?? "")", trigger: tick) {
            TaskRequest.list(try await app.call("factory.requests", TaskRequests.listParams(factory: factory)))
        } content: { list, reload in
            requests(list, reload)
        }
        .navigationTitle(name.map { "Requests for \($0)" } ?? "Task requests")
        .navigationBarTitleDisplayMode(.inline)
        .reload(on: [TaskRequests.changed], tick: $tick)
    }

    private func requests(_ list: [TaskRequest], _ reload: @escaping () async -> Void) -> some View {
        let all = TaskRequests.ordered(list)
        let waiting = TaskRequests.needsYou(all)
        let rest = all.filter { r in !waiting.contains(r) }
        return List {
            Section {
                if waiting.isEmpty { ListEmptyState(text: "Nothing waits for your approval.", systemImage: "checkmark.circle") }
                ForEach(waiting) { r in
                    ApprovalCard(request: r, framed: false) { approve, note in
                        _ = try await app.call("factory.request.decide", TaskRequests.decideParams(r.id, approve: approve, note: note))
                        await reload()
                    }
                }
            } header: {
                Text("Waiting for your approval")
            } footer: {
                Text("People with a Member role add tasks for approval by default; an Admin adds directly and approves others'. Change it per factory in Share…, and roles in Network.")
            }
            if !rest.isEmpty {
                Section("Decided") {
                    ForEach(rest) { r in RequestRow(request: r) }
                }
            }
        }
    }
}

// MARK: On someone else's MindWheel

/// Adding tasks to a factory someone else shares: one per line. Straight in or sent for approval, as its owner lets
/// the phone's user; the Mac's line says which.
struct GuestAddTasks: View {
    let connection: GuestConnection
    let factory: SharedFactory
    var added: () async -> Void = {}
    @State private var open = false
    @State private var text = ""
    @State private var busy = false
    @State private var said: String?
    @State private var failed = false

    private var titles: [String] { QuickWork.titles(text) }

    private var addTitle: String {
        if busy { return "Sending…" }
        return titles.count > 1 ? "Add \(titles.count) tasks" : "Add task"
    }

    var body: some View {
        if factory.mayAdd {
            VStack(alignment: .leading, spacing: 8) {
                if open {
                    Text("Add tasks").font(.headline)
                    TextField("One task per line", text: $text, axis: .vertical)
                        .lineLimit(3...10)
                        .textFieldStyle(.roundedBorder)
                        .disabled(busy)
                    Text(factory.adding == .approval ? "They wait until the owner or an admin approves them." : "They go into the factory at once.")
                        .font(.footnote).foregroundStyle(.secondary)
                    ButtonRow {
                        Button(addTitle) { add() }
                            .buttonStyle(.borderedProminent)
                            .disabled(titles.isEmpty || busy)
                        Button("Cancel") { open = false }
                            .buttonStyle(.borderless)
                            .disabled(busy)
                    }
                } else {
                    ButtonRow {
                        Button {
                            open = true
                            said = nil
                        } label: {
                            Label(factory.adding == .approval ? "Add tasks for approval" : "Add tasks", icon: "plus")
                        }
                    }
                }
                if let said {
                    Text(said).font(.footnote).foregroundStyle(failed ? Brand.error : .secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func add() {
        busy = true
        let params = TaskRequests.addParams(factory: factory.id, text: text)
        Task {
            do {
                let r = TaskRequests.added(try await connection.rpc.call("work.create", params, timeout: 60))
                said = r.text
                failed = false
                text = ""
                open = false
                await connection.refresh()
                await added()
            } catch {
                if !error.isCancellation {
                    said = error.userMessage
                    failed = true
                }
            }
            busy = false
        }
    }
}

/// Task requests on a factory someone else shares, as sections: for an admin, the others' waiting ones to approve or
/// decline; then the phone's own, with Withdraw while they wait. `requests` comes from `GuestRequestSections.load`.
struct GuestRequestSections: View {
    let connection: GuestConnection
    let requests: [TaskRequest]
    let role: MemberRole?
    let reload: () async -> Void

    private var toDecide: [TaskRequest] { role == .admin ? TaskRequests.needsYou(TaskRequests.ordered(requests)) : [] }
    private var mine: [TaskRequest] { TaskRequests.ordered(requests).filter(\.mine) }

    var body: some View {
        if !toDecide.isEmpty {
            Section {
                ForEach(toDecide) { r in
                    ApprovalCard(request: r, framed: false) { approve, note in
                        _ = try await connection.rpc.call("factory.request.decide", TaskRequests.decideParams(r.id, approve: approve, note: note))
                        await reload()
                    }
                }
            } header: {
                Text(verbatim: "Waiting for your approval · \(toDecide.count)")
            }
        }
        if !mine.isEmpty {
            Section("Your requests") {
                ForEach(mine) { r in
                    RequestRow(request: r) {
                        _ = try await connection.rpc.call("factory.request.withdraw", TaskRequests.withdrawParams(r.id))
                        await reload()
                    }
                }
            }
        }
    }

    /// The factory's requests the phone may see; none from a MindWheel without approvals.
    static func load(_ c: GuestConnection, factory: String) async -> [TaskRequest]? {
        guard let r = try? await c.rpc.call("factory.requests", TaskRequests.listParams(factory: factory)) else { return nil }
        return TaskRequest.list(r)
    }
}

// MARK: Sharing

/// In a factory's sharing: how each role adds tasks to it, and exceptions for the people its rules name (`people`,
/// key ids, named by `name`).
struct AddingTasksSections: View {
    let adding: FactoryAdding
    let people: [String]
    let name: (String) -> String
    let change: (FactoryAdding) -> Void

    var body: some View {
        Section {
            ForEach(MemberRole.allCases) { r in
                Picker(r.title, selection: Binding(get: { adding.mode(r).rawValue },
                                                   set: { v in if let m = TaskAdding(rawValue: v) { change(adding.with(r, m)) } })) {
                    ForEach(TaskAdding.allCases) { m in Text(m.title).tag(m.rawValue) }
                }
                .pickerStyle(.menu)
            }
        } header: {
            Text("Adding tasks")
        } footer: {
            Text("You always add directly. With Needs approval, their tasks wait for you or an admin.")
        }
        if !people.isEmpty {
            Section("Exceptions") {
                ForEach(people, id: \.self) { id in
                    Picker(name(id), selection: Binding(get: { adding.people[id]?.rawValue ?? "" },
                                                        set: { v in change(adding.with(person: id, TaskAdding(rawValue: v))) })) {
                        Text("As their role says").tag("")
                        ForEach(TaskAdding.allCases) { m in Text(m.title).tag(m.rawValue) }
                    }
                    .pickerStyle(.menu)
                }
            }
        }
    }
}
