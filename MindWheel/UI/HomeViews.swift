import MindWheelCore
import SwiftUI

/// My work, like My Work on the Mac: Build sessions waiting for you, what's working, your work items. In the Work tab.
struct BuildHomeView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.navigate) private var navigate
    @State private var tick = 0

    struct Data {
        var sessions: [SessionInfo]
        var work: [WorkItem]?
        var reviews: [JSONObject]
        var pending: PendingFacts?
    }

    var body: some View {
        Loading(key: app.currentScope ?? "", trigger: tick) {
            async let s = app.call("sessions.list", jsonOf(("scope", app.currentScope)))
            async let w = try? app.call("tracker.items", jsonOf(("scope", app.currentScope), ("mine", true)))
            async let r = try? app.scopedData("prs.reviews", key: "reviews", field: "project")
            async let p = try? app.pendingFacts()
            let sessions = try await s.objects("sessions").map(SessionInfo.parse)
            let (work, reviews, pending) = await (w, r, p)
            return Data(sessions: sessions, work: work?.objects("items").map(WorkItem.parse),
                        reviews: reviews?.objects("reviews") ?? [], pending: pending)
        } content: { d, _ in
            let waiting = SessionFilter.needsYou.pick(d.sessions, space: .build)
            let running = SessionFilter.working.pick(d.sessions, space: .build)
            let toApprove = d.pending.flatMap { $0.supported ? $0.entries.count : nil } ?? 0
            let work = d.work ?? []
            List {
                WorkHeaderSections()
                Section {
                    Text([
                        waiting.isEmpty ? "No Build session waits for you" : waiting.count == 1 ? "1 session waits for you" : "\(waiting.count) sessions wait for you",
                        running.isEmpty ? "none is working" : running.count == 1 ? "1 is working" : "\(running.count) are working",
                    ].joined(separator: ", ") + ".")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    QuickActions {
                        Button { navigate(.newSession(space: "build", ask: false)) } label: { Label("New session", icon: "plus") }
                        if app.quickWork { Button { navigate(.newTask()) } label: { Label("New task", icon: "checklist") } }
                    }
                }
                .listRowBackground(Color.clear)
                Section {
                    StatGrid(stats: [
                        Stat(title: SessionFilter.needsYou.title, count: waiting.count, symbol: "bubble.left", status: waiting.isEmpty ? .idle : .needsYou,
                             route: .sessions(space: "build", filter: SessionFilter.needsYou.id)),
                        toApprove > 0 ? Stat.factsToApprove(toApprove) : nil,
                        Stat(title: SessionFilter.working.title, count: running.count, symbol: "gearshape.2", status: running.isEmpty ? .idle : .running,
                             route: .sessions(space: "build", filter: SessionFilter.working.id)),
                        Stat(title: "Your work items", count: work.count, symbol: "list.bullet", status: .idle, route: .backlog),
                        Stat(title: "To review", count: d.reviews.count, symbol: "arrow.triangle.pull", status: d.reviews.isEmpty ? .idle : .needsYou, route: .pullRequests),
                    ].compactMap { $0 })
                }
                .listRowBackground(Color.clear)
                Section("Sessions waiting for you") {
                    if waiting.isEmpty { ListEmptyState(text: "No Build session waits for you.") }
                    ForEach(waiting) { SessionLine(session: $0, status: .needsYou) }
                }
                if !running.isEmpty { Section("Working now") { ForEach(running) { SessionLine(session: $0, status: .running) } } }
                Section("Your work items") {
                    if d.work?.isEmpty == true { ListEmptyState(text: "Nothing is assigned to you.") }
                    ForEach(work) { WorkItemRow(item: $0) }
                }
            }
        }
        .navigationTitle("My work")
        .navigationBarTitleDisplayMode(.inline)
        .reload(on: ["session.changed"], tick: $tick)
    }
}

/// The day at a glance: the date, a greeting, the Mac's summary in a sentence, and how many things need you.
struct Greeting: View {
    let summary: String?
    let needsYou: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(Self.day()).font(.subheadline.weight(.semibold)).foregroundStyle(.tint)
            Text(Self.hello()).font(.system(.largeTitle, design: .serif)).accessibilityAddTraits(.isHeader)
            if let summary, !summary.isEmpty {
                Text(summary).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).padding(.top, 2)
            }
            if needsYou > 0 {
                StatusChip(text: needsYou == 1 ? "1 thing needs you" : "\(needsYou) things need you", status: .needsYou).padding(.top, 6)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    static func day(_ date: Date = Date()) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_GB")
        f.dateFormat = "EEEE d MMMM"
        return f.string(from: date)
    }

    static func hello(_ date: Date = Date()) -> String {
        switch Calendar.current.component(.hour, from: date) {
        case 5...11: return "Good morning"
        case 12...17: return "Good afternoon"
        default: return "Good evening"
        }
    }
}

/// Big buttons that wrap whole onto the next line.
struct QuickActions<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        FlowLayout(spacing: 8, lineSpacing: 8) { content }
            .labelStyle(.titleAndIcon)
            .buttonStyle(.bordered)
            .controlSize(.large)
    }
}

/// One count on the dashboard: what it is, how many, where it leads, and how urgent it is.
struct Stat: Identifiable {
    var id: String { title }
    let title: String
    let count: Int
    let symbol: String
    let status: ItemStatus
    let route: Route

    static func factsToApprove(_ n: Int) -> Stat {
        Stat(title: "Facts to approve", count: n, symbol: "lightbulb", status: .needsYou, route: .factsToApprove)
    }
}

/// Tiles that wrap: as many per row as fit, never squeezed.
struct StatGrid: View {
    @Environment(\.navigate) private var navigate
    let stats: [Stat]

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 10)], spacing: 10) {
            ForEach(stats) { s in
                Button { navigate(s.route) } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Image(icon: s.symbol)
                            Spacer()
                            Circle().fill(s.status == .idle ? Color.secondary.opacity(0.5) : s.status.color).frame(width: 8, height: 8)
                        }
                        Text(verbatim: "\(s.count)").font(.title.bold())
                        Text(s.title).font(.subheadline.weight(.medium)).multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .foregroundStyle(s.status == .needsYou ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                    .padding(14)
                    .frame(maxWidth: .infinity, minHeight: 100, alignment: .topLeading)
                    .background(s.status == .needsYou ? AnyShapeStyle(.tint.opacity(0.12)) : s.status == .running ? AnyShapeStyle(Brand.running.opacity(0.12))
                                : AnyShapeStyle(Brand.card), in: RoundedRectangle(cornerRadius: 16))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(s.title): \(s.count)")
            }
        }
        .padding(.vertical, 4)
    }
}

/// Ask MindWheel: the brand's teal card with the mark in white.
struct AskCard: View {
    @Environment(\.navigate) private var navigate

    var body: some View {
        Button { navigate(.newSession(space: "plan")) } label: {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 8) {
                    Label("Ask MindWheel", icon: "sparkles").font(.title3.bold())
                    Text("Anything the Mac can do: start a meeting, find a decision, set up a factory. Type or dictate.")
                        .font(.subheadline)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("Ask anything…")
                        .font(.subheadline.weight(.medium))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(.white.opacity(0.18), in: Capsule())
                }
                Spacer(minLength: 0)
                BrandMark(size: 44, wheel: .white, spark: Brand.sparkOnTeal)
                    .frame(width: 64, height: 64)
                    .background(.white.opacity(0.14), in: Circle())
            }
            .foregroundStyle(Brand.heroText)
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Brand.tealFill, in: RoundedRectangle(cornerRadius: 18))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Ask MindWheel")
    }
}

/// Today's meetings still to come, the next one with Start on Mac.
struct MeetingsToday: View {
    @Environment(AppModel.self) private var app
    @Environment(\.navigate) private var navigate
    let data: JSONObject

    var body: some View {
        let events = Self.remaining(data)
        let nextId = data.obj("next")?.text("id") ?? data.text("next")
        if !events.isEmpty {
            Section {
                ForEach(Array(events.prefix(4).enumerated()), id: \.element.id) { i, ev in
                    let isNext = ev.id == nextId || ev.status == "live" || (nextId == nil && i == 0)
                    HStack(alignment: .top, spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(CalendarEvent.clock(ev.start)).font(.headline).foregroundStyle(isNext ? Brand.teal : .primary)
                            Text(CalendarEvent.clock(ev.end)).font(.caption).foregroundStyle(.secondary)
                        }
                        .frame(minWidth: 56, alignment: .leading)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(ev.title).fixedSize(horizontal: false, vertical: true)
                            let sub = [ev.online ? "Online" : "", ev.statusTitle.prefix(1).uppercased() + ev.statusTitle.dropFirst()].filter { !$0.isEmpty }.joined(separator: " · ")
                            if !sub.isEmpty { Text(sub).font(.caption).foregroundStyle(.secondary) }
                            if ev.status == "live" {
                                Button("Open the live meeting") { navigate(.macMeeting) }.buttonStyle(.borderedProminent).padding(.top, 4)
                            } else if isNext && ev.canStart {
                                Button {
                                    Task {
                                        let o = await app.runAndReport("meeting.mac.start", jsonOf(("event", ev.id)))
                                        if o?.ok == true { navigate(.macMeeting) }
                                    }
                                } label: { Label("Start on Mac", icon: "video") }
                                .buttonStyle(.borderedProminent)
                                .padding(.top, 4)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.vertical, 4)
                }
                if events.count > 4 { Button("\(events.count - 4) more") { navigate(.macMeeting) } }
            } header: {
                HStack { Text("Coming up today"); Spacer(); Button("All") { navigate(.macMeeting) }.font(.caption) }
            }
        }
    }

    /// What is left of today: not cancelled or filed, not over yet (live ones and other days stay), one per title and
    /// start.
    static func remaining(_ data: JSONObject, now: Date = Date()) -> [CalendarEvent] {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        let today = f.string(from: now)
        let clock = Calendar.current.dateComponents([.hour, .minute], from: now)
        let nowMinutes = (clock.hour ?? 0) * 60 + (clock.minute ?? 0)
        var seen = Set<String>()
        return data.objects("events").map(CalendarEvent.parse)
            .filter { $0.status != "cancelled" && $0.status != "filed" }
            .filter { ev in
                if ev.status == "live" || String(ev.date.prefix(10)) != today { return true }
                let parts = CalendarEvent.clock(ev.end).split(separator: ":").compactMap { Int($0) }
                guard parts.count == 2 else { return true }
                return parts[0] * 60 + parts[1] > nowMinutes
            }
            .filter { seen.insert("\($0.title)|\($0.start)").inserted }
    }
}

struct MeetingRow: View {
    @Environment(AppModel.self) private var app
    @Environment(\.navigate) private var navigate
    let event: CalendarEvent

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(event.title).font(.body.weight(.medium))
            Text(event.whenText()).font(.caption).foregroundStyle(.secondary)
            if event.status == "live" {
                Button("Open the live meeting") { navigate(.macMeeting) }.buttonStyle(.borderedProminent)
            } else if event.canStart {
                Button {
                    Task { await app.runAndReport("meeting.mac.start", jsonOf(("event", event.id), ("scope", app.currentScope))) }
                } label: { Label("Start on Mac", icon: "play.fill") }
                .buttonStyle(.bordered)
            }
        }
    }
}

/// A session on a dashboard: where it comes from, whether it's incognito, when it was touched, and what it waits for.
struct SessionLine: View {
    @Environment(AppModel.self) private var app
    @Environment(\.navigate) private var navigate
    let session: SessionInfo
    var status: ItemStatus = .needsYou
    @State private var dismissedAt: Double?

    var body: some View {
        if !(status == .needsYou && dismissedAt == session.updated) { line }
    }

    private var line: some View {
        Button { navigate(.sessionChat(id: session.id, title: session.title)) } label: {
            HStack(alignment: .top, spacing: 12) {
                Image(icon: session.incognito ? "eye.slash" : "bubble.left")
                    .foregroundStyle(status.color)
                    .frame(width: 36, height: 36)
                    .background(status.color.opacity(0.14), in: Circle())
                VStack(alignment: .leading, spacing: 4) {
                    Text(session.title).foregroundStyle(.primary).multilineTextAlignment(.leading)
                    let sub = [
                        session.factoryText.map { "Factory: \($0)" } ?? (session.ask ? "Question" : session.space.prefix(1).uppercased() + session.space.dropFirst()),
                        session.incognito ? "Incognito" : "",
                        session.updatedDate?.shortText ?? "",
                    ].filter { !$0.isEmpty }.joined(separator: " · ")
                    Text(sub).font(.caption).foregroundStyle(.secondary)
                    StatusChip(text: status == .running ? "Working" : session.asksArchive ? "Asks to be archived" : SessionGroups.stateTitle(session.state.isEmpty ? "waiting" : session.state), status: status)
                    if status == .needsYou, let w = session.waitsFor {
                        Text(w).font(.footnote).foregroundStyle(.primary).lineLimit(2)
                    }
                }
                Spacer(minLength: 0)
                if status == .needsYou && session.state != "blocked" { DismissQuestionButton { dismiss() } }
            }
        }
    }

    private func dismiss() {
        dismissedAt = session.updated
        Task {
            do { try await app.dismissQuestion(session: session.id) } catch {
                dismissedAt = nil
                if !SessionArchive.shared.goneIf(session.id, error) { app.notSent(error) }
            }
        }
    }
}

/// More: the mode's places that aren't tabs first (its remaining sections, in the Mac's order), then the places both
/// modes share, then Settings. The Mac and the project sit at the top.
struct MoreView: View {
    @Environment(AppModel.self) private var app
    @Environment(Navigator.self) private var navigator
    @Environment(\.navigate) private var navigate

    private struct Row: Identifiable {
        var id: String { title }
        let title: String
        let subtitle: String
        let symbol: String
        let route: Route
        var badge = 0
    }

    @Environment(\.treeMode) private var treeMode
    private var mode: Mode { treeMode ?? navigator.state.mode }

    var body: some View {
        let kb = Set(app.connection.lastHello?.sections ?? [])
        let sections = app.structure.sections(mode)
        let bar = app.bar(mode)
        let own = TabLayout.more(mode, sections: sections, bar: bar)
        List {
            Section {
                HStack(spacing: 8) {
                    MindWheelPicker(compact: true)
                    ScopePicker(compact: true) { navigate($0) }
                }
            }
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
            if !own.isEmpty {
                Section(mode.title) {
                    ForEach(own) { p in
                        row(Row(title: p.title, subtitle: about(p), symbol: p.symbol, route: p.root(mode: mode, kbSections: kb),
                                badge: badge(p, sections: sections)))
                    }
                }
            }
            Section("Everywhere") {
                ForEach(shared(bar)) { row($0) }
                DisclosureGroup {
                    if let u = app.usage { UsageSummary(usage: u).padding(.vertical, 4) } else {
                        Text("Nothing reported yet.").font(.footnote).foregroundStyle(.secondary)
                    }
                } label: {
                    label(Row(title: "Usage", subtitle: "How full the AI's limits are", symbol: "gauge.with.dots.needle.50percent", route: .more))
                }
            }
            NearbyMindWheelsSection()
            Section {
                row(Row(title: "Edit tab bar", subtitle: "Which places are tabs, and in what order", symbol: "more", route: .customise))
                row(Row(title: "Settings", subtitle: "Connection and pairing, voice, notifications, Customise…", symbol: "gearshape", route: .connection))
            }
        }
        .navigationTitle("More")
    }

    private func about(_ p: PhonePlace) -> String {
        switch p {
        case .phone(let t): return t.about
        case .section(let s): return s.count.map { $0 == 1 ? "1 item" : "\($0) items" } ?? "On the Mac's sidebar"
        }
    }

    /// What waits behind a More row, counted as its tab would count it.
    private func badge(_ p: PhonePlace, sections: [NavSection]) -> Int {
        let extras = app.badgeExtras(mode)
        switch p {
        case .section(let s): return TabBadges.waiting(s, mode: mode, extras: extras)
        case .phone(let t):
            let held = sections.filter { TabLayout.holders(ofSection: $0.id, mode: mode).first == t }
                .reduce(0) { $0 + TabBadges.waiting($1, mode: mode, extras: extras) }
            return held + (t == .knowledge ? extras["factsToApprove"] ?? 0 : 0)
        }
    }

    private func shared(_ bar: [PhonePlace]) -> [Row] {
        var rows = [
            Row(title: "Ask MindWheel", subtitle: "Type or talk to start a question", symbol: "sparkles", route: .newSession(space: mode.rawValue)),
        ]
        if !bar.contains(.phone(.voice)) {
            rows.append(Row(title: "Voice", subtitle: "Talk to MindWheel, hands free", symbol: "waveform", route: .voice))
        }
        rows.append(Row(title: "Projects", subtitle: "The Mac's projects: their folders and scopes", symbol: "folder", route: .projects))
        if app.updates.available(app) {
            rows.append(Row(title: "Update MindWheel", subtitle: "MindWheel \(app.connection.lastHello?.appVersion ?? "") on \(app.connection.pairedMacName ?? "your Mac")"
                .replacingOccurrences(of: "  ", with: " "), symbol: "arrow.down.circle", route: .updateMindWheel))
        }
        if let i = app.connection.lastHello?.instance {
            rows.append(Row(title: "Instances", subtitle: "Knowledge bases of their own, one open at a time. Open: \(i.name)", symbol: "square.stack.3d.up",
                            route: .instances))
        }
        rows += [
            Row(title: "Network", subtitle: "Who may connect to your Mac from their own MindWheel, and join requests", symbol: "person.2.wave.2", route: .network),
            Row(title: "Other MindWheels", subtitle: "Other people's MindWheels nearby, and the factories they share with you", symbol: "gearshape.2",
                route: .otherMindWheels()),
            Row(title: "Skills and plugins", subtitle: "The AI's skills, plugins and tools", symbol: "puzzlepiece.extension", route: .skillsTools()),
            Row(title: "All actions", subtitle: "Everything the Mac can do, by area, with a form for each", symbol: "bolt", route: .allActions(area: nil)),
            Row(title: "Strategies", subtitle: "How Build sessions work", symbol: "point.3.connected.trianglepath.dotted",
                route: .actionView(title: "Strategies", action: "strategies.list", area: "Strategies", about: "The strategies Build sessions and factories can use.")),
            Row(title: "People", subtitle: "Colleagues and people added by name", symbol: "person.crop.circle", route: .people),
            Row(title: "Tags", subtitle: "Everything with a tag", symbol: "tag", route: .tags),
            Row(title: "Private and shared", subtitle: "Which kinds of entries go into the project's repository", symbol: "lock.open", route: .sharingDefaults()),
        ]
        return rows
    }

    private func row(_ r: Row) -> some View {
        Button { navigate(r.route) } label: { label(r).contentShape(Rectangle()) }
            .buttonStyle(.plain)
    }

    private func label(_ r: Row) -> some View {
        HStack(spacing: 12) {
            Image(icon: r.symbol)
                .foregroundStyle(Brand.accent(mode))
                .frame(width: 36, height: 36)
                .background(Brand.accent(mode).opacity(0.1), in: Circle())
            VStack(alignment: .leading, spacing: 2) {
                Text(r.title).foregroundStyle(.primary)
                Text(r.subtitle).font(.caption).foregroundStyle(.secondary)
            }
            .multilineTextAlignment(.leading)
            Spacer(minLength: 4)
            AttentionBadge(count: r.badge)
        }
        .accessibilityElement(children: .combine)
    }
}
