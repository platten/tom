import XCTest

@testable import TomKit
@testable import TomKitUI

/// The rules pinned out of the recap's new owners — the viewer's email row
/// and the editor's cleanup — so they could be tested at all. The dead
/// sheet carried them as statics for exactly this reason; the re-scope moved
/// the living ones to their new homes and pinned them here byte-for-byte
/// (the `CalendarSheetRulesTests` precedent). What died with the sheet is
/// gone: the blocked-recipient guidance, the draft snapshot's staleness rule,
/// and the body field's label.
@MainActor
final class RecapExposureRulesTests: XCTestCase {
    // MARK: The viewer's email row

    func testTheRecapDoorNeedsOneNonBlankNoteField() {
        XCTAssertTrue(MeetingView.recapEnabled(roses: "- x", thorns: "", helpNeeded: ""))
        // Each of the three fields is independently sufficient — one named
        // case each, so no field can quietly lose its door.
        XCTAssertTrue(MeetingView.recapEnabled(roses: "", thorns: "- x", helpNeeded: ""))
        XCTAssertTrue(MeetingView.recapEnabled(roses: "", thorns: "", helpNeeded: "- x"))
        XCTAssertFalse(MeetingView.recapEnabled(roses: "", thorns: "  ", helpNeeded: "\n"))
        // A meeting carrying only Other Notes gets no recap: the door's gate
        // sees three fields, and Other Notes is not one of them.
        XCTAssertFalse(MeetingView.recapEnabled(roses: "", thorns: "", helpNeeded: ""))
    }

    func testAPersonsWithoutAnEmailGetAnEmptyTo() {
        // The compose hand-off's To: the person's email trimmed — a stray
        // space around a real address is fine. A blank or missing email is no
        // recipient at all: the draft still opens compose with an empty To,
        // and Mail is the editor (the dead sheet's blocked-recipient
        // guidance went with the recipient field it guarded).
        XCTAssertEqual(MeetingView.emailRecipients("  ada@example.com "), ["ada@example.com"])
        XCTAssertEqual(MeetingView.emailRecipients("ada@example.com"), ["ada@example.com"])
        XCTAssertEqual(MeetingView.emailRecipients("   "), [])
        XCTAssertEqual(MeetingView.emailRecipients(""), [])
        XCTAssertEqual(MeetingView.emailRecipients(nil), [])
    }

    func testTheViewerSentencesAreThePinnedBytes() {
        // The email row's answers verbatim — the flow tests read them by
        // value, so any rewording must fail here first.
        XCTAssertEqual(
            MeetingView.emailFailedReport,
            "The email draft could not be opened — Copy Recap is one tap away."
        )
        XCTAssertEqual(MeetingView.emailOpenedReport, "The recap draft opened in your mail app.")
        XCTAssertEqual(MeetingView.copiedReport, "Copied")
        // The closed door's in-body reason: the recap is built from the three
        // note fields and nothing else.
        XCTAssertEqual(
            MeetingView.recapClosedReason,
            "Nothing to recap — Roses, Thorns and Help Needed are all blank."
        )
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
        // The viewer's disappearance invalidates the hand-off: the attempt
        // is over, both captures (which hold the viewer's state) are
        // released, and whatever the mail app answers later — or never
        // answers — finds a claimed hand-off and answers nothing. Neither
        // the report nor anything else lands on the screen beneath.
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

    func testTheComposeHandoffFillsTheMailsCcFieldOnceTheDraftIsOpen() throws {
        // `NSSharingService` has no CC property, so the user's address
        // rides the hand-off and the share callback fills Mail's Cc field —
        // of Mail's frontmost window, the draft this hand-off just opened,
        // under its own subject as the guard. No address fills nothing; an
        // invalidated attempt fills nothing.
        let service = try XCTUnwrap(NSSharingService(named: .composeEmail))
        service.subject = "Recap: 1:1 with Ada — 2026-12-11"
        var filled: [String] = []
        let handoff = ComposeHandoff(service: service, ccAddress: "me@example.com") {
            subject, address in
            filled.append("\(subject)|\(address)")
        }
        handoff.sharingService(service, didShareItems: [])
        XCTAssertEqual(filled, ["Recap: 1:1 with Ada — 2026-12-11|me@example.com"])

        let noAddress = ComposeHandoff(service: service) { _, _ in filled.append("filled") }
        noAddress.sharingService(service, didShareItems: [])
        XCTAssertEqual(
            filled, ["Recap: 1:1 with Ada — 2026-12-11|me@example.com"],
            "a blank or absent address must not fill the CC line")

        let dead = ComposeHandoff(service: service, ccAddress: "me@example.com") { _, _ in
            filled.append("filled")
        }
        dead.invalidate()
        dead.sharingService(service, didShareItems: [])
        XCTAssertEqual(
            filled, ["Recap: 1:1 with Ada — 2026-12-11|me@example.com"],
            "an invalidated attempt must not fill the CC line")
    }

    func testTheCcFillScriptEscapesTheFreeTextItCarries() {
        // The subject is the draft's and carries the person's name — free
        // text — and it is the guard the fill checks before touching the Cc
        // field: Mail's frontmost window, confirmed by its own Subject
        // field. Backslashes, quotes and newlines must survive AppleScript's
        // string grammar; the application and the field are pinned bytes.
        let script = ComposeHandoff.ccFillScript(
            subject: "Recap: 1:1 with Ada \"Q\" \\ L\nnext", address: "me@example.com")
        XCTAssertTrue(script.contains(#"tell process "Mail""#), script)
        XCTAssertTrue(script.contains(#"if (count of windows) > 0 then"#), script)
        XCTAssertTrue(
            script.contains(
                #"if (value of text field "Subject:" of w) is "Recap: 1:1 with Ada \"Q\" \\ L\nnext" then"#),
            script)
        XCTAssertTrue(
            script.contains(#"set value of text field "Cc:" of w to "me@example.com""#),
            script)
    }

    func testTheOutlookChannelIsChosenByTheMailtoDefaultAndItsPointIsRightAnchored() {
        // Outlook has no accessibility children to script against, so the
        // hand-off types the Cc line through synthesized events — and the
        // client is chosen by the mailto default, the door the sharing
        // service itself walks, never by a guess. The Cc button's place is
        // right-anchored (108pt in from the right edge) and on the To row
        // (173pt below the window's top): the probe's measured capture,
        // pinned as the contract the click chain walks.
        XCTAssertEqual(
            ComposeHandoff.ccChannel(for: "com.microsoft.Outlook"),
            .outlook)
        XCTAssertEqual(ComposeHandoff.ccChannel(for: "com.apple.mail"), .appleMail)
        // An unresolved or unknown client is no channel, never a guess at
        // one: the draft stays open and un-CC'd rather than letting one
        // client's channel touch another's windows.
        XCTAssertEqual(ComposeHandoff.ccChannel(for: nil), .none)
        XCTAssertEqual(ComposeHandoff.ccChannel(for: "com.example.other"), .none)
        // The frame script's one-line answer, parsed: the measured capture
        // parses to the measured frame; an empty answer (the compose never
        // opened, or the match was ambiguous), a malformed one, and a span
        // that never landed are nil.
        XCTAssertEqual(
            ComposeHandoff.outlookFrameParsing("87,426,600,600"),
            CGRect(x: 87, y: 426, width: 600, height: 600))
        XCTAssertNil(ComposeHandoff.outlookFrameParsing(""))
        XCTAssertNil(ComposeHandoff.outlookFrameParsing("87,426"))
        XCTAssertNil(ComposeHandoff.outlookFrameParsing("0,0,0,0"))
        let point = ComposeHandoff.outlookCcButtonPoint(
            origin: CGPoint(x: 87, y: 426), size: CGSize(width: 600, height: 600))
        XCTAssertEqual(point, CGPoint(x: 579, y: 599))
        // The focus gate's script: the compose window denies itself, but the
        // process's focused element is readable — and the Cc field is
        // identified by its row, not by the role alone: a text field on the
        // Cc row (the caret measured 211pt below the window's top, inside
        // the pinned band) is the only place the address may be typed.
        let focusScript = ComposeHandoff.ccFieldFocusScript(windowY: 426)
        XCTAssertTrue(focusScript.contains(#"AXFocusedUIElement"#), focusScript)
        XCTAssertTrue(focusScript.contains(#"AXTextField"#), focusScript)
        XCTAssertTrue(focusScript.contains(#"set dy to (item 2 of pos) - 426.0"#), focusScript)
        XCTAssertTrue(focusScript.contains(#"if dy < 195 or dy > 235 then return false"#), focusScript)
    }

    func testTheWebMailChannelOpensTheGmailComposeURLWithPlainBody() {
        // A browser mailto default drops the sharing service's item, so the
        // draft opens through Gmail's web compose URL — To, Cc, Subject and
        // the body as plain text, the same trade Copy Recap makes. The
        // browser opens it in a new tab (a new window when it has none),
        // measured both beside a signed-in Gmail tab and with no Gmail tab
        // at all.
        XCTAssertTrue(ComposeHandoff.isWebMailClient("com.google.Chrome"))
        XCTAssertTrue(ComposeHandoff.isWebMailClient("com.brave.Browser"))
        XCTAssertFalse(ComposeHandoff.isWebMailClient("com.apple.mail"))
        XCTAssertFalse(ComposeHandoff.isWebMailClient("com.microsoft.Outlook"))
        XCTAssertFalse(ComposeHandoff.isWebMailClient(nil))
        let url = ComposeHandoff.webComposeURL(
            to: "ada@example.com",
            cc: "me@example.com",
            subject: "TOM recap",
            body: "line one\nline two & more"
        )
        let string = url?.absoluteString ?? ""
        XCTAssertTrue(string.hasPrefix("https://mail.google.com/mail/?view=cm&fs=1&"), string)
        XCTAssertTrue(string.contains("to=ada@example.com"), string)
        XCTAssertTrue(string.contains("cc=me@example.com"), string)
        XCTAssertTrue(string.contains("su=TOM%20recap"), string)
        XCTAssertTrue(string.contains("body=line%20one%0Aline%20two%20%26%20more"), string)
        // No address, no parameter: the Cc line stays empty rather than
        // riding an empty cc.
        let noCc = ComposeHandoff.webComposeURL(
            to: "ada@example.com", cc: nil, subject: "s", body: "b"
        )?.absoluteString ?? ""
        XCTAssertFalse(noCc.contains("cc="), noCc)
        // Encoding round-trips: reserved characters, newlines and unicode
        // come back byte for byte, and the at-sign inside an address stays
        // an address.
        let raw = "Roses & thorns = \"me\"\nline two — ünïcode"
        XCTAssertEqual(ComposeHandoff.webParam(raw)?.removingPercentEncoding, raw)
        // The web channel reports the browser, not the draft: a signed-out
        // browser lands on its start page with no draft at all (measured
        // 2026-12-11), so the success sentence claims the browser and
        // points where to look.
        XCTAssertEqual(
            MeetingView.webOpenedReport,
            "Your browser is opening the recap — check the draft there.")
        XCTAssertNotEqual(MeetingView.webOpenedReport, MeetingView.emailOpenedReport)
    }

    // MARK: The editor's cleanup

    func testAPolishWritesTheCleanedFieldsOnlyWhenNothingWasEdited() {
        // The polish's input is the three fields at request time, and a
        // success writes the cleaned words only while the writer has not
        // touched any of them since (the stale rule carries over from the
        // dead sheet whole-for-whole: an edited field keeps the user's
        // words, and the report card says so).
        let atRequest = RecapSections(roses: "- a", thorns: "- b", helpNeeded: "- c")
        XCTAssertTrue(
            MeetingEditView.polishReplacesFields(
                atRequest: atRequest, now: RecapSections(roses: "- a", thorns: "- b", helpNeeded: "- c")))
        XCTAssertFalse(
            MeetingEditView.polishReplacesFields(
                atRequest: atRequest, now: RecapSections(roses: "- edited", thorns: "- b", helpNeeded: "- c")))
        XCTAssertFalse(
            MeetingEditView.polishReplacesFields(
                atRequest: atRequest, now: RecapSections(roses: "- a", thorns: "- b", helpNeeded: "")))
    }

    func testTheEditorSentencesAreThePinnedBytes() {
        // The stale rule's card and the grayed button's captions verbatim —
        // every unavailable case answers with a sentence, because the button
        // is always drawn and its absence is no longer the explanation.
        XCTAssertEqual(MeetingEditView.staleReport, "Wording cleaned — your edits were kept.")
        XCTAssertEqual(
            MeetingEditView.polishUnavailableCaption(.deviceNotEligible),
            "Turn on Apple Intelligence in System Settings to clean up the wording."
        )
        XCTAssertEqual(
            MeetingEditView.polishUnavailableCaption(.appleIntelligenceNotEnabled),
            "Turn on Apple Intelligence in System Settings to clean up the wording."
        )
        XCTAssertEqual(
            MeetingEditView.polishUnavailableCaption(.modelNotReady),
            "The model isn't ready yet — try again in a moment."
        )
        XCTAssertNil(MeetingEditView.polishUnavailableCaption(.available))
    }

    func testACancelledPolishRequestAnswersNothing() {
        // The sheet's dismissal cancels the running polish request; a
        // cancelled request writes neither the fields nor a report, so a
        // late answer never lands on the screen beneath.
        XCTAssertTrue(MeetingEditView.polishRequestIsLive(cancelled: false))
        XCTAssertFalse(MeetingEditView.polishRequestIsLive(cancelled: true))
    }
}
