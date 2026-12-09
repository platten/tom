import AppKit
import XCTest

// The recap's exposure, end to end: the meeting row → the viewer →
// **Copy Recap** onto the pasteboard, byte-equal against `recapBody` over
// the seeded fields; and the meeting row → the viewer → Edit → the editor →
// **Polish Wording** over the hooked model → the three fields carry the
// cleaned words → Save → the viewer shows them, and the reopened editor
// returns the untouched Other Notes byte-identical. The second launch carries
// `TOM_TEST_AI_RESPONSE`, so the shell's polisher is the `MockNotesPolisher`
// and the model's answer is deterministic bytes.
//
// Open Email Draft is *not* driven: CI has no Mail, and the hand-off is
// hand-verified on the signed build (spec §7). The controls' paint is
// witnessed up front instead: the walk invokes a stop's action without
// finding the button, so each test first asserts the buttons it depends on
// are painted AND hittable — the original bug was an accessibility element
// for an unpainted button, and the guard must cover the paint, not just
// the element's existence.
//
// The last test pins the closed door's face: a meeting whose three note
// fields are blank — Other Notes is not one of them — gets the in-body
// reason alone, and neither email-row button is painted beside it. The
// reason text is the honest witness: a `Text` always vends to the
// accessibility tree, so the assertion does not depend on whether this SDK
// vends a *disabled* in-body button (the `.disabled` toolbar buttons did
// not vend on the old surfaces).

@MainActor
final class RecapFlowTests: XCTestCase {
    /// Copy Recap: the pasteboard holds exactly the recap body over the
    /// seeded fields — the same bytes `recapBody` assembles, TOM's headings
    /// over the projected bullets, Other Notes out.
    func testCopyRecapPutsTheRecapBodyOnThePasteboard() throws {
        let app = TomAppSession.launch(
            dbDirectory: TomAppSession.scratch(prefix: "recap-copy"),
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
            ])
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

        // The paint witness before the walk: each button must be a painted,
        // hittable control — the walk would fire their actions even if
        // neither were drawn, and existence alone is the original bug's
        // blind spot (an unpainted button vended an element too).
        XCTAssertTrue(
            TomAppSession.hittableButton(app, "Open Email Draft"),
            "the viewer never painted a hittable Open Email Draft"
        )
        XCTAssertTrue(
            TomAppSession.hittableButton(app, "Copy Recap"),
            "the viewer never painted a hittable Copy Recap"
        )

        // Copy Recap: the pasteboard is cleared first — it is system-wide
        // and a previous test's words could otherwise satisfy the assertion —
        // and then polled, because the app writes it in its own process
        // while the test reads the shared one.
        try TomAppSession.focus(app, identifier: "meeting-view-copy", maxHops: 24)
        NSPasteboard.general.clearContents()
        try TomAppSession.activate(app)
        let expected = "Roses\n- shipped the thing\n\nThorns\n- was blocked on API\n\nHelp Needed\n- your take on the retry policy"
        let deadline = Date().addingTimeInterval(10)
        var copied: String?
        repeat {
            copied = NSPasteboard.general.string(forType: .string)
            if copied == expected { break }
            usleep(100_000)
        } while Date() < deadline
        XCTAssertEqual(copied, expected, "Copy Recap never put the recap body on the pasteboard")
    }

    /// Polish Wording in the editor (hooked), then Save: the three fields
    /// carry the cleaned words, the viewer shows them, and the reopened
    /// editor returns the untouched fourth field byte-identical.
    func testPolishWordingCleansTheEditorFieldsAndSaveWritesThem() throws {
        let app = TomAppSession.launch(
            dbDirectory: TomAppSession.scratch(prefix: "recap-polish"),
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

        try TomAppSession.wait(app, identifier: "due-1")
        try TomAppSession.pressFocused(app, identifier: "due-1")
        try TomAppSession.wait(app, identifier: "meeting-1")
        try TomAppSession.focus(app, identifier: "meeting-1", maxHops: 24)
        try TomAppSession.activate(app)
        XCTAssertTrue(
            TomAppSession.textElement(app, "1:1 with Ada").waitForExistence(timeout: 10),
            "the meeting viewer never named the person"
        )

        // The Edit door: the viewer dismisses and the editor presents — the
        // dismiss-then-present hand-off (the EditFlowTests pattern).
        try TomAppSession.focus(app, identifier: "meeting-view-edit", maxHops: 24)
        try TomAppSession.activate(app)
        try TomAppSession.wait(app, identifier: "roses")

        // The paint witness before the walk: the cleanup button must be a
        // painted, hittable control — the walk would fire its action even
        // if it were not drawn, and existence alone is the original bug's
        // blind spot. (The hooked mock answers `.available`, so the button
        // is enabled here, not the grayed caption case.)
        XCTAssertTrue(
            TomAppSession.hittableButton(app, "Polish Wording"),
            "the editor never painted a hittable Polish Wording"
        )

        // Polish Wording (hooked): the three fields carry the deterministic
        // cleaned words. The assertion asks through each field's own value —
        // whether the editor's fields carry the words, not whether the tree
        // happens to contain them somewhere — and polls, because the model's
        // answer lands in its own process's beat.
        try TomAppSession.focus(app, identifier: "meeting-edit-polish", maxHops: 24)
        try TomAppSession.activate(app)
        for (identifier, cleaned) in [
            ("roses", "- shipped the thing cleanly"),
            ("thorns", "- was blocked on the API"),
            ("help-needed", "- your take on the retry policy, please"),
        ] {
            let deadline = Date().addingTimeInterval(10)
            var value: String?
            repeat {
                value = TomAppSession.text(app, identifier: identifier)
                if value == cleaned { break }
                usleep(100_000)
            } while Date() < deadline
            XCTAssertEqual(
                value, cleaned,
                "the hooked polish never wrote \"\(cleaned)\" into \(identifier)"
            )
        }

        // Save: the only write-back — the editor closes and the meeting
        // carries the cleaned words.
        try TomAppSession.focus(app, identifier: "save", maxHops: 24)
        try TomAppSession.activate(app)

        // The viewer shows them: reopen it through the meeting row, and the
        // rendered markdown carries all three cleaned wordings — each
        // distinct from its seeded words ("the API", ", please"), so a
        // partial write cannot pass.
        try TomAppSession.wait(app, identifier: "meeting-1")
        try TomAppSession.focus(app, identifier: "meeting-1", maxHops: 24)
        try TomAppSession.activate(app)
        for expected in [
            "shipped the thing cleanly",
            "was blocked on the API",
            "your take on the retry policy, please",
        ] {
            XCTAssertTrue(
                TomAppSession.textElementContaining(app, expected)
                    .waitForExistence(timeout: 10),
                "the reopened viewer never showed \"\(expected)\""
            )
        }

        // The fourth field, asked at its source: Save writes all four
        // fields (the editor's save includes Other Notes,
        // MeetingEditView.swift), and the polish never touched it — so
        // reopen the editor after Save and compare the full field value.
        // The viewer's rendered markdown only proves one paragraph; an
        // appended paragraph can leave a rendered element unchanged,
        // while the editor's field carries the whole saved string. The
        // round trip must return the seeded words byte-identical.
        try TomAppSession.focus(app, identifier: "meeting-view-edit", maxHops: 24)
        try TomAppSession.activate(app)
        try TomAppSession.wait(app, identifier: "notes")
        let notesDeadline = Date().addingTimeInterval(10)
        var otherNotes: String?
        repeat {
            otherNotes = TomAppSession.text(app, identifier: "notes")
            if otherNotes == "private: other notes text" { break }
            usleep(100_000)
        } while Date() < notesDeadline
        XCTAssertEqual(
            otherNotes, "private: other notes text",
            "the reopened editor's Other Notes field is not the seeded words, byte-identical"
        )
    }

    /// The closed door: all three note fields blank (the seed writes Other
    /// Notes and nothing else), so the email row vends only its in-body
    /// reason — and neither of the row's two buttons is painted beside it.
    /// The controls themselves are the witness: the viewer staying open
    /// after an activation proved nothing, because a successful compose
    /// leaves it open too.
    func testTheEmailRowIsClosedForAnOtherNotesOnlyMeeting() throws {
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

        // The reason text is the witness — a `Text` vends whether or not the
        // SDK vends the buttons a drawn row would carry.
        XCTAssertTrue(
            TomAppSession.textElement(
                app, "Nothing to recap — Roses, Thorns and Help Needed are all blank."
            ).waitForExistence(timeout: 10),
            "the closed email row never said why"
        )

        // The door's closed face, on the controls themselves: the viewer
        // staying open proves nothing (a successful compose leaves it open
        // too), so the row's two buttons are asserted absent beside the
        // reason — the closed branch paints the reason alone. Absence must
        // be *sustained*, and sampling each button twice a second apart
        // would miss one that paints and vanishes between the samples, so
        // both buttons are watched together over one bounded interval:
        // sampled every 100ms for three seconds, and a single observation
        // of either fails the test. (No duration-bearing non-existence
        // waiter exists on this SDK's `XCUIElement` — `waitForNonExistence`
        // answers the moment the element is gone — so the interval is the
        // harness's own poll, the same idiom the pasteboard check rides.)
        // The email stop is *not* activated — this test must never open
        // Mail, and the walk fires a stop's action whether or not its
        // button paints, so activation would witness the guard, not the
        // paint.
        let absentDeadline = Date().addingTimeInterval(3)
        var observed: [String] = []
        repeat {
            for label in ["Open Email Draft", "Copy Recap"] {
                if !observed.contains(label),
                   TomAppSession.buttonElement(app, label).exists {
                    observed.append(label)
                }
            }
            usleep(100_000)
        } while Date() < absentDeadline && observed.isEmpty
        XCTAssertTrue(
            observed.isEmpty,
            "the closed door painted \(observed.joined(separator: " and ")) beside the reason"
        )
    }
}
