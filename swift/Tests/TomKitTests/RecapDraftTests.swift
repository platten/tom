import XCTest

@testable import TomKit

/// The recap email's assembly contract: TOM owns the headings and their
/// order, the three fields project to plain text through the same block
/// parser the viewer renders with, and an all-blank meeting produces no
/// draft at all (the viewer disables Prepare Recap on exactly this fact).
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

    // MARK: The draft

    func testTheDraftOrdersHeadingsAsTomOwnsThem() {
        let draft = makeRecapDraft(roses: "- a", thorns: "- b", helpNeeded: "- c",
                                   personName: "Ada",
                                   occurredAt: local(year: 2026, month: 12, day: 8))
        XCTAssertEqual(draft?.body, "Roses\n- a\n\nThorns\n- b\n\nHelp Needed\n- c")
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

    func testARuleProjectsToDashes() {
        XCTAssertEqual(
            recapBody(roses: "---", thorns: "", helpNeeded: ""),
            "Roses\n---"
        )
    }

    func testInlineEmphasisAndCodeMarkersStrip() {
        XCTAssertEqual(
            recapBody(roses: "**bold**, *italic*, and `code`", thorns: "", helpNeeded: ""),
            "Roses\nbold, italic, and code"
        )
    }

    func testATableRowSurvivesVerbatimAsParagraphText() {
        XCTAssertEqual(
            recapBody(roses: "| a | b |", thorns: "", helpNeeded: ""),
            "Roses\n| a | b |"
        )
    }
}
