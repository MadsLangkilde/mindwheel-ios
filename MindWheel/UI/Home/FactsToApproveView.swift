import MindWheelCore
import SwiftUI

/// Every fact waiting for the user's yes or no, in every scope, grouped by scope. A decided card goes at once; the
/// Mac's words say what became of it. A Mac without `facts.pending` gets the proposed facts of the current scope.
struct FactsToApproveView: View {
    @Environment(AppModel.self) private var app
    @State private var decided: Set<String> = []

    var body: some View {
        Loading(key: app.currentScope ?? "") {
            try await app.pendingFacts()
        } content: { pending, _ in
            if !pending.supported {
                EntriesView(section: "facts", proposed: true)
            } else {
                list(PendingFacts(supported: true, entries: pending.entries.filter { !decided.contains($0.id) }))
            }
        }
        .navigationTitle("Facts to approve")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func list(_ pending: PendingFacts) -> some View {
        let titles = Dictionary(app.scopes.map { ($0.id, $0.title) }, uniquingKeysWith: { a, _ in a })
        return List {
            Section {
                Text("Sessions and meetings propose new facts and changes to facts. Nothing goes into the knowledge base until you approve it.")
                    .font(.subheadline).foregroundStyle(.secondary)
                if pending.entries.isEmpty { ListEmptyState(text: "No facts wait for your approval.", systemImage: "checkmark.seal") }
            }
            .listRowBackground(Color.clear)
            ForEach(pending.byScope(app.scopes.map(\.id)), id: \.scope) { g in
                Section {
                    ForEach(g.facts) { f in PendingFactCard(fact: f) { decide(f, $0) } }
                } header: {
                    Text("\(titles[g.scope] ?? (g.scope.isEmpty ? "No project" : g.scope)) · \(g.facts.count)")
                }
            }
        }
        .animation(.default, value: decided)
    }

    private func decide(_ f: PendingFact, _ approve: Bool) {
        decided.insert(f.id)
        Task {
            do {
                _ = try await PendingFacts.decide(f, approve: approve) { m, p in try await app.call(m, p) }
            } catch {
                decided.remove(f.id)
                app.problem(error)
            }
            app.bumpRefresh()
        }
    }
}

private struct PendingFactCard: View {
    @Environment(\.navigate) private var navigate
    let fact: PendingFact
    let decide: (Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            FlowLayout {
                StatusChip(text: fact.isChange ? "Change to a fact" : "New fact", status: .needsYou)
                if let by = fact.proposedBy { Chip(text: "From \(by)") }
            }
            Text(fact.title).font(.headline).fixedSize(horizontal: false, vertical: true)
            if fact.isChange {
                Text("Changes “\(fact.updatesTitle ?? "a fact")”. Approve updates it as proposed; Decline keeps it as it is.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if let t = fact.text {
                Text((try? AttributedString(markdown: t, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(t))
                    .textSelection(.enabled)
            }
            if let r = fact.reason { Text("Why: \(r)").font(.footnote).foregroundStyle(.secondary) }
            if let q = fact.question { Text(q).font(.body.weight(.medium)) }
            ButtonRow {
                Button("Approve") { decide(true) }.buttonStyle(.borderedProminent)
                Button("Decline") { decide(false) }
                if fact.isChange, let u = fact.updates {
                    Button("See the fact now") { navigate(.entry(id: u)) }.buttonStyle(.borderless)
                }
            }
            .padding(.top, 4)
        }
        .padding(.vertical, 6)
    }
}
