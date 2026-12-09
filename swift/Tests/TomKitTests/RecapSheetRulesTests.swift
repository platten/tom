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
        XCTAssertEqual(
            RecapSheet.emailStaleReport,
            "The email draft opened with your earlier wording — your edits are kept."
        )
        XCTAssertEqual(RecapSheet.copiedReport, "Copied")
        // The body field's heading and accessibility label are the same
        // pinned bytes — the flow test finds the heading by value, and a
        // `TextField("")` vends no value of its own.
        XCTAssertEqual(RecapSheet.emailBodyLabel, "Email body")
    }

    func testACancelledPolishRequestAnswersNothing() {
        // The sheet's dismissal cancels the running polish request (Done and
        // the email hand-off both dismiss while the model may still be
        // thinking); a cancelled request writes neither the body nor a
        // report, so a late answer never lands on the screen beneath.
        XCTAssertTrue(RecapSheet.polishRequestIsLive(cancelled: false))
        XCTAssertFalse(RecapSheet.polishRequestIsLive(cancelled: true))
    }

    func testASuccessDismissesOnlyWhileTheDraftMatchesTheSnapshot() {
        // A compose success dismisses only while the live draft still equals
        // the snapshot the hand-off carried — the mail app has the snapshot's
        // words, and dismissing a changed draft would discard the writer's
        // newer edits. The one-attempt guard (a second activation is ignored
        // while a hand-off is out) stays in the view, on `composeHandoff`.
        let snapshot = ComposeSnapshot(recipient: "a@x.com", subject: "Recap", body: "words")
        XCTAssertTrue(
            RecapSheet.emailDraftIsCurrent(
                snapshot, recipient: "a@x.com", subject: "Recap", body: "words"))
        XCTAssertFalse(
            RecapSheet.emailDraftIsCurrent(
                snapshot, recipient: "b@x.com", subject: "Recap", body: "words"))
        XCTAssertFalse(
            RecapSheet.emailDraftIsCurrent(
                snapshot, recipient: "a@x.com", subject: "Recap 2", body: "words"))
        XCTAssertFalse(
            RecapSheet.emailDraftIsCurrent(
                snapshot, recipient: "a@x.com", subject: "Recap", body: "newer words"))
    }

    func testTheComposeHandoffRoutesTheServicesTwoSignals() throws {
        // `perform(withItems:)` answers no Bool, so the delegate's two
        // callbacks are the service's only signal about the hand-off:
        // `didShareItems` the draft opened in the mail app,
        // `didFailToShareItems` it could not — and each must route to its
        // own door, never swapped.
        let service = try XCTUnwrap(NSSharingService(named: .composeEmail))
        let handoff = ComposeHandoff(service: service)
        var shared = false
        var failed = false
        handoff.onShare = { shared = true }
        handoff.onFail = { failed = true }
        handoff.sharingService(service, didShareItems: [])
        XCTAssertTrue(shared)
        XCTAssertFalse(failed)
        handoff.sharingService(
            service, didFailToShareItems: [], error: NSError(domain: "tom.test", code: 1))
        XCTAssertTrue(failed)
    }

    func testTheRecapDoorNeedsOneNonBlankNoteField() {
        XCTAssertTrue(MeetingView.recapEnabled(roses: "- x", thorns: "", helpNeeded: ""))
        // Each of the three fields is independently sufficient — one named
        // case each, so no field can quietly lose its door.
        XCTAssertTrue(MeetingView.recapEnabled(roses: "", thorns: "- x", helpNeeded: ""))
        XCTAssertTrue(MeetingView.recapEnabled(roses: "", thorns: "", helpNeeded: "- x"))
        XCTAssertFalse(MeetingView.recapEnabled(roses: "", thorns: "  ", helpNeeded: "\n"))
        // A meeting carrying only Other Notes gets no recap: the door's gate sees
        // three fields, and Other Notes is not one of them.
        XCTAssertFalse(MeetingView.recapEnabled(roses: "", thorns: "", helpNeeded: ""))
    }
}
