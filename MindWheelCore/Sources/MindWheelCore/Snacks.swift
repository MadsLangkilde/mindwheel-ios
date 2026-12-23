import Foundation

/// How long a snackbar stays before it goes by itself: long enough to read what it shows (two lines, or all of it once
/// `expanded`), longer for an error or one with something to tap, and never for good.
public enum SnackTiming {
    public static func millis(text: String, error: Bool, hasAction: Bool, expanded: Bool = false) -> Int {
        let base = hasAction ? 10_000 : error ? 7_000 : 4_500
        let shown = expanded ? text.count : min(text.count, SnackText.twoLines)
        let reading = (shown / 30) * 1_000
        return min(base + reading, expanded ? 20_000 : 14_000)
    }

    public static func seconds(text: String, error: Bool, hasAction: Bool, expanded: Bool = false) -> TimeInterval {
        TimeInterval(millis(text: text, error: error, hasAction: hasAction, expanded: expanded)) / 1000
    }
}

/// What a snackbar says: two lines at most, the rest on a tap.
public enum SnackText {
    /// About what two lines of a snackbar hold on a narrow phone.
    public static let twoLines = 110

    /// Whether `text` is likely more than two lines, so a tap shows the rest.
    public static func isLong(_ text: String) -> Bool {
        text.count > twoLines || text.filter { $0 == "\n" }.count >= 2
    }
}
