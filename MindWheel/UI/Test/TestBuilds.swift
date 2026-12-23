import MindWheelCore
import SwiftUI
import UIKit

/// The test builds this phone knows and asked for, while the app runs: the list kept in step with the Mac, the
/// builds asked for until the Mac answers, why asking failed, and Build from per project.
@MainActor
@Observable
final class TestBuilds {
    static let shared = TestBuilds()

    /// A build takes minutes, so its answer is awaited far longer than other requests.
    static let buildTimeout: TimeInterval = 30 * 60
    /// Fixing testing stops what hangs and looks at the Mac's tools again, which can take a while.
    static let repairTimeout: TimeInterval = 3 * 60

    private(set) var list = DeliveryList()
    /// Targets the phone asked the Mac to build, until the Mac answers.
    private(set) var starting: Set<String> = []
    /// Why asking the Mac for a build failed before it made one, per target, until the next ask.
    private(set) var problems: [String: BuildProblem] = [:]
    /// The Test screen's "Build from" per scope.
    var buildFrom = BuildFromPicks()
    /// The last `test.sources` answer per scope, shown at once (as being checked) the next time Test opens.
    private(set) var sourcesCache: [String: TestSources] = [:]
    /// Test is on screen: its cards show how builds go, so no notice repeats it.
    @ObservationIgnored var screenVisible = false
    @ObservationIgnored private var askedAt: [String: Date] = [:]
    @ObservationIgnored private var mac: String?

    /// Nothing of another Mac's builds may show for this one.
    private func follow(_ app: AppModel?) {
        guard let app else { return }
        let now = app.connection.active?.fingerprint
        guard now != mac else { return }
        mac = now
        list = DeliveryList()
        starting = []
        problems = [:]
        askedAt = [:]
        buildFrom.clear()
        sourcesCache = [:]
    }

    /// The builds of the scopes `visible` shows (`AppModel.visibleScopes`) that this phone can open.
    func deliveries(visible: Set<String>?) -> [Delivery] { list.of(visible: visible).filter(\.isForThisPhone) }

    /// `test.status` for `scope`: the Mac's list stands, and a build it doesn't list as building any more stops starting.
    func status(_ app: AppModel, scope: String?) async throws -> JSONObject {
        follow(app)
        let r = try await app.call("test.status", jsonOf(("scope", scope)))
        list.replaceShown(covers: TestTarget.covers(r, scope: scope), r.objects("deliveries").compactMap(Delivery.parse))
        let stale = BuildsStarting.stale(asked: askedAt, building: TestTarget.building(r), macSaysStates: TestTarget.saysStates(r))
        if !stale.isEmpty {
            stale.forEach { askedAt[$0] = nil }
            starting.subtract(stale)
        }
        return r
    }

    /// `test.sources`, or `.missing` from a Mac older than it; Build from forgets a session that is gone.
    func sources(_ app: AppModel, scope: String?) async throws -> TestSources {
        do {
            let s = TestSources.parse(try await app.call("test.sources", jsonOf(("scope", scope)), timeout: 60))
            buildFrom.reconcile(scope, s)
            sourcesCache[scope ?? ""] = s
            return s
        } catch let e as RemoteError where e.isMissingOnMac {
            buildFrom.reconcile(scope, .missing)
            sourcesCache[scope ?? ""] = .missing
            return .missing
        }
    }

    func cachedSources(scope: String?) -> TestSources? {
        follow(nil)
        return sourcesCache[scope ?? ""]
    }

    /// Removes builds the user asked to delete together, each as `remove` does.
    func remove(_ app: AppModel, all: [Delivery]) async {
        for d in all { await remove(app, d) }
    }

    /// A `test.delivery` event: true when a notice about it would repeat what Test shows or the phone asked for.
    func arrived(_ app: AppModel, _ d: Delivery) -> Bool {
        follow(app)
        list.arrived(d)
        return screenVisible || starting.contains(d.target)
    }

    func removed(_ id: String) { list.removed(id) }

    /// Removes `d` at once and asks the Mac to drop it (`test.remove`); it comes back when the Mac can't.
    func remove(_ app: AppModel, _ d: Delivery) async {
        let at = list.items.firstIndex { $0.id == d.id } ?? 0
        list.removed(d.id)
        do {
            _ = try await app.call("test.remove", jsonOf(("delivery", d.id)))
        } catch {
            list.insert(d, at: at)
            app.problem("Couldn't remove it. \(error.userMessage)")
        }
    }

    /// Asks the Mac to build `target` and deliver it (`test.deliver`); meanwhile Test lists it as building. An iPhone
    /// build's install link opens as soon as it comes, so iOS asks to install it.
    func request(_ app: AppModel, target: TestTarget, scope: String?, session: String?) {
        follow(app)
        let mac = app.connection.pairedMacName ?? "the Mac"
        if starting.contains(target.id) { return }
        let asked = Date()
        askedAt[target.id] = asked
        starting.insert(target.id)
        problems[target.id] = nil
        let latestThen = BuildProgress.latest(target.id, list.of(visible: app.visibleScopes))
        func noBuild(_ why: String) { problems[target.id] = BuildProblem.of(why, latest: latestThen) }
        Task {
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            app.bumpRefresh()
        }
        Task {
            let sent = Flag()
            let runner = ActionRunner(call: { m, p in
                if app.connection.rpc.isOpen { sent.on = true }
                return try await app.call(m, p, timeout: TestBuilds.buildTimeout)
            }, ask: { q in await app.confirmations.ask(q) })
            do {
                let o = try await runner.run("test.deliver", jsonOf(("target", target.id), ("scope", target.scope ?? scope), ("session", session)))
                let failed = o.data.string("state") == "failed"
                if o.status == .failed && o.data.text("id") == nil { noBuild(o.speech.isEmpty ? "Building \(target.title) didn't work." : o.speech) }
                if o.ok, !failed, let d = Delivery.parse(o.data), case .installLink(let u) = d.action, UIApplication.shared.applicationState == .active {
                    await UIApplication.shared.open(u)
                }
                if !screenVisible && (failed || o.status == .failed) {
                    app.problem(o.speech.isEmpty ? "Building \(target.title) didn't work." : o.speech, action: "Open Test", route: .test)
                }
            } catch {
                let offline = (error as? RemoteError)?.isOffline == true
                noBuild(sent.on && offline
                    ? "The connection to \(mac) closed before it answered. It may still be building: Test shows how it went once the phone is connected again."
                    : error.userMessage)
                if !screenVisible && !error.isCancellation { app.problem(error.userMessage, action: "Open Test", route: .test) }
            }
            if askedAt[target.id] == asked {
                askedAt[target.id] = nil
                starting.remove(target.id)
            }
            app.bumpRefresh()
        }
    }

    /// Asks the Mac to have a session fix `d` (`test.fix`), which then builds it again. Nil when asking failed,
    /// which `problem` already said.
    func fix(_ app: AppModel, _ d: Delivery, note: String, newSession: Bool) async -> FixAsked? {
        let text = note.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            let r = try await app.call("test.fix", jsonOf(("delivery", d.id), ("text", text.isEmpty ? nil : text), ("new", newSession ? true : nil)), timeout: 60)
            app.bumpRefresh()
            return FixAsked.parse(r)
        } catch let e as RemoteError where e.isMissingOnMac {
            app.problem(FixAsked.updateMac)
        } catch {
            app.problem(error)
        }
        return nil
    }
}

@MainActor
private final class Flag {
    var on = false
}
