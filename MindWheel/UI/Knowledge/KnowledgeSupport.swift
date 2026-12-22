import MindWheelCore
import SwiftUI

/// Calls the knowledge screens share: the `kb` command on the Mac, and read actions with a fallback for an older Mac.
@MainActor
enum KnowledgeCalls {
    static func kb(_ app: AppModel, _ args: [String]) async throws -> String {
        try await app.call("kb.run", jsonOf(("args", args)), timeout: 90).string("output") ?? ""
    }

    /// `kb … --json`, parsed.
    static func kbJSON(_ app: AppModel, _ args: [String]) async throws -> JSON {
        let out = try await kb(app, args)
        guard let v = JSON.parse(out) else {
            let first = out.split(separator: "\n").first { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            throw RemoteError(ErrorCode.failed, first.map(String.init) ?? "The Mac sent no data.")
        }
        return v
    }

    static func hasAction(_ app: AppModel, _ name: String) async -> Bool {
        (try? await app.actionCatalog().actions.contains { $0.name == name }) ?? false
    }

    /// The `data` of a read action, or `fallback`'s when the Mac doesn't offer the action. A failed action throws its
    /// sentence.
    static func read(_ app: AppModel, _ name: String, _ params: JSONObject = JSONObject(),
                     fallback: (() async throws -> JSON?)? = nil) async throws -> JSON? {
        if let fallback, !(await hasAction(app, name)) { return try await fallback() }
        let o = try await app.runAction(name, params)
        if o.status == .failed { throw RemoteError(ErrorCode.failed, o.speech.isEmpty ? "That didn't work." : o.speech) }
        return o.dataValue ?? .object(JSONObject())
    }

    /// Facts one at a time would be slow; their links come in a few at once.
    static func links(_ app: AppModel, of ids: [String]) async -> [String: EntryDoc] {
        var out: [String: EntryDoc] = [:]
        var queue = ids[...]
        await withTaskGroup(of: (String, EntryDoc?).self) { group in
            func add() {
                guard let id = queue.popFirst() else { return }
                group.addTask { @MainActor in
                    (id, (try? await app.call("entry.get", jsonOf(("id", id)))).map { EntryDoc.parse($0, id: id) })
                }
            }
            for _ in 0..<8 { add() }
            for await (id, doc) in group {
                if let doc { out[id] = doc }
                add()
            }
        }
        return out
    }
}

/// A filter choice that looks picked or not, and wraps whole in a `FlowLayout`.
struct ChoicePill: View {
    let title: String
    let selected: Bool
    let action: () -> Void

    init(_ title: String, selected: Bool, action: @escaping () -> Void) {
        self.title = title
        self.selected = selected
        self.action = action
    }

    @Environment(\.modeFill) private var fill

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline.weight(selected ? .semibold : .regular))
                .fixedSize(horizontal: false, vertical: true)
                .multilineTextAlignment(.leading)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .foregroundStyle(selected ? Color.white : Color.primary)
                .background(selected ? AnyShapeStyle(fill) : AnyShapeStyle(Color.secondary.opacity(0.14)), in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// An entry in a list: its title, what it says, its tags; tapping opens it.
struct EntrySummaryRow: View {
    @Environment(\.navigate) private var navigate
    let entry: EntrySummary
    var showSection = false
    /// A note's Open or Filed, first in the line under the title.
    var status: String?

    var body: some View {
        Button { navigate(.entry(id: entry.id)) } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text(entry.title).foregroundStyle(.primary).multilineTextAlignment(.leading)
                let sub = [status ?? "", showSection ? sectionTitle(entry.section) : "", entry.summary, entry.date].filter { !$0.isEmpty }.joined(separator: " · ")
                if !sub.isEmpty { Text(sub).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.leading) }
                if !entry.tags.isEmpty {
                    FlowLayout { ForEach(entry.tags, id: \.self) { Chip(text: "#\($0)", color: Brand.accent) } }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// Tags to pick from, the most used first; long lists fold after a dozen.
struct TagFilterRow: View {
    let counts: [(tag: String, count: Int)]
    @Binding var picked: Set<String>
    @State private var expanded = false

    var body: some View {
        let all = counts.map(\.tag)
        let n = Dictionary(counts.map { ($0.tag, $0.count) }, uniquingKeysWith: { a, _ in a })
        let shown = Tags.visible(all, picked: picked, expanded: expanded)
        FlowLayout {
            ForEach(shown, id: \.self) { t in
                ChoicePill("#\(t) \(n[t] ?? 0)", selected: picked.contains(t)) {
                    if picked.contains(t) { picked.remove(t) } else { picked.insert(t) }
                }
            }
            if shown.count < all.count || expanded && all.count > 12 {
                Button(expanded ? "Fewer" : "\(all.count - shown.count) more") { expanded.toggle() }
                    .buttonStyle(.borderless)
                    .font(.subheadline)
                    .padding(.vertical, 6)
            }
            if !picked.isEmpty {
                Button("Clear") { picked = [] }.buttonStyle(.borderless).font(.subheadline).padding(.vertical, 6)
            }
        }
    }
}

/// Tags as chips you can remove, and a field to add more (commas add several).
struct TagEditor: View {
    @Binding var tags: [String]
    @State private var draft = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !tags.isEmpty {
                FlowLayout {
                    ForEach(tags, id: \.self) { t in
                        Button { tags.removeAll { $0 == t } } label: {
                            HStack(spacing: 4) {
                                Text("#\(t)").fixedSize(horizontal: false, vertical: true)
                                Image(icon: "xmark").imageScale(.small)
                            }
                            .font(.caption.weight(.medium))
                            .foregroundStyle(Brand.accent)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Brand.accent.opacity(0.12), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Remove tag \(t)")
                    }
                }
            }
            HStack {
                TextField("Add a tag", text: $draft)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .onSubmit(add)
                    .submitLabel(.done)
                if !draft.trimmingCharacters(in: .whitespaces).isEmpty {
                    Button("Add", action: add).buttonStyle(.borderless)
                }
            }
        }
    }

    private func add() {
        tags = Tags.clean(tags + Tags.parse(draft))
        draft = ""
    }
}

/// Markdown as the Android app shows it: headings bold, bullets, inline bold and links. Code blocks and tables sit in
/// boxes as tall as their wrapped text, and each list, table and code block has a button that copies it as simple text.
struct MarkdownText: View {
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(MarkdownChunks.parse(text).enumerated()), id: \.offset) { _, chunk in
                switch chunk {
                case .lines(let lines):
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(Array(lines.enumerated()), id: \.offset) { _, l in line(l) }
                    }
                case .list(let items):
                    HStack(alignment: .top, spacing: 6) {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(Array(items.enumerated()), id: \.offset) { _, item in listItem(item) }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        CopyTextButton(text: PlainCopy.of(chunk) ?? "", what: "list")
                    }
                case .table(let header, let rows):
                    HStack(alignment: .top, spacing: 6) {
                        MarkdownTable(header: header, rows: rows)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        CopyTextButton(text: PlainCopy.of(chunk) ?? "", what: "table")
                    }
                case .code(let language, let code):
                    CodeBlock(language: language, code: code)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .textSelection(.enabled)
    }

    @ViewBuilder
    private func line(_ l: MarkdownLine) -> some View {
        switch l.kind {
        case .heading: Text(Self.inline(l.text)).font(.headline).padding(.top, 4)
        case .bullet:
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(l.text.first?.isNumber == true || l.text.hasPrefix("☐") || l.text.hasPrefix("☑") ? "" : "•")
                Text(Self.inline(l.text))
            }
            .padding(.leading, CGFloat(l.indent) * 14)
        case .code: Text(l.text).font(.footnote.monospaced())
        case .blank: Spacer().frame(height: 4)
        case .text: Text(Self.inline(l.text))
        }
    }

    private func listItem(_ item: MarkdownListItem) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            if let checked = item.checked {
                Text(checked ? "☑" : "☐")
            } else {
                Text(verbatim: item.ordered ? item.marker : "•").monospacedDigit()
            }
            Text(Self.inline(item.text)).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.leading, CGFloat(item.indent) * 14)
    }

    static func inline(_ s: String) -> AttributedString {
        (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(s)
    }
}

/// The Mac's other actions for an area (those starting with `prefix`), as buttons to their forms.
struct KnowledgeRelatedActions: View {
    @Environment(AppModel.self) private var app
    @Environment(\.navigate) private var navigate
    let prefix: String
    var defaults: [String: String] = [:]
    var title = "More you can do"
    @State private var actions: [ActionInfo] = []

    var body: some View {
        Group {
            if !actions.isEmpty {
                Section(title) {
                    ButtonRow {
                        ForEach(actions) { a in
                            let keys = Set(a.params.map(\.name))
                            Button(a.title) { navigate(.runAction(name: a.name, defaults: defaults.filter { keys.contains($0.key) })) }
                        }
                    }
                }
            }
        }
        .task(id: prefix) {
            let all = (try? await app.actionCatalog().actions) ?? []
            actions = all.filter { $0.name.hasPrefix(prefix) && !$0.name.hasSuffix(".get") && !$0.name.hasSuffix(".list") }
        }
    }
}
