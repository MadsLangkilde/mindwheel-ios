import Foundation

/// How much of the grid a tile takes: small 1×1, wide 2×1, large 2×2.
public enum TileSize: String, CaseIterable, Sendable, Hashable {
    case small, wide, large

    public var width: Int { self == .small ? 1 : 2 }
    public var height: Int { self == .large ? 2 : 1 }

    public var title: String {
        switch self {
        case .small: return "Small"
        case .wide: return "Wide"
        case .large: return "Large"
        }
    }
}

/// A tile a mode's Home can show. The ids are stable and shared with the Android app.
public enum TileId: String, CaseIterable, Sendable, Hashable, Identifiable {
    case needsYou, ask, usage, connection
    case recentPlan, facts, today, followups, reminders, goals, meetingNotes
    case working, factories, pullRequests, myWork, latestBuild, backlog, outside
    case statistics

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .needsYou: return "Needs you"
        case .ask: return "Ask MindWheel"
        case .usage: return "Usage"
        case .connection: return "Connection"
        case .recentPlan: return "Recent Plan sessions"
        case .facts: return "Facts to approve"
        case .today: return "Today and meetings"
        case .followups: return "Follow-ups"
        case .reminders: return "Reminders"
        case .goals: return "Goals"
        case .meetingNotes: return "Meeting notes"
        case .working: return "Working now"
        case .factories: return "Factories"
        case .pullRequests: return "Pull requests"
        case .myWork: return "My work"
        case .latestBuild: return "Latest build"
        case .backlog: return "Backlog"
        case .outside: return "Outside sessions"
        case .statistics: return "Statistics"
        }
    }

    public var about: String {
        switch self {
        case .needsYou: return "Questions and reviews that wait for you"
        case .ask: return "The questions you asked lately; tap it to ask another"
        case .usage: return "How full the AI's limits are"
        case .connection: return "Whether the Mac is online, with retry"
        case .recentPlan: return "The Plan sessions you touched last"
        case .facts: return "New facts and changes to approve"
        case .today: return "What is left in today's calendar"
        case .followups: return "Follow-ups waiting on you"
        case .reminders: return "Your open reminders"
        case .goals: return "Your goals and how they go"
        case .meetingNotes: return "The latest meeting summaries"
        case .working: return "Build sessions working now"
        case .factories: return "Each factory's status and what waits"
        case .pullRequests: return "Reviews waiting, and your own pull requests"
        case .myWork: return "Work items assigned to you"
        case .latestBuild: return "The newest test build and its state"
        case .backlog: return "Open work items in the project"
        case .outside: return "Sessions from the terminal and Claude desktop"
        case .statistics: return "A chart of your days: sessions, builds, merged pull requests…"
        }
    }

    public var symbol: String {
        switch self {
        case .needsYou: return "needs-you"
        case .ask: return "ask"
        case .usage: return "usage"
        case .connection: return "connection"
        case .recentPlan: return "sessions"
        case .facts: return "facts"
        case .today: return "today"
        case .followups: return "follow-ups"
        case .reminders: return "reminders"
        case .goals: return "goals"
        case .meetingNotes: return "meeting-notes"
        case .working: return "working"
        case .factories: return "factory"
        case .pullRequests: return "pull-request"
        case .myWork: return "my-work"
        case .latestBuild: return "test"
        case .backlog: return "backlog"
        case .outside: return "outside-sessions"
        case .statistics: return "statistics"
        }
    }

    /// Every tile comes in all three sizes, each drawn its own way (see `TileMetrics`).
    public var sizes: [TileSize] { TileSize.allCases }

    /// The size it is added at when the mode's default Home doesn't have it.
    public var usual: TileSize {
        switch self {
        case .needsYou: return .large
        case .connection, .backlog, .facts, .followups, .reminders, .pullRequests, .latestBuild, .usage: return .small
        default: return .wide
        }
    }

    /// The modes whose Home offers it.
    public var modes: Set<Mode> {
        switch self {
        case .needsYou, .ask, .usage, .connection, .statistics: return [.plan, .build]
        case .recentPlan, .facts, .today, .followups, .reminders, .goals, .meetingNotes: return [.plan]
        case .working, .factories, .pullRequests, .myWork, .latestBuild, .backlog, .outside: return [.build]
        }
    }

    /// The heading it is listed under when adding a tile.
    public var group: String { modes.count > 1 ? "Both modes" : modes.contains(.plan) ? "Plan" : "Build" }

    /// Its size when added: as in the mode's default Home, else its usual one.
    public func defaultSize(_ mode: Mode) -> TileSize {
        DashboardLayout.standard(mode).tiles.first { $0.id == self }?.size ?? usual
    }

    public static func offered(_ mode: Mode) -> [TileId] { allCases.filter { $0.modes.contains(mode) } }
}

public struct Tile: Hashable, Sendable, Identifiable {
    public var id: TileId
    public var size: TileSize

    public init(_ id: TileId, _ size: TileSize) {
        self.id = id
        self.size = size
    }
}

/// A tile at its place in the grid.
public struct PlacedTile: Hashable, Sendable {
    public var tile: Tile
    public var row: Int
    public var col: Int
}

/// The grid tiles are packed into: in order, each in the first place it fits, row by row, so holes left by a wide or
/// large tile are filled by later small ones and the layout never has gaps the user didn't make.
public enum TileGrid {
    public static func pack(_ tiles: [Tile], columns: Int) -> [PlacedTile] {
        let cols = max(columns, 1)
        var taken: [[Bool]] = []
        func free(_ r: Int, _ c: Int, _ w: Int, _ h: Int) -> Bool {
            guard c + w <= cols else { return false }
            for y in r..<(r + h) where y < taken.count {
                for x in c..<(c + w) where taken[y][x] { return false }
            }
            return true
        }
        var out: [PlacedTile] = []
        for t in tiles {
            let w = min(t.size.width, cols)
            let h = t.size.height
            var r = 0
            search: while true {
                for c in 0..<cols where free(r, c, w, h) {
                    while taken.count < r + h { taken.append(Array(repeating: false, count: cols)) }
                    for y in r..<(r + h) { for x in c..<(c + w) { taken[y][x] = true } }
                    out.append(PlacedTile(tile: t, row: r, col: c))
                    break search
                }
                r += 1
            }
        }
        return out
    }

    /// How many rows the packed tiles take.
    public static func rows(_ placed: [PlacedTile]) -> Int { placed.map { $0.row + $0.tile.size.height }.max() ?? 0 }

    /// Columns for a width: two on a phone, four on a wide screen.
    public static func columns(width: Double) -> Int { width >= 700 ? 4 : 2 }
}

/// A tile's place on screen, in points.
public struct TileFrame: Equatable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }
}

/// How big tiles are, whatever they show: every grid row is a square cell (a column's width) high, so a small tile is
/// square, a wide one half a square high and a large one square. Only accessibility text sizes make rows taller;
/// what a tile shows never does. What fits in a tile is worked out from its height.
public enum TileMetrics {
    /// Lines a wide tile lists under its title.
    public static let wideLines = 2
    /// Rows a large tile lists at most.
    public static let largeRows = 6
    /// The room a tile keeps around what it shows.
    public static let padding = 14.0
    public static let titleRow = 22.0
    /// One row of a large tile: a line and a secondary line under it.
    public static let largeRow = 40.0
    public static let footer = 22.0

    public static func columnWidth(width: Double, columns: Int, spacing: Double) -> Double {
        let n = Double(max(columns, 1))
        return max(0, (width - spacing * (n - 1)) / n)
    }

    /// A grid row's height: the column's width, taller only for accessibility text (`textScale` above 1).
    public static func rowHeight(columnWidth: Double, textScale: Double = 1) -> Double { columnWidth * max(1, textScale) }

    /// Where each packed tile goes.
    public static func frames(_ placed: [PlacedTile], width: Double, columns: Int, spacing: Double, textScale: Double = 1) -> [TileFrame] {
        let cols = max(columns, 1)
        let colW = columnWidth(width: width, columns: cols, spacing: spacing)
        let rowH = rowHeight(columnWidth: colW, textScale: textScale)
        return placed.map { p in
            let w = Double(min(p.tile.size.width, cols))
            let h = Double(p.tile.size.height)
            return TileFrame(x: Double(p.col) * (colW + spacing), y: Double(p.row) * (rowH + spacing),
                             width: colW * w + spacing * (w - 1), height: rowH * h + spacing * (h - 1))
        }
    }

    /// The grid's whole height.
    public static func height(_ placed: [PlacedTile], width: Double, columns: Int, spacing: Double, textScale: Double = 1) -> Double {
        let rows = TileGrid.rows(placed)
        guard rows > 0 else { return 0 }
        let rowH = rowHeight(columnWidth: columnWidth(width: width, columns: columns, spacing: spacing), textScale: textScale)
        return rowH * Double(rows) + spacing * Double(rows - 1)
    }

    /// The size of a tile on its own (a preview), for a grid `width` wide.
    public static func size(_ size: TileSize, width: Double, columns: Int, spacing: Double, textScale: Double = 1) -> (width: Double, height: Double) {
        let f = frames([PlacedTile(tile: Tile(.needsYou, size), row: 0, col: 0)], width: width, columns: columns, spacing: spacing, textScale: textScale)[0]
        return (f.width, f.height)
    }

    /// How many rows a large tile of `height` lists: as many as fit under its title and above See all, six at most.
    public static func largeRows(height: Double, textScale: Double = 1) -> Int {
        let s = max(1, textScale)
        let room = height - 2 * padding - titleRow * s - footer * s - 8
        return max(1, min(largeRows, Int(room / (largeRow * s))))
    }

    /// "+3 more" under a list that shows `shown` of `total`; nil when everything shows.
    public static func more(total: Int, shown: Int) -> String? { total > shown ? "+\(total - shown) more" : nil }
}

/// A mode's Home: its tiles in order; the order is the position.
public struct DashboardLayout: Equatable, Sendable {
    public private(set) var tiles: [Tile]
    public let mode: Mode

    public init(_ tiles: [Tile], mode: Mode) {
        var seen = Set<TileId>()
        self.mode = mode
        self.tiles = tiles.filter { $0.id.modes.contains(mode) && seen.insert($0.id).inserted }
            .map { $0.id.sizes.contains($0.size) ? $0 : Tile($0.id, $0.id.usual) }
    }

    public static func standard(_ mode: Mode) -> DashboardLayout {
        switch mode {
        case .plan:
            return DashboardLayout([Tile(.needsYou, .large), Tile(.today, .wide), Tile(.facts, .small), Tile(.followups, .small),
                                    Tile(.recentPlan, .wide), Tile(.statistics, .wide)], mode: .plan)
        case .build:
            return DashboardLayout([Tile(.needsYou, .large), Tile(.working, .wide), Tile(.factories, .wide), Tile(.pullRequests, .small),
                                    Tile(.latestBuild, .small), Tile(.statistics, .wide)], mode: .build)
        }
    }

    public var isStandard: Bool { self == .standard(mode) }

    public func contains(_ id: TileId) -> Bool { tiles.contains { $0.id == id } }

    /// The tiles the mode offers that aren't on it, to add.
    public var addable: [TileId] { TileId.offered(mode).filter { !contains($0) } }

    /// Puts tile `id` at `index` (in the order after it is taken out); the others reflow around it.
    public mutating func move(_ id: TileId, to index: Int) {
        guard let from = tiles.firstIndex(where: { $0.id == id }) else { return }
        let t = tiles.remove(at: from)
        tiles.insert(t, at: min(max(index, 0), tiles.count))
    }

    /// Moves tile `id` to where tile `target` is, as dragging one onto the other does.
    public mutating func move(_ id: TileId, onto target: TileId) {
        guard id != target, let to = tiles.firstIndex(where: { $0.id == target }) else { return }
        move(id, to: to)
    }

    public mutating func resize(_ id: TileId, to size: TileSize) {
        guard id.sizes.contains(size), let i = tiles.firstIndex(where: { $0.id == id }) else { return }
        tiles[i].size = size
    }

    /// The tile's next size among those it supports, round.
    public mutating func cycleSize(_ id: TileId) {
        guard let t = tiles.first(where: { $0.id == id }), let i = id.sizes.firstIndex(of: t.size) else { return }
        resize(id, to: id.sizes[(i + 1) % id.sizes.count])
    }

    public mutating func hide(_ id: TileId) { tiles.removeAll { $0.id == id } }

    /// Adds a tile the mode offers at the end, at `size` or its default size.
    public mutating func add(_ id: TileId, size: TileSize? = nil) {
        guard id.modes.contains(mode), !contains(id) else { return }
        let s = size.flatMap { id.sizes.contains($0) ? $0 : nil } ?? id.defaultSize(mode)
        tiles.append(Tile(id, s))
    }

    public mutating func reset() { self = .standard(mode) }

    /// `needsYou:large,today:wide,…`; empty means no tiles at all (not the default).
    public var serialized: String { tiles.map { "\($0.id.rawValue):\($0.size.rawValue)" }.joined(separator: ",") }

    /// What `serialized` wrote; nil for nothing saved. Tiles it doesn't know, or the mode doesn't offer, are left out.
    public static func parse(_ s: String?, mode: Mode) -> DashboardLayout? {
        guard let s else { return nil }
        let tiles: [Tile] = s.split(separator: ",").compactMap { part in
            let bits = part.split(separator: ":").map { $0.trimmingCharacters(in: .whitespaces) }
            guard let id = bits.first.flatMap(TileId.init(rawValue:)) else { return nil }
            return Tile(id, bits.count > 1 ? TileSize(rawValue: bits[1]) ?? id.defaultSize(mode) : id.defaultSize(mode))
        }
        return DashboardLayout(tiles, mode: mode)
    }

    /// The old Home (one list of cards for both modes) as this mode's layout: the cards it had on, in their order, as
    /// the tiles the mode offers, at each tile's default size. Nil when the old Home was the standard one.
    public static func migrate(_ old: DashboardConfig, mode: Mode) -> DashboardLayout? {
        guard !old.isStandard else { return nil }
        let ids: [TileId] = old.cards.compactMap { c in
            switch c {
            case .ask: return .ask
            case .needsYou: return .needsYou
            case .working: return .working
            case .recent: return .recentPlan
            case .factories: return .factories
            case .today, .meetings: return .today
            case .facts: return .facts
            case .builds: return .latestBuild
            case .usage: return .usage
            case .pullRequests: return .pullRequests
            case .reminders: return .reminders
            }
        }
        let layout = DashboardLayout(ids.map { Tile($0, $0.defaultSize(mode)) }, mode: mode)
        return layout.tiles.isEmpty ? .standard(mode) : layout
    }
}

/// The small tiles at the top of Factories (one per factory) and Work (counts): which show, in what order, in one row
/// or two.
public struct StripLayout: Equatable, Sendable {
    public private(set) var order: [String]
    public private(set) var hidden: Set<String>
    public private(set) var rows: Int

    public init(order: [String] = [], hidden: Set<String> = [], rows: Int = 1) {
        var seen = Set<String>()
        self.order = order.filter { seen.insert($0).inserted }
        self.hidden = hidden
        self.rows = rows == 2 ? 2 : 1
    }

    /// The available tiles in the user's order (new ones after, in the order given), hidden ones left out.
    public func shown(_ available: [String]) -> [String] {
        let known = order.filter(available.contains)
        return (known + available.filter { !known.contains($0) }).filter { !hidden.contains($0) }
    }

    /// What fits in the strip's rows at `columns` across.
    public func visible(_ available: [String], columns: Int) -> [String] { Array(shown(available).prefix(rows * max(columns, 1))) }

    public func hiddenOf(_ available: [String]) -> [String] { available.filter(hidden.contains) }

    /// Puts `id` at `index` of what is shown, keeping the order of hidden and unseen ones.
    public mutating func move(_ id: String, to index: Int, available: [String]) {
        var list = shown(available)
        guard let from = list.firstIndex(of: id) else { return }
        list.remove(at: from)
        list.insert(id, at: min(max(index, 0), list.count))
        order = list + order.filter { !list.contains($0) }
    }

    public mutating func move(_ id: String, onto target: String, available: [String]) {
        guard id != target, let to = shown(available).firstIndex(of: target) else { return }
        move(id, to: to, available: available)
    }

    public mutating func hide(_ id: String) { hidden.insert(id) }

    public mutating func show(_ id: String) {
        hidden.remove(id)
        order.removeAll { $0 == id }
        order.append(id)
    }

    public mutating func setRows(_ n: Int) { rows = n == 2 ? 2 : 1 }

    public var isStandard: Bool { order.isEmpty && hidden.isEmpty && rows == 1 }

    /// `2|a,b,-c`: the rows, then the order with hidden ones marked.
    public var serialized: String {
        "\(rows)|" + (order + hidden.filter { !order.contains($0) }.sorted()).map { (hidden.contains($0) ? "-" : "") + $0 }.joined(separator: ",")
    }

    public static func parse(_ s: String?) -> StripLayout {
        guard let s, !s.isEmpty else { return StripLayout() }
        let halves = s.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        let rows = Int(halves[0]) ?? 1
        let items = halves.count > 1 ? halves[1].split(separator: ",").map(String.init).filter { !$0.isEmpty } : []
        return StripLayout(order: items.map { $0.hasPrefix("-") ? String($0.dropFirst()) : $0 },
                           hidden: Set(items.filter { $0.hasPrefix("-") }.map { String($0.dropFirst()) }), rows: rows)
    }

    /// Work's tiles: counts for pull requests, work items and builds.
    public static let workTiles = ["pullRequests", "myWork", "latestBuild", "backlog"]
}

/// Where the phone keeps its layouts (tabs, Home, strips): per mode and per paired Mac instance, falling back to
/// the mode's last saved one, then to the defaults.
public final class PhoneLayouts {
    public enum Kind: String, Sendable {
        case tabs, home, factoriesStrip, workStrip, tileOptions
    }

    private let store: PlainStore

    public init(store: PlainStore) { self.store = store }

    private func key(_ kind: Kind, _ mode: Mode, _ instance: String?) -> String {
        "layout.\(kind.rawValue).\(mode.rawValue)" + (instance.map { ".\($0)" } ?? "")
    }

    /// The saved value for this Mac instance, else for the mode; nil when neither was saved.
    public func load(_ kind: Kind, mode: Mode, instance: String?) -> String? {
        if let instance, let v = store.string(key(kind, mode, instance)) { return v }
        return store.string(key(kind, mode, nil))
    }

    /// Saves for this instance, and as the mode's fallback for instances without their own.
    public func save(_ kind: Kind, mode: Mode, instance: String?, _ value: String) {
        if let instance { store.set(key(kind, mode, instance), value) }
        store.set(key(kind, mode, nil), value)
    }

    public func tabs(_ mode: Mode, instance: String?) -> [String]? { TabLayout.parse(load(.tabs, mode: mode, instance: instance)) }

    public func home(_ mode: Mode, instance: String?) -> DashboardLayout {
        DashboardLayout.parse(load(.home, mode: mode, instance: instance), mode: mode) ?? .standard(mode)
    }

    public func options(_ mode: Mode, instance: String?) -> TileOptions { TileOptions.parse(load(.tileOptions, mode: mode, instance: instance)) }

    public func strip(_ kind: Kind, mode: Mode, instance: String?) -> StripLayout { StripLayout.parse(load(kind, mode: mode, instance: instance)) }

    static let migratedKey = "layout.migrated"

    /// Turns the old Home cards (`AppSettings.homeCards`) into each mode's Home, once. True when it did.
    @discardableResult
    public func migrate(oldHomeCards: String) -> Bool {
        guard store.string(PhoneLayouts.migratedKey) == nil else { return false }
        store.set(PhoneLayouts.migratedKey, "1")
        guard !oldHomeCards.isEmpty else { return false }
        let old = DashboardConfig.parse(oldHomeCards)
        var did = false
        for m in Mode.allCases where store.string(key(.home, m, nil)) == nil {
            if let layout = DashboardLayout.migrate(old, mode: m) {
                save(.home, mode: m, instance: nil, layout.serialized)
                did = true
            }
        }
        return did
    }
}
