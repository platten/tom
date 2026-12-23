import XCTest

@testable import TomKit

/// The recap email's assembly contract: TOM owns the headings and their
/// order, the three fields project through the same block parser the viewer
/// renders with — the email's body as HTML (`recapHTML`, pinned in
/// `RecapHTMLTests`), Copy Recap's pasteboard as plain text — and an
/// all-blank meeting produces no draft at all (the viewer's email row
/// disables on exactly this fact).
final class RecapDraftTests: XCTestCase {
    /// A local instant from plain parts — `ymd` reads on `Calendar.current`,
    /// so the tests state moments on the same clock.
    private func local(year: Int, month: Int, day: Int) -> Date {
        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = day
        return Calendar.current.date(from: components)!
    }

    func testCustomRecapUsesOnlyNonblankOptedInFieldsInSnapshotOrder() {
        let fields = [
            MeetingField(key: "decisions", label: "Decisions & Plans", email: true, value: "**Ship**"),
            MeetingField(key: "roses", label: "Private Wins", email: false, value: "private"),
            MeetingField(key: "blank", label: "Blank", email: true, value: " \n"),
            MeetingField(key: "other_notes", label: "Follow-up", email: true, value: "Call Ada"),
        ]
        let draft = makeRecapDraft(fields: fields, personName: "Ada", occurredAt: Date())
        XCTAssertEqual(draft?.body, "<h2>Decisions &amp; Plans</h2>\n<p><strong>Ship</strong></p>\n<h2>Follow-up</h2>\n<p>Call Ada</p>")
        XCTAssertEqual(recapBody(fields: fields), "Decisions & Plans\nShip\n\nFollow-up\nCall Ada")
        XCTAssertNil(makeRecapDraft(fields: Array(fields[1...2]), personName: "Ada", occurredAt: Date()))
    }

    // MARK: The draft

    func testTheDraftOrdersHeadingsAsTomOwnsThem() {
        let draft = makeRecapDraft(roses: "- a", thorns: "- b", helpNeeded: "- c",
                                   personName: "Ada",
                                   occurredAt: local(year: 2026, month: 12, day: 8))
        // The draft's body is the email's HTML (the compose hand-off hands
        // it over as `public.html`); the plain projection is Copy Recap's.
        XCTAssertEqual(
            draft?.body,
            """
            <h2>Roses</h2>
            <ul>
            <li>a</li>
            </ul>
            <h2>Thorns</h2>
            <ul>
            <li>b</li>
            </ul>
            <h2>Help Needed</h2>
            <ul>
            <li>c</li>
            </ul>
            """
        )
    }

    func testTheSubjectIsThePinnedSentence() {
        let draft = makeRecapDraft(roses: "- a", thorns: "", helpNeeded: "",
                                   personName: "Ada",
                                   occurredAt: local(year: 2026, month: 12, day: 8))
        XCTAssertEqual(draft?.subject, "Recap: 1:1 with Ada — 2026-12-08")
    }

    func testAnEmptySectionOmitsItsHeading() {
        XCTAssertEqual(
            recapBody(roses: "- a", thorns: "", helpNeeded: "- c"),
            "Roses\n- a\n\nHelp Needed\n- c"
        )
    }

    func testAllThreeBlankMakesNoDraft() {
        XCTAssertNil(
            makeRecapDraft(roses: "", thorns: "  \n", helpNeeded: "\t",
                           personName: "Ada",
                           occurredAt: local(year: 2026, month: 12, day: 8))
        )
    }

    // MARK: The projection (the fields' raw markdown, through recapBody)

    func testALinkKeepsItsTextAndUrl() {
        XCTAssertEqual(
            recapBody(roses: "[win](https://x)", thorns: "", helpNeeded: ""),
            "Roses\nwin (https://x)"
        )
    }

    func testAnEmptyLinkTextProjectsToTheUrlAlone() {
        XCTAssertEqual(
            recapBody(roses: "[](https://x)", thorns: "", helpNeeded: ""),
            "Roses\nhttps://x"
        )
    }

    func testAnEmptyLinkUrlProjectsToTheTextAlone() {
        XCTAssertEqual(
            recapBody(roses: "[win]()", thorns: "", helpNeeded: ""),
            "Roses\nwin"
        )
    }

    func testAQuoteDropsItsMarker() {
        XCTAssertEqual(
            recapBody(roses: "> quoted", thorns: "", helpNeeded: ""),
            "Roses\nquoted"
        )
    }

    func testListMarkersSurviveAsWritten() {
        XCTAssertEqual(
            recapBody(roses: "1. first\n- bullet", thorns: "", helpNeeded: ""),
            "Roses\n1. first\n- bullet"
        )
    }

    func testAlternateMarkersProjectToTheCanonicalShapes() {
        // `+` items and `1)`-style numbers reach the same list cases; the
        // projection writes the canonical `- ` and `N. ` shapes.
        XCTAssertEqual(
            recapBody(roses: "+ bullet", thorns: "", helpNeeded: ""),
            "Roses\n- bullet"
        )
        XCTAssertEqual(
            recapBody(roses: "1) first", thorns: "", helpNeeded: ""),
            "Roses\n1. first"
        )
    }

    func testMatchedDelimitersOnlyStripAndUrlAndCodeContentsSurvive() {
        // The URL's `*` is not emphasis; the code span's `*` is not either.
        XCTAssertEqual(
            recapBody(roses: "[docs](https://example.com/a*b)", thorns: "", helpNeeded: ""),
            "Roses\ndocs (https://example.com/a*b)"
        )
        XCTAssertEqual(
            recapBody(roses: "`2 * 3`", thorns: "", helpNeeded: ""),
            "Roses\n2 * 3"
        )
    }

    func testAnEmphasisCloserNeverHidesInsideALinkOrCodeSpan() {
        // The outer `*` must close on the trailing `*`, not on the URL's —
        // link targets and code spans take no part in emphasis matching.
        XCTAssertEqual(
            recapBody(roses: "*see [docs](https://example.com/a*b)*", thorns: "", helpNeeded: ""),
            "Roses\nsee docs (https://example.com/a*b)"
        )
        XCTAssertEqual(
            recapBody(roses: "*see `2 * 3`*", thorns: "", helpNeeded: ""),
            "Roses\nsee 2 * 3"
        )
    }

    func testALinkTargetWithParensStaysWhole() {
        // The target runs to its *matching* `)`, parens included: the URL's
        // own parens and star take no part in the emphasis.
        XCTAssertEqual(
            recapBody(roses: "*see [docs](https://example.com/a(b)*c)*", thorns: "", helpNeeded: ""),
            "Roses\nsee docs (https://example.com/a(b)*c)"
        )
    }

    func testReverseNestedEmphasisStripsFully() {
        // The bold's opener is not the italic's closer: the trailing run
        // closes the bold first, then the italic — inner-first, both gone.
        XCTAssertEqual(
            recapBody(roses: "*outer **inner***", thorns: "", helpNeeded: ""),
            "Roses\nouter inner"
        )
    }

    func testALiteralStarThatOpensNoPairStaysText() {
        // The lone star is space-flanked: it neither opens nor closes, so it
        // is text — and the bold around it still strips.
        XCTAssertEqual(
            recapBody(roses: "**2 * 3**", thorns: "", helpNeeded: ""),
            "Roses\n2 * 3"
        )
    }

    func testNestedEmphasisStripsInnerFirst() {
        // `***` at the end is the italic's closer then the bold's: nested
        // pairs close inner-first, and both delimiters strip.
        XCTAssertEqual(
            recapBody(roses: "**outer *inner***", thorns: "", helpNeeded: ""),
            "Roses\nouter inner"
        )
    }

    func testASharedOpenerCanCloseBoldOrItalicFirst() {
        XCTAssertEqual(
            recapBody(roses: "***both** italic*", thorns: "", helpNeeded: ""),
            "Roses\nboth italic"
        )
        XCTAssertEqual(
            recapBody(roses: "***both* bold**", thorns: "", helpNeeded: ""),
            "Roses\nboth bold"
        )
    }

    func testUnmatchedStarsInAnOpenerStayText() {
        XCTAssertEqual(
            recapBody(roses: "***bold**", thorns: "", helpNeeded: ""),
            "Roses\n*bold"
        )
        XCTAssertEqual(
            recapBody(roses: "**bold*", thorns: "", helpNeeded: ""),
            "Roses\n**bold*"
        )
    }

    func testARuleProjectsToDashes() {
        XCTAssertEqual(
            recapBody(roses: "---", thorns: "", helpNeeded: ""),
            "Roses\n---"
        )
    }

    // MARK: Block separation and fences (the final review's finding 2)

    func testParagraphBreaksSurviveAsBlankLines() {
        // Two paragraph blocks side by side can only have come from a blank
        // line in the source — consecutive non-blank lines merge into one
        // paragraph — so the writer's paragraph break projects as one.
        XCTAssertEqual(
            recapBody(roses: "First\n\nSecond", thorns: "", helpNeeded: ""),
            "Roses\nFirst\n\nSecond"
        )
        // Three, and the breaks between each survive too.
        XCTAssertEqual(
            recapBody(roses: "a\n\nb\n\nc", thorns: "", helpNeeded: ""),
            "Roses\na\n\nb\n\nc"
        )
        // Merged lines inside one paragraph are line breaks, not paragraph
        // breaks — the separation the source did not have does not appear.
        XCTAssertEqual(
            recapBody(roses: "a\nb", thorns: "", helpNeeded: ""),
            "Roses\na\nb"
        )
    }

    func testAFencePassesThroughVerbatim() {
        // The subset has no fenced code: a triple-backtick run is not a
        // code span's delimiter, so the fence survives as text — the plan's
        // literal fallback, the same degradation a table row takes.
        XCTAssertEqual(
            recapBody(roses: "```\nlet x = 1\n```", thorns: "", helpNeeded: ""),
            "Roses\n```\nlet x = 1\n```"
        )
        // A lone fence line survives whole, and a fence after prose keeps
        // the prose's paragraph break beside it.
        XCTAssertEqual(
            recapBody(roses: "```\n```", thorns: "", helpNeeded: ""),
            "Roses\n```\n```"
        )
        XCTAssertEqual(
            recapBody(roses: "prose\n\n```\ncode\n```", thorns: "", helpNeeded: ""),
            "Roses\nprose\n\n```\ncode\n```"
        )
    }

    func testInlineEmphasisAndCodeMarkersStrip() {
        XCTAssertEqual(
            recapBody(roses: "**bold**, *italic*, and `code`", thorns: "", helpNeeded: ""),
            "Roses\nbold, italic, and code"
        )
    }

    // MARK: The decode seam (Task 3's TOM_TEST_AI_RESPONSE hook)

    func testWrongTypedSectionValuesThrow() {
        // The mock's diagnostic path: a wrong-typed value must throw so the
        // hook can NSLog it, never degrade to an intentional-looking blank.
        let json = Data(#"{"roses": 5, "thorns": "", "helpNeeded": ""}"#.utf8)
        XCTAssertThrowsError(try JSONDecoder().decode(RecapSections.self, from: json))
    }

    func testWellFormedSectionsRoundTrip() {
        let sections = RecapSections(roses: "- a", thorns: "", helpNeeded: "- c")
        let data = try! JSONEncoder().encode(sections)
        XCTAssertEqual(try JSONDecoder().decode(RecapSections.self, from: data), sections)
    }

    // MARK: The projection boundary

    func testPlainProsePassesThroughWithoutMarkers() {
        // A section whose inline carries no list marker at all: the
        // passthrough branch keeps the wording verbatim.
        XCTAssertEqual(
            recapBody(roses: "We shipped the recap draft today", thorns: "", helpNeeded: ""),
            "Roses\nWe shipped the recap draft today"
        )
    }

    func testATableRowSurvivesVerbatimAsParagraphText() {
        XCTAssertEqual(
            recapBody(roses: "| a | b |", thorns: "", helpNeeded: ""),
            "Roses\n| a | b |"
        )
    }
}
