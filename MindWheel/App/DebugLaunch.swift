import SwiftUI
#if DEBUG
import Foundation
import MindWheelCore

/// For trying screens in the simulator against Scripts/fake-mac: `MINDWHEEL_PAIR` pairs with an invite on launch,
/// `MINDWHEEL_MODE` picks Plan or Build, `MINDWHEEL_SCREEN` opens a screen, `MINDWHEEL_BOARD` lays factory boards out
/// as lanes or a list, `MINDWHEEL_UPDATE_TO` starts updating the Mac to that version, `MINDWHEEL_HOME_LAYOUT` and
/// `MINDWHEEL_TILE_OPTIONS` set the mode's Home and its tiles' options, `MINDWHEEL_WIDTH` narrows the app to that many
/// points to check small widths. Debug builds only.
extension AppModel {
    func debugLaunch() {
        let env = ProcessInfo.processInfo.environment
        if let m = env["MINDWHEEL_MODE"] { setMode(Mode.of(m)) }
        if env["MINDWHEEL_EDIT_HOME"] == "1" { homeEditing = true }
        if let l = env["MINDWHEEL_HOME_LAYOUT"], let layout = DashboardLayout.parse(l, mode: mode) { setHome(layout) }
        if let o = env["MINDWHEEL_TILE_OPTIONS"] { setHomeOptions(mode, TileOptions.parse(o)) }
        if let raw = env["MINDWHEEL_PAIR"] {
            let invites = raw.split(separator: " ").compactMap { PairingInvite.parse(String($0)) }.filter { connection.pairings.find($0.fingerprint) == nil }
            Task {
                for invite in invites { try? await connection.pair(invite, code: invite.code, deviceName: "Simulator") }
                if env["MINDWHEEL_PICKER"] == "1" { showingMacPicker = true }
            }
        }
        if let b = env["MINDWHEEL_BOARD"] { updateSettings { $0.boardLayout = b } }
        if let v = env["MINDWHEEL_UPDATE_TO"] {
            Task {
                _ = await connection.awaitConnected(timeout: 10)
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                updates.install(v)
            }
        }
        if env["MINDWHEEL_PERF"] == "1" { perfRun() }
        if let s = env["MINDWHEEL_SCREEN"], let r = DebugRoutes.route(s) {
            Task {
                _ = await connection.awaitConnected(timeout: 10)
                try? await Task.sleep(nanoseconds: 800_000_000)
                pendingRoute = r
            }
        }
    }
}

extension AppModel {
    /// Opens the session list, a session, Back, the session again and Back, timing each (`perf.log`).
    func perfRun() {
        PerfLog.write("perf run starts")
        Task {
            _ = await connection.awaitConnected(timeout: 15)
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            pendingRoute = .sessions(space: "plan")
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            for _ in 0..<2 {
                Navigator.shown?.go(.sessionChat(id: "s1", title: "Plan the checkout redesign"))
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                Navigator.shown?.back()
                try? await Task.sleep(nanoseconds: 3_000_000_000)
            }
            PerfLog.write("perf run ends")
        }
    }
}

enum DebugRoutes {
    static func route(_ s: String) -> Route? {
        let parts = s.split(separator: ":", maxSplits: 1).map(String.init)
        guard let first = parts.first else { return nil }
        let arg = parts.count > 1 ? parts[1] : nil
        switch first {
        case "assistant": return .assistant
        case "voice": return .voice
        case "backlog": return .backlog
        case "workitem": return .workItem(id: Int(arg ?? "") ?? 0)
        case "sessions": return .sessions(space: arg ?? "plan")
        case "needyou": return .sessions(space: arg ?? "build", filter: "needsYou")
        case "workingnow": return .sessions(space: arg ?? "build", filter: "working")
        case "newsession": return .newSession(space: arg ?? "plan")
        case "newwork": return .newSession(space: arg ?? "build", ask: false)
        case "askfactory": return .newSession(space: "build", ask: true, factory: arg ?? "f1", factoryName: "Night shift")
        case "factstoapprove": return .factsToApprove
        case "meetingnotes": return .meetingNotes
        case "meetingnote": return .meetingNote(id: arg ?? "acme/meetings/\(MeetingDay.today().string)-checkout-standup", title: "Meeting")
        case "meeting": return .meetingDetail(id: arg ?? "acme/meetings/design-review", title: "Meeting")
        case "board": return .factoryBoard(id: arg ?? "f1", name: "Factory")
        case "boarditem": return .factoryItem(factory: "f1", workItem: Int(arg ?? "") ?? 0, title: "Work item")
        case "instances": return .instances
        case "pair": return .pairMac
        case "pairfound": return .pairFound(name: arg ?? "Studio", hosts: ["100.64.0.9"], port: 7878, fingerprint: String(repeating: "ab", count: 32))
        case "links": return .linkViewer(session: arg ?? "lk1", reply: 5)
        case "options": return .web(title: "Options", url: PreviewURL.make(delivery: arg ?? "pv-buttons").absoluteString, preview: true)
        case "linkchat": return .sessionChat(id: arg ?? "lk1", title: "Button looks")
        case "buildlog": return .buildLog(delivery: arg ?? "d1", title: "Build")
        case "skills": return .skillsTools(tab: arg ?? "skills")
        case "skill": return .skillEditor(name: arg)
        case "sharing": return .sharingDefaults()
        case "othermindwheels": return .otherMindWheels()
        case "network": return .network
        case "factorysharing": return .factorySharing(id: arg ?? "f1", name: "Factory")
        case "approvals": return .approvals()
        case "voicesettings": return .voiceSettings
        case "update": return .updateMindWheel
        case "newtask": return .newTask(factory: arg)
        case "chat": return .sessionChat(id: arg ?? "s1", title: "Session")
        case "outside": return .outsideSession(id: arg ?? "x1", title: "Session")
        case "actions": return .allActions(area: arg)
        case "run": return .runAction(name: arg ?? "reminder.create", defaults: [:])
        case "today": return .actionView(title: "Today", action: "today.plan", area: "Today", about: "Your plan for today.")
        case "connection": return .connection
        case "more": return .more
        case "work": return .work
        case "customise": return .customise
        case "home": return .home
        case "overview": return .myWork
        case "facts": return .facts(section: arg ?? "facts", proposed: false)
        case "followups": return .followups(filter: arg ?? "mine")
        case "meetings": return .meetings
        case "macmeeting": return .macMeeting
        case "livemeeting": return .liveMeeting
        case "pr": return .pullRequest(id: Int(arg ?? "") ?? 0, title: "Pull request")
        case "project": return .projectEditor(id: arg)
        case "newproject": return .projectEditor(id: nil)
        case "newentry": return .newEntry(section: arg ?? "facts")
        case "proposed": return .facts(section: "facts", proposed: true)
        case "factories": return .factories
        case "factory": return .factoryEditor(id: arg, duplicate: false)
        case "test": return .test
        case "projects": return .projects
        case "knowledge": return .knowledge
        case "prs": return .pullRequests
        case "goals": return .goals
        case "quiz": return .quiz
        case "graph": return .factGraph(id: arg)
        case "entry": return .entry(id: arg ?? "")
        case "notes": return .facts(section: "notes", proposed: false)
        case "note": return .entry(id: arg ?? "acme/notes/2026-12-08-checkout-thoughts")
        case "newnote": return .newEntry(section: "notes")
        case "diagram": return .diagram(title: "How login works", source: "graph LR\n  App -->|cookie| BFF -->|refresh token| IdP")
        case "tags": return .tags
        case "people": return .people
        case "discussions": return .discussions
        case "preview": return .web(title: "Preview", url: PreviewURL.make(delivery: arg ?? "d3").absoluteString, preview: true)
        default: return nil
        }
    }
}
#endif

extension View {
    /// The app narrowed to `MINDWHEEL_WIDTH` points in debug builds.
    @ViewBuilder func debugWidth() -> some View {
        #if DEBUG
        if let w = ProcessInfo.processInfo.environment["MINDWHEEL_WIDTH"].flatMap(Double.init) {
            frame(width: w).frame(maxWidth: .infinity).background(Color.black.ignoresSafeArea())
        } else {
            self
        }
        #else
        self
        #endif
    }
}
