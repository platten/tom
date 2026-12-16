import XCTest

// Port of the old edit-flow suite's beats — the person detail's
// mutations: rename the open item, reopen the done one, edit the seeded
// meeting's summary, and delete that meeting while the items it spawned
// survive — plus the meeting viewer's own flow (rendered markdown, hidden
// empty sections, the Edit door into the editor, and the editor's live
// markdown fields). The old app built its fixture through widget callbacks in setup; this
// port launches into the same state through `TestSeed` (the meeting seed's
// fields and its items' done-states are that extension), so every assertion
// below reads the app exactly as the old app's did, through `TomAppSession`'s
// typed-key channels.
//
// The drill-in: firing the focused due row lands on People with that person
// selected, and `edit-person` exists only on the selected person's toolbar.
// The walk to any row control is by predicate with a generous hop budget —
// `edit-item-2` sits deep behind record/edit/archive — and the ported beats themselves are
// the replace-on-type convention's verifier (Ruling D): every rename asserts
// the exact new value and exact-gone old value, so a caret that typed a
// suffix instead of replacing shows up here as a failing assertion.
//
// A meeting row now opens the **viewer** (row → viewer → Edit → editor);
// the seeded meeting carries markdown in two of the four note fields so the
// viewer test can pin that the rendered words surface, the empty sections'
// titles stay hidden, and the editor carries the same words as source.
//
// Item ids are 1 ("Review deck", seeded done) and 2 ("Book offsite"); the
// meeting is 1. Identifier literals at the call sites, as everywhere here.

@MainActor
final class EditFlowTests: XCTestCase {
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

        // The meeting: the row opens the VIEWER now, and the viewer's Edit
        // door opens the editor — the rename itself is unchanged.
        try TomAppSession.focus(app, identifier: "meeting-1", maxHops: 24)
        try TomAppSession.activate(app)
        XCTAssertTrue(
            TomAppSession.textElement(app, "1:1 with Alice").waitForExistence(timeout: 10),
            "the meeting viewer never named the person"
        )
        try TomAppSession.focus(app, identifier: "meeting-view-edit", maxHops: 24)
        try TomAppSession.activate(app)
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

        // And delete it from its own editor — reached the same way, row →
        // viewer → Edit: ask, confirm — the meeting goes,
        // the empty meetings line arrives, and both items stay on the list.
        // (The walk reaching `meeting-1` also proves the save dismissed the
        // editor: while the sheet owns the walk its report hides the detail's,
        // and a sheet left open would fail this walk.)
        try TomAppSession.focus(app, identifier: "meeting-1", maxHops: 24)
        try TomAppSession.activate(app)
        try TomAppSession.focus(app, identifier: "meeting-view-edit", maxHops: 24)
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

    /// The viewer flow: a meeting seeded with markdown in two of the four
    /// note fields opens as rendered words — the filled sections draw their
    /// markdown, the empty sections' titles stay hidden, and the all-empty
    /// line never draws (Review Focus 3). The viewer's Edit door then opens
    /// the editor carrying the SOURCE markdown in its four fields. Editing a
    /// populated note pins the editor's focus and source contract — the
    /// same field stays the keyboard target and carries the exact raw
    /// source — and Cancel leaves the saved content standing.
    func testViewerRendersMarkdownAndEditorCarriesTheSource() throws {
        let app = TomAppSession.launch(
            dbDirectory: TomAppSession.scratch(prefix: "viewer-flow"),
            seed: try seed([
                "people": [["name": "Alice", "cadence": "weekly", "anchorDaysAgo": 20]],
                "meetings": [[
                    "person": "Alice", "occurredDaysAgo": 8, "summary": "Sync",
                    "durationMin": 30, "channel": "meet",
                    "roses": "**Shipped** the release",
                    "help": "1. Book a second reviewer",
                ], [
                    "person": "Alice", "occurredDaysAgo": 3, "summary": "Quiet one",
                ]],
            ])
        )
        defer { app.terminate() }

        try TomAppSession.wait(app, identifier: "due-1")
        try TomAppSession.pressFocused(app, identifier: "due-1")
        try TomAppSession.wait(app, identifier: "edit-person")

        // The row opens the VIEWER: titled, with the summary as its heading.
        try TomAppSession.focus(app, identifier: "meeting-1", maxHops: 24)
        try TomAppSession.activate(app)
        XCTAssertTrue(
            TomAppSession.textElement(app, "1:1 with Alice").waitForExistence(timeout: 10),
            "the viewer never titled itself"
        )
        XCTAssertTrue(
            TomAppSession.textElement(app, "Sync").waitForExistence(timeout: 10),
            "the viewer never drew the meeting's summary"
        )

        // Rendered words visible; the markers are gone — the words the
        // markdown parser produced, not the source.
        XCTAssertTrue(
            TomAppSession.textElementContaining(app, "Shipped the release")
                .waitForExistence(timeout: 10),
            "the viewer never rendered the roses markdown"
        )
        XCTAssertTrue(
            TomAppSession.textElementContaining(app, "Book a second reviewer")
                .waitForExistence(timeout: 10),
            "the viewer never rendered the help-needed markdown"
        )
        // The filled sections' titles draw…
        XCTAssertTrue(
            TomAppSession.textElement(app, "Roses (wins, things going well)").exists,
            "the roses section never drew its title"
        )
        // …and the empty sections' titles stay hidden, with the all-empty
        // line nowhere in sight.
        XCTAssertFalse(
            TomAppSession.textElement(app, "Thorns (challenges, frustrations, blockers)").exists,
            "an empty section drew its title"
        )
        XCTAssertFalse(
            TomAppSession.textElement(app, "Other Notes").exists,
            "an empty section drew its title"
        )
        XCTAssertFalse(
            TomAppSession.textElement(app, "No notes recorded.").exists,
            "the all-empty line drew beside rendered notes"
        )

        // The viewer's Edit door opens the editor — which carries the SOURCE
        // markdown in its four fields, markers and all.
        try TomAppSession.focus(app, identifier: "meeting-view-edit", maxHops: 24)
        try TomAppSession.activate(app)
        try TomAppSession.wait(app, identifier: "roses")
        XCTAssertEqual(
            TomAppSession.text(app, identifier: "roses"), "**Shipped** the release",
            "the editor never carried the roses source markdown"
        )
        XCTAssertEqual(
            TomAppSession.text(app, identifier: "thorns") ?? "", "",
            "the editor's empty thorns field was not empty"
        )
        XCTAssertEqual(
            TomAppSession.text(app, identifier: "help-needed"), "1. Book a second reviewer",
            "the editor never carried the help-needed source markdown"
        )
        XCTAssertEqual(
            TomAppSession.text(app, identifier: "notes") ?? "", "",
            "the editor's empty notes field was not empty"
        )

        // Edit the populated note: the walk's grant lands on the same field
        // — it remains the keyboard target — and the typed replacement is
        // the field's exact raw source, markers and all. (The walk's
        // whole-selection makes the typing replace — the replace-on-type
        // convention every rename in this file rides.)
        try TomAppSession.focus(app, identifier: "roses", maxHops: 24)
        try TomAppSession.activate(app)
        let rosesFocused = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier == %@ AND hasKeyboardFocus == 1", "roses")
        ).firstMatch
        XCTAssertTrue(rosesFocused.waitForExistence(timeout: 10), "the roses field never took focus")
        try TomAppSession.enter(app, "**Shipped** the release twice", identifier: "roses")
        XCTAssertEqual(
            TomAppSession.text(app, identifier: "roses"), "**Shipped** the release twice",
            "the edited roses field never carried its exact raw source"
        )

        // Cancel discards the draft — and the saved content stands: the
        // meeting reopens into the editor wearing its original source.
        try TomAppSession.focus(app, identifier: "cancel", maxHops: 24)
        try TomAppSession.activate(app)
        try TomAppSession.focus(app, identifier: "meeting-1", maxHops: 24)
        try TomAppSession.activate(app)
        try TomAppSession.focus(app, identifier: "meeting-view-edit", maxHops: 24)
        try TomAppSession.activate(app)
        try TomAppSession.wait(app, identifier: "roses")
        XCTAssertEqual(
            TomAppSession.text(app, identifier: "roses"), "**Shipped** the release",
            "Cancel left the saved content changed"
        )

        // And the all-empty meeting (Review Focus 3's other half): out of
        // the editor and into the noteless meeting's viewer — it says "No
        // notes recorded." quietly instead of drawing four empty headings.
        try TomAppSession.focus(app, identifier: "cancel", maxHops: 24)
        try TomAppSession.activate(app)
        try TomAppSession.focus(app, identifier: "meeting-2", maxHops: 24)
        try TomAppSession.activate(app)
        XCTAssertTrue(
            TomAppSession.textElement(app, "No notes recorded.").waitForExistence(timeout: 10),
            "the all-empty viewer never said so"
        )
        XCTAssertFalse(
            TomAppSession.textElement(app, "Roses (wins, things going well)").exists,
            "the all-empty viewer drew an empty section heading"
        )
    }
}
