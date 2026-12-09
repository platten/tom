import AppKit
import XCTest

// The recap flow: the meeting row → the viewer → Prepare Recap → the draft
// (TOM's headings over the seeded bullets, Other Notes excluded, the
// recipient prefilled) → Polish Wording over the hooked model → Copy Recap
// onto the pasteboard. The launch carries `TOM_TEST_AI_RESPONSE`, so the
// shell's polisher is the `MockNotesPolisher` and the model's answer is
// deterministic bytes: the seed's fields are the raw wording, the hook's are
// the cleaned one, and the pasteboard assertion is the re-rendered cleaned
// draft — the whole feature's seam, driven end to end.
//
// Open Email Draft is *not* driven: CI has no Mail, and the hand-off is
// hand-verified on the signed build (spec §7). The walk passes the email
// stop without activating it — the stop exists, the sheet does not open it.
//
// The second test pins the door's closed face: a meeting whose three note
// fields are blank — Other Notes is not one of them — keeps the walk's
// activation of the recap stop a no-op, because `FocusWalkModifier` fires a
// stop's action without checking availability and the view's guard is what
// keeps the door closed (the static pins the rule; this pins the walk). The
// rendered button is not the witness: a `.disabled` toolbar button does not
// vend itself to the accessibility tree on this SDK.

@MainActor
final class RecapFlowTests: XCTestCase {
    /// The whole flow: seed → prepare → polish → copy, ending with the
    /// pasteboard holding exactly the cleaned draft.
    func testRecapFlowSeedPreparePolishCopy() throws {
        let app = TomAppSession.launch(
            dbDirectory: TomAppSession.scratch(prefix: "recap-flow"),
            seed: try seed([
                "people": [[
                    "name": "Ada", "email": "ada@example.com",
                    "cadence": "weekly", "anchorDaysAgo": 20,
                ]],
                "meetings": [[
                    "person": "Ada", "occurredDaysAgo": 8, "summary": "Sync",
                    "roses": "- shipped the thing",
                    "thorns": "- was blocked on API",
                    "help": "- your take on the retry policy",
                    "notes": "private: other notes text",
                ]],
            ]),
            aiResponse: #"{"roses":"- shipped the thing cleanly","thorns":"- was blocked on the API","helpNeeded":"- your take on the retry policy, please"}"#
        )
        defer { app.terminate() }

        // The drill-in: fire the focused due row — the detail opens with Ada
        // selected — and the meeting row opens the viewer (the EditFlowTests
        // pattern).
        try TomAppSession.wait(app, identifier: "due-1")
        try TomAppSession.pressFocused(app, identifier: "due-1")
        try TomAppSession.wait(app, identifier: "meeting-1")
        try TomAppSession.focus(app, identifier: "meeting-1", maxHops: 24)
        try TomAppSession.activate(app)
        XCTAssertTrue(
            TomAppSession.textElement(app, "1:1 with Ada").waitForExistence(timeout: 10),
            "the meeting viewer never named the person"
        )

        // The recap door: the viewer dismisses and the sheet presents — the
        // dismiss-then-present hand-off.
        try TomAppSession.focus(app, identifier: "meeting-view-recap", maxHops: 24)
        try TomAppSession.activate(app)

        // The draft: TOM's headings over the seeded bullets, the recipient
        // prefilled with the person's email, and the private marker out —
        // the recap is about the meeting's outcomes, not its transcript.
        // The content assertions ask through the `recap-body` field itself:
        // the editor must carry the sections, not merely app-wide text that
        // could come from anywhere in the tree.
        XCTAssertTrue(
            bodyElement(app, containing: "Roses").waitForExistence(timeout: 10),
            "the recap draft never showed its first heading"
        )
        XCTAssertEqual(
            TomAppSession.text(app, identifier: "recap-recipient"), "ada@example.com",
            "the recipient field never prefilled the person's email"
        )
        XCTAssertTrue(
            bodyElement(app, containing: "- shipped the thing").exists,
            "the draft never carried the seeded bullets"
        )
        XCTAssertTrue(
            bodyElement(app, containing: "private: other notes text")
                .waitForNonExistence(timeout: 5),
            "the private Other Notes words reached the recap draft"
        )

        // Polish Wording (hooked): the body becomes the deterministic cleaned
        // text — the mock's answer re-rendered over the *stored* fields,
        // never over the draft the writer edits.
        try TomAppSession.focus(app, identifier: "recap-polish", maxHops: 24)
        try TomAppSession.activate(app)
        XCTAssertTrue(
            bodyElement(app, containing: "shipped the thing cleanly")
                .waitForExistence(timeout: 10),
            "the hooked polish never replaced the draft body"
        )

        // Copy Recap: the pasteboard holds the re-rendered cleaned draft.
        // The pasteboard is cleared first — it is system-wide and a previous
        // test's words could otherwise satisfy the assertion — and then
        // polled, because the app writes it in its own process while the test
        // reads the shared one.
        try TomAppSession.focus(app, identifier: "recap-copy", maxHops: 24)
        NSPasteboard.general.clearContents()
        try TomAppSession.activate(app)
        let cleaned = "Roses\n- shipped the thing cleanly\n\nThorns\n- was blocked on the API\n\nHelp Needed\n- your take on the retry policy, please"
        let deadline = Date().addingTimeInterval(10)
        var copied: String?
        repeat {
            copied = NSPasteboard.general.string(forType: .string)
            if copied == cleaned { break }
            usleep(100_000)
        } while Date() < deadline
        XCTAssertEqual(copied, cleaned, "Copy Recap never put the cleaned draft on the pasteboard")
    }

    /// The door's closed face: all three note fields blank (the seed writes
    /// Other Notes and nothing else), so Prepare Recap stays disabled and the
    /// walk's activation changes nothing — the viewer stays open.
    func testTheRecapDoorStaysClosedForAnOtherNotesOnlyMeeting() throws {
        let app = TomAppSession.launch(
            dbDirectory: TomAppSession.scratch(prefix: "recap-closed-door"),
            seed: try seed([
                "people": [["name": "Ada", "cadence": "weekly", "anchorDaysAgo": 20]],
                "meetings": [[
                    "person": "Ada", "occurredDaysAgo": 8, "summary": "Sync",
                    "notes": "private: other notes text",
                ]],
            ])
        )
        defer { app.terminate() }

        try TomAppSession.wait(app, identifier: "due-1")
        try TomAppSession.pressFocused(app, identifier: "due-1")
        try TomAppSession.wait(app, identifier: "meeting-1")
        try TomAppSession.focus(app, identifier: "meeting-1", maxHops: 24)
        try TomAppSession.activate(app)
        XCTAssertTrue(
            TomAppSession.textElement(app, "1:1 with Ada").waitForExistence(timeout: 10),
            "the meeting viewer never named the person"
        )

        // The door's closed face, witnessed through the walk: `focus` +
        // `activate` on the recap stop changes nothing. `activate` does not
        // wait for the action's outcome, and a broken handoff could present
        // the sheet a beat later — so the sheet's absence is checked over a
        // bounded interval, not sampled once, and only then is the viewer's
        // continued openness confirmed. (The button itself is not a witness
        // here: a `.disabled` toolbar button does not vend itself to the
        // accessibility tree on this SDK — the probe dump during the first
        // run saw `meeting-view-edit` and `meeting-view-done` and no
        // `meeting-view-recap` — so the walk, which reads the view's own
        // stop report, is the only honest channel for a closed door.)
        try TomAppSession.focus(app, identifier: "meeting-view-recap", maxHops: 24)
        try TomAppSession.activate(app)
        let sheet = TomAppSession.textElementContaining(app, "Recap — 1:1 with Ada")
        let absentDeadline = Date().addingTimeInterval(5)
        var sheetAppeared = false
        repeat {
            if sheet.exists { sheetAppeared = true; break }
            usleep(100_000)
        } while Date() < absentDeadline
        XCTAssertFalse(sheetAppeared, "the recap sheet appeared over the closed door")
        XCTAssertTrue(
            TomAppSession.textElement(app, "1:1 with Ada").waitForExistence(timeout: 5),
            "the walk opened a recap the closed door would have refused"
        )
    }

    /// The `recap-body` field's own content query: the draft assertions ask
    /// whether *the editor* carries these words, not whether the app's whole
    /// tree happens to contain them somewhere. The field's value is the
    /// draft itself — the same content attribute `textElementContaining`
    /// reads app-wide, narrowed to the one element that owns the wording.
    private func bodyElement(_ app: XCUIApplication, containing text: String) -> XCUIElement {
        app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier == %@ AND value CONTAINS %@", "recap-body", text)
        ).firstMatch
    }
}