import XCTest

@testable import TomKit
@testable import TomKitUI

/// The rules pinned out of `RecapSheet` so they could be tested at all: when
/// a successful polish is allowed to replace the body, and what the compose
/// hand-off takes as the recipient. Both live as statics on the sheet for
/// exactly this reason — the sheet itself needs XCUITest to move, and these
/// two facts are logic, not pixels (the `CalendarSheetRulesTests` precedent).
@MainActor
final class RecapSheetRulesTests: XCTestCase {
    func testAPolishReplacesOnlyAnUneditedBody() {
        // The polish's input is always the stored note fields, never the
        // body — so a success only re-renders the body when the writer has
        // not touched it since the request went out (the body at request
        // is byte-identical to the body now); an edited body keeps the
        // writer's words and the sheet says so.
        XCTAssertTrue(RecapSheet.polishReplacesBody(bodyAtRequest: "same", bodyNow: "same"))
        XCTAssertFalse(RecapSheet.polishReplacesBody(bodyAtRequest: "same", bodyNow: "edited"))
        XCTAssertFalse(RecapSheet.polishReplacesBody(bodyAtRequest: nil, bodyNow: "edited"))
    }

    func testARecipientsEmailTrimmedToNothingIsNoRecipient() {
        // The recipient is trimmed before the compose hand-off: a stray
        // space around a real address is fine, and a blank field is no
        // recipient at all — the failed-open report, never an empty To:.
        XCTAssertEqual(RecapSheet.emailRecipient("  ada@example.com "), "ada@example.com")
        XCTAssertNil(RecapSheet.emailRecipient("   "))
        XCTAssertNil(RecapSheet.emailRecipient(""))
    }

    func testTheSheetSentencesAreThePinnedBytes() {
        // The four report sentences verbatim — the flow tests read them by
        // value, so any rewording must fail here first.
        XCTAssertEqual(RecapSheet.staleReport, "Wording cleaned — your edits were kept.")
        XCTAssertEqual(
            RecapSheet.emailFailedReport,
            "The email draft could not be opened — Copy Recap is one tap away."
        )
        XCTAssertEqual(RecapSheet.emailOpenedReport, "The recap draft opened in your mail app.")
        XCTAssertEqual(RecapSheet.copiedReport, "Copied")
    }
}
