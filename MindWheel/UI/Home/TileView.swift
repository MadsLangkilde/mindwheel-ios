import MindWheelCore
import SwiftUI

/// How a tile looks, from its options: its colour, how parts are coloured, and which details show.
struct TileLook {
    var tint: Color
    var palette: TilePalette
    var legend = true
    var values = true
    var subtitle = true
    var rows: Int?
    var density: TileDensity = .comfortable
    var fill: TileFill = .glass
    /// The deep fill behind a solid tile.
    var deep: Color
    /// The tile's own colour, or the mode's when it is Auto: the other colours of a many-coloured tile avoid it.
    var own: TileColor

    init(_ id: TileId, options o: TileOptions, mode: Mode) {
        let c = o.color(id)
        own = c == .auto ? (mode == .plan ? .teal : .violet) : c
        tint = TileColors.color(c, mode: mode)
        deep = TileColors.deep(c, mode: mode)
        palette = o.palette(id)
        legend = o.legend(id)
        values = o.values(id)
        subtitle = o.subtitle(id)
        rows = o.rows(id)
        density = o.density(id)
        fill = o.fill(id)
    }

    var padding: CGFloat { density == .compact ? 12 : 16 }

    /// The colour of part `i`.
    func color(_ part: TilePart?, _ i: Int) -> Color {
        switch palette {
        case .meaning: return part?.color ?? TileColors.multi(tint, i, avoiding: own)
        case .shades: return tint.opacity([1, 0.7, 0.5, 0.36, 0.26, 0.18, 0.12][min(i, 6)])
        case .multi: return TileColors.multi(tint, i, avoiding: own)
        }
    }

    /// Parts with something in them, coloured, at most `cap`.
    func shown(_ parts: [TilePart], cap: Int? = nil) -> [(String, Int, Color)] {
        let all = parts.enumerated().map { (i, p) in (p.title, p.value, color(p, i)) }.filter { $0.1 > 0 }
        return Array(all.prefix(cap ?? rows ?? 8))
    }
}

enum TileColors {
    static func color(_ c: TileColor, mode: Mode) -> Color {
        guard let rgb = c.rgb else { return Brand.accent(mode) }
        return Brand.dynamic(light: ui(rgb.light), dark: ui(rgb.dark))
    }

    static func deep(_ c: TileColor, mode: Mode) -> Color {
        guard let rgb = c.rgb else { return Brand.fill(mode) }
        return Color(ui(rgb.light))
    }

    static func ui(_ v: UInt32) -> UIColor {
        UIColor(red: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255, blue: CGFloat(v & 0xFF) / 255, alpha: 1)
    }

    /// Distinct colours that start from `tint`.
    static func multi(_ tint: Color, _ i: Int, avoiding own: TileColor = .auto) -> Color {
        if i == 0 { return tint }
        let others = ([.rose, .lime, .blue, .slate, .green, .sky, .indigo, .violet, .cyan, .teal] as [TileColor]).filter { $0 != own }
        return color(others[(i - 1) % others.count], mode: .plan)
    }
}

/// One tile in its size class, drawn with the visual its options pick from the data it has: a small tile is its
/// number with the visual, a wide one a title row over the visual, a large one the visual with rows and See all.
struct TileView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.navigate) private var navigate
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let tile: Tile
    let data: HomeData?
    let mode: Mode
    var options = TileOptions()
    var lifted = false
    /// Only the visual, small: a choice in the options sheet.
    var mini = false
    @State private var answered: Set<String> = []
    @State private var more: String?

    private var size: TileSize { tile.size }

    var body: some View {
        let look = TileLook(tile.id, options: options, mode: mode)
        let kind = options.visual(tile.id, mode: mode)
        if mini {
            miniBody(look, kind ?? .number)
        } else {
            full(look, kind)
        }
    }

    private func miniBody(_ look: TileLook, _ kind: TileVisualKind) -> some View {
        let f = TileFeeds(app: app, data: data, mode: mode, options: options, answered: answered).feed(tile.id)
        return GeometryReader { g in
            Group {
                if f.loading {
                    ChartSkeleton(shape: Self.skeleton(kind))
                } else {
                    switch kind {
                    case .number:
                        numberText(f, size: 30).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                    case .list:
                        VStack(alignment: .leading, spacing: 5) {
                            ForEach(0..<3, id: \.self) { i in
                                HStack(spacing: 5) {
                                    Circle().fill(i == 0 ? look.tint : Color.secondary.opacity(0.4)).frame(width: 5, height: 5)
                                    Capsule().fill(Color.primary.opacity(i == 0 ? 0.45 : 0.2)).frame(width: [52, 40, 46][i], height: 5)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                    case .ring, .gauge:
                        visual(f, kind, look, size: .small, height: g.size.height).frame(width: g.size.height, height: g.size.height)
                            .frame(maxWidth: .infinity)
                    case .sparkline:
                        HStack(alignment: .bottom, spacing: 6) {
                            numberText(f, size: 18).fixedSize()
                            visual(f, .sparkline, look, size: .small, height: g.size.height)
                        }
                    case .timeline:
                        timeline(f, look, size: .small).frame(maxHeight: .infinity, alignment: .center)
                    default:
                        visual(f, kind, look, size: .small, height: g.size.height)
                    }
                }
            }
            .frame(width: g.size.width, height: g.size.height)
        }
        .allowsHitTesting(false)
    }

    private func full(_ look: TileLook, _ kind: TileVisualKind?) -> some View {
        GeometryReader { g in
            Group {
                if tile.id == .ask {
                    askTile(height: g.size.height, look: look)
                } else {
                    let f = TileFeeds(app: app, data: data, mode: mode, options: options, answered: answered).feed(tile.id)
                    switch size {
                    case .small: small(f, kind ?? .number, look)
                    case .wide, .large: big(f, kind ?? .number, look, height: g.size.height - 2 * look.padding)
                    }
                }
            }
            .padding(look.padding)
            .frame(width: g.size.width, height: g.size.height, alignment: .topLeading)
            .clipShape(RoundedRectangle(cornerRadius: Radius.tile, style: .continuous))
        }
        .glass(radius: Radius.tile, accent: look.fill == .solid ? look.deep : look.tint, fill: look.fill, glow: lifted)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(tile.id.title)
    }

    /// Where tapping a tile leads: its full screen.
    static func route(_ id: TileId, mode: Mode) -> Route? {
        switch id {
        case .needsYou: return .sessions(space: mode.rawValue, filter: SessionFilter.needsYou.id)
        case .ask: return .newSession(space: mode.rawValue)
        case .usage, .connection: return .connection
        case .recentPlan: return .sessions(space: "plan")
        case .facts: return .factsToApprove
        case .today: return .meetings
        case .followups: return .followups(filter: FollowupFilter.mine.rawValue)
        case .reminders: return .actionView(title: "Reminders", action: "reminders.list", area: "Reminders and Goals", about: "Your open reminders.")
        case .goals: return .goals
        case .meetingNotes: return .meetingNotes
        case .working: return .sessions(space: "build", filter: SessionFilter.working.id)
        case .factories: return .factories
        case .pullRequests: return .pullRequests
        case .myWork: return .myWork
        case .latestBuild: return .test
        case .backlog: return .backlog
        case .outside: return .sessions(space: "build")
        case .statistics: return nil
        }
    }

    // MARK: Parts of a tile

    private func icon(_ look: TileLook) -> some View {
        Image(icon: tile.id.symbol)
            .font(.system(size: 15, weight: .medium))
            .foregroundStyle(look.tint)
            .frame(width: 30, height: 30)
            .background(look.tint.opacity(0.13), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func numberText(_ f: TileFeed, size points: CGFloat) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            if let d = f.numberDot { StatusDot(color: d, size: points * 0.2).alignmentGuide(.firstTextBaseline) { $0[.bottom] + points * 0.04 } }
            Text(verbatim: f.number)
                .font(Typeface.number(points))
                .tracking(-0.6)
                .foregroundStyle(f.urgent ? Brand.attention : .primary)
                .lineLimit(1)
                .minimumScaleFactor(0.4)
                .contentTransition(reduceMotion ? .opacity : .numericText())
                .animation(.motion(reduceMotion), value: f.number)
        }
    }

    /// The line under a number: its label, or the tile's name when the label is turned off.
    private func caption(_ f: TileFeed, _ look: TileLook) -> some View {
        Text(look.subtitle ? f.label : tile.id.title).font(.footnote).foregroundStyle(.secondary).lineLimit(2)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func header(_ f: TileFeed, _ kind: TileVisualKind, _ look: TileLook) -> some View {
        HStack(alignment: .center, spacing: 10) {
            icon(look)
            VStack(alignment: .leading, spacing: 0) {
                Text(tile.id.title).font(Typeface.heading(15, relativeTo: .subheadline)).foregroundStyle(.primary).lineLimit(1)
                if look.subtitle, !f.loading, !f.label.isEmpty, kind != .number, !Self.repeats(f.label, tile.id.title) {
                    Text(f.label).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 6)
            if !f.loading && !f.number.isEmpty && kind != .number && kind != .sparkline && kind != .progress {
                HStack(spacing: 5) {
                    if let d = f.numberDot { StatusDot(color: d, size: 6) }
                    Text(verbatim: f.number).font(Typeface.number(24)).foregroundStyle(f.urgent ? Brand.attention : .primary).lineLimit(1)
                        .contentTransition(reduceMotion ? .opacity : .numericText())
                        .animation(.motion(reduceMotion), value: f.number)
                }
            }
        }
    }

    // MARK: Small

    private func small(_ f: TileFeed, _ kind: TileVisualKind, _ look: TileLook) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 6) {
                icon(look)
                Spacer(minLength: 0)
                if kind == .list && !f.loading {
                    numberText(f, size: 24)
                }
                if (kind == .ring || kind == .gauge) && !f.loading {
                    visual(f, kind, look, size: .small, height: 62).frame(width: 62, height: 62)
                }
            }
            if f.loading {
                Spacer(minLength: 4)
                SkeletonBar(width: 56, height: 30).modifier(Shimmer())
                SkeletonBar(width: 90, height: 9).padding(.top, 8).modifier(Shimmer())
            } else {
                switch kind {
                case .number:
                    Spacer(minLength: 4)
                    numberText(f, size: 42)
                    caption(f, look).padding(.top, 2)
                case .list:
                    Group {
                        if f.rows.isEmpty {
                            quiet(f.empty)
                        } else {
                            Fitting(most: min(look.rows ?? 4, f.rows.count)) { n in
                                VStack(alignment: .leading, spacing: look.density == .compact ? 4 : 7) {
                                    ForEach(f.rows.prefix(n)) { r in
                                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                                            StatusDot(color: r.dot ?? Color.secondary.opacity(0.5), size: 5, glows: r.dot != nil)
                                            Text(r.title).font(.footnote).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                                        }
                                    }
                                }
                            }
                        }
                    }
                    .padding(.top, 10)
                    Spacer(minLength: 0)
                    caption(f, look)
                case .ring, .gauge:
                    Spacer(minLength: 4)
                    numberText(f, size: 36)
                    caption(f, look)
                default:
                    Spacer(minLength: 6)
                    visual(f, kind, look, size: .small, height: 44).frame(maxHeight: 48)
                    Spacer(minLength: 6)
                    numberText(f, size: 32)
                    caption(f, look)
                }
            }
        }
    }

    // MARK: Wide and large

    private func big(_ f: TileFeed, _ kind: TileVisualKind, _ look: TileLook, height: CGFloat) -> some View {
        let large = size == .large
        let headerHeight: CGFloat = look.subtitle && kind != .number ? 38 : 30
        let footer: CGFloat = large ? 24 : 0
        let room = max(20, height - headerHeight - footer - 10)
        return VStack(alignment: .leading, spacing: 10) {
            header(f, kind, look).frame(height: headerHeight)
            if f.loading {
                ChartSkeleton(shape: Self.skeleton(kind)).frame(maxHeight: kind == .list ? 60 : .infinity)
                if kind == .list { skeletonRows(2) }
            } else {
                visual(f, kind, look, size: size, height: room)
                    .frame(height: room, alignment: .top)
            }
            if large && !f.loading {
                HStack {
                    if let more { Text(more).font(.caption).foregroundStyle(.secondary) }
                    Spacer()
                    if Self.route(tile.id, mode: mode) != nil {
                        Text("See all").font(.caption.weight(.semibold)).foregroundStyle(look.tint)
                        Image(glyph: .chevronRight).font(.caption2.weight(.semibold)).foregroundStyle(look.tint)
                    }
                }
                .frame(height: footer)
            }
        }
        .onPreferenceChange(TileMoreKey.self) { more = $0 }
    }

    // MARK: Visuals

    /// Kind `kind` drawn from the feed in `height` points.
    @ViewBuilder
    private func visual(_ f: TileFeed, _ kind: TileVisualKind, _ look: TileLook, size: TileSize, height: CGFloat) -> some View {
        let large = size == .large
        switch kind {
        case .number:
            VStack(alignment: .leading, spacing: 2) {
                numberText(f, size: large ? 64 : 48)
                if look.subtitle { Text(f.label).font(.subheadline).foregroundStyle(.secondary).lineLimit(2) }
                Spacer(minLength: 0)
                if large, !f.rows.isEmpty { rowsList(f, look, height: height * 0.45) }
            }
        case .list:
            if size == .small { EmptyView() } else { rowsList(f, look, height: height) }
        case .sparkline:
            if size == .small {
                seriesChart(f, .area, look, small: true)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .bottom, spacing: 14) {
                        VStack(alignment: .leading, spacing: 0) {
                            numberText(f, size: large ? 44 : 34)
                            if look.subtitle { Text(f.label).font(.caption).foregroundStyle(.secondary).lineLimit(2) }
                        }
                        .frame(maxWidth: 140, alignment: .leading)
                        seriesChart(f, .area, look, small: true)
                    }
                    .frame(height: large ? min(110, height * 0.45) : height)
                    if large { rowsList(f, look, height: height * 0.55 - 8) }
                }
            }
        case .bars, .line, .area, .heatmap:
            if f.series != nil {
                VStack(alignment: .leading, spacing: 6) {
                    seriesChart(f, kind, look, small: size == .small)
                    if size != .small && look.values, let s = f.series { seriesCaption(s, look, f) }
                    if large, let s = f.series, s.lines.count > 1, kind != .heatmap {
                        lineChart(s.lines[1].values, kind, color: TileColors.multi(look.tint, 1, avoiding: look.own), dates: s.dates)
                        if look.values { lineCaption(s.lines[1], dates: s.dates, color: TileColors.multi(look.tint, 1, avoiding: look.own)) }
                    }
                }
            } else if let parts = f.parts {
                CategoryBars(parts: look.shown(parts), values: look.values && size != .small)
            } else {
                quiet(f.empty)
            }
        case .stacked:
            if let s = f.groups.map(Self.columns) ?? f.series {
                let chart = StackedBarChart(lines: s.lines, columns: f.groups.map { $0.map(\.title) }) { i in
                    look.color(TilePart(id: s.lines[i].id, title: "", value: 0, color: s.lines[i].color), i)
                }
                .frame(minHeight: f.groups == nil ? 0 : 64)
                if size != .small && look.legend {
                    ViewThatFits(in: .vertical) {
                        VStack(alignment: .leading, spacing: 6) {
                            chart
                            ChartLegend(items: s.lines.enumerated().map { i, l in (l.title, l.values.reduce(0, +), look.color(TilePart(id: l.id, title: "", value: 0, color: l.color), i)) }, font: .caption2)
                        }
                        chart
                    }
                } else {
                    chart
                }
            } else {
                quiet(f.empty)
            }
        case .segmented:
            if let parts = breakdown(f) {
                VStack(alignment: .leading, spacing: 8) {
                    SegmentBar(segments: Segments.make(parts.map { ($0.0, $0.1) }, gap: 0.012), color: { s in parts.first { $0.0 == s.key }?.2 ?? look.tint },
                               height: size == .small ? 12 : large ? 18 : 14)
                    if size != .small && look.legend { ChartLegend(items: parts, font: .caption2) }
                    if large { rowsList(f, look, height: max(0, height - 80)) }
                    Spacer(minLength: 0)
                }
            } else {
                quiet(f.empty)
            }
        case .hbars where f.groups != nil:
            groupBars(f.groups ?? [], look, height: height, size: size)
        case .hbars:
            let parts = f.groups.map { gs in look.shown(gs.map { g in TilePart(id: g.id, title: g.title, value: g.parts.map(\.value).reduce(0, +)) }) } ?? breakdown(f)
            if let parts, !parts.isEmpty {
                let per: CGFloat = size == .small ? 14 : look.density == .compact ? 20 : 24
                let fit = max(1, Int((height + 6) / per))
                if size == .small {
                    VStack(spacing: 4) {
                        ForEach(Array(parts.prefix(min(fit, 3)).enumerated()), id: \.offset) { _, p in
                            ProgressBarView(fraction: Double(p.1) / Double(max(parts.map(\.1).max() ?? 1, 1)), color: p.2, height: 7)
                        }
                    }
                } else {
                    HorizontalBars(parts: Array(parts.prefix(fit)), values: look.values, rowHeight: per)
                }
            } else {
                quiet(f.empty)
            }
        case .ring:
            ringVisual(f, look, size: size, height: height)
        case .gauge:
            gaugeVisual(f, look, size: size, height: height)
        case .progress:
            if let l = f.limit {
                VStack(alignment: .leading, spacing: 8) {
                    if size != .small {
                        HStack(alignment: .firstTextBaseline) {
                            Text(verbatim: l.text).font(Typeface.number(large ? 48 : 36)).foregroundStyle(l.warn ? Brand.waiting : .primary)
                            Spacer()
                        }
                    }
                    ProgressBarView(fraction: l.fraction, color: l.warn ? Brand.waiting : look.tint, height: size == .small ? 10 : 14)
                    if size != .small, look.subtitle, let c = l.caption { Text(c).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                    if large { rowsList(f, look, height: max(0, height - 120)) }
                    Spacer(minLength: 0)
                }
            } else {
                quiet(f.empty)
            }
        case .waffle:
            let dots = waffleDots(f, look)
            if dots.isEmpty {
                quiet(f.empty)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    WaffleGrid(dots: Array(dots.prefix(size == .small ? 24 : large ? 80 : 40)))
                    if size != .small && look.legend, let parts = breakdown(f), parts.count > 1 { ChartLegend(items: parts, font: .caption2) }
                }
            }
        case .timeline:
            timeline(f, look, size: size)
        }
    }

    private func breakdown(_ f: TileFeed) -> [(String, Int, Color)]? {
        guard let parts = f.parts else { return nil }
        let look = TileLook(tile.id, options: options, mode: mode)
        let shown = look.shown(parts, cap: 8)
        return shown.isEmpty ? nil : shown
    }

    private func waffleDots(_ f: TileFeed, _ look: TileLook) -> [Color] {
        if let d = f.dots, look.palette == .meaning { return d }
        if let parts = f.parts {
            return parts.enumerated().flatMap { i, p in Array(repeating: look.color(p, i), count: min(p.value, 80)) }
        }
        if let d = f.dots { return d.indices.map { _ in look.tint } }
        let n = Int(f.number) ?? f.rows.count
        return Array(repeating: look.tint, count: min(n, 80))
    }

    // MARK: Series

    @ViewBuilder
    private func seriesChart(_ f: TileFeed, _ kind: TileVisualKind, _ look: TileLook, small: Bool) -> some View {
        if let s = f.series {
            if s.lines.count > 1 && kind == .bars && tile.id == .latestBuild {
                StackedBarChart(lines: s.lines, columns: f.groups.map { $0.map(\.title) }) { i in look.color(TilePart(id: s.lines[i].id, title: "", value: 0, color: s.lines[i].color), i) }
            } else {
                lineChart(s.lines.first?.values ?? [], kind, color: look.palette == .meaning ? (s.lines.first?.color ?? look.tint) : look.tint, dates: s.dates)
            }
        }
    }

    @ViewBuilder
    private func lineChart(_ v: [Int], _ kind: TileVisualKind, color: Color, dates: [String]) -> some View {
        let color = v.contains { $0 > 0 } ? color : Color.secondary.opacity(0.35)
        Group {
            switch kind {
            case .bars: BarChart(values: v, color: color)
            case .line: LineChart(values: v, color: color)
            case .heatmap: HeatmapChart(grid: HeatmapGrid.make(values: v, dates: dates), color: color)
            default: LineChart(values: v, color: color, filled: true)
            }
        }
        .id("\(kind.rawValue)#\(v.count)")
        .accessibilityElement()
        .accessibilityLabel(ChartSpeech.perDay(tile.id == .statistics ? options.metric : .sessions, values: v, dates: dates))
    }

    private func seriesCaption(_ s: TileSeries, _ look: TileLook, _ f: TileFeed) -> some View {
        lineCaption(s.lines.count == 1 || tile.id == .statistics ? s.lines[0] : .init(id: "all", title: f.seriesLabel.capitalized, values: s.sums),
                    dates: s.dates, color: look.palette == .meaning ? (s.lines.first?.color ?? look.tint) : look.tint)
    }

    private func lineCaption(_ l: TileSeries.Line, dates: [String], color: Color) -> some View {
        let v = l.values
        let top = v.indices.max { v[$0] < v[$1] }
        let most = top.flatMap { v[$0] > 0 && $0 < dates.count ? DayBuckets.date(dates[$0]) : nil }
        return HStack(alignment: .firstTextBaseline, spacing: 4) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text("\(l.title): \(v.reduce(0, +)) in \(v.count) days" + (most.map { " · most \($0.formatted(.dateTime.weekday(.abbreviated)))" } ?? ""))
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.caption2)
        .foregroundStyle(.secondary)
    }

    // MARK: Ring and gauge

    @ViewBuilder
    private func ringVisual(_ f: TileFeed, _ look: TileLook, size: TileSize, height: CGFloat) -> some View {
        let large = size == .large
        let line: CGFloat = size == .small ? 7 : large ? 14 : 11
        if let parts = breakdown(f), tile.id != .usage {
            let total = parts.map(\.1).reduce(0, +)
            let ring = ZStack {
                RingChart(segments: Segments.make(parts.map { ($0.0, $0.1) }, gap: 0.018), color: { s in parts.first { $0.0 == s.key }?.2 ?? look.tint }, lineWidth: line)
                if look.values && size != .small { Text(verbatim: "\(total)").font(Typeface.number(large ? 30 : 20)) }
            }
            if size == .small {
                ring
            } else {
                HStack(spacing: 16) {
                    ring.frame(width: min(height, large ? 170 : 120), height: min(height, large ? 170 : 120))
                    if look.legend {
                        VStack(alignment: .leading, spacing: large ? 7 : 4) { legendLines(Array(parts.prefix(large ? 8 : max(2, Int((height + 8) / 20)))), look) }
                    }
                    Spacer(minLength: 0)
                }
                .frame(maxHeight: .infinity, alignment: large ? .top : .center)
            }
        } else if let l = f.limit {
            ZStack {
                RingChart(segments: [Segment(key: "used", value: 1, start: 0, end: min(max(l.fraction, 0), 1))], color: { _ in l.warn ? Brand.waiting : look.tint }, lineWidth: line)
                if size != .small { Text(verbatim: l.text).font(Typeface.number(large ? 28 : 18)) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            quiet(f.empty)
        }
    }

    @ViewBuilder
    private func gaugeVisual(_ f: TileFeed, _ look: TileLook, size: TileSize, height: CGFloat) -> some View {
        if let l = f.limit {
            let large = size == .large
            let gauge = ZStack {
                GaugeArc(fraction: l.fraction, color: l.warn ? Brand.error : look.tint, lineWidth: size == .small ? 7 : large ? 14 : 10)
                if size != .small { Text(verbatim: l.text).font(Typeface.number(large ? 30 : 20)) }
            }
            if size == .small {
                gauge
            } else {
                HStack(spacing: 16) {
                    gauge.frame(width: min(height, large ? 170 : 120), height: min(height, large ? 170 : 120))
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(f.rows.prefix(look.rows ?? (large ? 5 : 3))) { r in
                            VStack(alignment: .leading, spacing: 0) {
                                HStack(spacing: 4) {
                                    Text(r.title).font(.caption.weight(.medium)).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                                    Spacer(minLength: 2)
                                    if look.values, let t = r.trailing { Text(verbatim: t).font(.caption.monospacedDigit()) }
                                }
                                if look.subtitle, let d = r.detail { Text(d).font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                            }
                        }
                    }
                    Spacer(minLength: 0)
                }
                .frame(maxHeight: .infinity, alignment: large ? .top : .center)
            }
        } else {
            quiet(f.empty)
        }
    }

    private func legendLines(_ items: [(String, Int, Color)], _ look: TileLook) -> some View {
        ForEach(Array(items.enumerated()), id: \.offset) { _, it in
            HStack(spacing: 6) {
                Circle().fill(it.2).frame(width: 8, height: 8)
                Text(it.0).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 2)
                if look.values { Text(verbatim: "\(it.1)").font(.caption.weight(.semibold).monospacedDigit()) }
            }
        }
    }

    // MARK: Groups (each factory's lanes)

    private func groupBars(_ groups: [TileGroup], _ look: TileLook, height: CGFloat, size: TileSize) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            let most = min(look.rows ?? 8, groups.count)
            let tries = (1...max(most, 1)).reversed().flatMap { n in [(n, true), (n, false)] }
            ViewThatFits(in: .vertical) {
                ForEach(Array(tries.enumerated()), id: \.offset) { _, t in groupRows(groups, shown: t.0, legend: t.1, look, size: size) }
            }
            Spacer(minLength: 0)
        }
    }

    /// All the groups the tile has room for, its legend when there is room for that too: every factory first.
    private func groupRows(_ groups: [TileGroup], shown: Int, legend: Bool, _ look: TileLook, size: TileSize) -> some View {
        let large = size == .large
        func bar(_ g: TileGroup) -> some View {
            let parts = g.parts.enumerated().map { i, p in (p.id, p.value, look.color(p, i)) }
            return SegmentBar(segments: Segments.make(parts.map { ($0.0, $0.1) }), color: { s in parts.first { $0.0 == s.key }?.2 ?? look.tint },
                              height: large ? 10 : 9)
        }
        func said(_ g: TileGroup) -> String {
            "\(g.title): " + g.parts.filter { $0.value > 0 }.map { "\($0.value) \($0.title.lowercased())" }.joined(separator: ", ")
        }
        return VStack(alignment: .leading, spacing: large ? 10 : 7) {
            if size == .wide {
                Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
                    ForEach(groups.prefix(shown)) { g in
                        GridRow {
                            Text(g.title).font(.caption.weight(.medium)).lineLimit(3)
                                .frame(maxWidth: 150, alignment: .leading)
                                .fixedSize(horizontal: false, vertical: true)
                            bar(g)
                        }
                        .contentShape(Rectangle())
                        .onTapGesture { if let r = g.route { navigate(r) } }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(said(g))
                        .accessibilityAddTraits(.isButton)
                    }
                }
            } else {
                ForEach(groups.prefix(shown)) { g in
                    Button { if let r = g.route { navigate(r) } } label: {
                        if size == .small {
                            bar(g)
                        } else {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(alignment: .firstTextBaseline, spacing: 6) {
                                    if g.live { PulsingDot(size: 6) } else { StatusDot(color: Color.secondary.opacity(0.5), size: 6, glows: false) }
                                    Text(g.title).font(.subheadline.weight(.medium)).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                                    Spacer(minLength: 4)
                                    if look.subtitle, let d = g.detail { Text(d).font(.caption).foregroundStyle(.secondary).fixedSize() }
                                }
                                bar(g)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(said(g))
                }
            }
            if shown < groups.count, size != .small, let more = TileMetrics.more(total: groups.count, shown: shown) {
                Text(more).font(.caption.weight(.medium)).foregroundStyle(look.tint)
            }
            if size != .small && look.legend && legend, let first = groups.first {
                let sums = first.parts.indices.map { i in groups.reduce(0) { $0 + (i < $1.parts.count ? $1.parts[i].value : 0) } }
                ChartLegend(items: first.parts.enumerated().compactMap { i, p in sums[i] > 0 ? (p.title, sums[i], look.color(p, i)) : nil }, font: .caption2)
            }
        }
    }

    // MARK: Today

    private func timeline(_ f: TileFeed, _ look: TileLook, size: TileSize) -> some View {
        let ev = f.events ?? []
        return VStack(alignment: .leading, spacing: 8) {
            DayTimelineView(events: ev, accent: look.tint, labels: size != .small).frame(height: size == .small ? 10 : 28)
            if size != .small {
                if ev.isEmpty {
                    quiet("Nothing more in the calendar today.")
                } else {
                    Fitting(most: min(look.rows ?? (size == .large ? 6 : 3), ev.count)) { count in
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(Array(ev.prefix(count).enumerated()), id: \.element.id) { i, n in
                                let live = n.status == "live"
                                HStack(alignment: .firstTextBaseline, spacing: 6) {
                                    Text(live ? "Now" : i == 0 || ev.first?.status == "live" ? "Next" : "Then").font(.caption.weight(.semibold))
                                        .foregroundStyle(live ? Brand.running : look.tint)
                                    Text(n.title).font(.subheadline).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                                    Spacer(minLength: 4)
                                    Text(verbatim: CalendarEvent.clock(n.start)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            }
            Spacer(minLength: 0)
        }
    }

    // MARK: Rows

    /// The rows that fit in `height`: one line each on a wide tile, two on a large one, with Needs you's answers inline.
    @ViewBuilder
    private func rowsList(_ f: TileFeed, _ look: TileLook, height: CGFloat) -> some View {
        let large = size == .large
        if let working = f.working {
            VStack(alignment: .leading, spacing: 6) {
                if working.isEmpty {
                    quiet(f.empty)
                } else {
                    Fitting(most: min(look.rows ?? 8, working.count)) { n in
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(working.prefix(n)) { s in
                                Button { navigate(.sessionChat(id: s.id, title: s.title)) } label: {
                                    WorkingStrip(session: s, since: app.workingClock.started(s.id), compact: !large)
                                }
                                .buttonStyle(.plain)
                            }
                            if let more = TileMetrics.more(total: working.count, shown: n) {
                                Text(more).font(.caption.weight(.medium)).foregroundStyle(look.tint)
                            }
                        }
                    }
                }
                Spacer(minLength: 0)
            }
            .animation(.mindwheel, value: working.map(\.id))
        } else {
            VStack(alignment: .leading, spacing: 0) {
                if f.rows.isEmpty {
                    if let n = f.needs { needsLine(n).padding(.bottom, 6) }
                    quiet(f.empty)
                } else {
                    Fitting(most: min(look.rows ?? 8, f.rows.count)) { n in rowsBody(f, look, shown: Array(f.rows.prefix(n))) }
                }
                Spacer(minLength: 0)
            }
        }
    }

    /// The rows that fit: titles wrap, so how many fit is measured, not guessed; the rest are "+N more".
    private func rowsBody(_ f: TileFeed, _ look: TileLook, shown: [TileRow]) -> some View {
        let large = size == .large
        let more = TileMetrics.more(total: f.total ?? f.rows.count, shown: shown.count)
        return VStack(alignment: .leading, spacing: 0) {
            if let n = f.needs { needsLine(n).padding(.bottom, 6) }
            VStack(alignment: .leading, spacing: large ? 0 : (look.density == .compact ? 4 : 8)) {
                ForEach(Array(shown.enumerated()), id: \.element.id) { i, r in
                    if large {
                        VStack(alignment: .leading, spacing: 0) {
                            if i > 0 { Rectangle().fill(Brand.hairline).frame(height: 1).padding(.leading, 17) }
                            fullRow(r, look)
                        }
                    } else {
                        compactRow(r)
                    }
                }
            }
            if !large, let more {
                Text(more).font(.caption.weight(.medium)).foregroundStyle(look.tint).padding(.top, 6)
            }
        }
        .preference(key: TileMoreKey.self, value: large ? more : nil)
    }

    private func needsLine(_ n: NeedsYouSummary) -> some View {
        HStack(spacing: 10) {
            KindStack(summary: n, size: 26)
            VStack(alignment: .leading, spacing: 1) {
                Text(n.shown.map { $0.0.count($0.1) }.joined(separator: " · ")).font(.caption.weight(.medium))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
    }

    private func actions(_ r: TileRow) -> Bool {
        guard let s = r.session, !answered.contains(s.id) else { return false }
        return s.state == "blocked" || s.trackerAsk != nil || !inlineOptions(s).isEmpty
    }

    private func inlineOptions(_ s: SessionInfo) -> [String] {
        YesNo.options(s.question?.text ?? "", given: s.question?.options ?? [])
    }

    private func compactRow(_ r: TileRow) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            StatusDot(color: r.dot ?? Color.secondary.opacity(0.5), size: 6, glows: r.dot != nil)
            Text(r.title).font(.subheadline).foregroundStyle(.primary).lineLimit(2).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            if let t = r.trailing { Text(verbatim: t).font(.caption.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1) }
        }
    }

    private func fullRow(_ r: TileRow, _ look: TileLook) -> some View {
        Button { if let route = r.route { navigate(route) } } label: {
            HStack(alignment: .top, spacing: 10) {
                StatusDot(color: r.dot ?? Color.secondary.opacity(0.5), size: 7, glows: r.dot != nil).padding(.top, 6)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(r.title).font(.subheadline.weight(.medium)).foregroundStyle(.primary).lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 4)
                        if let t = r.trailing {
                            if r.chip {
                                Text(verbatim: t).font(.caption2.weight(.semibold).monospacedDigit()).foregroundStyle(Brand.attention)
                                    .padding(.horizontal, 6).padding(.vertical, 2)
                                    .background(Brand.attention.opacity(0.14), in: Capsule())
                                    .lineLimit(1)
                            } else {
                                Text(verbatim: t).font(.caption.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                        if let m = r.mark { Image(icon: m.symbol).font(.caption).foregroundStyle(m.color) }
                    }
                    if actions(r), let s = r.session {
                        inline(s, look)
                    } else if look.subtitle, let d = r.detail {
                        Text(d).font(.caption).foregroundStyle(r.session != nil ? Brand.attention : .secondary).lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .padding(.vertical, look.density == .compact ? 3 : 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// Needs you's inline answers: a refused tool's Allow and Always Allow, the board question's move, or the
    /// question's first choices, and a close.
    @ViewBuilder
    private func inline(_ s: SessionInfo, _ look: TileLook) -> some View {
        HStack(spacing: 6) {
            if s.state == "blocked" {
                Button("Allow") { act(s) { _ = await app.runAndReport("session.allow", jsonOf(("id", s.id))) } }
                    .buttonStyle(.borderedProminent)
                if !app.alwaysAllowMissing {
                    Button("Always Allow") { act(s) { await app.allowAlways(session: s.id) } }.buttonStyle(.bordered)
                }
            } else if let t = s.trackerAsk {
                if let to = t.primary {
                    Button { act(s) { await moveItem(s, t, to) } } label: {
                        ViewThatFits(in: .horizontal) {
                            Text(t.title(to)).fixedSize()
                            Text(t.title(to).components(separatedBy: " (stays").first ?? t.title(to)).fixedSize()
                        }
                    }
                    .buttonStyle(.borderedProminent)
                }
                Button { act(s) { await moveItem(s, t, nil) } } label: { Text("Leave It").lineLimit(1) }.buttonStyle(.bordered)
                Button { act(s) { await moveItem(s, t, nil, dismiss: true) } } label: { Image(glyph: .close) }
                    .buttonStyle(.bordered)
                    .accessibilityLabel("Close without moving")
            } else {
                ForEach(Array(inlineOptions(s).prefix(2).enumerated()), id: \.offset) { _, o in
                    Button { act(s) { await answer(s, o) } } label: { Text(o).lineLimit(1) }.buttonStyle(.bordered)
                }
                Button { act(s) { try? await app.dismissQuestion(session: s.id) } } label: { Image(glyph: .close) }
                    .buttonStyle(.bordered)
                    .accessibilityLabel("Dismiss")
            }
            Spacer(minLength: 0)
        }
        .controlSize(.mini)
        .tint(look.tint)
        .padding(.top, 3)
    }

    private func act(_ s: SessionInfo, _ work: @escaping () async -> Void) {
        answered.insert(s.id)
        Task { await work() }
    }

    private func moveItem(_ s: SessionInfo, _ t: TrackerAsk, _ target: TrackerAsk.Target?, dismiss: Bool = false) async {
        let params = dismiss ? TrackerAsk.dismiss(session: s.id) : TrackerAsk.params(session: s.id, target: target, choice: 0, ask: t)
        if await app.runAndReport("session.tracker", params)?.ok != true { answered.remove(s.id) }
    }

    private func answer(_ s: SessionInfo, _ option: String) async {
        do { _ = try await app.call("session.send", jsonOf(("id", s.id), ("text", option))) } catch {
            answered.remove(s.id)
            if !SessionArchive.shared.goneIf(s.id, error) { app.notSent(error) }
        }
    }

    private func quiet(_ text: String) -> some View {
        Text(text).font(.subheadline).foregroundStyle(.secondary).lineLimit(2).frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private func skeletonRows(_ n: Int) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(0..<max(n, 1), id: \.self) { i in SkeletonBar(width: i % 2 == 0 ? 180 : 140, height: 10) }
        }
        .modifier(Shimmer())
    }

    /// Groups as stacked columns: one column per group (a factory), one layer per part (a lane).
    static func columns(_ groups: [TileGroup]) -> TileSeries {
        let parts = groups.first?.parts ?? []
        return TileSeries(dates: groups.map(\.title), lines: parts.indices.map { i in
            TileSeries.Line(id: parts[i].id, title: parts[i].title, values: groups.map { i < $0.parts.count ? $0.parts[i].value : 0 }, color: parts[i].color)
        })
    }

    /// Whether a label only says what the title says ("recent sessions" under Recent Plan sessions).
    static func repeats(_ label: String, _ title: String) -> Bool {
        let t = Set(title.lowercased().split(separator: " "))
        return label.lowercased().split(separator: " ").allSatisfy { t.contains($0) }
    }

    static func skeleton(_ kind: TileVisualKind) -> ChartSkeleton.Shape {
        switch kind {
        case .ring, .gauge: return .ring
        case .segmented, .progress, .hbars, .timeline: return .bar
        case .waffle: return .strip
        case .line, .area, .sparkline: return .line
        case .list, .number: return .bar
        default: return .bars
        }
    }

    // MARK: Ask

    /// Ask MindWheel: a way in (tapping the tile opens it), with the questions asked last when there is room. Typing and
    /// talking are in the conversation it opens, not on Home.
    @ViewBuilder
    private func askTile(height: CGFloat, look: TileLook) -> some View {
        if size == .small {
            VStack(alignment: .leading, spacing: 6) {
                icon(look)
                Spacer(minLength: 0)
                Text("Ask").font(Typeface.heading(30, relativeTo: .title))
                Text("Tap to ask").font(.footnote).foregroundStyle(.secondary)
            }
        } else {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    BrandMark(size: 22)
                    Text("Ask MindWheel").font(Typeface.heading(16, relativeTo: .headline))
                }
                let recent = (data?.sessions ?? []).filter { $0.ask && !$0.archived }.sorted { $0.updated > $1.updated }
                let rows = size == .large ? (look.rows ?? max(1, TileMetrics.largeRows(height: Double(height)) - 2)) : 1
                if recent.isEmpty {
                    quiet(data?.sessions == nil ? "" : "Nothing asked yet. Tap to ask MindWheel anything.")
                } else {
                    if size == .large { Text("Asked lately").font(.caption.weight(.semibold)).foregroundStyle(.secondary) }
                    ForEach(recent.prefix(rows)) { s in
                        Button { navigate(.sessionChat(id: s.id, title: s.title)) } label: {
                            compactRow(TileRow(id: s.id, title: s.title, trailing: s.updatedDate.map { TimeText.at($0.timeIntervalSince1970) }))
                        }
                        .buttonStyle(.plain)
                    }
                }
                Spacer(minLength: 0)
            }
        }
    }
}

/// A session at work: a breathing dot, its title, its current step and how long it has worked, ticking.
struct WorkingStrip: View {
    let session: SessionInfo
    let since: Double?
    /// One line: the step beside the title.
    var compact = false

    var body: some View {
        HStack(spacing: 8) {
            PulsingDot(size: 7)
            if compact {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(session.title).font(.subheadline.weight(.medium)).foregroundStyle(.primary).fixedSize()
                        Text(step).font(.caption).foregroundStyle(.secondary).fixedSize()
                    }
                    Text(session.title).font(.subheadline.weight(.medium)).foregroundStyle(.primary).lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                VStack(alignment: .leading, spacing: 1) {
                    Text(session.title).font(.subheadline.weight(.medium)).foregroundStyle(.primary).lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(step).font(.caption).foregroundStyle(.secondary).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 4)
            if let since {
                TimelineView(.periodic(from: .now, by: 1)) { ctx in
                    Text(verbatim: WaitAge.clock(since: since, now: ctx.date))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .contentTransition(.numericText())
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, compact ? 5 : 6)
        .background(Brand.running.opacity(0.09), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var step: String {
        if let p = session.progress { return p.now.isEmpty ? p.headline : p.now }
        return RecentSessions.stateLine(session)
    }
}

/// "+3 more" from a large tile's rows, for its footer beside See all.
private struct TileMoreKey: PreferenceKey {
    static let defaultValue: String? = nil
    static func reduce(value: inout String?, nextValue: () -> String?) { value = nextValue() ?? value }
}

/// The most of something (rows, factories, events) that fits the height it is given, down to one: wrapped titles
/// take what they need, and nothing is cut at the tile's edge.
struct Fitting<Content: View>: View {
    let most: Int
    @ViewBuilder let content: (Int) -> Content

    var body: some View {
        ViewThatFits(in: .vertical) {
            ForEach(Array((1...max(most, 1)).reversed()), id: \.self) { n in content(n) }
        }
    }
}
