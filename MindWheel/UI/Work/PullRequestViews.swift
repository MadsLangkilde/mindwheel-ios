import MindWheelCore
import SwiftUI

/// The user's open pull requests (`prs.list`) with what blocks completing them; each opens.
struct PullRequestsView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.navigate) private var navigate
    @State private var tick = 0

    var body: some View {
        Loading(key: app.currentScope ?? "", trigger: tick) {
            let d = try await app.scopedData("prs.list", key: "prs", field: "scope")
            return (open: d.objects("prs").map(PullRequest.parse), closed: d.objects("closed").map(PullRequest.parse))
        } content: { prs, _ in
            List {
                WorkHeaderSections()
                Section {
                    Text("Your pull requests in Azure DevOps, with what blocks completing them.").foregroundStyle(.secondary)
                    if prs.open.isEmpty { ListEmptyState(text: "You have no active pull requests.", systemImage: "arrow.triangle.pull") }
                }
                if !prs.open.isEmpty {
                    Section { ForEach(prs.open) { PullRequestRow(pr: $0) } }
                }
                if !prs.closed.isEmpty {
                    Section("Recently closed") {
                        ForEach(prs.closed) { pr in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(verbatim: "!\(pr.id) \(pr.title)").multilineTextAlignment(.leading)
                                Text([pr.repo, pr.status].filter { !$0.isEmpty }.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                Section {
                    Button { navigate(.allActions(area: "Pull Requests")) } label: { Label("Pull request actions", icon: "bolt") }
                }
            }
        }
        .navigationTitle("Pull requests")
    }
}

private struct PullRequestRow: View {
    @Environment(\.navigate) private var navigate
    let pr: PullRequest

    var body: some View {
        Button { navigate(.pullRequest(id: pr.id, title: pr.title)) } label: {
            VStack(alignment: .leading, spacing: 6) {
                Text(verbatim: "!\(pr.id) \(pr.title)").font(.body.weight(.medium)).foregroundStyle(.primary).multilineTextAlignment(.leading)
                FlowLayout {
                    if !pr.repo.isEmpty { Chip(text: pr.repo) }
                    if pr.draft { Chip(text: "Draft") }
                    if pr.openThreads > 0 { StatusChip(text: pr.openThreads == 1 ? "1 open comment" : "\(pr.openThreads) open comments", status: .needsYou) }
                    if pr.autoComplete { Chip(text: "Auto-complete on", color: Brand.running) }
                    if pr.canComplete { StatusChip(text: "Ready to complete", status: .done) }
                }
                if !pr.canComplete {
                    Text(pr.blockers.joined(separator: "; ")).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.leading)
                }
            }
        }
    }
}

/// One pull request (`pr.get`): status, reviewers, work items, comment threads; comment, reply, vote and complete.
struct PullRequestView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.navigate) private var navigate
    @Environment(\.openURL) private var openURL
    let id: Int
    let title: String
    @State private var tick = 0
    @State private var comment = ""
    @State private var replies: [Int: String] = [:]
    @State private var completing: Bool?
    @State private var busy = false

    var body: some View {
        Loading(key: "\(id)", trigger: tick) {
            PullRequest.parse(try await app.workData("pr.get", jsonOf(("id", id))))
        } content: { pr, _ in
            List {
                header(pr)
                if !pr.blockers.isEmpty {
                    Section("Not ready to complete") {
                        ForEach(pr.blockers, id: \.self) { b in
                            Label(b, icon: "hourglass").foregroundStyle(Brand.error)
                        }
                    }
                }
                actions(pr)
                if !pr.reviewers.isEmpty {
                    Section("Reviewers") {
                        ForEach(pr.reviewers, id: \.name) { r in
                            HStack(alignment: .firstTextBaseline) {
                                Text(r.name)
                                if r.required { Text("required").font(.caption).foregroundStyle(.secondary) }
                                Spacer(minLength: 8)
                                Text(r.voteName).font(.subheadline).foregroundStyle(r.vote > 0 ? Brand.done : r.vote < 0 ? Brand.error : .secondary)
                            }
                        }
                    }
                }
                if !pr.workItems.isEmpty {
                    Section("Work items") {
                        FlowLayout {
                            ForEach(pr.workItems, id: \.self) { w in
                                Button { navigate(.workItem(id: w)) } label: { Text(verbatim: "#\(w)") }.buttonStyle(.bordered)
                            }
                        }
                    }
                }
                if let d = pr.description, !d.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Section("Description") { Text(markdown(d)).textSelection(.enabled) }
                }
                Section("New comment") {
                    TextField("A comment on the pull request", text: $comment, axis: .vertical).lineLimit(2...6)
                    Button("Post comment") {
                        let text = comment.trimmingCharacters(in: .whitespacesAndNewlines)
                        run("pr.comment", jsonOf(("id", id), ("text", text))) { comment = "" }
                    }
                    .disabled(busy || comment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                let open = pr.threads.filter(\.isOpen)
                let resolved = pr.threads.filter { !$0.isOpen }
                if pr.threads.isEmpty {
                    Section("Comments") { ListEmptyState(text: "No comments yet.", systemImage: "text.bubble") }
                }
                ForEach(open) { thread($0) }
                if !resolved.isEmpty {
                    Section {
                        DisclosureGroup("Resolved · \(resolved.count)") {
                            ForEach(resolved) { t in threadBody(t) }
                        }
                    }
                }
            }
            .sheet(isPresented: Binding(get: { completing != nil }, set: { if !$0 { completing = nil } })) {
                CompletePullRequestSheet(pr: pr, auto: completing ?? false) { tick += 1 }
            }
        }
        .navigationTitle(Text(verbatim: "!\(id)"))
        .navigationBarTitleDisplayMode(.inline)
    }

    private func header(_ pr: PullRequest) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                Text(pr.title.isEmpty ? title : pr.title).font(.title3.bold()).fixedSize(horizontal: false, vertical: true)
                if !pr.source.isEmpty {
                    Text(verbatim: "\(pr.source) → \(pr.target)").font(.callout.monospaced()).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                FlowLayout {
                    if !pr.repo.isEmpty { Chip(text: pr.repo) }
                    if !pr.author.isEmpty { Chip(text: pr.author, systemImage: "person") }
                    if pr.draft { Chip(text: "Draft") }
                    if pr.autoComplete { Chip(text: "Auto-complete on", color: Brand.running) }
                    if pr.canComplete { StatusChip(text: "Ready to complete", status: .done) }
                    if pr.openThreads > 0 { StatusChip(text: pr.openThreads == 1 ? "1 open comment" : "\(pr.openThreads) open comments", status: .needsYou) }
                }
            }
            .padding(.vertical, 4)
        }
    }

    private func actions(_ pr: PullRequest) -> some View {
        Section {
            ButtonRow {
                if pr.canComplete {
                    Button { completing = false } label: { Label("Complete…", icon: "checkmark.circle") }.buttonStyle(.borderedProminent)
                } else if !pr.autoComplete {
                    Button { completing = true } label: { Label("Complete when ready…", icon: "clock") }
                }
                if pr.autoComplete {
                    Button { run("pr.autocomplete.cancel", jsonOf(("id", id))) } label: { Label("Cancel auto-complete", icon: "xmark.circle") }
                }
                Menu {
                    ForEach(PullRequest.votes, id: \.0) { v in
                        Button(v.1) { run("pr.vote", jsonOf(("id", id), ("vote", v.0))) }
                    }
                } label: {
                    Label("Vote", icon: "hand.thumbsup")
                }
                if pr.openThreads > 0 {
                    Menu {
                        ForEach(PullRequest.commentModes, id: \.0) { m in
                            Button(m.1) { run("pr.comments.handle", jsonOf(("id", id), ("mode", m.0))) }
                        }
                    } label: {
                        Label("Handle the comments", icon: "sparkles")
                    }
                }
                if pr.hasConflicts {
                    Button { run("pr.conflicts", jsonOf(("id", id))) } label: { Label("Resolve conflicts", icon: "arrow.triangle.merge") }
                }
                if pr.buildFailed {
                    Button { run("pr.build.fix", jsonOf(("id", id))) } label: { Label("Fix the build", icon: "wrench.and.screwdriver") }
                }
                if pr.hasBuild {
                    Button { run("pr.build.rerun", jsonOf(("id", id))) } label: { Label("Run the build again", icon: "arrow.clockwise") }
                }
                if let url = URL(string: pr.url), !pr.url.isEmpty {
                    Button { openURL(url) } label: { Label("Open in browser", icon: "arrow.up.right.square") }
                }
            }
            .disabled(busy)
        }
    }

    private func thread(_ t: PullRequest.Thread) -> some View {
        Section {
            threadBody(t)
        } header: {
            Text([t.place ?? "General comment", PullRequest.threadStatusTitle(t.status)].joined(separator: " · "))
        }
    }

    @ViewBuilder private func threadBody(_ t: PullRequest.Thread) -> some View {
        if !t.isOpen, let place = t.place {
            Text([place, PullRequest.threadStatusTitle(t.status)].joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
        }
        ForEach(t.comments) { c in
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline) {
                    Text(c.author).font(.subheadline.weight(.semibold)).foregroundStyle(Brand.accent)
                    Spacer(minLength: 8)
                    if !c.date.isEmpty { Text(String(c.date.prefix(10))).font(.caption).foregroundStyle(.secondary) }
                }
                Text(markdown(c.content)).textSelection(.enabled)
            }
        }
        let reply = Binding(get: { replies[t.id] ?? "" }, set: { replies[t.id] = $0 })
        let text = reply.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines)
        TextField("Reply", text: reply, axis: .vertical).lineLimit(1...6)
        ButtonRow {
            Button("Reply") { run("pr.reply", jsonOf(("id", id), ("thread", t.id), ("text", text))) { replies[t.id] = nil } }
                .disabled(busy || text.isEmpty)
            if t.isOpen {
                Button("Reply & resolve") { run("pr.reply", jsonOf(("id", id), ("thread", t.id), ("text", text), ("resolve", true))) { replies[t.id] = nil } }
                    .disabled(busy || text.isEmpty)
            }
            Menu {
                ForEach(PullRequest.threadStatuses.filter { $0.0 != t.status }, id: \.0) { s in
                    Button(s.0 == "active" ? "Reopen" : s.1) { run("pr.thread", jsonOf(("id", id), ("thread", t.id), ("status", s.0))) }
                }
            } label: {
                Text("Status")
            }
        }
        .disabled(busy)
    }

    private func markdown(_ s: String) -> AttributedString {
        (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(s)
    }

    private func run(_ action: String, _ params: JSONObject, then: @escaping () -> Void = {}) {
        busy = true
        Task {
            let o = await app.runAndReport(action, params)
            busy = false
            if o?.ok == true { then(); tick += 1 }
        }
    }
}

/// Complete a pull request now, or set it to complete by itself when what blocks it passes.
private struct CompletePullRequestSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let pr: PullRequest
    let auto: Bool
    var done: () -> Void
    @State private var strategy: String
    @State private var deleteBranch: Bool
    @State private var completeWorkItems = false
    @State private var message: String
    @State private var busy = false

    init(pr: PullRequest, auto: Bool, done: @escaping () -> Void) {
        self.pr = pr
        self.auto = auto
        self.done = done
        _strategy = State(initialValue: pr.strategies.first ?? "squash")
        _deleteBranch = State(initialValue: !pr.keepBranch)
        _message = State(initialValue: "Merged PR \(pr.id): \(pr.title)")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(pr.title).font(.headline)
                    if !pr.source.isEmpty { Text(verbatim: "\(pr.source) → \(pr.target)").font(.callout.monospaced()).foregroundStyle(.secondary) }
                }
                if !pr.canComplete {
                    Section {
                        ForEach(pr.blockers, id: \.self) { Label($0, icon: "hourglass").foregroundStyle(Brand.error) }
                    } header: {
                        Text("Not ready to complete now")
                    } footer: {
                        Text("Set auto-complete and it merges by itself when these pass.")
                    }
                }
                Section {
                    let strategies = pr.strategies.isEmpty ? ["squash"] : pr.strategies
                    WorkChoice(label: "Merge type", selection: strategy, choices: strategies.map { ($0, PullRequest.strategyTitle($0)) },
                               enabled: strategies.count > 1) { strategy = $0 }
                    WorkToggle(title: "Delete \(pr.source.isEmpty ? "the branch" : pr.source) after merging",
                               detail: pr.keepBranch ? "This looks like a release or test branch, so it is kept by default." : nil, isOn: $deleteBranch)
                    WorkToggle(title: "Complete linked work items",
                               detail: "Moves the linked PBIs and bugs on in Azure DevOps. Off by default, so they stay where the team puts them.",
                               isOn: $completeWorkItems)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Merge commit message").font(.subheadline).foregroundStyle(.secondary)
                        TextField("Merge commit message", text: $message, axis: .vertical).lineLimit(2...6)
                    }
                }
            }
            .navigationTitle(Text(verbatim: "Complete !\(pr.id)"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(auto ? "Set auto-complete" : "Complete now") { Task { await complete() } }.disabled(busy)
                }
            }
        }
        .workSheetChrome()
    }

    private func complete() async {
        busy = true
        defer { busy = false }
        let o = await app.runAndReport("pr.complete", jsonOf(("id", pr.id), ("auto", auto), ("strategy", strategy), ("delete_branch", deleteBranch),
                                                              ("complete_work_items", completeWorkItems),
                                                              ("message", message.trimmingCharacters(in: .whitespacesAndNewlines))))
        if o?.ok == true {
            done()
            dismiss()
        }
    }
}
