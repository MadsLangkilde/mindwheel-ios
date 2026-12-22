import MindWheelCore
import SwiftUI
import UIKit

/// Copies `text`, and says so for a moment with a check.
struct CopyTextButton: View {
    let text: String
    var what = "text"
    @State private var copied = false

    var body: some View {
        Button {
            UIPasteboard.general.string = text
            copied = true
            Task { try? await Task.sleep(for: .seconds(1.5)); copied = false }
        } label: {
            Image(glyph: copied ? .check : .copy)
                .font(.caption)
                .foregroundStyle(copied ? Brand.done : Color.secondary)
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(copied ? "Copied" : "Copy the \(what) as simple text")
    }
}

/// A fenced code block: its language and a Copy button above the code, which wraps. The box is as tall as its text at
/// the width it gets, so the text never runs past its border.
struct CodeBlock: View {
    let language: String
    let code: String
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(language.isEmpty ? "code" : language).font(.caption).foregroundStyle(.secondary)
                Spacer(minLength: 8)
                Button {
                    UIPasteboard.general.string = code
                    copied = true
                    Task { try? await Task.sleep(for: .seconds(1.5)); copied = false }
                } label: {
                    Label(copied ? "Copied" : "Copy", glyph: copied ? .check : .copy).font(.caption)
                }
                .buttonStyle(.borderless)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            Divider()
            Text(verbatim: code)
                .font(.footnote.monospaced())
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
        }
        .fixedSize(horizontal: false, vertical: true)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.secondary.opacity(0.08)))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.secondary.opacity(0.15)))
    }
}

/// A Markdown table, as the Mac draws it: each column as wide as its longest cell up to a limit, so long cells wrap
/// inside their own column and every row is as tall as its tallest cell. When the columns don't fit the width, the
/// widest give way first so the table fits; only when even narrowed columns don't fit does it scroll sideways.
struct MarkdownTable: View {
    let header: [String]
    let rows: [[String]]
    @State private var available: CGFloat = 0

    private static let maxColumn: CGFloat = 220
    private static let minColumn: CGFloat = 36
    private static let narrowest: CGFloat = 64
    private static let cellPadding: CGFloat = 8

    var body: some View {
        let natural = columnWidths()
        let widths = available > 0
            ? TableColumns.fit(natural, into: available - CGFloat(natural.count) * Self.cellPadding * 2, narrowest: Self.narrowest)
            : natural
        ScrollView(.horizontal, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 0) {
                row(header, widths: widths, bold: true)
                    .background(Color.secondary.opacity(0.08))
                ForEach(Array(rows.enumerated()), id: \.offset) { i, r in
                    Divider()
                    row(r, widths: widths, bold: false)
                        .background(i % 2 == 1 ? Color.secondary.opacity(0.03) : .clear)
                }
            }
            .fixedSize(horizontal: true, vertical: true)
        }
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { available = $0 }
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.secondary.opacity(0.05)))
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.secondary.opacity(0.15)))
    }

    private func row(_ cells: [String], widths: [CGFloat], bold: Bool) -> some View {
        HStack(alignment: .top, spacing: 0) {
            ForEach(0..<widths.count, id: \.self) { i in
                Text(MarkdownText.inline(i < cells.count ? cells[i] : ""))
                    .font(bold ? .subheadline.weight(.semibold) : .subheadline)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(width: widths[i], alignment: .topLeading)
                    .padding(.horizontal, Self.cellPadding)
                    .padding(.vertical, 6)
            }
        }
    }

    /// Measured in the subheadline font: the longest cell (or header) per column, between the limits.
    private func columnWidths() -> [CGFloat] {
        let regular = UIFont.preferredFont(forTextStyle: .subheadline)
        let bold = UIFont.systemFont(ofSize: regular.pointSize, weight: .semibold)
        func width(_ s: String, _ font: UIFont) -> CGFloat {
            String(MarkdownText.inline(s).characters).components(separatedBy: "\n")
                .map { ($0 as NSString).size(withAttributes: [.font: font]).width }
                .max() ?? 0
        }
        let count = max(header.count, rows.map(\.count).max() ?? 0)
        return (0..<count).map { i in
            var w = i < header.count ? width(header[i], bold) : 0
            for r in rows where i < r.count { w = max(w, width(r[i], regular)) }
            return min(max(ceil(w) + 2, Self.minColumn), Self.maxColumn)
        }
    }

}
