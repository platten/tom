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
        // The href is a double-quoted attribute: a quote in a target is
        // escaped too, so it cannot inject attributes.
        assertBothProjections(
            "[t](https://x/a\"b)", plain: "t (https://x/a\"b)",
            html: "<p><a href=\"https://x/a&quot;b\">t</a></p>"
        )
        // Only http/https/mailto stay clickable. mailto anchors; anything
        // else degrades to its display with the target written once after
        // it — the plain projection's link shape, in both renderings.
        assertBothProjections(
            "[m](mailto:someone@example.com)", plain: "m (mailto:someone@example.com)",
            html: "<p><a href=\"mailto:someone@example.com\">m</a></p>"
        )
        assertBothProjections(
            "[f](ftp://example.com)", plain: "f (ftp://example.com)",
            html: "<p>f (ftp://example.com)</p>"
        )
        assertBothProjections(
            "[x](#anchor)", plain: "x (#anchor)",
            html: "<p>x (#anchor)</p>"
        )
    }

    func testOneAnchorPerLinkWithItsStylingInsideAndNoMerging() {
        // One link whose label carries mixed emphasis is still one anchor —
        // the label's styling renders inside it, not as separate anchors.
        assertBothProjections(
            "[*a* **b**](https://example.com)", plain: "a b (https://example.com)",
            html: "<p><a href=\"https://example.com\"><em>a</em> <strong>b</strong></a></p>"
        )
        // Two adjacent links stay two anchors even at the same URL: the
        // anchor is keyed on link identity, not the URL.
        assertBothProjections(
            "[a](https://x) [b](https://x)", plain: "a (https://x) b (https://x)",
            html: "<p><a href=\"https://x\">a</a> <a href=\"https://x\">b</a></p>"
        )
        // Emphasis spanning a link stays open across it — the anchor opens
        // and closes outside the styling stack.
        assertBothProjections(
            "*see [docs](https://x) and more*", plain: "see docs (https://x) and more",
            html: "<p><em>see <a href=\"https://x\">docs</a> and more</em></p>"
        )
        // A style that ends INSIDE a link's label closes inside the anchor
        // (round-3 finding): the spanning emphasis stays open across the
        // anchor, the label's internal styling nests inside it — no crossed
        // tags, no style closing after `</a>`.
        assertBothProjections(
            "*see [a __b__ c](https://x) more*", plain: "see a __b__ c (https://x) more",
            html: "<p><em>see <a href=\"https://x\">a <strong>b</strong> c</a> more</em></p>"
        )
        // The mirror: strong spans the anchor, the label's italic nests.
        assertBothProjections(
            "**see [a *b* c](https://x) more**", plain: "see a b c (https://x) more",
            html: "<p><strong>see <a href=\"https://x\">a <em>b</em> c</a> more</strong></p>"
        )
        // Span identity, not tag name (round-4 finding): the outer emphasis
        // ENDED before the link, and the label's `<em>` is a different span
        // — the renderer must not mistake the label's new `<em>` for the
        // ended outer one's. The outer `<em>` closes before the anchor; the
        // label's opens inside it.
        assertBothProjections(
            "*outer **inner***[_a_ b](https://x)",
            plain: "outer inner_a_ b (https://x)",
            html: "<p><em>outer <strong>inner</strong></em><a href=\"https://x\"><em>a</em> b</a></p>"
        )
        // One id allocator across the whole recursion (round-5 finding):
        // sibling link labels must not reuse ids — the empty-target sibling
        // leaves its `<strong>` open, and the next sibling's `<em>` must be
        // its OWN span, not a match for the open one. The outer `<strong>`
        // closes before the anchor; the label's opens inside it.
        assertBothProjections(
            "[__a__]()[_b_ c](https://x)",
            plain: "__a___b_ c (https://x)",
            html: "<p><strong>a</strong><a href=\"https://x\"><em>b</em> c</a></p>"
        )
        // Styling that ends at the link boundary closes BEFORE the anchor
        // opens — no crossed tags: `` `code`[label](url) `` must not emit
        // `<code>code<a …></code>label</a>`.
        assertBothProjections(
            "`code`[label](https://x)", plain: "codelabel (https://x)",
            html: "<p><code>code</code><a href=\"https://x\">label</a></p>"
        )
        // The mirror: a code span after a clickable link opens fresh.
        assertBothProjections(
            "[label](https://x) `code`", plain: "label (https://x) code",
            html: "<p><a href=\"https://x\">label</a> <code>code</code></p>"
        )
        // Every code span gets its own id (round-5 finding): the sentinel
        // let a label's code span match an outer code span's open tag across
        // an anchor boundary — `<code>a<a …>b</code> c</a>`. With per-span
        // ids the outer `<code>` closes before the anchor and the label's
        // opens inside it.
        assertBothProjections(
            "`a`[`b` c](https://x)", plain: "ab c (https://x)",
            html: "<p><code>a</code><a href=\"https://x\"><code>b</code> c</a></p>"
        )
    }

    func testEmphasisAndCodeRenderAsTagsInHTMLAndStripInPlain() {
        assertBothProjections(
            "**bold**, *italic*, and `code`", plain: "bold, italic, and code",
            html: "<p><strong>bold</strong>, <em>italic</em>, and <code>code</code></p>"
        )
        // The asymmetry (round-2 ruling, round-3 refined): the token walk is
        // shared and the HTML styles both delimiter characters, but the base
        // Copy contract strips star delimiters and keeps underscore ones
        // literal — the plain projection emits the source's underscores, the
        // HTML renders `<em>`/`<strong>`. Underscore runs pair under the
        // same flanking rules as stars EXCEPT the intraword exemption
        // (round-3 ruling, matching the viewer): a `_` between two word
        // characters is neither opener nor closer, so `snake_case` stays
        // literal in both; an intraword `*` still styles (TOM's contract).
        assertBothProjections(
            "__bold__ and _em_", plain: "__bold__ and _em_",
            html: "<p><strong>bold</strong> and <em>em</em></p>"
        )
        assertBothProjections(
            "_em phasis_ and __bold words__", plain: "_em phasis_ and __bold words__",
            html: "<p><em>em phasis</em> and <strong>bold words</strong></p>"
        )
        assertBothProjections(
            "snake_case_word", plain: "snake_case_word",
            html: "<p>snake_case_word</p>"
        )
        // The base Copy contract's parity is universal, not corpus luck
        // (round-3 finding): markers keep the source's place — an
        // underscore span inside a link label copies with its underscores
        // attached to the label, and nested underscore spans keep every
        // inner marker. The HTML styles them.
        assertBothProjections(
            "[_docs_](https://x)", plain: "_docs_ (https://x)",
            html: "<p><a href=\"https://x\"><em>docs</em></a></p>"
        )
        assertBothProjections(
            "_a _b_ c_", plain: "_a _b_ c_",
            html: "<p><em>a <em>b</em> c</em></p>"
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
        // Underscore emphasis spanning a link: the display inherits it, and
        // the plain projection keeps the underscores literal (the asymmetry).
        assertBothProjections(
            "_see [docs](https://x)_", plain: "_see docs (https://x)_",
            html: "<p><em>see <a href=\"https://x\">docs</a></em></p>"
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
            html: "<p><em>outer <strong>inner</strong></em></p>"
        )
        // A shared `***` opener splits into its units; the closers spend
        // them in the order they meet, and the tail keeps the styling the
        // still-open units carry — the `**` closer leaves the italic open
        // around the tail (the bold closes inside it), the `*` closer
        // leaves the bold open around the tail. The runs carry the
        // source's nesting order, so the tags nest the way the source
        // nested: whichever unit closes LAST is outermost.
        assertBothProjections(
            "***both** italic*", plain: "both italic",
            html: "<p><em><strong>both</strong> italic</em></p>"
        )
        assertBothProjections(
            "***both* bold**", plain: "both bold",
            html: "<p><strong><em>both</em> bold</strong></p>"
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
        // Unmatched mixed markers: only like characters pair, so a lone
        // star with an underscore after it has no closer and stays text.
        assertBothProjections(
            "*word_", plain: "*word_",
            html: "<p>*word_</p>"
        )
        // The mirror (round-3 finding): an unmatched `_` opener must not
        // block a later `*` closer from reaching its `*` opener — the star
        // emphasis pairs across it, the `_` stays literal inside.
        assertBothProjections(
            "*one _two*", plain: "one _two",
            html: "<p><em>one _two</em></p>"
        )
        // Crossing delimiter pairs (round-4 finding): the reach-past pairing
        // can pair an underscore span that CROSSES a star span. The crossing
        // underscore pair is rejected — its underscores stay literal in HTML
        // too, like Copy — so the star pairs survive and the stack pops in
        // order. Copy's bytes are untouched by the rejection either way.
        assertBothProjections(
            "**a _b** c_", plain: "a _b c_",
            html: "<p><strong>a _b</strong> c_</p>"
        )
        // The pin-now sibling: the same crossing with a lone star — the
        // crossing `_`…`_` span no longer drags the tail into emphasis.
        assertBothProjections(
            "*a _b* c_", plain: "a _b c_",
            html: "<p><em>a _b</em> c_</p>"
        )
        // The mirror order (the underscore pair forms first, the star pair
        // later and crosses it): the underscore pair is still the rejected
        // side — the star pairs are Copy's contract and never lose.
        assertBothProjections(
            "_a **b_ c**", plain: "_a b_ c",
            html: "<p>_a <strong>b_ c</strong></p>"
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
        // TOM's field headings pin to `<h2>`; the writer's own heading
        // blocks render at the level they wrote. A writer's `##` is an
        // `<h2>` too — a different element, not a colliding one: the two
        // stay structurally apart, and the writer's structure survives.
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