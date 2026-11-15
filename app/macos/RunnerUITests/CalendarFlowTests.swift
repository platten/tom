import XCTest

// Calendar plan, Task 6: the month header. The screen opens on the month
// TOM_TEST_CALENDAR_MONTH names, and prev/next walk it month by month —
// including the two edges where hand arithmetic goes wrong (August 2026 grows
// to six rows; July gives it back). Correctness of *which month* is the point:
// no assertion here cares about row height, only that the header reads the
// month the walk says it should. The events themselves arrive with Task 7's
// chips; this test seeds one person so the screen has a database worth
// opening, and nothing more.
//
// Identifiers are literals written at the call site — the `TomAppSession`
// discipline; the product's `TomIdentifiers` holds the same strings and a
// rename the tests can't see is exactly what this file is for. The month name
// waits through `textElement` (the value-equality query every flow test uses
// for changing words) before the identifier read, because after a menu-driven
// shift the value lands one render later than the click.

@MainActor
final class CalendarFlowTests: XCTestCase {
    func testMonthHeaderOpensPinnedAndWalksPrevAndNext() throws {
        let people = try seed(["people": [["name": "Ada", "cadence": "none"]]])
        let app = TomAppSession.launch(
            dbDirectory: TomAppSession.scratch(prefix: "calendar"),
            seed: people,
            section: "calendar",
            calendarMonth: "2026-08"
        )
        defer { app.terminate() }

        // The launch seam pinned the month: TOM_TEST_CALENDAR_MONTH=2026-08
        // opens August, not the wall-clock month.
        assertMonth(app, "August 2026", "the launch pin (TOM_TEST_CALENDAR_MONTH=2026-08)")

        // The walk's stops carry their real actions: activating the next stop
        // shifts the grid exactly one month forward…
        try TomAppSession.focus(app, identifier: "calendar-next")
        try TomAppSession.activate(app)
        assertMonth(app, "September 2026", "next from August")

        // …and prev walks back one, twice: September → August → July. Two
        // prev activations against the same stop also prove the walk settles
        // where it stopped — a second focus of "calendar-prev" takes no hop.
        try TomAppSession.focus(app, identifier: "calendar-prev")
        try TomAppSession.activate(app)
        assertMonth(app, "August 2026", "prev from September")
        try TomAppSession.focus(app, identifier: "calendar-prev")
        try TomAppSession.activate(app)
        assertMonth(app, "July 2026", "prev from August")
    }

    /// Waits for the header to read `expected` (the words appear as an
    /// element's value) and then reads the same sentence off the titled
    /// element itself, so a correct month drawn somewhere other than the
    /// header cannot pass.
    private func assertMonth(_ app: XCUIApplication, _ expected: String, _ reachedBy: String) {
        XCTAssertTrue(
            TomAppSession.textElement(app, expected).waitForExistence(timeout: 10),
            "after \(reachedBy) the screen never read \"\(expected)\" anywhere"
        )
        XCTAssertEqual(
            TomAppSession.text(app, identifier: "calendar-title"), expected,
            "after \(reachedBy) the month header (calendar-title) does not read \"\(expected)\""
        )
    }
}
