import XCTest

// Port of the old recording-flow suite's beats — record a 1:1 from the
// person detail, type all four note fields, spawn two items through the
// form's own fields, complete one, and watch the due queue answer the
// meeting. The old app built its fixture through
// widget callbacks in setup; this port launches into the same state through
// `TestSeed` (a weekly person anchored six days back with no meeting is
// due by construction — one arrived slot, so a meeting recorded today
// settles the queue under the settled-slot rule), and drives the record sheet through
// `TomAppSession`'
// walk channels exactly as `EditFlowTests` drives the editor's.
//
// The save is fired through the walk rather than `tap`: the notes field holds
// real focus when save is reached, and a typed Return out of a plain-style
// field never routes to the default button on this OS (the Task 11 finding).
// The exit to the people list is the debug leaf "Go to People", which clears
// the selection so the list's walk answers. The queue beat ends on a debug menu
// leaf, "Go to Due List", because rail clicks stay inert under automation
// (the ledger's ruling); it writes the same `selection` the rail would.
//
// Item ids are 1 ("Review deck") and 2 ("Book offsite"); the meeting is 1.
// Identifier literals at the call sites, as everywhere here.

@MainActor
final class RecordingFlowTests: XCTestCase {
    /// The whole ported flow: due row → record sheet → two typed items and
    /// notes → save → complete one item → back out → the queue reads nobody
    /// due.
    func testRecordAOneOnOneGetItsItemsCompleteOneAndClearTheQueue() throws {
        let app = TomAppSession.launch(
            dbDirectory: TomAppSession.scratch(prefix: "recording-flow"),
            seed: try seed([
                "people": [["name": "Alice", "cadence": "weekly", "anchorDaysAgo": 6]],
            ])
        )
        defer { app.terminate() }

        // Fire the focused due row: the detail opens, and its name line is
        // the landmark the people list vends. Nothing is open, nothing has
        // been met — both empty lines are on screen, waiting to be wrong.
        try TomAppSession.wait(app, identifier: "due-1")
        try TomAppSession.pressFocused(app, identifier: "due-1")
        try TomAppSession.wait(app, identifier: "people")
        XCTAssertTrue(
            TomAppSession.textElement(app, "Open items").waitForExistence(timeout: 10),
            "the detail never drew its open-items section"
        )
        XCTAssertTrue(
            TomAppSession.textElementContaining(app, "No meetings yet")
                .waitForExistence(timeout: 10),
            "a person never met did not read as never met"
        )

        // The record sheet: the toolbar button opens it, and it titles
        // itself with the person it is about. Real focus parks on the summary
        // on open — the old app's autofocus — so the first typing needs no walk.
        try TomAppSession.focus(app, identifier: "record-meeting", maxHops: 24)
        try TomAppSession.activate(app)
        try TomAppSession.wait(app, identifier: "summary")
        XCTAssertTrue(
            TomAppSession.textElement(app, "1:1 with Alice").waitForExistence(timeout: 10),
            "the record sheet never named the person"
        )
        try TomAppSession.enter(app, "Sync", identifier: "summary")

        // The four note fields, in body order: type into each — roses,
        // thorns, help needed, then the long-standing notes field (its
        // identifier is unchanged).
        try TomAppSession.focus(app, identifier: "roses", maxHops: 24)
        try TomAppSession.activate(app)
        try TomAppSession.enter(app, "Shipped the release", identifier: "roses")
        try TomAppSession.focus(app, identifier: "thorns", maxHops: 24)
        try TomAppSession.activate(app)
        try TomAppSession.enter(app, "Review queue grew", identifier: "thorns")
        try TomAppSession.focus(app, identifier: "help-needed", maxHops: 24)
        try TomAppSession.activate(app)
        try TomAppSession.enter(app, "A second reviewer", identifier: "help-needed")
        try TomAppSession.focus(app, identifier: "notes", maxHops: 24)
        try TomAppSession.activate(app)
        try TomAppSession.enter(app, "Talked through Q4", identifier: "notes")

        // The item rows: type the first, press the add button to grow a
        // second, type it too — the blank starter row is filled, not skipped.
        try TomAppSession.focus(app, identifier: "item-0", maxHops: 24)
        try TomAppSession.activate(app)
        try TomAppSession.enter(app, "Review deck", identifier: "item-0")
        try TomAppSession.focus(app, identifier: "add-item", maxHops: 24)
        try TomAppSession.activate(app)
        try TomAppSession.focus(app, identifier: "item-1", maxHops: 24)
        try TomAppSession.activate(app)
        try TomAppSession.enter(app, "Book offsite", identifier: "item-1")

        // Save — through the walk, because the item field holds real focus
        // and this OS will not route its Return to the default button. The
        // save fires, and the rows underneath are already the meeting's
        // spawn.
        try TomAppSession.focus(app, identifier: "save", maxHops: 24)
        try TomAppSession.activate(app)
        try TomAppSession.wait(app, identifier: "complete-item-1")
        XCTAssertTrue(
            TomAppSession.textElement(app, "Review deck").exists,
            "the first spawned item never reached the detail"
        )
        XCTAssertTrue(
            TomAppSession.textElement(app, "Book offsite").exists,
            "the second spawned item never reached the detail"
        )
        XCTAssertTrue(
            TomAppSession.textElement(app, "Sync").exists,
            "the meeting row never carried its summary"
        )

        // Complete the first item: its reopen arrives, the done list's empty
        // line leaves, the done row keeps its words, and only the still-open
        // item keeps a complete button.
        try TomAppSession.focus(app, identifier: "complete-item-1", maxHops: 24)
        try TomAppSession.activate(app)
        try TomAppSession.wait(app, identifier: "reopen-1")
        XCTAssertFalse(
            TomAppSession.textElementContaining(app, "Nothing completed yet.").exists,
            "the done list claimed to be empty while its item sat completed"
        )
        XCTAssertFalse(
            TomAppSession.element(app, identifier: "complete-item-1").exists,
            "a completed item kept its complete button"
        )
        XCTAssertTrue(TomAppSession.textElement(app, "Review deck").exists)
        XCTAssertTrue(TomAppSession.textElement(app, "Book offsite").exists)

        // The people list beside the detail reads the old app's line: one
        // open item left standing. (The list is on screen the whole time
        // now; the leaf clears the selection so the list's walk is the
        // one answering, as the old back arrow left it.)
        try TomAppSession.menu(app, "TOM Test", "Go to People")
        XCTAssertTrue(
            TomAppSession.textElement(app, "weekly · 1 open items").waitForExistence(timeout: 10),
            "the people list never counted the one item left open"
        )

        // And the queue answers the meeting: the 1:1 recorded today falls
        // into the only arrived slot's window ([6 days back, next week)),
        // settling it — the queue reads nobody due.
        try TomAppSession.menu(app, "TOM Test", "Go to Due List")
        XCTAssertTrue(
            TomAppSession.textElementContaining(app, "Nobody is due. 🎉")
                .waitForExistence(timeout: 10),
            "recording the meeting today left Alice due"
        )
    }

    /// Paul's bug, reproduced on the roses field: type one line, press
    /// Return, type the second — the field's own value must come back with
    /// the newline between them. The report: Return selected the whole line
    /// instead of inserting the new line, so no second line was ever
    /// reachable. The typing channel is the one the whole suite rides —
    /// `typeText` into the field the product's focus contract granted.
    func testNoteFieldTakesATypedReturnAsANewLine() throws {
        let app = TomAppSession.launch(
            dbDirectory: TomAppSession.scratch(prefix: "multiline-note"),
            seed: try seed([
                "people": [["name": "Alice", "cadence": "weekly", "anchorDaysAgo": 6]],
            ])
        )
        defer { app.terminate() }

        try TomAppSession.wait(app, identifier: "due-1")
        try TomAppSession.pressFocused(app, identifier: "due-1")
        try TomAppSession.wait(app, identifier: "people")
        try TomAppSession.focus(app, identifier: "record-meeting", maxHops: 24)
        try TomAppSession.activate(app)
        try TomAppSession.wait(app, identifier: "summary")

        // The product's focus contract grants the roses field's focus —
        // the walk's focus write and a click land the same field in the
        // same state.
        try TomAppSession.focus(app, identifier: "roses", maxHops: 24)
        try TomAppSession.activate(app)
        let roses = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier == %@ AND hasKeyboardFocus == 1", "roses")
        ).firstMatch
        XCTAssertTrue(roses.waitForExistence(timeout: 10), "the roses field never took focus")

        roses.typeText("one\ntwo")

        XCTAssertEqual(
            TomAppSession.text(app, identifier: "roses"),
            "one\ntwo",
            "a typed Return in the roses field did not become a new line"
        )
    }

    /// The custom-schema beat: a seed's `schemaFields` replace the default
    /// schema for the launch — the file lands through `TestSeed`'s schema
    /// seam, written beside the store before the first frame, the app
    /// supplying the scratch directory — and the record sheet builds its
    /// note fields from that schema. A field the defaults never had
    /// (`follow_up`, not emailed) records its markdown through the
    /// harness's focus/activate/enter path, saves, and reads back both
    /// ways: the rendered words in the viewer, the exact source in the
    /// editor.
    func testCustomSchemaFieldRecordsItsMarkdownAndEditsItBack() throws {
        let app = TomAppSession.launch(
            dbDirectory: TomAppSession.scratch(prefix: "custom-schema"),
            seed: try seed([
                "people": [["name": "Alice", "cadence": "weekly", "anchorDaysAgo": 6]],
                "schemaFields": [
                    ["key": "follow_up", "label": "Follow up", "email": false],
                ],
            ])
        )
        defer { app.terminate() }

        try TomAppSession.wait(app, identifier: "due-1")
        try TomAppSession.pressFocused(app, identifier: "due-1")
        try TomAppSession.wait(app, identifier: "people")
        try TomAppSession.focus(app, identifier: "record-meeting", maxHops: 24)
        try TomAppSession.activate(app)
        try TomAppSession.wait(app, identifier: "summary")
        // The save refuses a blank summary and stays open — the parse both
        // meeting saves share — so the summary gets its words before the
        // walk to the note field. Real focus parks on the summary on open,
        // so this typing needs no walk.
        try TomAppSession.enter(app, "Sync", identifier: "summary")

        // The sheet's note fields are the schema's — the default four are
        // gone; the custom field is the one the walk grants. (The suite's
        // own idiom: `waitForNonExistence` under `XCTAssertTrue` — it
        // answers true the moment the element is absent, which is the
        // pass this assertion wants.)
        XCTAssertTrue(
            TomAppSession.element(app, identifier: "roses")
                .waitForNonExistence(timeout: 10),
            "the record sheet drew the default schema beside the custom one"
        )
        try TomAppSession.focus(app, identifier: "meeting-field:follow_up", maxHops: 24)
        try TomAppSession.activate(app)
        // The same field remains the keyboard target — the focus contract
        // every typing beat rides.
        let focused = app.descendants(matching: .any).matching(
            NSPredicate(
                format: "identifier == %@ AND hasKeyboardFocus == 1",
                "meeting-field:follow_up"
            )
        ).firstMatch
        XCTAssertTrue(
            focused.waitForExistence(timeout: 10), "the custom field never took focus"
        )
        try TomAppSession.enter(
            app, "**Ship** the follow-up", identifier: "meeting-field:follow_up"
        )

        // Save through the walk (the field holds real focus), and the
        // meeting lands on the detail.
        try TomAppSession.focus(app, identifier: "save", maxHops: 24)
        try TomAppSession.activate(app)
        try TomAppSession.wait(app, identifier: "meeting-1")

        // The viewer renders the custom field's markdown…
        try TomAppSession.focus(app, identifier: "meeting-1", maxHops: 24)
        try TomAppSession.activate(app)
        XCTAssertTrue(
            TomAppSession.textElementContaining(app, "Ship the follow-up")
                .waitForExistence(timeout: 10),
            "the viewer never rendered the custom field's markdown"
        )
        // …and the editor carries the exact source, markers and all.
        try TomAppSession.focus(app, identifier: "meeting-view-edit", maxHops: 24)
        try TomAppSession.activate(app)
        try TomAppSession.wait(app, identifier: "meeting-field:follow_up")
        XCTAssertEqual(
            TomAppSession.text(app, identifier: "meeting-field:follow_up"),
            "**Ship** the follow-up",
            "the editor never carried the custom field's source markdown"
        )
    }

    /// The refusal beat: a record save with an empty summary stays open, and
    /// the guard's sentence draws *inside* the sheet — the report banners ride
    /// over the window beneath this modal, so a refusal published only through
    /// the queue would be invisible while the sheet is up. Typing the summary
    /// clears the sentence, and the next save closes the sheet.
    func testRecordRefusalDrawsItsSentenceInsideTheSheet() throws {
        let app = TomAppSession.launch(
            dbDirectory: TomAppSession.scratch(prefix: "refusal"),
            seed: try seed([
                "people": [["name": "Alice", "cadence": "weekly", "anchorDaysAgo": 6]],
            ])
        )
        defer { app.terminate() }

        try TomAppSession.wait(app, identifier: "due-1")
        try TomAppSession.pressFocused(app, identifier: "due-1")
        try TomAppSession.wait(app, identifier: "people")
        try TomAppSession.focus(app, identifier: "record-meeting", maxHops: 24)
        try TomAppSession.activate(app)
        try TomAppSession.wait(app, identifier: "summary")

        // Save with the summary still empty — the parse's first guard. The
        // save fires through the walk, as everywhere here.
        try TomAppSession.focus(app, identifier: "save", maxHops: 24)
        try TomAppSession.activate(app)

        // The sheet stays open on the words, and the words are in the sheet:
        // the refusal sentence draws in-body, named by its identifier.
        XCTAssertTrue(
            TomAppSession.element(app, identifier: "summary").exists,
            "the refused save closed the sheet"
        )
        XCTAssertTrue(
            TomAppSession.element(app, identifier: "validation-error")
                .waitForExistence(timeout: 10),
            "the refusal never drew its sentence inside the sheet"
        )
        XCTAssertTrue(
            TomAppSession.textElementContaining(app, "A summary is required")
                .waitForExistence(timeout: 10),
            "the in-body sentence never carried the guard's words"
        )

        // Fix the summary — the typing clears the sentence — and save again:
        // the meeting lands and the sheet closes.
        try TomAppSession.focus(app, identifier: "summary", maxHops: 24)
        try TomAppSession.activate(app)
        try TomAppSession.enter(app, "Sync", identifier: "summary")
        XCTAssertTrue(
            TomAppSession.element(app, identifier: "validation-error")
                .waitForNonExistence(timeout: 10),
            "editing the summary left the refusal sentence standing"
        )
        try TomAppSession.focus(app, identifier: "save", maxHops: 24)
        try TomAppSession.activate(app)
        try TomAppSession.wait(app, identifier: "meeting-1")
    }
}
