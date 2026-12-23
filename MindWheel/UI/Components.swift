import MindWheelCore
import SwiftUI

/// Lays children out in rows, wrapping whole children to the next row: chips and pills never scroll sideways and are
/// never cut off.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6
    var lineSpacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0, widest: CGFloat = 0
        for s in subviews {
            let size = fitted(s, width)
            if x > 0, x + size.width > width {
                y += line + lineSpacing
                x = 0
                line = 0
            }
            x += size.width + spacing
            widest = max(widest, x - spacing)
            line = max(line, size.height)
        }
        return CGSize(width: proposal.width ?? widest, height: y + line)
    }

    /// A child at its ideal size, or wrapped to the row's width when wider; never stretched taller.
    private func fitted(_ s: LayoutSubview, _ width: CGFloat) -> CGSize {
        let ideal = s.sizeThatFits(.unspecified)
        if ideal.width <= width { return ideal }
        return s.sizeThatFits(ProposedViewSize(width: width, height: nil))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, line: CGFloat = 0
        for s in subviews {
            let size = fitted(s, bounds.width)
            if x > bounds.minX, x + size.width > bounds.maxX {
                y += line + lineSpacing
                x = bounds.minX
                line = 0
            }
            s.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(width: size.width, height: size.height))
            x += size.width + spacing
            line = max(line, size.height)
        }
    }
}

/// Buttons that wrap as whole pills, each showing its title.
struct ButtonRow<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        FlowLayout { content }
            .labelStyle(.titleAndIcon)
            .buttonStyle(.bordered)
    }
}

/// A row of chips that wraps.
struct ChipRow: View {
    let items: [String]
    var color: Color = .secondary
    var onTap: ((String) -> Void)?

    var body: some View {
        FlowLayout {
            ForEach(items, id: \.self) { t in
                Chip(text: t, color: color)
                    .onTapGesture { onTap?(t) }
            }
        }
    }
}

struct Chip: View {
    let text: String
    var color: Color = .secondary
    var systemImage: String?

    var body: some View {
        HStack(spacing: 4) {
            if let systemImage { Image(icon: systemImage).imageScale(.small) }
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
        .font(.caption.weight(.medium))
        .foregroundStyle(color)
        .padding(.horizontal, 9)
        .padding(.vertical, 3)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay { Capsule().strokeBorder(color.opacity(0.45), lineWidth: 1) }
    }
}

struct StatusChip: View {
    let text: String
    let status: ItemStatus

    var body: some View { Chip(text: text, color: status.color) }
}

/// A list's empty state: at the top, never centred.
struct ListEmptyState: View {
    let text: String
    var systemImage: String = "tray"
    var detail: String?

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(icon: systemImage).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 4) {
                Text(text)
                if let detail { Text(detail).font(.footnote).foregroundStyle(.secondary) }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 8)
    }
}

/// A request that failed: the sentence and Retry.
struct ErrorRetry: View {
    let message: String
    let retry: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(message, icon: "exclamationmark.triangle").foregroundStyle(Brand.error)
            Button("Retry", action: retry).buttonStyle(.bordered)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 8)
    }
}

enum Load<T> {
    case loading
    case loaded(T)
    case failed(String)

    var value: T? { if case .loaded(let v) = self { return v }; return nil }
}

/// Loads something from the Mac, again on `index.changed`, when `trigger` changes and on pull to refresh. It shows
/// what it had at once: what this place on screen showed last, else what the response cache has (also after a cold
/// start), and refreshes quietly behind it with a thin hairline under the top bar; the new answer replaces it in
/// place. Only with nothing at all does it show a placeholder. Everything is top-aligned. While the Mac can't be
/// reached the overlay says so: nothing here changes for it. Reloads asked for while one runs wait for it and then
/// run once, so a stream of changes (a session talking live) never keeps it from loading.
struct Loading<T, Content: View>: View {
    @Environment(AppModel.self) private var app
    let key: String
    let trigger: AnyHashable
    let site: String
    let load: @MainActor () async throws -> T
    @ViewBuilder let content: (T, @escaping () async -> Void) -> Content
    @State private var value: T?
    @State private var valueKey: String?
    @State private var failure: String?
    @State private var reloads = Reloads()
    @State private var from = "memory"
    @State private var refreshing = false
    var perf: String?

    init(key: String = "", trigger: AnyHashable = 0, perf: String? = nil, fileID: String = #fileID, line: Int = #line,
         load: @escaping @MainActor () async throws -> T,
         @ViewBuilder content: @escaping (T, @escaping () async -> Void) -> Content) {
        self.key = key
        self.trigger = trigger
        self.perf = perf
        site = "\(fileID):\(line)"
        self.load = load
        self.content = content
    }

    private var cacheKey: String { "\(site)|\(key)" }

    var body: some View {
        let shown: T? = valueKey == key ? value : (app.lastLoaded[cacheKey] as? T) ?? (valueKey == nil ? value : nil)
        Group {
            if let shown {
                content(shown, reload)
                    .onAppear { if let perf { PerfLog.content(perf, from: from) } }
                    .safeAreaInset(edge: .top, spacing: 0) {
                        if let failure {
                            ErrorRetry(message: failure) { Task { await reload() } }
                                .padding(.horizontal, 16)
                                .background(.bar)
                        }
                    }
                    .overlay(alignment: .top) { if refreshing { Hairline() } }
                    .fadingEdges()
            } else if let failure {
                List {
                    ListHeaderSection()
                    ErrorRetry(message: failure) { Task { await reload() } }
                }
            } else {
                List {
                    ListHeaderSection()
                    ForEach(0..<4, id: \.self) { _ in
                        VStack(alignment: .leading, spacing: 8) {
                            SkeletonBar(width: 200, height: 12)
                            SkeletonBar(width: 140, height: 9)
                        }
                        .padding(.vertical, 6)
                        .modifier(Shimmer())
                    }
                }
            }
        }
        .refreshable { await reloads.ask { await fetch(force: true) }.value }
        .task(id: "\(key)#\(trigger)#\(app.refresh)") {
            if valueKey != key && app.lastLoaded[cacheKey] == nil { await fromCache() }
            reloads.ask { await fetch(force: false) }
        }
    }

    func reload() async { await reloads.ask { await fetch(force: false) }.value }

    /// What the response cache can answer without asking the Mac.
    private func fromCache() async {
        let k = key
        guard let v = try? await CacheUse.$current.withValue(.cacheOnly, operation: { try await load() }) else { return }
        guard valueKey != k || value == nil else { return }
        value = v
        valueKey = k
        from = "cache"
    }

    private func fetch(force: Bool) async {
        let k = key
        let place = cacheKey
        refreshing = value != nil || app.lastLoaded[place] != nil
        defer { refreshing = false }
        do {
            let v = try await CacheUse.$current.withValue(force ? .force : .normal, operation: { try await load() })
            app.lastLoaded[place] = v
            if value == nil || valueKey != k { from = "network" }
            value = v
            valueKey = k
            failure = nil
        } catch {
            if error.isCancellation { return }
            let offline = (error as? RemoteError)?.isOffline ?? false
            failure = offline && !app.connection.state.isConnected ? nil : error.userMessage
        }
    }
}

/// A thin line under the top bar while a screen refreshes what it shows.
struct Hairline: View {
    @State private var on = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { g in
            Capsule()
                .fill(LinearGradient(colors: [.clear, Brand.accent.opacity(0.8), .clear], startPoint: .leading, endPoint: .trailing))
                .frame(width: g.size.width * 0.4, height: 2)
                .offset(x: on ? g.size.width * 0.8 : -g.size.width * 0.2)
        }
        .frame(height: 2)
        .allowsHitTesting(false)
        .onAppear {
            if reduceMotion { on = true } else { withAnimation(.easeInOut(duration: 1).repeatForever(autoreverses: true)) { on = true } }
        }
        .accessibilityHidden(true)
    }
}

extension View {
    /// Counts up `tick` when one of the Mac's events `names` comes: a burst of them (a session talking) is one count,
    /// at most every `every` seconds, so the screen loads again once instead of over and over.
    func reload(on names: Set<String>, tick: Binding<Int>, every: TimeInterval = 2) -> some View {
        modifier(ReloadOnEvents(names: names, tick: tick, every: every))
    }
}

private struct ReloadOnEvents: ViewModifier {
    @Environment(AppModel.self) private var app
    @Environment(\.treeShown) private var shown
    let names: Set<String>
    @Binding var tick: Int
    let every: TimeInterval
    @State private var batch: Coalesce?
    @State private var missed = false
    @State private var visible = true

    func body(content: Content) -> some View {
        content
            .onAppear { visible = shown }
            .task {
                let b = batch ?? Coalesce(every: every, settle: Coalesce.burst)
                batch = b
                defer { b.cancel() }
                for await (name, _) in app.events.stream() where names.contains(name) {
                    if visible { b.ask { tick += 1 } } else { missed = true }
                }
            }
            .onChange(of: shown) { _, now in
                visible = now
                guard now, missed else { return }
                missed = false
                tick += 1
            }
    }
}

private struct ListHeaderKey: EnvironmentKey {
    static let defaultValue: AnyView? = nil
}

extension EnvironmentValues {
    /// What a screen puts at the top of the list of the part it holds (Skills, Plugins and Tools' choice): the list
    /// shows it as its first row, so it scrolls away with the rest instead of taking room for good.
    var listHeader: AnyView? {
        get { self[ListHeaderKey.self] }
        set { self[ListHeaderKey.self] = newValue }
    }
}

/// A list's first row: the `listHeader` of the screen around it, if it gives one.
struct ListHeaderSection: View {
    @Environment(\.listHeader) private var header

    var body: some View {
        if let header {
            Section { header }
        }
    }
}

/// A header over a group of rows, with an optional count.
struct SectionTitle: View {
    let text: String
    var count: Int?

    var body: some View {
        HStack {
            Text(text)
            if let count { Text("\(count)").foregroundStyle(.secondary) }
        }
    }
}

/// A count badge for what needs the user.
struct NeedsYouBadge: View {
    let count: Int

    var body: some View {
        if count > 0 {
            Text("\(count)")
                .font(.caption2.bold().monospacedDigit())
                .foregroundStyle(.white)
                .padding(.horizontal, 5)
                .frame(minWidth: 16, minHeight: 16)
                .background(Brand.urgent, in: Capsule())
                .shadow(color: Brand.urgent.opacity(0.5), radius: 4)
                .accessibilityLabel("\(count) need you")
        }
    }
}

extension Date {
    var shortText: String { formatted(date: .abbreviated, time: .shortened) }
}
