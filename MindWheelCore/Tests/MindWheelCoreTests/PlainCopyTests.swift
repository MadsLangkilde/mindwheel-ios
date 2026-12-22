import MindWheelCore
import XCTest

final class PlainCopyTests: XCTestCase {
    func testAListKeepsItsMarkersWithoutTheMarks() {
        let md = """
        **Change from Error to Warning**

        1. **Door** must be `open`
        2. See [the guide](https://x.dk/g) and [https://y.dk](https://y.dk)
           - a _nested_ point
        - [x] done
        - [ ] ~~to do~~ __later__
        """
        let chunks = MarkdownChunks.parse(md)
        XCTAssertEqual(chunks.count, 2)
        XCTAssertEqual(chunks[0], .lines([MarkdownLine(.text, "**Change from Error to Warning**")]))
        XCTAssertEqual(PlainCopy.of(chunks[1]), """
        1. Door must be open
        2. See the guide (https://x.dk/g) and https://y.dk
          - a nested point
        [x] done
        [ ] to do later
        """)
    }

    func testATableBecomesTabSeparatedRows() {
        let md = """
        Codes:

        | Code | Text |
        |---|:---:|
        | 12 | **Not enough** paper |
        | 13 | a \\| b |

        After.
        """
        let chunks = MarkdownChunks.parse(md)
        XCTAssertEqual(chunks.count, 3)
        guard case .table(let header, let rows) = chunks[1] else { return XCTFail("no table") }
        XCTAssertEqual(header, ["Code", "Text"])
        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(PlainCopy.of(chunks[1]), "Code\tText\n12\tNot enough paper\n13\ta | b")
        XCTAssertEqual(chunks[2], .lines([MarkdownLine(.text, "After.")]))
    }

    func testCodeStaysAsWritten() {
        let chunks = MarkdownChunks.parse("Run:\n```text\na **b**\n  - c\n```\nDone")
        XCTAssertEqual(chunks, [
            .lines([MarkdownLine(.text, "Run:")]),
            .code(language: "text", text: "a **b**\n  - c"),
            .lines([MarkdownLine(.text, "Done")]),
        ])
        XCTAssertEqual(PlainCopy.of(chunks[1]), "a **b**\n  - c")
    }

    func testWordsWithUnderscoresAndProductsStay() {
        XCTAssertEqual(PlainCopy.inline("snake_case_name and 2*3*4"), "snake_case_name and 2*3*4")
        XCTAssertEqual(PlainCopy.inline("*italic* and _also_"), "italic and also")
    }

    func testAListStaysOneAcrossBlankLinesAndWrappedLines() {
        let md = "- one\n  goes on\n\n- two\n\nNot a list"
        let chunks = MarkdownChunks.parse(md)
        XCTAssertEqual(chunks.count, 2)
        XCTAssertEqual(PlainCopy.of(chunks[0]), "- one goes on\n- two")
        XCTAssertEqual(chunks[1], .lines([MarkdownLine(.text, "Not a list")]))
    }

    func testPipesWithoutASeparatorAreNoTable() {
        XCTAssertEqual(MarkdownChunks.parse("| not | a table"), [.lines([MarkdownLine(.text, "| not | a table")])])
    }

    func testTableColumnsFitByNarrowingTheWidest() {
        XCTAssertEqual(TableColumns.fit([40, 100, 220], into: 400, narrowest: 64), [40, 100, 220])
        XCTAssertEqual(TableColumns.fit([40, 100, 220], into: 280, narrowest: 64), [40, 100, 140])
        XCTAssertEqual(TableColumns.fit([40, 200, 220], into: 280, narrowest: 64), [40, 120, 120])
        XCTAssertEqual(TableColumns.fit([200, 200, 200], into: 120, narrowest: 64), [64, 64, 64])
    }
}
