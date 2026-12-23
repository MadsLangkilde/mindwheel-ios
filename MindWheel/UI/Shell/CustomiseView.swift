import MindWheelCore
import SwiftUI

/// Editing the tab bar (More → Edit tab bar, a long press on the tab bar, Settings → Customise…): per mode, which
/// places are tabs between Home and More, as many as fit or none, in what order (whatever isn't a tab is in More); its
/// Home; and in Build the strip at the top of Work. Kept on this phone, per Mac.
struct CustomiseView: View {
    @Environment(AppModel.self) private var app
    @Environment(Navigator.self) private var navigator
    @Environment(\.switchMode) private var switchMode
    @State private var picked: Mode?

    var body: some View {
        let mode = picked ?? navigator.state.mode
        let sections = app.structure.sections(mode)
        let fits = TabLayout.freeSlots(width: app.windowWidth)
        let chosen = Array(app.bar(mode).dropFirst().dropLast())
        let others = TabLayout.pickable(mode, sections: sections).filter { p in !chosen.contains { $0.id == p.id } }
        let full = chosen.count >= fits
        List {
            Section {
                Picker("Mode", selection: Binding(get: { mode }, set: { picked = $0 })) {
                    ForEach(Mode.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
            }
            Section {
                fixed(.phone(.home))
                if chosen.isEmpty {
                    Text("No tabs between Home and More.").foregroundStyle(.secondary).moveDisabled(true).deleteDisabled(true)
                }
                ForEach(chosen) { p in
                    HStack(spacing: 12) {
                        Image(icon: p.symbol).foregroundStyle(Brand.accent(mode)).frame(width: 28)
                        Text(p.title)
                        Spacer(minLength: 8)
                    }
                }
                .onMove { from, to in
                    var ids = chosen.map(\.id)
                    ids.move(fromOffsets: from, toOffset: to)
                    app.setTabs(mode, ids)
                }
                .onDelete { offsets in
                    var ids = chosen.map(\.id)
                    ids.remove(atOffsets: offsets)
                    app.setTabs(mode, ids)
                }
                fixed(.phone(.more))
            } header: {
                Text("\(mode.title) tab bar")
            } footer: {
                Text("Home and More are always there. Add up to \(fits) \(fits == 1 ? "tab" : "tabs") between them, or none; drag to reorder. "
                    + "Whatever isn't a tab is in More.")
            }
            if !others.isEmpty {
                Section {
                    ForEach(others) { p in
                        Button {
                            app.setTabs(mode, chosen.map(\.id) + [p.id])
                        } label: {
                            HStack(spacing: 12) {
                                Image(icon: p.symbol).foregroundStyle(.secondary).frame(width: 28)
                                Text(p.title).foregroundStyle(.primary)
                                Spacer(minLength: 8)
                                if !full {
                                    Image(systemName: "plus.circle.fill").foregroundStyle(Brand.accent(mode))
                                        .accessibilityLabel("Add \(p.title) to the tab bar")
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(full)
                    }
                    .moveDisabled(true)
                    .deleteDisabled(true)
                } header: {
                    Text("In More")
                } footer: {
                    Text(full ? "The tab bar is full. Take a tab off to add one of these." : "Tap one to add it to the tab bar.")
                }
            }
            Section {
                Button("Lay out \(mode.title) Home…") {
                    switchMode(mode)
                    navigator.select(NavState.home, root: .home)
                    app.homeEditing = true
                }
                Button("Reset \(mode.title) Home to default") {
                    var l = app.home(mode)
                    l.reset()
                    app.setHome(l)
                }
                .disabled(app.home(mode).isStandard)
            } header: {
                Text("\(mode.title) Home")
            } footer: {
                Text("On Home, Edit or a long press on a tile moves, resizes, removes and adds tiles.")
            }
            if mode == .build {
                Section {
                    stripRows("Work", .workStrip)
                    Button("Show every strip tile again") { app.setStrip(.workStrip, StripLayout()) }
                        .disabled(app.strip(.workStrip).isStandard)
                } header: {
                    Text("Strips")
                } footer: {
                    Text("The small tiles at the top of Work. Edit beside them reorders and hides them.")
                }
            }
            Section {
                Button("Reset \(mode.title) tabs to default") { app.setTabs(mode, TabLayout.defaults(mode)) }
                    .disabled(chosen.map(\.id) == TabLayout.defaults(mode))
            }
        }
        .environment(\.editMode, .constant(.active))
        .navigationTitle("Tab bar and Home")
        .navigationBarTitleDisplayMode(.inline)
        .tint(Brand.accent(mode))
    }

    private func fixed(_ p: PhonePlace) -> some View {
        HStack(spacing: 12) {
            Image(icon: p.symbol).foregroundStyle(.secondary).frame(width: 28)
            Text(p.title).foregroundStyle(.secondary)
            Spacer(minLength: 8)
            Image(icon: "lock").imageScale(.small).foregroundStyle(.secondary).accessibilityLabel("Always a tab")
        }
        .moveDisabled(true)
    }

    private func stripRows(_ title: String, _ kind: PhoneLayouts.Kind) -> some View {
        let s = app.strip(kind)
        return HStack {
            Text(title)
            Spacer(minLength: 8)
            Picker(title, selection: Binding(get: { s.rows }, set: { n in
                var c = app.strip(kind)
                c.setRows(n)
                app.setStrip(kind, c)
            })) {
                Text("One row").tag(1)
                Text("Two rows").tag(2)
            }
            .labelsHidden()
        }
    }
}
