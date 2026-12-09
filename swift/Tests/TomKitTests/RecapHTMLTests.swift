import XCTest

@testable import TomKit

/// The email body's HTML projection (plan 2026-12-09-recap-html-email):
/// exact-output pins for every block and inline kind, the escaping and
/// degradation rules, block separation at mixed boundaries — and the drift
/// guard: the plain projection's own test inputs run through both
/// projections here, so the two cannot drift from each other or from the
/// parser. The draft's body carrying the HTML is pinned in
/// `RecapDraftTests`; Copy Recap's pasteboard content stays `recapBody`.
final class RecapHTMLTests: XCTestCase {
    /// One field's projection through both seams: `recapBody`'s heading +
    /// plain text, and `recapHTML`'s `<h2>` + fragment. Every case below is
    /// an input the plain projection's suite already pins — the same bytes
    /// through the same tokenizer, two renderings.
    private func assertBothProjections(
        _ input: String, plain: String, html: String,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        XCTAssertEqual(
            recapBody(roses: input, thorns: "", helpNeeded: ""),
            "Roses\n" + plain, file: file, line: line
        )
        XCTAssertEqual(
            recapHTML(roses: input, thorns: "", helpNeeded: ""),
            "<h2>Roses</h2>\n" + html, file: file, line: line
        )
    }

    // MARK: The drift guard — the plain suite's inputs, both renderings

    func testLinksRenderAsAnchorsInHTMLAndKeepTheirTextAndUrlInPlain() {
        assertBothProjections(
            "[win](https://x)", plain: "win (https://x)",
            html: "<p><a href=\"https://x\">win</a></p>"
        )
        // The empty-display and empty-target degradations mirror: the URL
        // alone and the text alone, in both renderings.
        assertBothProjections(
            "[](https://x)", plain: "https://x",
            html: "<p>https://x</p>"
        )
        assertBothProjections(
            "[win]()", plain: "win",
            html: "<p>win</p>"
        )
        // The URL's `*` is not emphasis — the href carries it verbatim.
        assertBothProjections(
            "[docs](https://example.com/a*b)", plain: "docs (https://example.com/a*b)",
            html: "<p><a href=\"https://example.com/a*b\">docs</a></p>"
        )
        // A target with parens of its own stays whole.
        assertBothProjections(
            "*see [docs](https://example.com/a(b)*c)*", plain: "see docs (https://example.com/a(b)*c)",
            html: "<p><em>see <a href=\"https://example.com/a(b)*c\">docs</a></em></p>"
        )
        // The ampersand in a target survives as an entity — in the href.
        assertBothProjections(
            "[t](https://x?a=1&b=2)", plain: "t (https://x?a=1&b=2)",
            html: "<p><a href=\"https://x?a=1&amp;b=2\">t</a></p>"
        )
    }

    func testEmphasisAndCodeRenderAsTagsInHTMLAndStripInPlain() {
        assertBothProjections(
            "**bold**, *italic*, and `code`", plain: "bold, italic, and code",
            html: "<p><strong>bold</strong>, <em>italic</em>, and <code>code</code></p>"
        )
        // The underscore delimiters render the same shapes.
        assertBothProjections(
            "__bold__ and _em_", plain: "bold and em",
            html: "<p><strong>bold</strong> and <em>em</em></p>"
        )
        // The code span's `*` is verbatim — the tags wrap, the content survives.
        assertBothProjections(
            "`2 * 3`", plain: "2 * 3",
            html: "<p><code>2 * 3</code></p>"
        )
        // A link's display inherits the surrounding emphasis.
        assertBothProjections(
            "*see [docs](https://example.com/a*b)*", plain: "see docs (https://example.com/a*b)",
            html: "<p><em>see <a href=\"https://example.com/a*b\">docs</a></em></p>"
        )
        // The closer never hides inside a link target or a code span.
        assertBothProjections(
            "*see `2 * 3`*", plain: "see 2 * 3",
            html: "<p><em>see <code>2 * 3</code></em></p>"
        )
    }

    func testEmphasisPairingRendersTheSameSpansInBothProjections() {
        // Nested pairs: the tags nest the way the plain projection strips.
        assertBothProjections(
            "**outer *inner***", plain: "outer inner",
            html: "<p><strong>outer <em>inner</em></strong></p>"
        )
        assertBothProjections(
            "*outer **inner***", plain: "outer inner",
            html: "<p><em>outer </em><strong><em>inner</em></strong></p>"
        )
        // A shared `***` opener can close bold or italic first; whichever
        // spends first, both delimiters strip in plain and tag in HTML.
        assertBothProjections(
            "***both** italic*", plain: "both italic",
            html: "<p><strong><em>both</em> italic</strong></p>"
        )
        assertBothProjections(
            "***both* bold**", plain: "both bold",
            html: "<p><strong><em>both</em></strong><em> bold</em></p>"
        )
        // The lone space-flanked star is text in both — the bold still strips.
        assertBothProjections(
            "**2 * 3**", plain: "2 * 3",
            html: "<p><strong>2 * 3</strong></p>"
        )
        // Unspent delimiters stay text in both renderings.
        assertBothProjections(
            "***bold**", plain: "*bold",
            html: "<p>*<strong>bold</strong></p>"
        )
        assertBothProjections(
            "**bold*", plain: "**bold*",
            html: "<p>**bold*</p>"
        )
    }

    func testBlockKindsRenderAsTheirElements() {
        assertBothProjections(
            "> quoted", plain: "quoted",
            html: "<blockquote>quoted</blockquote>"
        )
        assertBothProjections(
            "1. first\n- bullet", plain: "1. first\n- bullet",
            html: "<ol>\n<li>first</li>\n</ol>\n<ul>\n<li>bullet</li>\n</ul>"
        )
        // Alternate markers reach the same list cases; HTML renders the
        // canonical shapes.
        assertBothProjections(
            "+ bullet", plain: "- bullet",
            html: "<ul>\n<li>bullet</li>\n</ul>"
        )
        assertBothProjections(
            "1) first", plain: "1. first",
            html: "<ol>\n<li>first</li>\n</ol>"
        )
        assertBothProjections(
            "---", plain: "---",
            html: "<hr>"
        )
        assertBothProjections(
            "We shipped the recap draft today",
            plain: "We shipped the recap draft today",
            html: "<p>We shipped the recap draft today</p>"
        )
    }

    func testEscapingSurvivesAsEntities() {
        assertBothProjections(
            "A & B < C > D", plain: "A & B < C > D",
            html: "<p>A &amp; B &lt; C &gt; D</p>"
        )
        // The escape rides the text and the attribute alike.
        assertBothProjections(
            "[a & b](https://x?a=1&b=2)", plain: "a & b (https://x?a=1&b=2)",
            html: "<p><a href=\"https://x?a=1&amp;b=2\">a &amp; b</a></p>"
        )
    }

    func testOutsideSubsetInputDegradesToEscapedParagraphText() {
        // The subset has no fenced code: the fence survives as text, the
        // same degradation a table row takes.
        assertBothProjections(
            "```\nlet x = 1\n```", plain: "```\nlet x = 1\n```",
            html: "<p>```\nlet x = 1\n```</p>"
        )
        assertBothProjections(
            "| a | b |", plain: "| a | b |",
            html: "<p>| a | b |</p>"
        )
    }

    // MARK: The HTML projection's own rules

    func testFieldHeadingsPinToH2AndEmptySectionsOmit() {
        XCTAssertEqual(
            recapHTML(roses: "- a", thorns: "  \n", helpNeeded: "- c"),
            """
            <h2>Roses</h2>
            <ul>
            <li>a</li>
            </ul>
            <h2>Help Needed</h2>
            <ul>
            <li>c</li>
            </ul>
            """
        )
        // All three blank: the fragment is empty (the draft's nil gate is
        // `makeRecapDraft`'s; the projection's own answer is no sections).
        XCTAssertEqual(recapHTML(roses: "", thorns: "", helpNeeded: ""), "")
    }

    func testTheWriterHeadingBlocksRenderAtTheirOwnLevel() {
        // TOM's field headings pin to `<h2>` everywhere; the writer's own
        // heading blocks render at the level they wrote — the two never
        // collide, and the writer's structure survives.
        XCTAssertEqual(
            recapHTML(roses: "# Top\n## Mid\n### Deep", thorns: "", helpNeeded: ""),
            """
            <h2>Roses</h2>
            <h1>Top</h1>
            <h2>Mid</h2>
            <h3>Deep</h3>
            """
        )
    }

    func testConsecutiveListItemsGroupIntoOneList() {
        XCTAssertEqual(
            recapHTML(roses: "- a\n- b\n- c", thorns: "", helpNeeded: ""),
            """
            <h2>Roses</h2>
            <ul>
            <li>a</li>
            <li>b</li>
            <li>c</li>
            </ul>
            """
        )
        XCTAssertEqual(
            recapHTML(roses: "1. a\n2. b", thorns: "", helpNeeded: ""),
            """
            <h2>Roses</h2>
            <ol>
            <li>a</li>
            <li>b</li>
            </ol>
            """
        )
    }

    func testBlockSeparationSurvivesAtMixedBoundaries() {
        // The finding-2 lesson, carried over structurally: every block
        // emits its own element, so no two adjacent blocks can merge. Two
        // paragraph blocks side by side can only have come from a blank
        // line — the writer's paragraph break renders as two `<p>`s; a
        // merged pair of lines stays one paragraph.
        XCTAssertEqual(
            recapHTML(roses: "First\n\nSecond", thorns: "", helpNeeded: ""),
            "<h2>Roses</h2>\n<p>First</p>\n<p>Second</p>"
        )
        XCTAssertEqual(
            recapHTML(roses: "a\nb", thorns: "", helpNeeded: ""),
            "<h2>Roses</h2>\n<p>a\nb</p>"
        )
        // A paragraph break beside a list, a quote, and a rule: each side
        // keeps its own element.
        XCTAssertEqual(
            recapHTML(roses: "prose\n\n- item\n\n> quote\n\n---", thorns: "", helpNeeded: ""),
            """
            <h2>Roses</h2>
            <p>prose</p>
            <ul>
            <li>item</li>
            </ul>
            <blockquote>quote</blockquote>
            <hr>
            """
        )
    }
}