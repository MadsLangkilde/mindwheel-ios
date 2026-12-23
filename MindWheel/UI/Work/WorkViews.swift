import MindWheelCore
import SwiftUI

extension AppModel {
    /// The `data` of a read action; a failed one throws its sentence.
    func workData(_ name: String, _ params: JSONObject = JSONObject()) async throws -> JSONObject {
        let o = try await runAction(name, params)
        if o.status == .failed { throw RemoteError(ErrorCode.failed, o.speech.isEmpty ? "That didn't work." : o.speech) }
        return o.data
    }

    /// A read action's list under `key` kept to the current scope's: the Mac's own pull requests and outside sessions
    /// by `scope`, reviews by `project`. The scope goes along as `scope`; a Mac from before 2026-12-23 ignores it, and
    /// the phone keeps them.
    func scopedData(_ name: String, key: String, field: String) async throws -> JSONObject {
        let visible = visibleScopes
        var data = try await workData(name, jsonOf(("scope", currentScope)))
        guard let visible else { return data }
        let kept = data.objects(key).filter { Scopes.shows(visible, $0.string(field)) }
        data[key] = .array(kept.map { .object($0) })
        return data
    }

    /// Runs an action the user already said yes to on the phone (a delete asked with a dialog): when the Mac asks
    /// again, the yes is given for them. Says why when it fails, like `runAndReport`.
    @discardableResult
    func runAfterYes(_ name: String, _ params: JSONObject) async -> ActionOutcome? {
        do {
            var o = ActionOutcome.parse(try await call("action.run", jsonOf(("name", name), ("params", params))))
            if o.status == .needsConfirmation, let token = o.token {
                o = ActionOutcome.parse(try await call("action.confirm", jsonOf(("token", token))))
            }
            if !o.ok && o.status != .cancelled { problem(o.speech.isEmpty ? "That didn't work." : o.speech) }
            return o
        } catch {
            problem(error)
            return nil
        }
    }
}

extension View {
    /// For a sheet: the Mac's yes-or-no questions and the snackbars show in the sheet too, where the screen under it
    /// can't show them.
    func workSheetChrome() -> some View { modifier(WorkSheetChrome()) }
}

private struct WorkSheetChrome: ViewModifier {
    @Environment(AppModel.self) private var app

    func body(content: Content) -> some View {
        content
            .scrollContentBackground(.hidden)
            .background(Brand.background)
            .overlay(alignment: .bottom) { SnackbarHost(connection: false).padding(.bottom, 8) }
            .alert("Are you sure?", isPresented: Binding(get: { app.confirmations.pending != nil }, set: { if !$0 { app.confirmations.answer(false) } }),
                   presenting: app.confirmations.pending) { _ in
                Button("Yes") { app.confirmations.answer(true) }
                Button("No", role: .cancel) { app.confirmations.answer(false) }
            } message: { q in
                Text(q.text)
            }
    }
}

/// A choice with its label above and the chosen title in full below, so long titles wrap instead of being cut off.
struct WorkChoice: View {
    let label: String
    let selection: String
    let choices: [(id: String, title: String)]
    var enabled = true
    let onChange: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.subheadline).foregroundStyle(.secondary)
            Menu {
                ForEach(choices, id: \.id) { c in
                    Button { onChange(c.id) } label: {
                        if c.id == selection { Label(c.title, icon: "checkmark") } else { Text(c.title) }
                    }
                }
            } label: {
                HStack(alignment: .firstTextBaseline) {
                    Text(choices.first { $0.id == selection }?.title ?? (selection.isEmpty ? "Choose" : humanize(selection)))
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Image(icon: "chevron.up.chevron.down").imageScale(.small)
                }
            }
            .disabled(!enabled)
        }
        .padding(.vertical, 2)
    }
}

/// A switch with a line under its title that says more.
struct WorkToggle: View {
    let title: String
    var detail: String?
    @Binding var isOn: Bool

    var body: some View {
        Toggle(isOn: $isOn) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if let detail, !detail.isEmpty { Text(detail).font(.caption).foregroundStyle(.secondary) }
            }
        }
    }
}

/// A chip that is on or off, for picking several from a wrapping row.
struct WorkPickChip: View {
    let title: String
    let on: Bool
    var enabled = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Chip(text: title, color: on ? Brand.accent : .secondary, systemImage: on ? "checkmark" : nil)
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.5)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// Problems listed as bullets, in the layout.
struct WorkProblems: View {
    var title: String?
    let problems: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let title { Text(title).font(.subheadline.weight(.semibold)) }
            ForEach(problems, id: \.self) { p in
                Label { Text(p).fixedSize(horizontal: false, vertical: true) } icon: { Image(icon: "exclamationmark.circle") }
            }
        }
        .font(.subheadline)
        .foregroundStyle(Brand.error)
    }
}
