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

    // MARK: - The source-aware line scan (the live editor's seam)

    /// The classifier agrees with the parser on the kind, and says where
    /// the pieces sit: heading hashes as the marker, the trimmed title as
    /// the content, UTF-16 offsets on the untrimmed line.
    func testScanLocatesHeadingMarkerAndContent() {
        let scan = scanMarkdownLine("## Title")
        XCTAssertEqual(scan.kind, .heading(level: 2))
        XCTAssertEqual(scan.indent, 0..<0)
        XCTAssertEqual(scan.marker, 0..<2)
        XCTAssertEqual(scan.content, 3..<8)
        XCTAssertEqual(markdownLineSlice("## Title", scan.content!), "Title")
    }

    /// An indented heading keeps its indent outside the marker: the scan
    /// reports the whitespace run, then the hashes, then the content.
    func testScanKeepsIndentOutsideTheMarker() {
        let scan = scanMarkdownLine("  ### H")
        XCTAssertEqual(scan.kind, .heading(level: 3))
        XCTAssertEqual(scan.indent, 0..<2)
        XCTAssertEqual(scan.marker, 2..<5)
        XCTAssertEqual(scan.content, 6..<7)
        XCTAssertEqual(markdownLineSlice("  ### H", scan.content!), "H")
    }

    /// Unordered, ordered, and quote markers land on their syntax only —
    /// the marker character, the number plus closer, the `>` — and the
    /// content is the trimmed rest.
    func testScanLocatesListAndQuoteMarkers() {
        let dash = scanMarkdownLine("- item")
        XCTAssertEqual(dash.kind, .unorderedItem(marker: "-"))
        XCTAssertEqual(dash.marker, 0..<1)
        XCTAssertEqual(dash.content, 2..<6)
        XCTAssertEqual(markdownLineSlice("- item", dash.content!), "item")

        let ordered = scanMarkdownLine("12) x")
        XCTAssertEqual(ordered.kind, .orderedItem(number: 12))
        XCTAssertEqual(ordered.marker, 0..<3)
        XCTAssertEqual(ordered.content, 4..<5)
        XCTAssertEqual(markdownLineSlice("12) x", ordered.content!), "x")

        let tight = scanMarkdownLine(">more")
        XCTAssertEqual(tight.kind, .quote)
        XCTAssertEqual(tight.marker, 0..<1)
        XCTAssertEqual(tight.content, 1..<5)
        XCTAssertEqual(markdownLineSlice(">more", tight.content!), "more")

        let spaced = scanMarkdownLine("> quoted")
        XCTAssertEqual(spaced.content, 2..<8)
        XCTAssertEqual(markdownLineSlice("> quoted", spaced.content!), "quoted")
    }

    /// A rule's marker spans its whole syntax; a rule carries no content.
    func testScanRuleSpansItsWholeSyntax() {
        let rule = scanMarkdownLine("---")
        XCTAssertEqual(rule.kind, .rule)
        XCTAssertEqual(rule.marker, 0..<3)
        XCTAssertNil(rule.content)

        let spaced = scanMarkdownLine("- - -")
        XCTAssertEqual(spaced.kind, .rule)
        XCTAssertEqual(spaced.marker, 0..<5)
        XCTAssertNil(spaced.content)
    }

    /// Blank lines carry nothing at all — no indent, no marker, no content.
    func testScanBlankCarriesNothing() {
        for line in ["", "   ", "\t"] {
            let scan = scanMarkdownLine(line)
            XCTAssertEqual(scan.kind, .blank)
            XCTAssertNil(scan.indent)
            XCTAssertNil(scan.marker)
            XCTAssertNil(scan.content)
        }
    }

    /// A bare marker is an empty item with an empty content range where
    /// its content would sit; trailing spaces stay outside the content.
    func testScanBareMarkersAndTrailingSpaces() {
        let bare = scanMarkdownLine("-")
        XCTAssertEqual(bare.kind, .unorderedItem(marker: "-"))
        XCTAssertEqual(bare.content, 1..<1)
        XCTAssertEqual(markdownLineSlice("-", bare.content!), "")

        let trailing = scanMarkdownLine("- item  ")
        XCTAssertEqual(trailing.content, 2..<6)
        XCTAssertEqual(markdownLineSlice("- item  ", trailing.content!), "item")
    }

    /// Paragraph text is the whole trimmed line, marker-less — and a line
    /// that only looks like a marker (`-item`) is paragraph text with the
    /// marker included, exactly as the parser reports it.
    func testScanParagraphsCarryTheTrimmedLine() {
        let plain = scanMarkdownLine("hello")
        XCTAssertEqual(plain.kind, .paragraph)
        XCTAssertNil(plain.marker)
        XCTAssertEqual(plain.content, 0..<5)

        let lookalike = scanMarkdownLine("-item")
        XCTAssertEqual(lookalike.kind, .paragraph)
        XCTAssertEqual(lookalike.content, 0..<5)
        XCTAssertEqual(markdownLineSlice("-item", lookalike.content!), "-item")
    }

    /// The ranges are UTF-16 code units, not characters: an emoji counts
    /// two, and the content range still cuts the right slice.
    func testScanCountsUTF16Units() {
        let scan = scanMarkdownLine("- 🎉")
        XCTAssertEqual(scan.kind, .unorderedItem(marker: "-"))
        XCTAssertEqual(scan.marker, 0..<1)
        XCTAssertEqual(scan.content, 2..<4)
        XCTAssertEqual(markdownLineSlice("- 🎉", scan.content!), "🎉")
    }

    /// A lone `#` line and a seven-hash line stay paragraph text for the
    /// scanner too, content and all — the parser's degradation, mirrored.
    func testScanHeadingLookalikesStayParagraphs() {
        let tight = scanMarkdownLine("#Tight")
        XCTAssertEqual(tight.kind, .paragraph)
        XCTAssertEqual(markdownLineSlice("#Tight", tight.content!), "#Tight")

        let seven = scanMarkdownLine("#######")
        XCTAssertEqual(seven.kind, .paragraph)
        XCTAssertEqual(markdownLineSlice("#######", seven.content!), "#######")
    }

    /// The slice helper answers the empty string rather than trapping on a
    /// range past the line's end — an out-of-subset range degrades quietly.
    func testSliceDegradesQuietlyOnBadRanges() {
        XCTAssertEqual(markdownLineSlice("ab", 9..<9), "")
        XCTAssertEqual(markdownLineSlice("", 0..<0), "")
    }
}