import XCTest

@testable import TomKit

// The bounded markdown subset the meeting notes render with (spec §5):
// ATX headings, `-`/`*`/`+` and `1.`-style lists, `>` quotes, `---`-style
// rules, and paragraphs. The parser is views-free and pure, so every
// contract here is a value comparison — and the degradation cases (a
// table, a fenced block, a stray hash) pin the review-focus promise that
// outside-subset input becomes paragraph *text*: nothing drops, nothing
// reorders, nothing panics.

final class MarkdownTests: XCTestCase {
    /// Headings parse at every level the subset allows, one through six.
    func testAtxHeadingsParseAtEveryLevel() {
        for level in 1...6 {
            let blocks = parseMarkdownBlocks(String(repeating: "#", count: level) + " Title")
            XCTAssertEqual(blocks, [.heading(level: level, inline: "Title")])
        }
    }

    /// A `#` with no space after it, or seven hashes, is not a heading —
    /// both degrade to paragraph text, markers and all.
    func testHeadingLookalikesDegradeToParagraphText() {
        XCTAssertEqual(parseMarkdownBlocks("#Tight"), [.paragraph(inline: "#Tight")])
        XCTAssertEqual(parseMarkdownBlocks("#######"), [.paragraph(inline: "#######")])
    }

    /// The three unordered markers each open an item, and consecutive
    /// markers group as separate items — one block per line, in order.
    func testUnorderedListMarkersDashStarPlus() {
        XCTAssertEqual(
            parseMarkdownBlocks("- ship\n* write\n+ test"),
            [
                .unorderedItem(inline: "ship"),
                .unorderedItem(inline: "write"),
                .unorderedItem(inline: "test"),
            ]
        )
    }

    /// Ordered items keep their number, and both the `.` and `)`
    /// closers open an item.
    func testOrderedListKeepsItsNumber() {
        XCTAssertEqual(
            parseMarkdownBlocks("1. one\n2) two\n10. ten"),
            [
                .orderedItem(number: 1, inline: "one"),
                .orderedItem(number: 2, inline: "two"),
                .orderedItem(number: 10, inline: "ten"),
            ]
        )
    }

    /// A bare marker is an empty item, not a dropped line.
    func testBareMarkersBecomeEmptyItems() {
        XCTAssertEqual(
            parseMarkdownBlocks("-\n1."),
            [.unorderedItem(inline: ""), .orderedItem(number: 1, inline: "")]
        )
    }

    /// Text after a list item is a paragraph of its own — the list does
    /// not swallow what follows it.
    func testTextAfterAListItemStartsItsOwnParagraph() {
        XCTAssertEqual(
            parseMarkdownBlocks("- item\ntail text"),
            [.unorderedItem(inline: "item"), .paragraph(inline: "tail text")]
        )
    }

    /// Blockquote lines, with or without the space after `>`.
    func testQuoteLines() {
        XCTAssertEqual(
            parseMarkdownBlocks("> quoted\n>more"),
            [.quote(inline: "quoted"), .quote(inline: "more")]
        )
    }

    /// Thematic breaks in each spelling the subset allows, ending a
    /// paragraph and starting none.
    func testThematicBreaks() {
        XCTAssertEqual(
            parseMarkdownBlocks("before\n---\nafter"),
            [.paragraph(inline: "before"), .rule, .paragraph(inline: "after")]
        )
        XCTAssertEqual(parseMarkdownBlocks("***"), [.rule])
        XCTAssertEqual(parseMarkdownBlocks("- - -"), [.rule])
    }

    /// A blank line separates two paragraphs; one line is a paragraph.
    func testBlankLinesSeparateParagraphs() {
        XCTAssertEqual(
            parseMarkdownBlocks("first\n\nsecond"),
            [.paragraph(inline: "first"), .paragraph(inline: "second")]
        )
    }

    /// Consecutive text lines merge into one paragraph, newline-joined —
    /// the blank line, not the line break, is what separates.
    func testConsecutiveTextLinesMergeIntoOneParagraph() {
        XCTAssertEqual(
            parseMarkdownBlocks("first\nsecond"),
            [.paragraph(inline: "first\nsecond")]
        )
    }

    /// Outside the subset — a table, a fenced code block — every line
    /// survives as paragraph text, in order.
    func testMalformedMarkdownDegradesToParagraphText() {
        XCTAssertEqual(
            parseMarkdownBlocks("| a | b |\n| - | - |\n| 1 | 2 |"),
            [.paragraph(inline: "| a | b |\n| - | - |\n| 1 | 2 |")]
        )
        XCTAssertEqual(
            parseMarkdownBlocks("```\ncode\n```"),
            [.paragraph(inline: "```\ncode\n```")]
        )
    }

    /// The whole promise in one document: heading, list, quote, rule, and
    /// closing text, every block present and in order.
    func testMixedDocumentKeepsEveryBlockInOrder() {
        let text = """
        # Plan

        - roses idea
        > a quote
        ---
        closing words
        """
        XCTAssertEqual(
            parseMarkdownBlocks(text),
            [
                .heading(level: 1, inline: "Plan"),
                .unorderedItem(inline: "roses idea"),
                .quote(inline: "a quote"),
                .rule,
                .paragraph(inline: "closing words"),
            ]
        )
    }

    /// Empty and whitespace-only input yield no blocks.
    func testEmptyInputYieldsNoBlocks() {
        XCTAssertEqual(parseMarkdownBlocks(""), [])
        XCTAssertEqual(parseMarkdownBlocks("   \n\n  "), [])
    }

    /// Inline content stays raw — bold, italic, code, links and
    /// strikethrough are the renderer's business (`AttributedString`),
    /// never the block parser's.
    func testInlineMarkdownStaysRaw() {
        XCTAssertEqual(
            parseMarkdownBlocks("- **bold** and *it* and `code` and [link](url)"),
            [.unorderedItem(inline: "**bold** and *it* and `code` and [link](url)")]
        )
        XCTAssertEqual(
            parseMarkdownBlocks("# **Heavy**"),
            [.heading(level: 1, inline: "**Heavy**")]
        )
    }

    /// Indented markers still open items — the subset has no nesting, and
    /// a leading indent is not a reason to drop the line's meaning.
    func testIndentedMarkersStillParse() {
        XCTAssertEqual(
            parseMarkdownBlocks("  - indented"),
            [.unorderedItem(inline: "indented")]
        )
    }
}