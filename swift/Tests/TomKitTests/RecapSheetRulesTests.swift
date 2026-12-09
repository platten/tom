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
        // and the body now are the same string); an edited body keeps the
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
        // own door, never swapped. One-shot: the first callback claims the
        // hand-off, so the second signal on the same attempt is silence —
        // each door is proven on its own attempt.
        let service = try XCTUnwrap(NSSharingService(named: .composeEmail))
        var shared = false
        var failed = false
        let shareHandoff = ComposeHandoff(service: service)
        shareHandoff.onShare = { shared = true }
        shareHandoff.onFail = { failed = true }
        shareHandoff.sharingService(service, didShareItems: [])
        XCTAssertTrue(shared)
        XCTAssertFalse(failed)
        shareHandoff.sharingService(
            service, didFailToShareItems: [], error: NSError(domain: "tom.test", code: 1))
        XCTAssertFalse(failed, "a claimed hand-off answered twice")

        let failHandoff = ComposeHandoff(service: service)
        failHandoff.onShare = { shared = true }
        failHandoff.onFail = { failed = true }
        failHandoff.sharingService(
            service, didFailToShareItems: [], error: NSError(domain: "tom.test", code: 1))
        XCTAssertTrue(failed)
    }

    func testAnInvalidatedComposeAttemptPublishesAndDismissesNothing() throws {
        // The sheet's disappearance invalidates the hand-off: the attempt
        // is over, both captures (which hold the sheet's draft state) are
        // released, and whatever the mail app answers later — or never
        // answers — finds a claimed hand-off and answers nothing. Neither
        // the report nor the dismissal lands on the screen beneath.
        let service = try XCTUnwrap(NSSharingService(named: .composeEmail))
        let handoff = ComposeHandoff(service: service)
        var ran = false
        handoff.onShare = { ran = true }
        handoff.onFail = { ran = true }
        handoff.invalidate()
        XCTAssertNil(handoff.onShare, "invalidate must release the captures")
        XCTAssertNil(handoff.onFail)
        handoff.sharingService(service, didShareItems: [])
        handoff.sharingService(
            service, didFailToShareItems: [], error: NSError(domain: "tom.test", code: 1))
        XCTAssertFalse(ran, "an invalidated attempt answered")
    }

    func testABlockedActivationAnswersInSheetWithTheDraftIntact() throws {
        // A recipient that trims to nothing blocks the hand-off before the
        // mail app is ever consulted — this test never needs Mail — and the
        // sheet answers inside itself: the app's report banners float over
        // the window beneath the modal sheet, hidden by the very sheet that
        // owes them. The guidance is the pinned failed-open sentence, and
        // it is the only thing the blocked path writes: the draft it was
        // given comes back exactly as it went in.
        let draft = makeRecapDraft(
            roses: "- shipped the thing", thorns: "", helpNeeded: "",
            personName: "Ada", occurredAt: Date(timeIntervalSince1970: 0))
        let blocked = RecapSheet.blockedActivation(recipient: "   ", draft: draft)
        XCTAssertEqual(blocked.guidance, RecapSheet.emailFailedReport)
        XCTAssertEqual(blocked.draft, draft)
        // A real recipient is no block: the hand-off goes out, no guidance.
        XCTAssertNil(RecapSheet.blockedActivation(recipient: "ada@example.com", draft: draft).guidance)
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
