import XCTest
import TomKit
@testable import TomKitUI

/// The presentation plan's contract: what the editor may conceal, style,
/// and decorate — pinned as values, over the original source. The rules
/// under test are the plan's: concealments are verified delimiters only,
/// never prose, whitespace, or a newline; unverified syntax degrades the
/// line to editable source; block chrome survives an inline bail; and
/// UTF-16 ranges convert the parser's UTF-8 columns honestly.
final class MarkdownLivePresentationTests: XCTestCase {
    /// Bold prose: the run carries the style, the asterisks are concealed,
    /// and nothing else on the line moves.
    func testBoldParagraphStylesAndConcealsDelimiters() {
        let plan = MarkdownLivePresentation.plan(for: "hello **world**")
        XCTAssertEqual(plan.count, 1)
        let line = plan[0]
        XCTAssertEqual(line.styles, [MarkdownLiveStyle(range: NSRange(location: 8, length: 5), bold: true)])
        XCTAssertEqual(line.concealments, [NSRange(location: 6, length: 2), NSRange(location: 13, length: 2)])
        XCTAssertEqual(line.concealmentStyle, .shrink)
        XCTAssertNil(line.decoration)
    }

    /// Concealments are delimiters, full stop: every concealed character
    /// is syntax, and no prose character falls inside a conceal range.
    func testConcealmentsNeverSwallowProse() {
        let source = "the **bold** part"
        let line = MarkdownLivePresentation.plan(for: source)[0]
        let characters = Array(source)
        for range in line.concealments {
            for index in range.location..<(range.location + range.length) {
                XCTAssertTrue("*_~`".contains(characters[index]), "concealed a non-delimiter at \(index)")
            }
        }
        XCTAssertEqual(line.concealments, [NSRange(location: 4, length: 2), NSRange(location: 10, length: 2)])
    }

    /// A newline is never concealed — a concealed newline would eat the
    /// line break the editor's layout lives on.
    func testNewlinesAreNeverConcealed() {
        let source = "**a**\n*b*\nlast"
        let plan = MarkdownLivePresentation.plan(for: source)
        let newlines = source.enumerated().compactMap { (offset, character) -> Int? in
            character == "\n" ? offset : nil
        }
        XCTAssertEqual(newlines.count, 2)
        for line in plan {
            for range in line.concealments {
                for newline in newlines {
                    XCTAssertFalse(
                        range.location <= newline && newline < range.location + range.length,
                        "a conceal range swallowed the newline at \(newline)"
                    )
                }
            }
        }
    }

    /// An image is outside the subset: its `![` and `](url)` fail the
    /// grammar, and the whole line degrades to honest source.
    func testImageDegradesLineToSource() {
        let line = MarkdownLivePresentation.plan(for: "![img](url)")[0]
        XCTAssertEqual(line.kind, .paragraph)
        XCTAssertTrue(line.styles.isEmpty)
        XCTAssertTrue(line.concealments.isEmpty)
    }

    /// A titled link carries whitespace inside its closer — the grammar
    /// rejects it, and the line degrades.
    func testTitledLinkDegradesLineToSource() {
        let line = MarkdownLivePresentation.plan(for: "[t](url \"title\")")[0]
        XCTAssertTrue(line.styles.isEmpty)
        XCTAssertTrue(line.concealments.isEmpty)
    }

    /// A plain link: the label is styled as a link, the brackets and the
    /// target are concealed — the reader sees a label, the editor keeps
    /// the syntax.
    func testLinkStylesLabelAndConcealsSyntax() {
        let line = MarkdownLivePresentation.plan(for: "[TOM](https://tom.app)")[0]
        XCTAssertEqual(line.styles, [MarkdownLiveStyle(range: NSRange(location: 1, length: 3), link: true)])
        XCTAssertEqual(line.concealments, [
            NSRange(location: 0, length: 1),
            NSRange(location: 4, length: 18),
        ])
    }

    /// A heading keeps its level for the font choice, conceals its hashes,
    /// and decorates nothing.
    func testHeadingConcealsHashesAndKeepsLevel() {
        let line = MarkdownLivePresentation.plan(for: "## Title")[0]
        XCTAssertEqual(line.kind, .heading(level: 2))
        XCTAssertEqual(line.headingLevel, 2)
        XCTAssertEqual(line.concealments, [NSRange(location: 0, length: 2)])
        XCTAssertTrue(line.styles.isEmpty)
        XCTAssertNil(line.decoration)
    }

    /// An unordered item: the marker keeps its width under a clear
    /// foreground (the bullet draws over it), content hangs, the bullet
    /// is the decoration.
    func testUnorderedItemBulletsAndHangsContent() {
        let line = MarkdownLivePresentation.plan(for: "- item")[0]
        XCTAssertEqual(line.kind, .unorderedItem(marker: "-"))
        XCTAssertEqual(line.decoration, .bullet)
        XCTAssertEqual(line.concealments, [NSRange(location: 0, length: 1)])
        XCTAssertEqual(line.concealmentStyle, .keepWidth)
        XCTAssertEqual(line.hangingPrefix, NSRange(location: 0, length: 2))
    }

    /// An ordered item keeps its numeral visible (secondary ink) and hangs
    /// wrapped content under the content, not the number. Nothing is
    /// concealed on the marker.
    func testOrderedItemKeepsNumeralSecondaryAndHangs() {
        let line = MarkdownLivePresentation.plan(for: "12) x")[0]
        XCTAssertEqual(line.kind, .orderedItem(number: 12))
        XCTAssertEqual(line.secondaryRanges, [NSRange(location: 0, length: 3)])
        XCTAssertEqual(line.hangingPrefix, NSRange(location: 0, length: 4))
        XCTAssertTrue(line.concealments.isEmpty)
    }

    /// A quote conceals its `>`, paints its content secondary, and insets
    /// the whole line 14pt — the read view's padding, mirrored.
    func testQuoteInsetsAndMarksSecondary() {
        let line = MarkdownLivePresentation.plan(for: "> quote")[0]
        XCTAssertEqual(line.kind, .quote)
        XCTAssertEqual(line.concealments, [NSRange(location: 0, length: 1)])
        XCTAssertEqual(line.concealmentStyle, .shrink)
        XCTAssertEqual(line.secondaryRanges, [NSRange(location: 2, length: 5)])
        XCTAssertEqual(line.inset, 14)
    }

    /// A rule conceals its whole syntax at natural width and draws the
    /// rule over the line.
    func testRuleConcealsWholeSyntaxAndDecorates() {
        let line = MarkdownLivePresentation.plan(for: "---")[0]
        XCTAssertEqual(line.kind, .rule)
        XCTAssertEqual(line.concealments, [NSRange(location: 0, length: 3)])
        XCTAssertEqual(line.concealmentStyle, .keepWidth)
        XCTAssertEqual(line.decoration, .rule)
    }

    /// A blank line carries nothing at all.
    func testBlankLineCarriesNothing() {
        let line = MarkdownLivePresentation.plan(for: "   ")[0]
        XCTAssertEqual(line.kind, .blank)
        XCTAssertTrue(line.styles.isEmpty)
        XCTAssertTrue(line.concealments.isEmpty)
        XCTAssertNil(line.decoration)
    }

    /// Nested markup composes: the inner run is bold *and* italic, the
    /// outer runs bold, and every concealment is still a delimiter.
    func testNestedMarkupComposesStyles() {
        let line = MarkdownLivePresentation.plan(for: "**a *b* c**")[0]
        XCTAssertEqual(line.styles.count, 3)
        XCTAssertTrue(line.styles.allSatisfy(\.bold))
        XCTAssertTrue(line.styles.contains(where: { $0.italic }))
        let inner = line.styles.first(where: { $0.italic })
        XCTAssertEqual(inner?.range, NSRange(location: 5, length: 1))
        XCTAssertEqual(line.concealments.count, 4)
        let characters = Array("**a *b* c**")
        for range in line.concealments {
            for index in range.location..<(range.location + range.length) {
                XCTAssertTrue("*_~`".contains(characters[index]), "concealed a non-delimiter at \(index)")
            }
        }
    }

    /// The parser's columns are UTF-8 bytes; the plan's ranges are UTF-16.
    /// An emoji's four UTF-8 bytes are two UTF-16 units — the conversion
    /// has to be honest or the style lands on the wrong characters.
    func testEmojiRunsConvertUtf8ToUtf16() {
        let line = MarkdownLivePresentation.plan(for: "**🎉**")[0]
        XCTAssertEqual(line.styles, [MarkdownLiveStyle(range: NSRange(location: 2, length: 2), bold: true)])
        XCTAssertEqual(line.concealments, [NSRange(location: 0, length: 2), NSRange(location: 4, length: 2)])
    }

    /// An escaped delimiter the parser left literal stays source: the run
    /// covers it, no gap appears, nothing is concealed.
    func testEscapesStayLiteralSource() {
        let line = MarkdownLivePresentation.plan(for: "\\*escape\\*")[0]
        XCTAssertTrue(line.styles.isEmpty)
        XCTAssertTrue(line.concealments.isEmpty)
    }

    /// An intraword underscore is not emphasis — the run covers the whole
    /// word, and the line stays source.
    func testIntrawordUnderscoreStaysSource() {
        let line = MarkdownLivePresentation.plan(for: "snake_case_word")[0]
        XCTAssertTrue(line.styles.isEmpty)
        XCTAssertTrue(line.concealments.isEmpty)
    }

    /// Strikethrough and inline code ride the same verified path.
    func testStrikethroughAndCodeStyles() {
        let line = MarkdownLivePresentation.plan(for: "~~gone~~ and `code`")[0]
        let strike = line.styles.first(where: \.strike)
        let code = line.styles.first(where: \.code)
        XCTAssertEqual(strike?.range, NSRange(location: 2, length: 4))
        XCTAssertEqual(code?.range, NSRange(location: 14, length: 4))
    }

    /// Multi-line sources assign absolute ranges per line: line two's
    /// ranges sit past line one's length, newline included.
    func testMultiLineSourceAssignsAbsoluteRangesPerLine() {
        let plan = MarkdownLivePresentation.plan(for: "a\n**b**")
        XCTAssertEqual(plan.count, 2)
        XCTAssertEqual(plan[0].range, NSRange(location: 0, length: 2))
        XCTAssertEqual(plan[0].kind, .paragraph)
        XCTAssertEqual(plan[1].range, NSRange(location: 2, length: 5))
        XCTAssertEqual(plan[1].styles, [MarkdownLiveStyle(range: NSRange(location: 4, length: 1), bold: true)])
        XCTAssertEqual(plan[1].concealments, [NSRange(location: 2, length: 2), NSRange(location: 5, length: 2)])
    }

    /// Block chrome survives an inline bail: the list item still bullets
    /// and hangs, but its unverified image content stays source.
    func testBlockChromeSurvivesInlineBail() {
        let line = MarkdownLivePresentation.plan(for: "- ![img](x)")[0]
        XCTAssertEqual(line.kind, .unorderedItem(marker: "-"))
        XCTAssertEqual(line.decoration, .bullet)
        XCTAssertEqual(line.hangingPrefix, NSRange(location: 0, length: 2))
        XCTAssertEqual(line.concealments, [NSRange(location: 0, length: 1)])
        XCTAssertTrue(line.styles.isEmpty)
    }

    /// The plan is pure over its input — the editor caches it per distinct
    /// source, so the same source must always answer the same plan.
    func testPlanIsPure() {
        let source = "- **ship** the release\n> nice\n"
        XCTAssertEqual(MarkdownLivePresentation.plan(for: source), MarkdownLivePresentation.plan(for: source))
    }

    /// The empty source plans one empty line — the editor's caret still
    /// has a line to stand on.
    func testEmptySourcePlansOneEmptyLine() {
        let plan = MarkdownLivePresentation.plan(for: "")
        XCTAssertEqual(plan.count, 1)
        XCTAssertEqual(plan[0].range, NSRange(location: 0, length: 0))
        XCTAssertEqual(plan[0].kind, .blank)
    }

    /// A trailing newline gets its own (empty) line, so the caret after
    /// the last break has a line to stand on too.
    func testTrailingNewlineGetsItsOwnLine() {
        let plan = MarkdownLivePresentation.plan(for: "a\n")
        XCTAssertEqual(plan.count, 2)
        XCTAssertEqual(plan[0].range, NSRange(location: 0, length: 2))
        XCTAssertEqual(plan[1].range, NSRange(location: 2, length: 0))
    }

    /// The delimiter grammar, pinned directly: the subset's syntax passes,
    /// everything else fails — images, titled links, HTML, prose.
    func testVerifiedDelimiterGrammar() {
        for gap in ["**", "*", "~~", "`", "``", "_", "[", "](url)", "]()", "](https://tom.app)"] {
            XCTAssertTrue(MarkdownLivePresentation.verifiedDelimiter(gap), "\(gap) should verify")
        }
        for gap in ["![img](url)", "](url \"title\")", "<b>", "a", " ", "(*", "]*", "]("] {
            XCTAssertFalse(MarkdownLivePresentation.verifiedDelimiter(gap), "\(gap) should fail")
        }
    }
}