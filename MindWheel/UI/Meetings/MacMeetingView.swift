import MindWheelCore
import SwiftUI

/// A meeting the Mac runs itself: start one from the calendar or now, then follow it live, add notes, pause the
/// transcription, stop it and file it, all through the `meeting.mac.*` actions.
struct MacMeetingView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.navigate) private var navigate
    @State private var status: Load<ActionOutcome> = .loading
    @State private var events: Load<ActionOutcome> = .loading
    @State private var tick = 0
    @State private var title = ""
    @State private var transcribe = true
    @State private var note = ""
    @State private var busy = false

    private var live: MacMeetingStatus? {
        guard let o = status.value, o.ok else { return nil }
        return MacMeetingStatus.parse(o.data)
    }

    var body: some View {
        List {
            statusSection
            if let live { liveSections(live) }
            if live?.isLive != true { startSection }
            calendarSection
        }
        .navigationTitle("Meeting on the Mac")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await reload() }
        .task(id: "\(tick)#\(app.refresh)") { await loadStatus() }
        .task(id: "\(app.refresh)#\(app.currentScope ?? "")") { await loadEvents() }
        .task {
            for await (name, _) in app.events.stream() where name == "meeting.changed" { tick += 1 }
        }
        .task(id: "\(live?.meeting ?? "")#\(live?.stage ?? "")") {
            while live?.keepsPolling == true {
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                guard !Task.isCancelled else { return }
                tick += 1
            }
        }
    }

    @ViewBuilder private var statusSection: some View {
        switch status {
        case .loading:
            Section {
                Text("Looking at the Mac's meeting window").redacted(reason: .placeholder)
            }
        case .failed(let m):
            Section { ErrorRetry(message: m) { tick += 1 } }
        case .loaded(let o):
            if o.status == .failed {
                Section {
                    ErrorRetry(message: o.speech.localizedCaseInsensitiveContains("can't do")
                        ? "The Mac's MindWheel can't run meetings from the phone yet. Update it on the Mac."
                        : (o.speech.isEmpty ? "Couldn't ask the Mac about its meeting." : o.speech)) { tick += 1 }
                }
            } else if live == nil {
                Section {
                    ListEmptyState(text: o.speech.isEmpty ? "No meeting is open on the Mac." : o.speech, systemImage: "desktopcomputer")
                }
            }
        }
    }

    @ViewBuilder private func liveSections(_ m: MacMeetingStatus) -> some View {
        Section {
            Text(m.summaryLine())
                .foregroundStyle(m.isLive ? Brand.error : .primary)
            if busy { ProgressView().frame(maxWidth: .infinity, alignment: .leading) }
            if m.isLive {
                TextField("Add a note", text: $note, axis: .vertical)
                    .lineLimit(2...6)
                ButtonRow {
                    Button {
                        act("meeting.mac.note", jsonOf(("text", note.trimmingCharacters(in: .whitespacesAndNewlines)), ("meeting", m.meeting))) { note = "" }
                    } label: { Label("Add note", icon: "square.and.pencil") }
                    .buttonStyle(.borderedProminent)
                    .disabled(busy || note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    Button {
                        act("meeting.mac.transcribe", jsonOf(("on", !m.transcribing), ("meeting", m.meeting)))
                    } label: {
                        Label(m.transcribing ? "Pause transcription" : "Transcribe", icon: m.transcribing ? "pause" : "waveform")
                    }
                    .disabled(busy)
                    Button(role: .destructive) {
                        act("meeting.mac.stop", jsonOf(("meeting", m.meeting)))
                    } label: { Label("Stop", icon: "stop.fill") }
                    .disabled(busy)
                }
            }
            if m.isReview {
                Text("The Mac's suggestions are ready. Accept, edit or reject each; only what you accept is filed.")
                    .font(.subheadline)
                ButtonRow {
                    Button { navigate(.meetingDetail(id: m.meeting, title: m.title)) } label: { Label("Review", icon: "checklist") }
                        .buttonStyle(.borderedProminent)
                }
            }
            ButtonRow {
                Button { navigate(.meetingDetail(id: m.meeting, title: m.title)) } label: { Label("Notes and transcript", icon: "doc.text") }
                Button { act("app.show", jsonOf(("screen", "meeting"), ("id", m.meeting))) } label: { Label("Show on the Mac", icon: "macwindow") }
            }
        } header: {
            Text(m.title)
        }
        let latest = m.latest()
        if !latest.isEmpty {
            Section("Latest") {
                ForEach(Array(latest.enumerated()), id: \.offset) { _, l in
                    Text(l.display).font(.subheadline)
                }
            }
        }
        let notes = m.notesTail()
        if !notes.isEmpty {
            Section("Notes") { Text(MeetingText.markdown(notes)).font(.subheadline) }
        }
        if let p = m.proposals {
            let rows: JSON = p.array.map { .array(Array($0.prefix(20))) } ?? p
            let blocks = DataView.blocks(.object(jsonOf(("proposals", rows))))
            if blocks.isEmpty {
                Section("Proposals") { ListEmptyState(text: "No proposals from this meeting.") }
            } else {
                DataBlocksView(blocks: blocks)
            }
        }
    }

    private var startSection: some View {
        Section("Start one now on the Mac") {
            TextField("Title (optional)", text: $title)
            Toggle("Transcribe", isOn: $transcribe)
            Button {
                let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
                act("meeting.mac.start", jsonOf(("title", t.isEmpty ? nil : t), ("scope", app.currentScope), ("transcribe", transcribe))) { title = "" }
            } label: {
                Text("Start on Mac").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .disabled(busy)
        }
    }

    @ViewBuilder private var calendarSection: some View {
        Section("Today and tomorrow") {
            switch events {
            case .loading:
                ForEach(0..<2, id: \.self) { _ in
                    VStack(alignment: .leading, spacing: 4) {
                        Text("A meeting in the calendar")
                        Text("Today · 14:00–14:30").font(.caption)
                    }
                    .redacted(reason: .placeholder)
                }
            case .failed(let m):
                ErrorRetry(message: m) { Task { await loadEvents() } }
            case .loaded(let o):
                if !o.ok {
                    ErrorRetry(message: o.speech.isEmpty ? "Couldn't read the calendar." : o.speech) { Task { await loadEvents() } }
                } else {
                    let list = o.data.objects("events").map(CalendarEvent.parse)
                    if list.isEmpty { ListEmptyState(text: "No meetings in the calendar today or tomorrow.", systemImage: "calendar") }
                    ForEach(list) { ev in eventRow(ev) }
                }
            }
        }
    }

    private func eventRow(_ ev: CalendarEvent) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(ev.title).font(.body.weight(.medium))
            Text(ev.whenText()).font(.caption).foregroundStyle(.secondary)
            if !ev.attendees.isEmpty {
                Text(MeetingList.attendees(ev.attendees)).font(.caption).foregroundStyle(.secondary)
            }
            ButtonRow {
                if ev.canStart {
                    Button { act("meeting.mac.start", jsonOf(("event", ev.id), ("transcribe", transcribe))) } label: {
                        Label("Start on Mac", icon: "play.fill")
                    }
                    .disabled(busy)
                }
                Button { navigate(.meetingDetail(id: ev.id, title: ev.title)) } label: { Label("Notes", icon: "doc.text") }
            }
            .padding(.top, 2)
        }
        .padding(.vertical, 2)
    }

    private func act(_ name: String, _ params: JSONObject, after: @escaping () -> Void = {}) {
        busy = true
        Task {
            let o = await app.runAndReport(name, params)
            if o?.ok == true { after() }
            busy = false
            tick += 1
            if name == "meeting.mac.start" || name == "meeting.mac.file" { await loadEvents() }
        }
    }

    private func reload() async {
        async let a: Void = loadStatus()
        async let b: Void = loadEvents()
        _ = await (a, b)
    }

    private func loadStatus() async {
        do {
            status = .loaded(try await app.runAction("meeting.mac.status"))
        } catch is CancellationError {
        } catch {
            if case .loaded = status {} else { status = .failed(error.userMessage) }
        }
    }

    private func loadEvents() async {
        do {
            events = .loaded(try await app.runAction("calendar.upcoming", jsonOf(("days", 2), ("scope", app.currentScope))))
        } catch is CancellationError {
        } catch {
            if case .loaded = events {} else { events = .failed(error.userMessage) }
        }
    }
}
