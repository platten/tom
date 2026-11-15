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
//
// Task 7 grows this file with the chips: a feed event whose attendee matches a
// seeded person must draw its chip in the cell for `start_at` *in this
// machine's local calendar* (Review Focus 1 — the expected cell id is computed
// from the same UTC instant through `Calendar.current`, never hard-coded), and
// activating the chip's walk stop opens the details popover with the summary.
// The unassigned half (Review Focus 4) seeds an event whose attendee matches
// nobody, walks its chip, and drives the popover's Assign-person popup by the
// popup's own accessibility press then `pickPopup` — spike-4's channel, minus
// `openPopup`'s bring-forward, which hands key to the main window and
// dismisses a transient popover before the press can land. The chip ids
// `calendar-event-<n>` name the
// core's rowids: `TestSeed` applies feeds last and `upsert_events` inserts in
// ICS order, so a fresh scratch database numbers a two-VEVENT feed 1 and 2.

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

    // MARK: - Task 7: chips and the details popover

    /// The one seeded state both chip tests launch into: Ada with an email,
    /// and a feed carrying two events on August 13 UTC — one whose attendee
    /// matches Ada (`Synced standup`, rowid 1), one whose attendee matches
    /// nobody (`Studio class`, rowid 2). The month pin parks the grid on
    /// August wherever the wall clock sits, and events landing mid-month stay
    /// inside it in every time zone on earth.
    private func launchChipCalendar() -> XCUIApplication {
        let spec = try! seed([
            "people": [["name": "Ada", "email": "ada@example.com", "cadence": "none"]],
            "feeds": [[
                "label": "Work", "source": "https://x/feed.ics",
                "ics": """
                BEGIN:VCALENDAR
                VERSION:2.0
                PRODID:-//tom tests//EN
                BEGIN:VEVENT
                UID:sync-1@feed
                SUMMARY:Synced standup
                DTSTART:20260813T043000Z
                DTEND:20260813T050000Z
                ATTENDEE:mailto:ada@example.com
                END:VEVENT
                BEGIN:VEVENT
                UID:stray-2@feed
                SUMMARY:Studio class
                DTSTART:20260813T120000Z
                ATTENDEE:mailto:nobody@example.com
                END:VEVENT
                END:VCALENDAR
                """,
            ]],
        ])
        return TomAppSession.launch(
            dbDirectory: TomAppSession.scratch(prefix: "calendar"),
            seed: spec,
            section: "calendar",
            calendarMonth: "2026-08"
        )
    }

    /// The cell id the chip must land in, computed exactly as Review Focus 1
    /// demands: the UTC instant becomes a `Date`, and `Calendar.current` says
    /// which local calendar day that instant is — the same zero-padded
    /// `calendar-day-yyyy-MM-dd` shape `TomIdentifiers.calendarDay` builds. On
    /// a machine west of UTC the standup lives on the 12th locally; the test
    /// follows, because the screen must.
    private func localCellId(
        year: Int, month: Int, day: Int, hour: Int, minute: Int
    ) -> String {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        let instant = utc.date(
            from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute)
        )!
        let local = Calendar.current.dateComponents([.year, .month, .day], from: instant)
        return String(format: "calendar-day-%04d-%02d-%02d", local.year!, local.month!, local.day!)
    }

    func testMatchedEventChipLandsOnLocalDayCellAndOpensDetailsWithSummary() throws {
        let app = launchChipCalendar()
        defer { app.terminate() }

        // The August grid is up (the pin's own witness, cheap to re-read).
        assertMonth(app, "August 2026", "the chip launch's pin")

        // Review Focus 1: the chip rides the cell for the event's LOCAL day.
        let cell = TomAppSession.element(app, identifier: localCellId(year: 2026, month: 8, day: 13, hour: 4, minute: 30))
        XCTAssertTrue(
            cell.waitForExistence(timeout: 10),
            "the cell for the standup's local day never appeared"
        )
        let chip = TomAppSession.element(app, identifier: "calendar-event-1")
        XCTAssertTrue(
            chip.waitForExistence(timeout: 10),
            "the attendee-matched event drew no chip (calendar-event-1)"
        )
        // Containment without a promoted-group query: the chip's rect sits in
        // its cell's rect (grown by 2 pt against rounding) — the chip is a
        // sibling of the promoted cell container, found by its own id, and it
        // belongs to THIS cell and no other.
        XCTAssertTrue(
            cell.frame.insetBy(dx: -2, dy: -2).contains(chip.frame),
            "the chip is drawn outside the cell for the event's local day"
        )

        // The walk reaches the chip's stop and activating it is the chip's
        // real action: the details popover opens and reads the summary.
        try TomAppSession.focus(app, identifier: "calendar-event-1")
        try TomAppSession.activate(app)
        XCTAssertTrue(
            TomAppSession.element(app, identifier: "calendar-event-details").waitForExistence(timeout: 10),
            "activating the chip's stop opened no details popover"
        )
        XCTAssertTrue(
            TomAppSession.textElement(app, "Synced standup").waitForExistence(timeout: 10),
            "the details popover never read the event's summary"
        )
    }

    func testUnassignedEventChipOffersAssignPickerAndPersonChoiceSticks() throws {
        let app = launchChipCalendar()
        defer { app.terminate() }

        // Review Focus 4, user-visible half: an event whose attendee matched
        // nobody still renders — its chip is there even though no person is.
        let chip = TomAppSession.element(app, identifier: "calendar-event-2")
        XCTAssertTrue(
            chip.waitForExistence(timeout: 10),
            "the event whose attendee matched nobody drew no chip"
        )

        try TomAppSession.focus(app, identifier: "calendar-event-2")
        try TomAppSession.activate(app)
        XCTAssertTrue(
            TomAppSession.element(app, identifier: "calendar-event-details").waitForExistence(timeout: 10),
            "the unassigned event's chip opened no details popover"
        )
        XCTAssertTrue(
            TomAppSession.textElement(app, "Studio class").waitForExistence(timeout: 10),
            "the unassigned event's popover never read its summary"
        )

        // The popover carries the fix in itself: an Assign-person popup,
        // pressed through the accessibility channel that opened the interval
        // popup (a mouse would reach nothing here). But NOT through
        // `openPopup`: its `bringForward` hands key to the MAIN window, and a
        // macOS popover is transient — it dismissed itself before the press
        // ever ran. And this popup was doubly unreachable when first wired: an
        // AX dump showed an identifier on the popover's content ROOT
        // overwriting every leaf's own, so `event-assign` matched nothing even
        // with the popover demonstrably open — which is why the product rides
        // `calendar-event-details` on the summary leaf instead. Here the app
        // is already frontmost — the walk drives menu leaves — so the popup's
        // own AX press is all it needs.
        let assign = TomAppSession.element(app, identifier: "event-assign")
        XCTAssertTrue(
            assign.waitForExistence(timeout: 10),
            "the unassigned event's popover offers no assign popup (event-assign)"
        )
        assign.click()
        try TomAppSession.pickPopup(app, title: "Ada")

        // The pick is an immediate edit: the event has a person now, so the
        // popover names that person and stops offering the picker.
        XCTAssertTrue(
            TomAppSession.textElement(app, "Ada").waitForExistence(timeout: 10),
            "after picking Ada the popover never named her"
        )
        XCTAssertFalse(
            TomAppSession.element(app, identifier: "event-assign").exists,
            "the popover still offers an assign picker for an event that has a person"
        )
    }
}
