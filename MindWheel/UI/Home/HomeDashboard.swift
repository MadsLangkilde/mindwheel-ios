import MindWheelCore
import SwiftUI
import UniformTypeIdentifiers

/// What Home's tiles show, loaded for the tiles on it. Nil means it couldn't be loaded (or isn't on Home).
struct HomeData {
    var sessions: [SessionInfo]?
    var factories: [Factory]?
    var events: JSONObject?
    var pending: PendingFacts?
    var builds: [Delivery]?
    var reviews: [JSONObject]?
    var myPRs: [PullRequest]?
    var reminders: ActionOutcome?
    var followups: [EntrySummary]?
    var goals: [Goal]?
    var notes: [MeetingNote]?
    var myWork: [WorkItem]?
    var backlog: [WorkItem]?
    var outside: [OutsideSession]?
    /// The Statistics tile's days (and the Factories tile's Done per day): from the Mac, or counted on the phone.
    var stats: StatsSummary?

    @MainActor
    static func load(_ app: AppModel, tiles: Set<TileId>, options: TileOptions = TileOptions()) async -> HomeData {
        let scope = app.currentScope
        let has: @Sendable (TileId...) -> Bool = { ids in !tiles.isDisjoint(with: ids) }
        let macStats = app.hasFeature(StatsSummary.feature)
        let statsDays = max(has(.statistics) ? options.range : 0, has(.factories) ? options.range(.factories) : 0)
        let countHere = has(.statistics) && !macStats
        async let st = macStats && statsDays > 0 ? try? app.call(StatsSummary.method, StatsSummary.params(days: statsDays, scope: scope)) : nil
        async let s = has(.needsYou, .recentPlan, .working) || countHere ? try? app.call("sessions.list", jsonOf(("scope", scope))) : nil
        async let f = has(.factories, .needsYou) ? try? app.workData("factories.status", jsonOf(("scope", scope))) : nil
        async let e = has(.today) ? try? app.runAction("calendar.upcoming", jsonOf(("days", 1), ("scope", scope))) : nil
        async let p = has(.facts) ? try? app.pendingFacts() : nil
        async let b = has(.latestBuild) || countHere ? try? TestBuilds.shared.status(app, scope: scope) : nil
        async let r = has(.pullRequests) ? try? app.scopedData("prs.reviews", key: "reviews", field: "project") : nil
        async let pr = has(.pullRequests) ? try? app.scopedData("prs.list", key: "prs", field: "scope") : nil
        async let rm = has(.reminders) ? try? app.runAction("reminders.list", jsonOf(("scope", scope))) : nil
        async let fu = has(.followups) ? try? app.runAction("followups.list", jsonOf(("filter", FollowupFilter.mine.rawValue), ("scope", scope))) : nil
        async let g = has(.goals) ? try? app.workData("goals.list") : nil
        async let n = has(.meetingNotes) ? try? MeetingNotesApi.load(MeetingNotesFilter(scope: scope, limit: 3)) { m, q in try await app.call(m, q) } : nil
        async let mine = has(.myWork) ? try? app.call("tracker.items", jsonOf(("scope", scope), ("mine", true))) : nil
        async let all = has(.backlog) ? try? app.call("tracker.items", jsonOf(("scope", scope), ("mine", false))) : nil
        async let o = has(.outside) ? try? app.scopedData("outside.list", key: "sessions", field: "scope") : nil
        let (ss, fs, ev, pf, bs, rv, prs, rms, fus, gs, ns, mw, bl, os) = await (s, f, e, p, b, r, pr, rm, fu, g, n, mine, all, o)
        let sessions = ss?.objects("sessions").map(SessionInfo.parse)
        let visible = app.visibleScopes
        let builds = bs.map { _ in TestBuilds.shared.deliveries(visible: visible) }
        if let sessions { app.workingClock.observe(sessions) }
        var stats = await st.map(StatsSummary.parse)
        if stats == nil, countHere, sessions != nil || builds != nil {
            stats = StatsSummary.fallback(sessions: sessions ?? [], builds: builds ?? [], days: options.range)
        }
        return HomeData(
            sessions: sessions,
            factories: fs.map { Factory.relevant($0.objects("factories").map(Factory.parse), scope: scope, allScopes: app.scopes) },
            events: ev.flatMap { $0.status == .done ? $0.data : nil },
            pending: pf,
            builds: builds,
            reviews: rv?.objects("reviews"),
            myPRs: prs?.objects("prs").map(PullRequest.parse),
            reminders: rms.map { ScopedReminders.keep($0, visible: visible) },
            followups: fus.flatMap { $0.ok ? EntrySummary.list($0.data) : nil },
            goals: gs?.objects("goals").map(Goal.parse),
            notes: ns.map(\.notes),
            myWork: mw?.objects("items").map(WorkItem.parse),
            backlog: bl?.objects("items").map(WorkItem.parse),
            outside: os.map { OutsideSession.list($0).filter { !$0.ignored } },
            stats: stats)
    }
}

/// A mode's Home: a grid of tiles the user lays out (Edit, or a long press on a tile). Two columns on a phone, four
/// on a wide screen; tiles are packed in order, so the order is the position. Every tile has the fixed size of its
/// size class, so nothing moves when data arrives, refreshes or goes missing.
struct HomeView: View {
    @Environment(AppModel.self) private var app
    @Environment(Navigator.self) private var navigator
    @Environment(\.navigate) private var navigate
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var tick = 0
    @State private var adding = false
    @State private var dragging: TileId?
    @State private var dropped = 0
    @State private var settingUp: TileId?
    #if DEBUG
    @State private var scrollAt = ScrollPosition(edge: .top)
    #endif

    @Environment(\.treeMode) private var treeMode
    private var mode: Mode { treeMode ?? navigator.state.mode }

    var body: some View {
        let layout = app.home(mode)
        let editing = app.homeEditing
        let ids = Set(layout.tiles.map(\.id))
        let options = app.homeOptions(mode)
        let range = (ids.contains(.statistics) ? "#\(options.range)" : "") + (ids.contains(.factories) ? "#f\(options.range(.factories))" : "")
        Loading(key: "\(mode.rawValue)#\(app.currentScope ?? "")#\(ids.map(\.rawValue).sorted().joined(separator: ","))\(range)", trigger: tick, perf: "home") {
            await HomeData.load(app, tiles: ids, options: options)
        } content: { d, _ in
            grid(layout, data: d, editing: editing, options: options)
        }
        .navigationTitle("Home")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { withAnimation(.mindwheel) { app.homeEditing.toggle() } } label: {
                    Image(glyph: editing ? .check : .edit).fontWeight(editing ? .semibold : .regular)
                }
                .accessibilityLabel(editing ? "Done" : "Edit Home")
            }
        }
        .sensoryFeedback(.impact(weight: .light), trigger: dragging) { _, new in new != nil }
        .sensoryFeedback(.impact(weight: .medium), trigger: dropped)
        .sensoryFeedback(.selection, trigger: editing)
        .sheet(isPresented: $adding) { AddTileSheet(mode: mode) }
        .sheet(item: $settingUp) { id in TileOptionsSheet(id: id, mode: mode) }
        #if DEBUG
        .task {
            if let t = ProcessInfo.processInfo.environment["MINDWHEEL_TILE_SHEET"].flatMap(TileId.init(rawValue:)), app.home(mode).contains(t), mode == navigator.state.mode {
                try? await Task.sleep(for: .seconds(2))
                settingUp = t
            }
        }
        #endif
        .onChange(of: app.overlay.appearances) { _, _ in dragging = nil }
        .reload(on: ["session.changed", "factory.changed", "index.changed", "test.delivery", "outside.changed"], tick: $tick)
    }

    private func grid(_ layout: DashboardLayout, data d: HomeData?, editing: Bool, options: TileOptions) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HomeHeader(mode: mode).modifier(ApprovalsOnHome())
                ClaudeSignInCard()
                if editing { editBar(layout) }
                if layout.tiles.isEmpty {
                    ListEmptyState(text: "Home has no tiles.", systemImage: "square.grid.2x2", detail: "Add the ones you want with Add tile.")
                }
                TileGridLayout(spacing: 12, textScale: TileText.scale(typeSize)) {
                    ForEach(layout.tiles) { t in
                        TileView(tile: t, data: d, mode: mode, options: options, lifted: dragging == t.id)
                            .modifier(TileEditing(tile: t, layout: layout, editing: editing, dragging: $dragging, dropped: $dropped, settingUp: $settingUp))
                            .layoutValue(key: TileKey.self, value: t)
                    }
                }
                .animation(reduceMotion ? nil : .mindwheel, value: layout)
            }
            .padding(.horizontal, 16)
            .padding(.top, 6)
            .padding(.bottom, 24)
        }
        .defaultScrollAnchor(Self.startsAt)
        #if DEBUG
        .scrollPosition($scrollAt)
        .task {
            if ProcessInfo.processInfo.environment["MINDWHEEL_SCROLL_END"] == "1" {
                try? await Task.sleep(for: .seconds(4))
                scrollAt.scrollTo(edge: .bottom)
            }
            guard ProcessInfo.processInfo.environment["MINDWHEEL_SCROLL_PERF"] == "1", mode == navigator.state.mode else { return }
            try? await Task.sleep(for: .seconds(5))
            let meter = FrameMeter()
            meter.start("home scroll \(mode.rawValue)")
            for _ in 0..<3 {
                withAnimation(.linear(duration: 1.5)) { scrollAt.scrollTo(edge: .bottom) }
                try? await Task.sleep(for: .seconds(1.6))
                withAnimation(.linear(duration: 1.5)) { scrollAt.scrollTo(edge: .top) }
                try? await Task.sleep(for: .seconds(1.6))
            }
            meter.stop()
        }
        #endif
    }

    #if DEBUG
    private static let startsAt: UnitPoint = switch ProcessInfo.processInfo.environment["MINDWHEEL_SCROLLED"] {
    case "1": .center
    case "bottom": .bottom
    default: .top
    }
    #else
    private static let startsAt = UnitPoint.top
    #endif

    private func editBar(_ layout: DashboardLayout) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            ButtonRow {
                Button { adding = true } label: { Label("Add tile", icon: "plus") }
                    .buttonStyle(.borderedProminent)
                    .disabled(layout.addable.isEmpty)
                Button { navigate(.customise) } label: { Label("Customise…", glyph: .filter) }
                    .buttonStyle(.bordered)
            }
            Text("Drag a tile to move it; the others make room. Tap its size to change it, or the gear to style it. Kept on this phone for this Mac.")
                .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .tint(Brand.accent(mode))
        .padding(.bottom, 2)
    }
}

/// How much accessibility text sizes grow the grid's rows; ordinary sizes never do.
enum TileText {
    static func scale(_ t: DynamicTypeSize) -> Double {
        switch t {
        case .accessibility1: return 1.25
        case .accessibility2: return 1.5
        case .accessibility3: return 1.75
        case .accessibility4: return 2
        case .accessibility5: return 2.25
        default: return 1
        }
    }
}

/// The top of Home: the day, a greeting, and the project the phone works in.
private struct HomeHeader: View {
    let mode: Mode

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(Greeting.day().uppercased())
                    .font(.caption.weight(.semibold))
                    .tracking(1.2)
                    .foregroundStyle(Brand.accent(mode))
                Text(Greeting.hello())
                    .font(Typeface.heading(30, relativeTo: .largeTitle))
                    .tracking(-0.6)
                    .accessibilityAddTraits(.isHeader)
            }
            HStack(spacing: 8) {
                MindWheelPicker(compact: true)
                ScopePicker(compact: true) { _ in }
            }
        }
    }
}

// MARK: Grid

struct TileKey: LayoutValueKey {
    static let defaultValue = Tile(.needsYou, .wide)
}

/// Lays tiles out as `TileGrid.pack` places them, each at its size class's fixed size (`TileMetrics`): square cells,
/// taller only for accessibility text sizes, never for what a tile shows.
struct TileGridLayout: Layout {
    var spacing: CGFloat = 12
    var textScale: Double = 1

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 360
        let cols = TileGrid.columns(width: Double(width))
        let placed = TileGrid.pack(subviews.map { $0[TileKey.self] }, columns: cols)
        return CGSize(width: width, height: TileMetrics.height(placed, width: Double(width), columns: cols, spacing: Double(spacing), textScale: textScale))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let cols = TileGrid.columns(width: Double(bounds.width))
        let placed = TileGrid.pack(subviews.map { $0[TileKey.self] }, columns: cols)
        let frames = TileMetrics.frames(placed, width: Double(bounds.width), columns: cols, spacing: Double(spacing), textScale: textScale)
        for (i, v) in subviews.enumerated() {
            let f = frames[i]
            v.place(at: CGPoint(x: bounds.minX + f.x, y: bounds.minY + f.y), proposal: ProposedViewSize(width: f.width, height: f.height))
        }
    }
}

/// A tile in edit mode wiggles a little and shows its remove and size controls; dragging it moves it. Outside edit
/// mode a tap opens its screen and a long press starts edit mode.
private struct TileEditing: ViewModifier {
    @Environment(AppModel.self) private var app
    @Environment(\.navigate) private var navigate
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let tile: Tile
    let layout: DashboardLayout
    let editing: Bool
    @Binding var dragging: TileId?
    @Binding var dropped: Int
    @Binding var settingUp: TileId?

    func body(content: Content) -> some View {
        if editing {
            content
                .allowsHitTesting(false)
                .overlay(alignment: .topLeading) { removeButton }
                .overlay(alignment: .topTrailing) { if TileOptions.has(tile.id) { optionsButton } }
                .overlay(alignment: .bottomTrailing) { sizeButton }
                .modifier(Wiggle(on: !reduceMotion && dragging == nil, seed: tile.id.rawValue.count))
                .scaleEffect(dragging == tile.id ? 0.96 : 1)
                .opacity(dragging == tile.id ? 0.5 : 1)
                .onDrag {
                    dragging = tile.id
                    return NSItemProvider(object: tile.id.rawValue as NSString)
                }
                .onDrop(of: [.text], delegate: TileDrop(target: tile.id, app: app, mode: layout.mode, dragging: $dragging, dropped: $dropped))
                .accessibilityElement(children: .contain)
                .accessibilityAction(named: "Move earlier") { move(-1) }
                .accessibilityAction(named: "Move later") { move(1) }
                .accessibilityAction(named: "Change size") { cycle() }
                .accessibilityAction(named: "Options") { if TileOptions.has(tile.id) { settingUp = tile.id } }
        } else {
            content
                .contentShape(RoundedRectangle(cornerRadius: Radius.tile, style: .continuous))
                .onTapGesture { if let r = TileView.route(tile.id, mode: layout.mode) { navigate(r) } }
                .contextMenu {
                    Button { settingUp = tile.id } label: { Label("Customise…", glyph: .settings) }
                    Button { withAnimation(.mindwheel) { app.homeEditing = true } } label: { Label("Edit Home", glyph: .edit) }
                    Button(role: .destructive) {
                        var l = layout
                        l.hide(tile.id)
                        withAnimation(.mindwheel) { app.setHome(l) }
                    } label: { Label("Remove from Home", glyph: .trash) }
                }
                .accessibilityAddTraits(.isButton)
                .accessibilityAction(named: "Customise") { settingUp = tile.id }
                .accessibilityAction(named: "Edit Home") { app.homeEditing = true }
        }
    }

    private var removeButton: some View {
        Button {
            var l = layout
            withAnimation(.mindwheel) { l.hide(tile.id) }
            app.setHome(l)
        } label: {
            Image(icon: "minus.circle.fill")
                .symbolRenderingMode(.palette)
                .foregroundStyle(.white, Color.secondary)
                .font(.title2)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .offset(x: -14, y: -14)
        .accessibilityLabel("Remove \(tile.id.title)")
    }

    /// The tile's own options: the chart and what it counts, which factory, which build target.
    private var optionsButton: some View {
        Button { settingUp = tile.id } label: {
            Image(glyph: .settings)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 28, height: 28)
                .background(Brand.fill(layout.mode), in: Circle())
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .offset(x: 10, y: -10)
        .accessibilityLabel("Options for \(tile.id.title)")
    }

    /// Cycles small → wide → large.
    private var sizeButton: some View {
        Button(action: cycle) {
            HStack(spacing: 3) {
                Image(icon: "arrow.up.left.and.arrow.down.right")
                Text(tile.size.title)
            }
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 8)
            .frame(height: 24)
            .background(Brand.fill(layout.mode), in: Capsule())
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .offset(x: 8, y: 10)
        .accessibilityLabel("Size of \(tile.id.title): \(tile.size.title). Change size")
    }

    private func cycle() {
        var l = layout
        l.cycleSize(tile.id)
        withAnimation(.mindwheel) { app.setHome(l) }
    }

    private func move(_ by: Int) {
        guard let i = layout.tiles.firstIndex(of: tile) else { return }
        var l = layout
        l.move(tile.id, to: i + by)
        app.setHome(l)
    }
}

private struct TileDrop: DropDelegate {
    let target: TileId
    let app: AppModel
    let mode: Mode
    @Binding var dragging: TileId?
    @Binding var dropped: Int

    func dropEntered(info: DropInfo) {
        guard let d = dragging, d != target else { return }
        Task { @MainActor in
            var l = app.home(mode)
            l.move(d, onto: target)
            withAnimation(.mindwheel) { app.setHome(l) }
        }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }

    func performDrop(info: DropInfo) -> Bool {
        dragging = nil
        dropped += 1
        return true
    }
}

/// A gentle rock, as on the home screen, while Home is being laid out.
private struct Wiggle: ViewModifier {
    let on: Bool
    let seed: Int
    @State private var phase = false

    func body(content: Content) -> some View {
        content
            .rotationEffect(.degrees(on ? (phase ? 0.6 : -0.6) : 0))
            .animation(on ? .easeInOut(duration: 0.14 + Double(seed % 4) * 0.01).repeatForever(autoreverses: true) : .default, value: phase)
            .onAppear { if on { phase = true } }
    }
}

// MARK: Add a tile

/// The tiles not on this Home, grouped, each with a line about it, a live preview at its real size and its sizes.
private struct AddTileSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.navigate) private var navigate
    let mode: Mode
    @State private var sizes: [TileId: TileSize] = [:]
    @State private var data: HomeData?

    var body: some View {
        let layout = app.home(mode)
        let addable = layout.addable.filter { $0 != .goals || app.structure.sections(.plan).contains { $0.id == "goals" } }
        let groups = ["Both modes", mode.title].map { g in (g, addable.filter { $0.group == g }) }.filter { !$0.1.isEmpty }
        NavigationStack {
            List {
                if addable.isEmpty { ListEmptyState(text: "Every tile is on Home already.", systemImage: "checkmark.circle") }
                ForEach(groups, id: \.0) { g, ids in
                    Section(g) {
                        ForEach(ids) { id in row(id) }
                    }
                }
                Section {
                    Button("Reset Home to default") {
                        var l = layout
                        l.reset()
                        app.setHome(l)
                        dismiss()
                    }
                    .disabled(layout.isStandard)
                    Button("Customise tabs and strips…") {
                        dismiss()
                        navigate(.customise)
                    }
                } footer: {
                    Text("Kept on this phone, for this Mac and mode.")
                }
            }
            .scrollContentBackground(.hidden)
            .background(ModeBackdrop(mode: mode))
            .navigationTitle("Add a tile")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .task {
                data = (try? await CacheUse.$current.withValue(.cacheOnly) { await HomeData.load(app, tiles: Set(addable)) })
                data = await HomeData.load(app, tiles: Set(addable))
            }
        }
        .tint(Brand.accent(mode))
    }

    private func row(_ id: TileId) -> some View {
        let size = sizes[id] ?? id.defaultSize(mode)
        return VStack(alignment: .leading, spacing: 12) {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text(id.title).font(.body.weight(.medium))
                    Text(id.about).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            } icon: { Image(icon: id.symbol).foregroundStyle(Brand.accent(mode)) }
            TilePreview(tile: Tile(id, size), data: data, mode: mode)
            FlowLayout(spacing: 8) {
                ForEach(id.sizes, id: \.self) { s in ChoicePill(s.title, selected: s == size) { withAnimation(.mindwheel) { sizes[id] = s } } }
                Button {
                    var l = app.home(mode)
                    l.add(id, size: size)
                    app.setHome(l)
                } label: { Label("Add", icon: "plus") }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(.vertical, 6)
    }
}

/// A tile at the size it will have on Home, for the width the sheet has.
private struct TilePreview: View {
    let tile: Tile
    let data: HomeData?
    let mode: Mode
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var width: CGFloat = 320

    var body: some View {
        let cols = 2
        let s = TileMetrics.size(tile.size, width: Double(width), columns: cols, spacing: 12, textScale: TileText.scale(typeSize))
        TileView(tile: tile, data: data, mode: mode)
            .frame(width: s.width, height: s.height)
            .frame(maxWidth: .infinity, alignment: .leading)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }
}
