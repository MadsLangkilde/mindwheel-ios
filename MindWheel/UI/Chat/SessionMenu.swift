import MindWheelCore
import SwiftUI

/// A session's ⋮ menu. A Build session's starts with Test: one "Deliver …" per target of the session's project (or
/// why it can't), building this session's version (`test.status` for its scope, then `test.deliver` with `session`).
/// Then archive (delete for an incognito session), Stop while it works, and Show on the Mac.
struct SessionMenu: View {
    @Environment(AppModel.self) private var app
    @Environment(\.navigate) private var navigate
    let id: String
    let title: String
    let session: SessionInfo?
    @State private var targets: [TestTarget]?
    @State private var testProblem: String?
    @State private var tick = 0
    /// The scope the targets came from: the session's, or the Test screen's when the session's has nothing to test.
    @State private var testScope: String?
    @State private var checking = false

    var body: some View {
        let archived = SessionArchive.shared.overrides[id] ?? session?.archived ?? false
        let incognito = session?.incognito ?? false
        let build = session?.space == "build"
        Menu {
            if build {
                Section("Test") { testItems }
            }
            Button(role: incognito && !archived ? .destructive : nil) {
                SessionArchive.shared.toggle(app, id: id, archive: !archived, incognito: incognito)
            } label: {
                Label(archived ? "Unarchive" : incognito ? "Delete" : "Archive", icon: archived ? "tray.and.arrow.up" : incognito ? "trash" : "archivebox")
            }
            if session?.working == true {
                Button { stop() } label: { Label("Stop", icon: "stop.circle") }
            }
            Button {
                Task { await app.runAndReport("app.show", jsonOf(("screen", "session"), ("id", id))) }
            } label: { Label("Show on the Mac", icon: "desktopcomputer") }
        } label: {
            Image(icon: "ellipsis.circle")
        }
        .accessibilityLabel("Session options")
        .task(id: "\(build)#\(session?.scope ?? "")#\(tick)") { if build { await loadTargets() } }
    }

    @ViewBuilder
    private var testItems: some View {
        if let targets, !(checking && !targets.contains { $0.whyNot == nil }) {
            if targets.isEmpty {
                Button { navigate(.test) } label: {
                    Label { Text("Nothing to test here yet"); Text("This project has no test targets. Set one up on the Test screen.") } icon: { Image(icon: "testtube.2") }
                }
            } else {
                ForEach(targets) { t in
                    Button { deliver(t) } label: {
                        Label {
                            Text("Deliver \(t.title)")
                            if let why = t.whyNot { Text("\(why). Open Test to set it up.") }
                        } icon: { Image(icon: "testtube.2") }
                    }
                }
                Button("Open Test") { navigate(.test) }
            }
        } else if let testProblem, targets == nil {
            Button { tick += 1 } label: {
                Label { Text("Couldn't check testing"); Text(testProblem) } icon: { Image(icon: "arrow.clockwise") }
            }
        } else {
            Button {} label: { Text("Checking what can be tested…") }.disabled(true)
        }
    }

    /// The session's scope first; when that has nothing this phone can test (a scope with no repository of its own),
    /// the scope the Test screen shows, as building a session's version from there works the same. Right after the
    /// Mac starts it is still looking at its tools and nothing is ready yet: it asks again, as Test does.
    private func loadTargets() async {
        do {
            var scope = session?.scope
            var status = try await app.call("test.status", jsonOf(("scope", scope)))
            let own = TestTarget.list(status).filter { TestTarget.forIPhone($0.type) }
            if own.isEmpty, status.bool("checking") != true, let current = app.currentScope, current != scope {
                scope = current
                status = try await app.call("test.status", jsonOf(("scope", current)))
            }
            testScope = scope
            targets = TestTarget.list(status).filter { TestTarget.forIPhone($0.type) }
            checking = status.bool("checking") == true
            testProblem = nil
            if checking {
                try? await Task.sleep(for: .seconds(3))
                if !Task.isCancelled { tick += 1 }
            }
        } catch {
            testProblem = error.userMessage
        }
    }

    private func deliver(_ t: TestTarget) {
        if t.whyNot != nil { navigate(.test); return }
        Task {
            do {
                let o = try await app.runAction("test.deliver", jsonOf(("target", t.id), ("scope", t.scope ?? testScope ?? session?.scope), ("session", id)))
                if o.status == .failed { app.problem(o.speech.isEmpty ? "The build didn't start." : o.speech) }
                app.bumpRefresh()
            } catch {
                app.problem(error)
            }
        }
    }

    private func stop() {
        Task {
            do {
                _ = try await app.call("session.stop", jsonOf(("id", id)))
            } catch {
                if !SessionArchive.shared.goneIf(id, error) { app.problem(error) }
            }
        }
    }
}
