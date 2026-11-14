import XCTest

// Ports of the old person flow (the old person-flow suite): the disclosure and
// row-archive halves through the old home screen's confirm dialog, and the
// detail side — the pre-filled edit that saves in place with the anchor
// carried, and the detail's own archive→confirm→back route (Task 11). The
// edit beat types name and notes where the old app also switched the cadence picker:
// no drivable channel exists for a picker on this runner (the ledger's
// Ruling C), and cadence-edit saving is a model unit test instead.
//
// Both ports reach their controls through the debug focus router
// (`TomAppSession.focus`): a "Focus Next" menu click is one hop, the topmost
// claiming screen advances its *logical* walk and reports the stop it points
// at through the invisible `focus-report` text, and an "Activate Focused"
// menu click fires that stop through the screen's own action code
// (`AppModel`'s router tells why the walk is logical and why a menu stands in
// for Tab and Return: no click lands on this runner's window contents, no Tab
// keystroke reaches a split-detail's stops, and after a programmatic split
// navigation no focus write a detail makes lands at all — the Task 10
// rulings). Sheets claim the walk above their presenter and hand it back on
// dismiss, so a sheet's walk starts from its first declared stop (Cancel)
// while the list's report is hidden behind it.
//
// The seeded person arrives *already* archived (`TestSeed`'s optional
// "archived" flag through the real `setPersonArchived`) rather than by
// driving an archive dialog the disclosure test would otherwise have to
// build — the launch is the state the old app's callback produced.
//
// Identifier literals at the call sites, as everywhere here (`TomAppSession`'s
// header); the shared row-control identifiers (`archive-person` on every
// row's archive button) are deliberately non-unique — these seeds keep at
// most one active row visible where the test acts, so firstMatch is the
// right row.

@MainActor
final class PersonFlowTests: XCTestCase {
    /// The UTC calendar the seed's day arithmetic uses — anchors are UTC day
    /// counts (`TestSeed`'s seam), so the test's arithmetic must not drift
    /// into the machine's zone.
    private var utcCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    /// The day `days` before UTC today, as a Date.
    private func dayMinus(_ days: Int) -> Date {
        utcCalendar.date(byAdding: .day, value: -days, to: Date())!
    }

    /// `ymd`'s format over the day's UTC parts — what the detail renders
    /// from a `CalendarDay`, with no local-zone round trip in between.
    private func ymd(_ day: Date) -> String {
        let parts = utcCalendar.dateComponents([.year, .month, .day], from: day)
        return String(format: "%d-%02d-%02d", parts.year!, parts.month!, parts.day!)
    }

    /// Crosses from the queue to the people list the way a user does now:
    /// fire the focused due row — which lands on the person *detail*, the old app's
    /// pushed-route semantics (Ruling A), and the detail shares the "people"
    /// identifier so this wait answers in either mode — then fire the
    /// detail's back button to arrive at the list, exactly where a user who
    /// pressed back would be. Alice weekly 20 days anchored is due in every
    /// seed here, and a fresh scratch database numbers her `due-1`.
    private func goToPeople(_ app: XCUIApplication) throws {
        try TomAppSession.wait(app, identifier: "due-1")
        try TomAppSession.pressFocused(app, identifier: "due-1")
        try TomAppSession.wait(app, identifier: "people")
        try TomAppSession.focus(app, identifier: "person-back")
        try TomAppSession.activate(app)
    }

    /// The archived disclosure: a collapsed line that says someone is out of
    /// the queue, a fire that opens it to a restore button, and a fire of
    /// that button that puts the person back. Bob is seeded archived on
    /// purpose — a monthly anchored five days back is due *because* he is
    /// archived and absent from the queue, and returns not-due the moment he
    /// is restored, so the same seed proves both sides without a date moving.
    func testArchivedDisclosureRoundTrip() throws {
        let app = TomAppSession.launch(
            dbDirectory: TomAppSession.scratch(prefix: "person-archived"),
            seed: try seed([
                "people": [
                    ["name": "Alice", "cadence": "weekly", "anchorDaysAgo": 20],
                    ["name": "Bob", "cadence": "monthly", "anchorDaysAgo": 5,
                     "archived": true],
                ],
            ])
        )
        defer { app.terminate() }
        try goToPeople(app)

        // Collapsed: the count and the promise the old app's words keep, and no
        // restore button — Bob is named by count, not reachable.
        XCTAssertTrue(
            TomAppSession.textElementContaining(app, "Archived (1)")
                .waitForExistence(timeout: 10),
            "the collapsed archived line never counted Bob"
        )
        XCTAssertTrue(
            TomAppSession.textElementContaining(app, "Out of the queue").exists,
            "the collapsed archived line never promised what staying archived keeps"
        )
        XCTAssertFalse(TomAppSession.element(app, identifier: "restore-2").exists)

        // Opened: the hint gives its place to the row, and the row carries
        // its restore button.
        try TomAppSession.focus(app, identifier: "toggle-archived")
        try TomAppSession.activate(app)
        try TomAppSession.wait(app, identifier: "restore-2")
        XCTAssertTrue(TomAppSession.element(app, identifier: "archived-2").exists)
        XCTAssertTrue(
            TomAppSession.textElementContaining(app, "Out of the queue")
                .waitForNonExistence(timeout: 10),
            "the collapsed hint outstayed the opening"
        )

        // Restored: back in the active rows and back with the old app's cadence
        // line; the whole archived section is gone with its last member, so
        // "Archived" no longer reads anywhere — safe against the rows'
        // "Archive" buttons, because "Archive" does not contain "Archived".
        try TomAppSession.focus(app, identifier: "restore-2")
        try TomAppSession.activate(app)
        XCTAssertTrue(
            TomAppSession.textElement(app, "Bob").waitForExistence(timeout: 10),
            "the restored person never rejoined the active rows"
        )
        XCTAssertTrue(
            TomAppSession.textElementContaining(app, "Archived")
                .waitForNonExistence(timeout: 10),
            "the archived section outstayed its last member"
        )
        XCTAssertTrue(
            TomAppSession.textElement(app, "monthly · 0 open items").exists,
            "the restored row never read its cadence line"
        )
    }

    /// The row's archive asks first: firing a row's archive control opens a
    /// sheet that names the person and promises history survives, and only
    /// the sheet's confirm archives — the row button alone changes nothing,
    /// which the sheet's very existence proves.
    func testRowArchiveAsksFirst() throws {
        let app = TomAppSession.launch(
            dbDirectory: TomAppSession.scratch(prefix: "person-archive"),
            seed: try seed([
                "people": [["name": "Alice", "cadence": "weekly", "anchorDaysAgo": 20]],
            ])
        )
        defer { app.terminate() }
        try goToPeople(app)

        // The row is the list's first walk stop; its archive button is the
        // next one, one hop away.
        try TomAppSession.focus(app, identifier: "archive-person")
        try TomAppSession.activate(app)
        XCTAssertTrue(
            TomAppSession.textElement(app, "Archive Alice?").waitForExistence(timeout: 10),
            "the archive sheet never named the person it was asking about"
        )
        XCTAssertTrue(
            TomAppSession.textElementContaining(app, "every meeting, item and note stays")
                .exists,
            "the archive sheet never promised what archiving keeps"
        )

        // A bare Return must not answer a destructive question. The
        // redesign once put Archive in the sheet's confirmation slot, which
        // makes it the window's default button, and a Return archived the
        // person unasked — so Return is typed here at the open sheet and the
        // sheet must still be standing, Alice still active, afterwards.
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(
            TomAppSession.textElement(app, "Archive Alice?").waitForExistence(timeout: 2),
            "a bare Return closed the archive sheet — the destructive button is the default"
        )
        XCTAssertFalse(
            TomAppSession.textElementContaining(app, "Archived (1)").exists,
            "a bare Return archived Alice without anyone confirming"
        )

        // Confirm, and she leaves the active rows — silently, as live's
        // confirm did; the vanishing row and the new count are the report.
        // The sheet owns the walk now; it opened parked on Cancel, and
        // confirm is the next stop, one hop away.
        try TomAppSession.focus(app, identifier: "confirm-archive")
        try TomAppSession.activate(app)
        XCTAssertTrue(
            TomAppSession.textElement(app, "Alice").waitForNonExistence(timeout: 10),
            "the confirmed archive left her row in the list"
        )
        XCTAssertTrue(
            TomAppSession.textElementContaining(app, "Archived (1)")
                .waitForExistence(timeout: 10),
            "the archive never reached the collapsed count"
        )
    }

    /// The remaining old-app edit beat: the edit form opens pre-filled, a rename
    /// and a notes edit save *in place*, and cadenceAnchor/email/team ride
    /// through untouched — the visible anchor proof is the detail's cadence
    /// line, asserted with the seeded anchor's `ymd` both before and after
    /// the save, and the stored notes/email read through a reopened form
    /// (where the replaced old notes are meaningfully *gone*). Cadence
    /// switching is Ruling C's — typed here as name and notes instead.
    func testEditPersonPrefilledAndSavesInPlace() throws {
        let app = TomAppSession.launch(
            dbDirectory: TomAppSession.scratch(prefix: "person-edit"),
            seed: try seed([
                "people": [[
                    "name": "Alice", "email": "alice@example.com", "team": "Platform",
                    "cadence": "weekly", "anchorDaysAgo": 20, "notes": "Prefers mornings",
                ]],
            ])
        )
        defer { app.terminate() }

        // The drill-in lands on the detail (Ruling A), and its cadence line
        // carries the anchor and the team — the before-save half of the
        // anchor-carried proof.
        try TomAppSession.wait(app, identifier: "due-1")
        try TomAppSession.pressFocused(app, identifier: "due-1")
        try TomAppSession.wait(app, identifier: "people")
        let anchored = "weekly · anchored \(ymd(dayMinus(20))) · Platform"
        XCTAssertTrue(
            TomAppSession.textElementContaining(app, anchored).waitForExistence(timeout: 10),
            "the detail never read the seeded anchor and team"
        )

        // The edit form pre-fills from the store — email and notes read
        // through their fields' value channel.
        try TomAppSession.focus(app, identifier: "edit-person")
        try TomAppSession.activate(app)
        XCTAssertTrue(
            TomAppSession.textElementContaining(app, "alice@example.com")
                .waitForExistence(timeout: 10),
            "the edit form never pre-filled the email"
        )
        XCTAssertTrue(
            TomAppSession.textElementContaining(app, "Prefers mornings")
                .waitForExistence(timeout: 10),
            "the edit form never pre-filled the notes"
        )

        // Rename — the name field holds the focus the sheet granted it on
        // open, and typing replaces the pre-filled text (Ruling D; the exact
        // header assertions after save are that convention's verifier).
        try TomAppSession.enter(app, "Alice Two", identifier: "person-name")
        // The notes stop doubles as the late-focus-write proof (Ruling E): an
        // @FocusState write made after the sheet fully drew and the walk
        // hopped must still vend keyboard focus for `enter` to land.
        try TomAppSession.focus(app, identifier: "person-notes")
        try TomAppSession.activate(app)
        try TomAppSession.enter(app, "Runs async 1:1s", identifier: "person-notes")
        try TomAppSession.focus(app, identifier: "person-save")
        try TomAppSession.activate(app)

        // Saved in place: the walk answers the detail again (the sheet
        // released it — while the form owned the walk this report was the
        // form's and no hop would name `person-back`), the header carries
        // the new name, and the anchor line survives the save intact.
        try TomAppSession.focus(app, identifier: "person-back")
        XCTAssertTrue(
            TomAppSession.textElement(app, "Alice Two").waitForExistence(timeout: 10),
            "the saved name never reached the detail"
        )
        XCTAssertTrue(
            TomAppSession.textElement(app, "Alice").waitForNonExistence(timeout: 10),
            "the old name outstayed the save"
        )
        XCTAssertTrue(
            TomAppSession.textElementContaining(app, anchored).exists,
            "the save lost the anchor the detail had just read"
        )

        // The stored truth, read through a reopened form: new notes present,
        // old notes gone everywhere, email carried (team rode through the
        // anchored line above).
        try TomAppSession.focus(app, identifier: "edit-person")
        try TomAppSession.activate(app)
        XCTAssertTrue(
            TomAppSession.textElementContaining(app, "Runs async 1:1s")
                .waitForExistence(timeout: 10),
            "the new notes never reached the reopened form"
        )
        XCTAssertTrue(
            TomAppSession.textElementContaining(app, "Prefers mornings")
                .waitForNonExistence(timeout: 10),
            "the old notes outstayed the save"
        )
        XCTAssertTrue(
            TomAppSession.textElementContaining(app, "alice@example.com").exists,
            "the save lost the email"
        )
    }

    /// The detail's own archive route (the spec's §4 promise): firing the
    /// detail toolbar's archive asks through the same confirm sheet the list
    /// uses, and confirming lands back on the list — the old app's detail popped
    /// back, so the archived card must *not* outstay the confirmation, and
    /// the collapsed count is the list's voice answering.
    func testDetailArchiveConfirmsAndBacksOutToList() throws {
        let app = TomAppSession.launch(
            dbDirectory: TomAppSession.scratch(prefix: "person-detail-archive"),
            seed: try seed([
                "people": [["name": "Alice", "cadence": "weekly", "anchorDaysAgo": 20]],
            ])
        )
        defer { app.terminate() }
        try TomAppSession.wait(app, identifier: "due-1")
        try TomAppSession.pressFocused(app, identifier: "due-1")
        try TomAppSession.wait(app, identifier: "edit-person")

        // Ask: the shared sheet names her; the detail's report hides beneath
        // its own sheet, so the walk now runs the sheet's stops.
        try TomAppSession.focus(app, identifier: "archive-person", maxHops: 24)
        try TomAppSession.activate(app)
        XCTAssertTrue(
            TomAppSession.textElement(app, "Archive Alice?").waitForExistence(timeout: 10),
            "the detail's archive never asked through the shared sheet"
        )
        try TomAppSession.focus(app, identifier: "confirm-archive")
        try TomAppSession.activate(app)

        // Back on the list, not parked on an archived detail: the card is
        // gone, the row left the active list, and the collapsed count took
        // her.
        XCTAssertTrue(
            TomAppSession.textElementContaining(app, "Archived — out of the queue")
                .waitForNonExistence(timeout: 10),
            "the archived card outstayed the detail it belonged to"
        )
        XCTAssertTrue(
            TomAppSession.textElement(app, "Alice").waitForNonExistence(timeout: 10),
            "the archived person stayed in the active rows"
        )
        XCTAssertTrue(
            TomAppSession.textElementContaining(app, "Archived (1)")
                .waitForExistence(timeout: 10),
            "the archive never reached the list's collapsed count"
        )
    }

    /// The people list's own row owes the same activation as the queue's —
    /// typed as a button vending its drill-in, where the shipped row was
    /// plain text carrying only a Return handler and the user's mouse found
    /// nothing. `DueListTests.testTheQueueRowVendsAPressableActivation`
    /// carries the contract and the forensics of why a synthesized pointer
    /// proves nothing here; standing on the list via `goToPeople`, Alice's
    /// row (`person-1`, first in a fresh scratch database) must answer the
    /// button query.
    func testThePeopleListRowVendsAPressableActivation() throws {
        let app = TomAppSession.launch(
            dbDirectory: TomAppSession.scratch(prefix: "person-press"),
            seed: try seed([
                "people": [
                    ["name": "Alice", "cadence": "weekly", "anchorDaysAgo": 20],
                    ["name": "Bob", "cadence": "monthly", "anchorDaysAgo": 5],
                ],
            ])
        )
        defer { app.terminate() }
        try goToPeople(app)

        try TomAppSession.wait(app, identifier: "person-1")
        XCTAssertTrue(
            app.buttons["person-1"].waitForExistence(timeout: 10),
            "the people row vend no activation — no way in for a pointer or a VoiceOver user"
        )
    }

}
