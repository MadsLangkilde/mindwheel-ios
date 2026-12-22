import Foundation

/// One item of a Markdown list: how deep it sits, its marker as written (`-`, `1.`), and its box when it is a task.
public struct MarkdownListItem: Equatable, Sendable {
    public var indent: Int
    public var marker: String
    public var checked: Bool?
    public var text: String

    public init(indent: Int, marker: String, checked: Bool? = nil, text: String) {
        self.indent = indent
        self.marker = marker
        self.checked = checked
        self.text = text
    }

    public var ordered: Bool { marker.first?.isNumber == true }
}

/// Markdown cut into what the phone draws as a whole: runs of plain lines, each list (its items together), each code
/// block and each table. Lists and tables get a button that copies them as simple text.
public enum MarkdownChunk: Equatable, Sendable {
    case lines([MarkdownLine])
    case list([MarkdownListItem])
    case code(language: String, text: String)
    case table(header: [String], rows: [[String]])
}

public enum MarkdownChunks {
    static let itemPattern = #"^([-*+]|\d+[.)])\s+"#
    static let separatorPattern = #"^\|?\s*:?-+:?\s*(\|\s*:?-+:?\s*)*\|?$"#

    public static func parse(_ markdown: String) -> [MarkdownChunk] {
        let lines = markdown.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var out: [MarkdownChunk] = []
        var plain: [String] = []
        func flush() {
            let parsed = MarkdownLine.lines(plain.joined(separator: "\n"))
            if !parsed.isEmpty { out.append(.lines(parsed)) }
            plain = []
        }
        var i = 0
        while i < lines.count {
            let raw = lines[i]
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                flush()
                let language = trimmed.dropFirst(3).trimmingCharacters(in: .whitespaces)
                var body: [String] = []
                i += 1
                while i < lines.count, !lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                    body.append(lines[i])
                    i += 1
                }
                out.append(.code(language: language, text: body.joined(separator: "\n")))
                i += 1
                continue
            }
            if trimmed.hasPrefix("|"), i + 1 < lines.count, isSeparator(lines[i + 1]) {
                flush()
                let header = cells(trimmed)
                var rows: [[String]] = []
                i += 2
                while i < lines.count {
                    let t = lines[i].trimmingCharacters(in: .whitespaces)
                    guard t.hasPrefix("|") else { break }
                    rows.append(cells(t))
                    i += 1
                }
                out.append(.table(header: header, rows: rows))
                continue
            }
            if let item = listItem(raw) {
                flush()
                var items = [item]
                i += 1
                while i < lines.count {
                    let line = lines[i]
                    let t = line.trimmingCharacters(in: .whitespaces)
                    if let next = listItem(line) {
                        items.append(next)
                    } else if t.isEmpty {
                        let following = lines[(i + 1)...].first { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
                        guard let following, listItem(following) != nil else { break }
                    } else if leading(line) >= 2, !t.hasPrefix("```"), !t.hasPrefix("|") {
                        items[items.count - 1].text += " " + t
                    } else {
                        break
                    }
                    i += 1
                }
                out.append(.list(items))
                continue
            }
            plain.append(raw)
            i += 1
        }
        flush()
        return out
    }

    static func leading(_ line: String) -> Int {
        line.prefix { $0 == " " || $0 == "\t" }.reduce(0) { $0 + ($1 == "\t" ? 2 : 1) }
    }

    static func listItem(_ line: String) -> MarkdownListItem? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard let r = trimmed.range(of: itemPattern, options: .regularExpression) else { return nil }
        let marker = trimmed[r].trimmingCharacters(in: .whitespaces)
        var text = String(trimmed[r.upperBound...])
        var checked: Bool?
        if let box = text.range(of: #"^\[([ xX])\](\s+|$)"#, options: .regularExpression) {
            checked = text[box].dropFirst().first != " "
            text = String(text[box.upperBound...])
        }
        return MarkdownListItem(indent: leading(line) / 2, marker: marker, checked: checked, text: text)
    }

    static func isSeparator(_ line: String) -> Bool {
        let t = line.trimmingCharacters(in: .whitespaces)
        return t.contains("-") && t.range(of: separatorPattern, options: .regularExpression) != nil
    }

    static func cells(_ row: String) -> [String] {
        var t = row.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("|") { t.removeFirst() }
        if t.hasSuffix("|") && !t.hasSuffix("\\|") { t.removeLast() }
        var cells: [String] = []
        var cell = ""
        var escaped = false
        for c in t {
            if escaped { cell.append(c); escaped = false; continue }
            if c == "\\" { escaped = true; continue }
            if c == "|" { cells.append(cell.trimmingCharacters(in: .whitespaces)); cell = ""; continue }
            cell.append(c)
        }
        cells.append(cell.trimmingCharacters(in: .whitespaces))
        return cells
    }
}

/// How wide a table's columns are drawn.
public enum TableColumns {
    /// The columns in `budget`: those narrower than an even share keep their width, the rest share what is left, but
    /// none narrower than `narrowest` (nor than it was). Columns that already fit keep their widths.
    public static func fit(_ natural: [CGFloat], into budget: CGFloat, narrowest: CGFloat) -> [CGFloat] {
        guard natural.reduce(0, +) > budget, !natural.isEmpty else { return natural }
        var remaining = budget
        var left = natural.count
        var cap = budget / CGFloat(left)
        for w in natural.sorted() {
            cap = remaining / CGFloat(left)
            if w > cap { break }
            remaining -= w
            left -= 1
        }
        return natural.map { min($0, max(cap, narrowest)) }
    }
}

/// What a Copy button puts on the pasteboard: Markdown as simple text, as the Mac's `PlainCopy` in KBCore. Lists keep
/// their dashes and numbers, a table becomes tab-separated rows (they paste into a spreadsheet as cells), and the
/// marks (`**`, `` ` ``, links) go.
public enum PlainCopy {
    public static func of(list items: [MarkdownListItem]) -> String {
        items.map { item in
            let mark = item.checked.map { $0 ? "[x]" : "[ ]" } ?? (item.ordered ? item.marker : "-")
            return String(repeating: "  ", count: item.indent) + mark + " " + inline(item.text)
        }
        .joined(separator: "\n")
    }

    public static func of(header: [String], rows: [[String]]) -> String {
        ([header] + rows).map { $0.map(inline).joined(separator: "\t") }.joined(separator: "\n")
    }

    /// The simple text of a list, table or code block; nil for plain lines, which have no button.
    public static func of(_ chunk: MarkdownChunk) -> String? {
        switch chunk {
        case .list(let items): return of(list: items)
        case .table(let header, let rows): return of(header: header, rows: rows)
        case .code(_, let text): return text
        case .lines: return nil
        }
    }

    /// One line without its marks: a link keeps its text, and its address when that differs.
    public static func inline(_ text: String) -> String {
        var s = text
        s = replace(s, #"\[([^\]]+)\]\(([^)\s]*)\)"#) { m in m[1] == m[2] || m[2].isEmpty ? m[1] : "\(m[1]) (\(m[2]))" }
        s = s.replacingOccurrences(of: #"`([^`]*)`"#, with: "$1", options: .regularExpression)
        s = s.replacingOccurrences(of: #"(\*\*|__|~~)(?=\S)(.+?)(?<=\S)\1"#, with: "$2", options: .regularExpression)
        s = s.replacingOccurrences(of: #"(?<![\w*])\*(?=\S)(.+?)(?<=\S)\*(?![\w*])"#, with: "$1", options: .regularExpression)
        s = s.replacingOccurrences(of: #"(?<![\w_])_(?=\S)(.+?)(?<=\S)_(?![\w_])"#, with: "$1", options: .regularExpression)
        return s
    }

    private static func replace(_ s: String, _ pattern: String, _ make: ([String]) -> String) -> String {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return s }
        let ns = s as NSString
        var out = ""
        var at = 0
        for m in re.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: at, length: m.range.location - at))
            let groups = (0..<m.numberOfRanges).map { i in
                m.range(at: i).location == NSNotFound ? "" : ns.substring(with: m.range(at: i))
            }
            out += make(groups)
            at = m.range.location + m.range.length
        }
        return out + ns.substring(from: at)
    }
}
