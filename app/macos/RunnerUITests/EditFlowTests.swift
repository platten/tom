import XCTest

// Port of the old edit-flow suite's beats — the person detail's
// mutations: rename the open item, reopen the done one, edit the seeded
// meeting's summary, and delete that meeting while the items it spawned
// survive. The old app built its fixture through widget callbacks in setup; this
// port launches into the same state through `TestSeed` (the meeting seed's
// fields and its items' done-states are that extension), so every assertion
// below reads the app exactly as the old app's did, through `TomAppSession`'s
// typed-key channels.
//
// The drill-in is the old app's own route: firing the focused due row now lands on
// the person *detail* (Ruling A — the old app pushed PersonScreen from the same
// row), and `edit-person` exists only there. The walk to any row control is
// by predicate with a generous hop budget — `edit-item-2` sits eight stops
// deep behind back/record/edit/archive — and the ported beats themselves are
// the replace-on-type convention's verifier (Ruling D): every rename asserts
// the exact new value and exact-gone old value, so a caret that typed a
// suffix instead of replacing shows up here as a failing assertion.
//
// Item ids are 1 ("Review deck", seeded done) and 2 ("Book offsite"); the
// meeting is 1. Identifier literals at the call sites, as everywhere here.

@MainActor
final class EditFlowTests: XCTestCase {
    /// Serializes a seed document, as in `PersonFlowTests`.
    private func seed(_ payload: [String: Any]) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: payload)
        return String(decoding: data, as: UTF8.self)
    }

    /// The whole ported flow: rename → reopen → meeting edit → meeting delete,
    /// with the old app's "its items stay" asserted at both crossings.
    func testRenameReopenMeetingEditAndMeetingDelete() throws {
        let app = TomAppSession.launch(
            dbDirectory: TomAppSession.scratch(prefix: "edit-flow"),
            seed: try seed([
                "people": [["name": "Alice", "cadence": "weekly", "anchorDaysAgo": 20]],
                "meetings": [[
                    "person": "Alice", "occurredDaysAgo": 8, "summary": "Sync",
                    "durationMin": 30, "channel": "meet", "notes": "Talked through Q4",
                    "items": [["text": "Review deck", "done": true],
                              ["text": "Book offsite"]],
                ]],
            ])
        )
        defer { app.terminate() }

        // Fire the focused due row: the detail opens, and its toolbar's edit
        // button is the landmark that exists only there.
        try TomAppSession.wait(app, identifier: "due-1")
        try TomAppSession.pressFocused(app, identifier: "due-1")
        try TomAppSession.wait(app, identifier: "edit-person")

        // The seeded meeting row carries its fields — duration and channel
        // only: ymdHm renders local while the seed pins the instant to UTC
        // noon, so the date tail stays out of the assertion (tz-safe ruling).
        XCTAssertTrue(
            TomAppSession.textElementContaining(app, " · 30 min · meet")
                .waitForExistence(timeout: 10),
            "the meeting row never carried its duration and channel"
        )

        // The old app's setup state: both items visible, the done one sitting
        // completed, so the done list's empty line is *not* on screen.
        XCTAssertTrue(
            TomAppSession.textElement(app, "Review deck").waitForExistence(timeout: 10),
            "the completed item never showed in the detail"
        )
        XCTAssertTrue(
            TomAppSession.textElement(app, "Book offsite").exists,
            "the open item never showed in the detail"
        )
        XCTAssertFalse(
            TomAppSession.textElementContaining(app, "Nothing completed yet.").exists,
            "the done list claimed to be empty while its item sat completed"
        )

        // The open item's text editor: the sheet titles itself, the typed
        // rename replaces the pre-filled text, and the save lands on the row.
        try TomAppSession.focus(app, identifier: "edit-item-2", maxHops: 24)
        try TomAppSession.activate(app)
        XCTAssertTrue(
            TomAppSession.textElement(app, "Edit item").waitForExistence(timeout: 10),
            "the item editor never titled itself"
        )
        try TomAppSession.enter(app, "Book offsite room", identifier: "item-edit")
        try TomAppSession.tap(app, identifier: "item-edit-save")
        XCTAssertTrue(
            TomAppSession.textElement(app, "Book offsite room").waitForExistence(timeout: 10),
            "the rename never reached the open list"
        )
        XCTAssertTrue(
            TomAppSession.textElement(app, "Book offsite").waitForNonExistence(timeout: 10),
            "the old text outstayed the rename"
        )

        // Reopen the done one. The row was visible either way — the empty
        // line's return is the proof the item crossed out of the done list.
        try TomAppSession.focus(app, identifier: "reopen-1", maxHops: 24)
        try TomAppSession.activate(app)
        XCTAssertTrue(TomAppSession.textElement(app, "Review deck").exists)
        XCTAssertTrue(
            TomAppSession.textElementContaining(app, "Nothing completed yet.")
                .waitForExistence(timeout: 10),
            "the done list kept company after its last item reopened"
        )

        // The meeting editor: open through its row, replace the summary,
        // save — the exact new title replaces the exact old one, and
        // The old app's items are untouched by a meeting edit.
        try TomAppSession.focus(app, identifier: "meeting-1", maxHops: 24)
        try TomAppSession.activate(app)
        XCTAssertTrue(
            TomAppSession.textElement(app, "1:1 with Alice").waitForExistence(timeout: 10),
            "the meeting editor never named the person"
        )
        try TomAppSession.enter(app, "Sync #2", identifier: "summary")
        try TomAppSession.tap(app, identifier: "save")
        XCTAssertTrue(
            TomAppSession.textElement(app, "Sync #2").waitForExistence(timeout: 10),
            "the saved summary never reached the meetings list"
        )
        XCTAssertTrue(
            TomAppSession.textElement(app, "Sync").waitForNonExistence(timeout: 10),
            "the old summary outstayed the save"
        )
        XCTAssertTrue(TomAppSession.textElement(app, "Review deck").exists)
        XCTAssertTrue(TomAppSession.textElement(app, "Book offsite room").exists)

        // And delete it from its own editor: ask, confirm — the meeting goes,
        // the empty meetings line arrives, and both items stay on the list.
        // (The walk reaching `meeting-1` also proves the save dismissed the
        // editor: while the sheet owns the walk its report hides the detail's,
        // and a sheet left open would fail this walk.)
        try TomAppSession.focus(app, identifier: "meeting-1", maxHops: 24)
        try TomAppSession.activate(app)
        try TomAppSession.focus(app, identifier: "delete")
        try TomAppSession.activate(app)
        XCTAssertTrue(
            TomAppSession.textElement(app, "Delete this 1:1?").waitForExistence(timeout: 10),
            "the delete confirm never asked"
        )
        try TomAppSession.focus(app, identifier: "confirm-delete")
        try TomAppSession.activate(app)
        XCTAssertTrue(
            TomAppSession.textElement(app, "Sync #2").waitForNonExistence(timeout: 10),
            "the confirmed delete left the meeting's row"
        )
        XCTAssertTrue(
            TomAppSession.textElementContaining(app, "No meetings yet")
                .waitForExistence(timeout: 10),
            "the empty meetings line never arrived"
        )
        XCTAssertTrue(TomAppSession.textElement(app, "Review deck").exists)
        XCTAssertTrue(TomAppSession.textElement(app, "Book offsite room").exists)
    }
}
