import XCTest

// Ports of the archived-person and row-archive halves of the Dart flow tests
// (`person_flow_test.dart`'s disclosure and archive beats, `home_screen.dart`'s
// confirm-archive dialog) — the list side only; the person *detail*'s
// edit/archive route is Task 11's, and its edit beat stays there.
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
// build — the launch is the state Dart's callback produced.
//
// Identifier literals at the call sites, as everywhere here (`TomAppSession`'s
// header); the shared row-control identifiers (`archive-person` on every
// row's archive button) are deliberately non-unique — these seeds keep at
// most one active row visible where the test acts, so firstMatch is the
// right row.

@MainActor
final class PersonFlowTests: XCTestCase {
    /// Serializes a seed document, as in `DueListTests`.
    private func seed(_ payload: [String: Any]) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: payload)
        return String(decoding: data, as: UTF8.self)
    }

    /// Crosses from the queue to the people list the way a user does: fire
    /// the focused due row and wait for People's heading. Alice weekly 20
    /// days anchored is due in every seed here, and a fresh scratch database
    /// numbers her `due-1`.
    private func goToPeople(_ app: XCUIApplication) throws {
        try TomAppSession.wait(app, identifier: "due-1")
        try TomAppSession.pressFocused(app, identifier: "due-1")
        try TomAppSession.wait(app, identifier: "people")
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

        // Collapsed: the count and the promise Dart's words keep, and no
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

        // Restored: back in the active rows and back with Dart's cadence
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

}
