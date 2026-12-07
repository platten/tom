import XCTest

// The Items screen: the rail's row between Due and Calendar, every open
// action item from every person in the core's own priority order, resolvable
// in place. The screen has no commands of its own, so it is reached the way
// the calendar is — through the launch seam's `section:` — and driven the
// way every screen here is driven: the focus walk's stops carry the real
// actions (complete, carry, edit), and the sheet's Save is pressed the way
// the edit flow has always pressed it.
//
// Identifiers are literals at the call site — the `TomAppSession` discipline.
// Item ids are the core's rowids on a fresh scratch database: people and
// meetings seed first, and `newActionItems` creates in order, so Ada's two
// items are 1 and 2 (2 done) and Bob's is 3.

@MainActor
final class ItemsFlowTests: XCTestCase {
    /// The one seeded state every test launches into: two people, each with
    /// a meeting, one of whose items is already done — so the screen has a
    /// queue to count, a done row to leave out, and two names to subtitle
    /// with.
    private func launchItems() -> XCUIApplication {
        let spec = try! seed([
            "people": [
                ["name": "Ada", "cadence": "none"],
                ["name": "Bob", "cadence": "none"],
            ],
            "meetings": [
                ["person": "Ada", "occurredDaysAgo": 3, "summary": "sync",
                 "items": [["text": "Ship the report"], ["text": "Send the deck", "done": true]]],
                ["person": "Bob", "occurredDaysAgo": 2, "summary": "sync",
                 "items": [["text": "Draft the brief"]]],
            ],
        ])
        let app = TomAppSession.launch(
            dbDirectory: TomAppSession.scratch(prefix: "items"),
            seed: spec,
            section: "items"
        )
        return app
    }

    func testTheOpenListCountsNamesAndLeavesDoneOut() throws {
        let app = launchItems()
        defer { app.terminate() }

        // The queue is counted the way the due queue is: one heading.
        XCTAssertTrue(
            TomAppSession.textElement(app, "Open items (2)").waitForExistence(timeout: 10),
            "the screen never counted its two open items"
        )
        // Both people's items are in, subtitled with the person's name —
        // on this screen *whose* item it is is the point.
        XCTAssertTrue(
            TomAppSession.textElement(app, "Ada · new").waitForExistence(timeout: 10),
            "Ada's item carries no person subtitle"
        )
        XCTAssertTrue(
            TomAppSession.textElement(app, "Bob · new").waitForExistence(timeout: 10),
            "Bob's item carries no person subtitle"
        )
        // The done item is not open, so it is not here.
        XCTAssertFalse(
            TomAppSession.textElement(app, "Send the deck").exists,
            "a done item is standing in the open queue"
        )
    }

    func testCompleteAndCarryResolveInPlace() throws {
        let app = launchItems()
        defer { app.terminate() }
        try TomAppSession.wait(app, identifier: "items")

        // Complete Ada's item: the row leaves the queue and the heading
        // recounts — the movement is the news, the way it has always been.
        try TomAppSession.focus(app, identifier: "complete-item-1")
        try TomAppSession.activate(app)
        XCTAssertTrue(
            TomAppSession.textElement(app, "Open items (1)").waitForExistence(timeout: 10),
            "completing the item left the queue still counting two"
        )
        XCTAssertFalse(
            TomAppSession.textElement(app, "Ship the report").exists,
            "the completed item is still standing in the queue"
        )

        // Carry Bob's: the item stays — carrying resolves it into the next
        // 1:1, not out of the queue — and the subtitle reads the carry.
        try TomAppSession.focus(app, identifier: "carry-item-3")
        try TomAppSession.activate(app)
        XCTAssertTrue(
            TomAppSession.textElement(app, "Bob · carried ×1").waitForExistence(timeout: 10),
            "the carried item's subtitle never read the carry"
        )
        XCTAssertTrue(
            TomAppSession.textElement(app, "Draft the brief").exists,
            "carrying dropped the item out of the queue"
        )
    }

    func testNoteRoundTripsThroughTheEditSheet() throws {
        let app = launchItems()
        defer { app.terminate() }
        try TomAppSession.wait(app, identifier: "items")

        // The row's edit stop opens the same sheet the person card's does.
        try TomAppSession.focus(app, identifier: "edit-item-3")
        try TomAppSession.activate(app)
        try TomAppSession.wait(app, identifier: "item-edit-note")

        // The note is free form: type it, save, and it stands in the row.
        try TomAppSession.enter(app, "Waiting on the vault", identifier: "item-edit-note")
        try TomAppSession.tap(app, identifier: "item-edit-save")
        XCTAssertTrue(
            TomAppSession.textElement(app, "Waiting on the vault").waitForExistence(timeout: 10),
            "the saved note never stood in the row"
        )
        // The text ride along untouched by a note save.
        XCTAssertTrue(TomAppSession.textElement(app, "Draft the brief").exists)
    }
}
