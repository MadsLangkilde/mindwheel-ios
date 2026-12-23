import Foundation

/// A scope from `hello`: part of a project (a Mac older than projects sends none), or the project-wide one when `wide`.
/// `shows` are the scopes whose sessions, factories and builds show while it is chosen; `all` says it shows everything
/// (the Overview). A Mac from before 2026-12-23 sends neither.
public struct Scope: Equatable, Hashable, Sendable, Identifiable {
    public var id: String
    public var title: String
    public var project: String?
    public var projectTitle: String?
    public var wide: Bool
    public var shows: [String]?
    public var all: Bool

    public init(id: String, title: String, project: String? = nil, projectTitle: String? = nil, wide: Bool = false,
                shows: [String]? = nil, all: Bool = false) {
        self.id = id
        self.title = title
        self.project = project
        self.projectTitle = projectTitle
        self.wide = wide
        self.shows = shows
        self.all = all
    }

    public static func parse(_ o: JSONObject) -> Scope? {
        guard let id = o.text("id"), !id.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        let project = o.text("project").flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 }
        return Scope(id: id, title: o.string("title") ?? id, project: project, projectTitle: o.string("projectTitle"), wide: o.bool("wide") == true,
                     shows: o["shows"] == nil ? nil : o.strings("shows"), all: o.bool("all") == true)
    }
}

/// One project's scopes for a picker: the project-wide scope first. `title` is nil for scopes of no project.
public struct ScopeGroup: Equatable, Sendable, Identifiable {
    public var project: String?
    public var title: String?
    public var scopes: [Scope]
    public var id: String { project ?? "-" }
}

public enum Scopes {
    /// The Mac's scopes by project, projects in the order they first appear, each with its project-wide scope first.
    public static func grouped(_ scopes: [Scope]) -> [ScopeGroup] {
        var order: [String?] = []
        var by: [String: [Scope]] = [:]
        for s in scopes {
            let k = s.project ?? "\u{0}"
            if by[k] == nil { order.append(s.project); by[k] = [] }
            by[k]!.append(s)
        }
        return order.map { project in
            let list = by[project ?? "\u{0}"]!
            let title = project.map { p in
                list.compactMap { $0.projectTitle?.isEmpty == false ? $0.projectTitle : nil }.first ?? list.first { $0.wide }?.title ?? p
            }
            return ScopeGroup(project: project, title: title, scopes: list.filter(\.wide) + list.filter { !$0.wide })
        }
    }

    /// The scope the phone works in: its own choice while the Mac still has it, else the Mac's current one. Without a
    /// list from the Mac (not connected yet), the choice as it is.
    public static func resolve(chosen: String?, macCurrent: String?, scopes: [Scope]?) -> String? {
        guard let scopes else { return chosen ?? macCurrent }
        if let chosen, scopes.contains(where: { $0.id == chosen }) { return chosen }
        if let macCurrent, scopes.isEmpty || scopes.contains(where: { $0.id == macCurrent }) { return macCurrent }
        return scopes.first?.id ?? chosen
    }

    /// The scopes whose sessions, factories, pull requests and builds show while `current` is chosen; nil shows
    /// everything (no scope chosen, or the Overview that spans every scope). An older Mac doesn't say: a project-wide
    /// scope then shows its project, any other only itself.
    public static func visible(_ current: String?, in scopes: [Scope]?) -> Set<String>? {
        guard let current else { return nil }
        guard let scopes, let s = scopes.first(where: { $0.id == current }) else { return [current] }
        if s.all { return nil }
        if let shows = s.shows { return Set(shows).union([s.id]) }
        if !s.wide { return [s.id] }
        guard let project = s.project else { return nil }
        return Set(scopes.filter { $0.project == project }.map(\.id))
    }

    /// Whether something of `scope` shows with `visible`; one of no scope only with everything, unless `unscoped`.
    public static func shows(_ visible: Set<String>?, _ scope: String?, unscoped: Bool = false) -> Bool {
        guard let visible else { return true }
        guard let scope, !scope.isEmpty else { return unscoped }
        return visible.contains(scope)
    }

    /// Whether something that works in several scopes (a factory) shows with `visible`.
    public static func showsAny(_ visible: Set<String>?, _ scopes: [String]) -> Bool {
        guard let visible else { return true }
        return scopes.contains(where: visible.contains)
    }

    /// The Mac keeps lists to the scope asked for: Macs from 2026-12-23, whose `hello` says what each scope shows.
    public static func filteredOnMac(_ scopes: [Scope]) -> Bool { scopes.contains { $0.shows != nil || $0.all } }

    /// How a scope reads on its own, outside its group ("Acme Go · Android").
    public static func label(_ s: Scope) -> String {
        guard let p = s.projectTitle, !p.isEmpty, p != s.title else { return s.title }
        return "\(p) · \(s.title)"
    }
}
