import MindWheelCore
import SwiftUI

/// Archiving and unarchiving sessions, shown at once (an override until the list says so too). Archiving an incognito
/// session deletes it.
@MainActor
@Observable
final class SessionArchive {
    static let shared = SessionArchive()
    var overrides: [String: Bool] = [:]
    /// Sessions the Mac no longer has (deleted there, or not brought back): they stay out of the lists, nothing asks
    /// about them, and their screens leave the back stacks (`NavState.dropSessions`).
    private(set) var gone: Set<String> = []

    func markGone(_ id: String) {
        overrides[id] = nil
        gone.insert(id)
    }

    /// Marks `id` gone when `error` is the Mac saying it has no such session (`SessionGone`); true when it was.
    @discardableResult
    func goneIf(_ id: String?, _ error: Error) -> Bool {
        guard let id, SessionGone.of(error) else { return false }
        markGone(id)
        return true
    }

    /// Brings `id` out of the archive: `session.restore` (older Macs: `session.archive` with `archived: false`). One the
    /// Mac no longer has is marked gone.
    func restore(_ app: AppModel, id: String) async throws -> RestoreOutcome {
        overrides[id] = false
        do {
            let outcome: RestoreOutcome
            do {
                outcome = RestoreOutcome.parse(try await app.call("session.restore", jsonOf(("id", id))))
            } catch let e as RemoteError where e.code == ErrorCode.unknownMethod {
                _ = try await app.call("session.archive", jsonOf(("id", id), ("archived", false)))
                outcome = .restored(nil)
            }
            if case .gone = outcome { markGone(id) }
            return outcome
        } catch {
            overrides[id] = nil
            goneIf(id, error)
            throw error
        }
    }

    func toggle(_ app: AppModel, id: String, archive: Bool, incognito: Bool = false) {
        overrides[id] = archive
        Task {
            do {
                _ = try await app.call("session.archive", jsonOf(("id", id), ("archived", archive)))
                if archive && incognito { markGone(id) }
                app.bumpRefresh()
            } catch {
                overrides[id] = nil
                if !goneIf(id, error) { app.problem(error) }
            }
        }
    }
}

/// A space's sessions: Plan's grouped by kind as on the Mac; Build's software factories first (with the sessions
/// started about each), then the sessions by project, helpers under their lead. With `filter` only the sessions a
/// dashboard tile counted. Archived ones fold away at the end; tapping one asks to bring it back.
struct SessionsView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.navigate) private var navigate
    let space: String
    var filter: String?
    @State private var search = ""
    @State private var showOlder = false
    @State private var showArchived = false
    @State private var showIgnored = false
    @State private var restoring: SessionInfo?
    @State private var gone: Set<String> = []
    /// Questions dismissed here, by session and the `updated` they had: a newer question shows again.
    @State private var dismissed: [String: Double] = [:]
    @State private var tick = 0

    private var sessionFilter: SessionFilter? { SessionFilter.of(filter) }
    private var build: Bool { space == "build" }

    var body: some View {
        Loading(key: "\(space)#\(filter ?? "")#\(app.currentScope ?? "")", trigger: tick, perf: "sessions list") {
            async let listed = app.call("sessions.list", jsonOf(("scope", app.currentScope), ("archived", true)))
            async let found: JSONObject? = build && filter == nil ? (try? await app.scopedData("outside.list", key: "sessions", field: "scope")) : nil
            var factories: [Factory] = []
            if build && filter == nil, let r = try? await app.workData("factories.status", jsonOf(("scope", app.currentScope))) {
                factories = r.objects("factories").map(Factory.parse)
            }
            return SessionsLoad(sessions: try await listed.objects("sessions").map(SessionInfo.parse), factories: factories,
                                outside: OutsideSession.list(await found))
        } content: { load, _ in
            list(load)
        }
        .navigationTitle(sessionFilter?.title ?? (build ? "Build sessions" : "Sessions"))
        .alert(restoring.map { "Bring “\($0.title)” back?" } ?? "", isPresented: Binding(get: { restoring != nil }, set: { if !$0 { restoring = nil } }),
               presenting: restoring) { s in
            Button("Bring Back") { restore(s) }
            Button("Cancel", role: .cancel) {}
        } message: { s in
            Text(s.isLink ? "It comes out of the archive. \(RestoreOutcome.linkHome(s))" : "It comes out of the archive and opens.")
        }
        .reload(on: ["session.changed", "factory.changed", "outside.changed"], tick: $tick)
    }

    @ViewBuilder
    private func list(_ load: SessionsLoad) -> some View {
        let sessions = SessionGroups.withOverrides(load.sessions.filter { !gone.contains($0.id) && !SessionArchive.shared.gone.contains($0.id) },
                                                   SessionArchive.shared.overrides)
        let scopes = app.scopes.map { ($0.id, Scopes.label($0)) }
        let inSpace = sessions.filter { ($0.space == "build") == build && $0.role != "overseer" && !$0.archived }
        let q = search.trimmingCharacters(in: .whitespaces)
        let grouped: GroupedSessions = sessionFilter.map { SessionGroups.filtered(sessions, filter: $0, space: build ? .build : .plan, scopes: scopes) }
            ?? (build ? SessionGroups.build(sessions, scopes: scopes, factories: load.factories, outside: load.outside) : SessionGroups.plan(sessions))
        List {
            Group {
            if sessionFilter == nil {
                Section {
                    if build && app.quickWork {
                        Button { navigate(.newTask()) } label: { Label("New task", icon: "checklist") }
                            .buttonStyle(.bordered)
                    }
                    if inSpace.count > 8 {
                        HStack {
                            Image(icon: "magnifyingglass").foregroundStyle(.secondary)
                            TextField("Search sessions", text: $search).textInputAutocapitalization(.never)
                        }
                    }
                }
            }
            if sessionFilter == nil && q.isEmpty {
                let now = RecentSessions.top(inSpace, mode: build ? .build : .plan, limit: RecentSessions.listed)
                if !now.isEmpty {
                    Section("Now") {
                        ForEach(now) { s in
                            SessionNowRow(session: s, open: false) { navigate(.sessionChat(id: s.id, title: s.title)) }
                                .listRowInsets(EdgeInsets(top: 0, leading: 4, bottom: 0, trailing: 4))
                        }
                    }
                }
            }
            if !q.isEmpty {
                let found = inSpace.filter { $0.title.localizedCaseInsensitiveContains(q) }
                if found.isEmpty { ListEmptyState(text: "No session matches “\(q)”.", systemImage: "magnifyingglass") }
                ForEach(found) { row($0, indent: 0) }
            } else {
                if grouped.isEmpty {
                    if let f = sessionFilter {
                        ListEmptyState(text: f.empty, systemImage: "checkmark.circle")
                    } else if build {
                        ListEmptyState(text: "No Build sessions yet.", systemImage: "bubble.left.and.text.bubble.right",
                                       detail: "A Build session writes the code; factories start them too.")
                    } else {
                        ListEmptyState(text: "No Plan sessions yet.", systemImage: "bubble.left.and.text.bubble.right",
                                       detail: "Sessions started here, from Research, Ideas or anywhere else in Plan, show here.")
                    }
                }
                if !grouped.factories.isEmpty {
                    Section {
                        ForEach(grouped.factories) { g in
                            factoryRow(g)
                            ForEach(g.rows) { r in row(r.session, indent: r.indent) }
                        }
                    } header: {
                        Text("Software factories · \(grouped.factories.count)").padding(.bottom, 6)
                    }
                }
                ForEach(grouped.groups) { g in
                    Section {
                        ForEach(g.rows) { r in row(r.session, indent: r.indent) }
                        ForEach(g.outside) { OutsideSessionRow(session: $0) }
                    } header: {
                        HStack { Text(g.heading); NeedsYouBadge(count: g.needsYou) }.padding(.bottom, 6)
                    }
                }
                if !grouped.older.isEmpty {
                    Section {
                        DisclosureGroup("Older · \(grouped.older.count)", isExpanded: $showOlder) {
                            ForEach(grouped.older) { row($0, indent: 0) }
                        }
                    }
                }
                if !grouped.archived.isEmpty && sessionFilter == nil {
                    Section {
                        DisclosureGroup("Archived · \(grouped.archived.count)", isExpanded: $showArchived) {
                            ForEach(grouped.archived) { row($0, indent: 0) }
                        }
                    }
                }
                if !grouped.ignoredOutside.isEmpty && sessionFilter == nil {
                    Section {
                        DisclosureGroup("Ignored · \(grouped.ignoredOutside.count)", isExpanded: $showIgnored) {
                            ForEach(grouped.ignoredOutside) { OutsideSessionRow(session: $0) }
                        }
                    }
                }
            }
            }
            .listRowBackground(Rectangle().fill(.ultraThinMaterial).overlay(Brand.card.opacity(0.5)))
            .listRowSeparatorTint(Brand.hairline)
            .listSectionSpacing(18)
        }
    }

    private func factoryRow(_ g: FactoryGroup) -> some View {
        let f = g.factory
        let needs = g.needsYou + f.questions.count
        return Button { navigate(.factoryBoard(id: f.id, name: f.name)) } label: {
            VStack(alignment: .leading, spacing: 4) {
                Label { Text(f.name).font(.body.weight(.semibold)).multilineTextAlignment(.leading) } icon: { Image(icon: "gearshape.2") }
                    .foregroundStyle(.primary)
                FlowLayout {
                    Text(f.statusTitle).font(.caption).foregroundStyle(.secondary)
                    if needs > 0 { StatusChip(text: needs == 1 ? "1 needs you" : "\(needs) need you", status: .needsYou) }
                    else if f.isRunning { StatusChip(text: "Running", status: .running) }
                }
            }
            .padding(.vertical, 2)
        }
    }

    private func row(_ s: SessionInfo, indent: Int) -> some View {
        let incognito = s.incognito
        return Button { s.archived ? (restoring = s) : open(s) } label: {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        if incognito { Image(icon: "eye.slash").foregroundStyle(.secondary).accessibilityLabel("Incognito") }
                        Text(s.title).font(.body.weight(.medium)).foregroundStyle(.primary).multilineTextAlignment(.leading)
                    }
                    let sub = SessionGroups.subtitle(s, updated: s.updatedDate?.shortText ?? "")
                    if !sub.isEmpty { Text(sub).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.leading) }
                    let limit = s.limitText()
                    let landing = s.space == "build" ? s.landing : nil
                    let needs = s.needsYou && dismissed[s.id] != s.updated
                    if needs {
                        HStack(alignment: .center, spacing: 6) {
                            StatusChip(text: s.asksArchive ? "Asks to be archived" : SessionGroups.stateTitle(s.state == "blocked" ? "blocked" : "waiting"), status: .needsYou)
                            Spacer(minLength: 0)
                            if s.state != "blocked" { DismissQuestionButton { dismiss(s) } }
                        }
                        if let w = s.waitsFor { Text(w).font(.footnote).foregroundStyle(.primary).lineLimit(2) }
                    } else if s.canBeArchived {
                        TintChip(text: "Can be archived", foreground: Brand.teal, background: Brand.teal.opacity(0.12))
                    } else if let q = s.waitsForReply, !s.working {
                        Text("Waiting for your reply: \(q)").font(.footnote).foregroundStyle(.secondary).lineLimit(2)
                    }
                    if (!needs && s.working) || limit != nil || landing != nil {
                        FlowLayout {
                            if !needs && s.working {
                                StatusChip(text: "Working", status: .running)
                            }
                            if let limit { TintChip(text: limit, foreground: Brand.onWaitingContainer, background: Brand.waitingContainer) }
                            if let landing { TintChip.landing(landing) }
                        }
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.leading, CGFloat(indent) * 18)
            .padding(.vertical, 2)
        }
        .swipeActions {
            Button(archiveTitle(s)) { toggleArchive(s) }.tint(s.archived ? Brand.running : incognito ? Brand.error : .gray)
        }
        .contextMenu {
            Button { s.archived ? (restoring = s) : open(s) } label: { Label("Open", icon: "arrow.up.right") }
            Button { toggleArchive(s) } label: { Label(archiveTitle(s), icon: s.archived ? "tray.and.arrow.up" : incognito ? "trash" : "archivebox") }
            if let origin = s.origin, origin.contains("/") {
                Button { navigate(.entry(id: origin)) } label: { Label("Open where it started", icon: "doc.text") }
            }
            Button { Task { await app.runAndReport("app.show", jsonOf(("screen", "session"), ("id", s.id))) } } label: {
                Label("Show on the Mac", icon: "desktopcomputer")
            }
        }
    }

    private func dismiss(_ s: SessionInfo) {
        dismissed[s.id] = s.updated
        Task {
            do { try await app.dismissQuestion(session: s.id) } catch {
                dismissed[s.id] = nil
                app.notSent(error)
            }
        }
    }

    private func archiveTitle(_ s: SessionInfo) -> String { s.archived ? "Unarchive" : s.incognito ? "Delete" : "Archive" }

    private func toggleArchive(_ s: SessionInfo) {
        if s.archived { restoring = s } else { SessionArchive.shared.toggle(app, id: s.id, archive: true, incognito: s.incognito) }
    }

    private func open(_ s: SessionInfo) {
        if s.isLink {
            if let r = linkRoute(s) { navigate(r) } else {
                Task { await app.runAndReport("app.show", jsonOf(("screen", s.linkScreen ?? "sessions"), ("id", s.linkId))) }
            }
        } else {
            navigate(.sessionChat(id: s.id, title: s.title))
        }
    }

    private func linkRoute(_ s: SessionInfo) -> Route? {
        switch s.linkScreen {
        case "meeting": return .meetingDetail(id: s.linkId ?? "", title: s.title)
        case "goals": return .goals
        case "ask": return .assistant
        default: return nil
        }
    }

    /// `session.restore` brings it back (older Macs: `session.archive` with `archived: false`). A session opens; one
    /// the Mac no longer has leaves the list, saying why.
    private func restore(_ s: SessionInfo) {
        Task {
            do {
                switch try await SessionArchive.shared.restore(app, id: s.id) {
                case .gone(let message):
                    gone.insert(s.id)
                    app.problem(message)
                case .restored(let back):
                    app.bumpRefresh()
                    if !s.isLink { navigate(.sessionChat(id: s.id, title: back?.title ?? s.title)) }
                }
            } catch {
                if !SessionGone.of(error) { app.problem(error) }
            }
        }
    }
}

private struct SessionsLoad {
    var sessions: [SessionInfo]
    var factories: [Factory]
    var outside: [OutsideSession] = []
}
