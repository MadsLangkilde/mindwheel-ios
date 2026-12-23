import MindWheelCore
import SwiftUI

/// What Build's Work tab shows below its strip.
enum WorkSegment: String, CaseIterable {
    case myWork, pullRequests, backlog, testing

    var title: String {
        switch self {
        case .myWork: return "My work"
        case .pullRequests: return "Pull requests"
        case .backlog: return "Backlog"
        case .testing: return "Testing"
        }
    }
}

/// The Work tab's choice and its strip's counts, shared with the screen it shows.
@MainActor
@Observable
final class WorkTabState {
    var segment: WorkSegment = .myWork
    var reviews: Int?
    var myPRs: Int?
    var myItems: Int?
    var backlog: Int?
    var latest: Delivery?
    var buildsKnown = false

    func load(_ app: AppModel) async {
        let scope = app.currentScope
        async let r = try? app.scopedData("prs.reviews", key: "reviews", field: "project")
        async let p = try? app.scopedData("prs.list", key: "prs", field: "scope")
        async let m = try? app.call("tracker.items", jsonOf(("scope", scope), ("mine", true)))
        async let b = try? app.call("tracker.items", jsonOf(("scope", scope), ("mine", false)))
        async let t = try? TestBuilds.shared.status(app, scope: scope)
        let (rv, pr, mine, all, builds) = await (r, p, m, b, t)
        reviews = rv?.objects("reviews").count
        myPRs = pr?.objects("prs").count
        myItems = mine?.objects("items").count
        backlog = all?.objects("items").count
        buildsKnown = builds != nil
        latest = TestBuilds.shared.deliveries(visible: app.visibleScopes).first
    }

    var tiles: [StripTile] {
        func n(_ v: Int?) -> String { v.map(String.init) ?? "–" }
        let build = latest.map { BuildProgress.earlierStatus($0) }
        return [
            StripTile(id: "pullRequests", title: "Pull requests", value: n(reviews), detail: "reviews wait" + (myPRs.map { " · \($0) of yours" } ?? ""),
                      status: (reviews ?? 0) > 0 ? .needsYou : .idle, route: .pullRequests),
            StripTile(id: "myWork", title: "My work", value: n(myItems), detail: "items assigned to you", route: .myWork),
            StripTile(id: "latestBuild", title: "Latest build", value: build?.words ?? (buildsKnown ? "None yet" : "–"), detail: latest?.title,
                      status: build.map { $0.failed ? .needsYou : $0.running ? .running : $0.done ? .done : .idle } ?? .idle, route: .test),
            StripTile(id: "backlog", title: "Backlog", value: n(backlog), detail: "open work items", route: .backlog),
        ]
    }
}

/// Build's Work tab: a strip of counts, then My work, Pull requests, Backlog or Testing, picked at the top.
struct WorkView: View {
    @Environment(AppModel.self) private var app
    @State private var state = WorkTabState()
    @State private var tick = 0

    var body: some View {
        Group {
            switch state.segment {
            case .myWork: BuildHomeView()
            case .pullRequests: PullRequestsView()
            case .backlog: BacklogView()
            case .testing: TestView()
            }
        }
        .environment(\.workTab, state)
        .navigationTitle("Work")
        .task(id: "\(app.currentScope ?? "")#\(app.refresh)#\(tick)") { await state.load(app) }
        .reload(on: ["test.delivery", "session.changed"], tick: $tick, every: 5)
    }
}

/// The top of the screen the Work tab shows: its strip and the four choices. Nothing elsewhere.
struct WorkHeaderSections: View {
    @Environment(\.workTab) private var work

    var body: some View {
        if let work {
            TileStripSection(kind: .workStrip, title: "At a glance", tiles: work.tiles)
                .listSectionSpacing(.compact)
            Section {
                FlowLayout(spacing: 8) {
                    ForEach(WorkSegment.allCases, id: \.self) { s in
                        ChoicePill(s.title, selected: work.segment == s) { work.segment = s }
                    }
                }
            }
            .listRowBackground(Color.clear)
            .listSectionSpacing(.compact)
        }
    }
}

private struct WorkTabKey: EnvironmentKey {
    static let defaultValue: WorkTabState? = nil
}

extension EnvironmentValues {
    /// Set inside the Work tab: the screen it shows puts the Work strip and choices at its top.
    var workTab: WorkTabState? {
        get { self[WorkTabKey.self] }
        set { self[WorkTabKey.self] = newValue }
    }
}
