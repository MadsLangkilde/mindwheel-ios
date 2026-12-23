import Foundation

/// A build, link or preview the Mac delivered (`test.delivery`, or a review card's `delivery`).
public struct Delivery: Equatable, Sendable, Identifiable, Hashable {
    public var id: String
    public var scope: String
    public var target: String
    /// `apk`, `url`, `preview`, `testflight`.
    public var kind: String
    public var title: String
    public var url: String?
    public var size: Int?
    /// `android` or `ios` when the Mac says which phone it is for; nil for any.
    public var platform: String?
    public var state: String?
    public var message: String?
    /// `test.log` has what the build printed.
    public var hasLog = false
    /// The Build session whose version was built; nil for the Mac's own copy.
    public var session: String?
    /// When the Mac started it, in seconds since 1970.
    public var created: Double?
    /// Which build of its target it is: 1, 2, 3…; nil from a Mac that doesn't count them.
    public var number: Int?
    /// What the Mac is doing now, while it builds.
    public var step: String?
    /// A session asked to fix this build, and how that goes.
    public var fix: DeliveryFix?
    /// The build this one is the fixed version of.
    public var fixes: String?
    /// Why a failed build failed and what to try.
    public var diagnosis: Diagnosis?
    /// The app's version as its build says; only app builds have them.
    public var versionName: String?
    public var versionCode: String?

    public init(id: String, scope: String = "", target: String = "", kind: String, title: String, url: String? = nil, size: Int? = nil,
                platform: String? = nil, state: String? = nil, message: String? = nil) {
        self.id = id
        self.scope = scope
        self.target = target
        self.kind = kind
        self.title = title
        self.url = url
        self.size = size
        self.platform = platform
        self.state = state
        self.message = message
    }

    public static func parse(_ o: JSONObject) -> Delivery? {
        guard let id = o.text("id"), !id.isEmpty else { return nil }
        func nonBlank(_ s: String?) -> String? { s.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 } }
        var d = Delivery(id: id, scope: o.string("scope") ?? "", target: o.string("target") ?? "", kind: o.string("kind") ?? "url",
                         title: o.string("title") ?? "Delivery", url: o.string("url"), size: o.int("size"), platform: o.string("platform"),
                         state: o.string("state"), message: o.string("message"))
        d.hasLog = o.bool("hasLog") == true
        d.session = nonBlank(o.text("session"))
        d.created = o.double("created")
        d.number = o.int("number").flatMap { $0 > 0 ? $0 : nil }
        d.step = nonBlank(o.string("step"))
        d.fix = o.obj("fix").flatMap(DeliveryFix.parse)
        d.fixes = nonBlank(o.text("fixes"))
        d.diagnosis = Diagnosis.parse(o.obj("diagnosis"))
        d.versionName = nonBlank(o.text("versionName"))
        d.versionCode = nonBlank(o.text("versionCode"))
        return d
    }

    /// "Build 12 · today 14:32": tells this build from the others of its target.
    public func label(now: Date = Date(), timeZone: TimeZone = .current) -> String? { BuildLabel.of(number, created, now: now, timeZone: timeZone) }

    /// "Version 1.4.0 · code 52"; nil for a website or preview, or when the Mac didn't say.
    public var versionLabel: String? { isAppBuild ? BuildLabel.version(versionName, versionCode) : nil }

    public var isBuilding: Bool { state == "building" }
    public var hasFailed: Bool { state == "failed" }

    /// An app to install on this phone: an ad hoc link or a TestFlight build (or an APK, for an Android phone).
    public var isAppBuild: Bool {
        switch kind {
        case "apk", "testflight", "ipa": return true
        default:
            if case .installLink = action { return true }
            if case .testFlight = action { return true }
            return false
        }
    }

    /// The build failed, or the Mac heard it couldn't be installed: something a session can fix.
    public var wentWrong: Bool { hasFailed || (isAppBuild && state == "sent" && message != nil) }

    /// What a `test.delivery` event says, on top of what the list knew: the event says less than `test.status`.
    public func merged(into was: Delivery?, now: Date = Date()) -> Delivery {
        var d = self
        d.created = created ?? was?.created ?? now.timeIntervalSince1970
        d.number = number ?? was?.number
        d.session = session ?? was?.session
        d.hasLog = hasLog || was?.hasLog == true
        d.state = state ?? was?.state.flatMap { $0 == "building" ? nil : $0 }
        d.fix = fix ?? was?.fix
        d.fixes = fixes ?? was?.fixes
        d.diagnosis = diagnosis ?? was?.diagnosis
        d.versionName = versionName ?? was?.versionName
        d.versionCode = versionCode ?? was?.versionCode
        return d
    }

    /// What an iPhone does with it.
    public var action: DeliveryAction {
        switch kind {
        case "apk": return .otherPlatform("An Android build: install it on an Android phone.")
        case "preview": return .preview
        case "testflight":
            return .testFlight(URL(string: url ?? "") ?? URL(string: "itms-beta://")!)
        default:
            if let platform, platform != "ios" { return .otherPlatform("For \(platform == "android" ? "Android" : platform).") }
            guard let s = url, let u = URL(string: s) else { return .otherPlatform("The Mac sent no link.") }
            switch u.scheme?.lowercased() {
            case "itms-services": return .installLink(u)
            case "itms-beta": return .testFlight(u)
            case "http", "https":
                if u.host?.lowercased() == "testflight.apple.com" { return .testFlight(u) }
                return .web(u)
            default: return .external(u)
            }
        }
    }

    /// Shown on this phone: everything not meant for another platform. APKs from a Mac that doesn't say the platform
    /// still show, marked as Android builds.
    public var isForThisPhone: Bool { platform == nil || platform == "ios" }
}

public enum DeliveryAction: Equatable, Sendable {
    /// An ad hoc build: iOS installs it from the `itms-services` link.
    case installLink(URL)
    /// A TestFlight build: open the TestFlight app (or its public link).
    case testFlight(URL)
    case web(URL)
    case external(URL)
    case preview
    case otherPlatform(String)
}

/// A change ready for review (`review.card`): tests, screenshots (before and after), and what the user can do.
public struct ReviewCard: Equatable, Sendable, Identifiable {
    public struct Image: Equatable, Sendable, Hashable {
        public var title: String
        public var path: String
        public var before: String?
    }

    public var id: String
    public var scope: String
    public var title: String
    public var summary: String
    public var workItem: Int?
    public var session: String?
    public var factory: String?
    public var passed: Int?
    public var failed: Int?
    public var testLines: [String]
    public var images: [Image]
    public var delivery: Delivery?
    public var actions: [String]

    public static func parse(_ o: JSONObject) -> ReviewCard? {
        guard let id = o.text("id"), !id.isEmpty else { return nil }
        let tests = o.obj("tests")
        let actions = o.strings("actions")
        var delivery = o.obj("delivery").flatMap(Delivery.parse)
        if delivery == nil, let did = o.text("delivery") { delivery = Delivery(id: did, kind: "url", title: o.string("title") ?? "") }
        return ReviewCard(id: id, scope: o.string("scope") ?? "", title: o.string("title") ?? "A change", summary: o.string("summary") ?? "",
                          workItem: o.int("workItem"), session: o.string("session"), factory: o.string("factory"),
                          passed: tests.int("passed"), failed: tests.int("failed"), testLines: tests.strings("lines"),
                          images: o.objects("images").compactMap { i in
                              guard let p = i.string("path") else { return nil }
                              return Image(title: i.string("title") ?? "", path: p, before: i.string("before"))
                          },
                          delivery: delivery, actions: actions.isEmpty ? ["approve", "pause", "change"] : actions)
    }

    public var testsText: String? {
        guard let passed else { return nil }
        return "Tests: \(passed) passed" + ((failed ?? 0) > 0 ? ", \(failed!) failed" : "")
    }

    /// Install only when there is something this phone can install.
    public var canInstall: Bool {
        guard actions.contains("install") else { return false }
        guard let d = delivery else { return true }
        if case .otherPlatform = d.action { return false }
        return true
    }
}

/// Preview pages load in a web view whose every request goes to the Mac with `preview.get`:
/// `mindwheel-preview://<delivery>/<path>?<query>`.
public enum PreviewURL {
    public static let scheme = "mindwheel-preview"

    public static func make(delivery: String, path: String = "index.html") -> URL {
        URL(string: "\(scheme)://\(delivery)/\(path.hasPrefix("/") ? String(path.dropFirst()) : path)")!
    }

    /// The delivery and the `preview.get` path (with its query) of a preview URL, or nil when it isn't one.
    public static func parse(_ url: URL) -> (delivery: String, path: String)? {
        guard url.scheme == scheme, let host = url.host, !host.isEmpty else { return nil }
        var path = url.path
        if path.hasPrefix("/") { path.removeFirst() }
        if path.isEmpty { path = "index.html" }
        if let q = url.query, !q.isEmpty { path += "?\(q)" }
        return (host, path)
    }
}

/// Where a tapped notification leads, from its payload (`route`, `id`), as the Mac sends it.
public enum NotificationRoute {
    public static func route(_ info: [AnyHashable: Any]) -> Route? {
        let id = info["id"] as? String
        switch info["route"] as? String {
        case "test", "review": return .test
        case "factories", "factory": return .factories
        case "session": return id.map { .sessionChat(id: $0, title: info["title"] as? String ?? "Session") }
        case "sessions": return .sessions(space: "plan")
        case "entry": return id.map { .entry(id: $0) }
        default: return nil
        }
    }

    /// Which paired MindWheel sent it (`mindwheel`, its id: the first 16 hex digits of its fingerprint), when that
    /// isn't the one the phone is on; nil from older Macs or for the one in use.
    public static func otherMindWheel(_ info: [AnyHashable: Any], in pairings: Pairings) -> StoredPairing? {
        guard let id = (info["mindwheel"] as? String)?.lowercased(), id.count >= 16 else { return nil }
        guard let mac = pairings.macs.first(where: { MindWheelLink.idOf($0.fingerprint) == id }) else { return nil }
        return pairings.active?.isMac(mac.fingerprint) == true ? nil : mac
    }

    /// The scope to switch to before opening it: its `scope`, when the one the phone shows doesn't show it.
    public static func scope(_ info: [AnyHashable: Any], visible: Set<String>?) -> String? {
        guard let s = info["scope"] as? String, !s.isEmpty, !Scopes.shows(visible, s) else { return nil }
        return s
    }
}

/// APNs environment for the device token, from how the app was signed.
public enum PushEnvironment {
    public static func name(debug: Bool) -> String { debug ? "sandbox" : "production" }
}
