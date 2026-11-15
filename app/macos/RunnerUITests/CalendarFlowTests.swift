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

    // MARK: - Task 8: the create door, and the edit sheet behind it

    // Task 8 grows this file with the sheets. The create door is a *day click*,
    // and no synthesized mouse reaches window contents here — so the walk
    // carries a stand-in stop, `add-today`, whose activation runs exactly the
    // callback a cell click runs (schedule on today). Its sibling is the
    // per-event `event-edit-<id>` entry: walk a chip's details stop, then
    // this one, and its activation closes the popover and presents the edit
    // sheet (popovers refuse to coexist with sheets). Both are walk-only ids —
    // no visible control carries them, exactly like the sheets' long-standing
    // "cancel" and "date" reports.
    //
    // The edit sheet's time pickers are deliberately *not* typed into, and the
    // facts that decided it are on record because they cost five red runs:
    // activating the `edit-event-start` stop writes @FocusState as its real
    // action, but the leaves that *report* keyboard focus afterwards are five
    // identical id-less elements (AX element type 75, empty value), and a digit
    // typed through that predicate reaches the picker's subtree on some runs and
    // not others. Inside the picker there is nothing to aim at instead: its
    // subtree is three id-less leaves — raw types 79 (a stepper reporting the
    // normalized value 0.5), 59 and 60 — none an AXTextField, so
    // `descendants(matching: .textField)` matches zero elements and a click on
    // the picker container is refused ("No matches found"); an NSStepper takes
    // actions rather than children, so its arrows expose no buttons to press
    // either. The ruling: on this machine a SwiftUI DatePicker's time
    // components are an AX read-only mirror — a person's clicks drive Apple's
    // own NSDatePicker just fine, but XCUITest has no editable leaf. So the
    // edit sheet's time contract is witnessed by what identity can prove
    // without ever parsing a clock string off the screen: an untouched save
    // must preserve the stored time line exactly (a sheet that prefilled
    // anything but the row would move the event), and an endless event's save
    // must gain the end the picker shows it — start plus one hour, computed
    // here from stored instants, never read from the fields.

    /// The launch the create-door test needs: Ada alone on a fresh scratch
    /// database, opened straight to Calendar on the *wall-clock* month — no
    /// pin, because today must be on the grid for a create-on-today flow —
    /// and no feed, so the hand-created event is the database's first event
    /// rowid: `calendar-event-1`.
    private func launchTodayCalendar() -> XCUIApplication {
        let spec = try! seed(["people": [["name": "Ada", "cadence": "none"]]])
        return TomAppSession.launch(
            dbDirectory: TomAppSession.scratch(prefix: "calendar"),
            seed: spec,
            section: "calendar"
        )
    }

    /// Today's cell id, built the way `TomIdentifiers.calendarDay` builds it:
    /// zero-padded components of the wall-clock day, so the id names the same
    /// local cell the grid draws.
    private func todayCellId() -> String {
        let parts = Calendar.current.dateComponents([.year, .month, .day], from: Date())
        return String(format: "calendar-day-%04d-%02d-%02d", parts.year!, parts.month!, parts.day!)
    }

    /// The short-locale clock words the product would print for an instant —
    /// the same `.timeStyle = .short` read `timeRange(of:)` takes, so an
    /// assertion on the popover's time line speaks the machine's own language.
    private func shortTime(_ instant: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        return formatter.string(from: instant)
    }

    // An empty database is the one launch that cannot schedule anything: an
    // event always needs a person, and there is nobody. The sheet says so out
    // loud where its Save would otherwise be a silently dead button, and the
    // save stop's activation — the walk firing the control's real action —
    // creates nothing while the sheet stands open to fix.
    func testAddSheetOnAnEmptyDatabaseSaysWhyItCannotSaveAndSavingCreatesNothing() throws {
        let spec = try! seed(["people": [String]()])
        let app = TomAppSession.launch(
            dbDirectory: TomAppSession.scratch(prefix: "calendar"),
            seed: spec,
            section: "calendar"
        )
        defer { app.terminate() }

        try TomAppSession.focus(app, identifier: "add-today")
        try TomAppSession.activate(app)
        XCTAssertTrue(
            TomAppSession.textElement(app, "Add event").waitForExistence(timeout: 10),
            "activating the create door on an empty database opened no add-event sheet"
        )
        XCTAssertTrue(
            TomAppSession.textElement(app, "Add a person first.").waitForExistence(timeout: 10),
            "the sheet never said why its Save cannot run without a person"
        )

        // The save stop is still reachable (the walk names what the screen
        // shows); its real action is a button that cannot run — no event is
        // created and the sheet stays open.
        try TomAppSession.focus(app, identifier: "add-event-save")
        try TomAppSession.activate(app)
        XCTAssertTrue(
            TomAppSession.textElement(app, "Add event").exists,
            "the shut save closed the sheet anyway"
        )
        XCTAssertFalse(
            TomAppSession.element(app, identifier: "calendar-event-1").exists,
            "the shut save created an event after all"
        )
    }

    func testAddTodayDoorDrawsChipOnTodayWithoutRelaunchAndTheEditSaveMakesItsShownEndReal() throws {
        let app = launchTodayCalendar()
        defer { app.terminate() }

        // The walk's create door: activating it is a cell click on today —
        // the sheet opens, prefilled. The title is its witness (FormSheet
        // draws it as a value-bearing Text; the Save button carries its words
        // on `label`, so the same string names the title alone).
        try TomAppSession.focus(app, identifier: "add-today")
        try TomAppSession.activate(app)
        XCTAssertTrue(
            TomAppSession.textElement(app, "Add event").waitForExistence(timeout: 10),
            "activating the create door opened no add-event sheet"
        )

        // The sheet's Save is a walk stop whose activation IS the button's
        // real action. Nothing is typed: the person comes pre-filled (first
        // active person — Ada is the only one) and so does the day.
        try TomAppSession.focus(app, identifier: "add-event-save")
        try TomAppSession.activate(app)

        // Created, not announced-by-relaunch: the new chip stands on today's
        // cell in the grid that never left screen. The event is this fresh
        // database's first event rowid.
        let chip = TomAppSession.element(app, identifier: "calendar-event-1")
        XCTAssertTrue(
            chip.waitForExistence(timeout: 10),
            "the save drew no chip for the new event (calendar-event-1)"
        )
        let today = TomAppSession.element(app, identifier: todayCellId())
        XCTAssertTrue(
            today.frame.insetBy(dx: -2, dy: -2).contains(chip.frame),
            "the new chip was drawn outside today's cell"
        )
        XCTAssertFalse(
            TomAppSession.textElement(app, "Add event").exists,
            "the save left the add-event sheet standing"
        )

        // And the chip's popover carries what the pre-fill created: the
        // summary built from the pre-filled person, and the prefilled clock
        // time — 09:00 local, alone because a hand-made event has no end.
        try TomAppSession.focus(app, identifier: "calendar-event-1")
        try TomAppSession.activate(app)
        XCTAssertTrue(
            TomAppSession.textElement(app, "1:1 with Ada").waitForExistence(timeout: 10),
            "the created event's popover never read the person-derived summary"
        )
        XCTAssertTrue(
            TomAppSession.textElement(app, shortTime(
                Calendar.current.date(bySettingHour: 9, minute: 0, second: 0, of: Date())!
            )).waitForExistence(timeout: 10),
            "the created event's popover never read the prefilled 09:00 start"
        )

        // The edit sheet's other prefill rule, witnessed on exactly the event
        // this test created. A hand-made 1:1 has no declared end, and the edit
        // sheet shows its end one hour after the start — this wire can leave an
        // end alone but never clear it, so saving an endless event gives it the
        // end on screen, said rather than hidden. Nothing is touched on the
        // form either; Save writes what the sheet shows, and the popover —
        // reopened with no relaunch — must now read a pair of times where it
        // read one. A start seeded to anything but the row's 09:00, or an end
        // seeded to anything but start+1h, fails this line.
        try TomAppSession.focus(app, identifier: "event-edit-1")
        try TomAppSession.activate(app)
        XCTAssertTrue(
            TomAppSession.textElement(app, "Edit event").waitForExistence(timeout: 10),
            "activating the created event's edit door opened no edit sheet"
        )
        try TomAppSession.focus(app, identifier: "edit-event-save")
        try TomAppSession.activate(app)
        XCTAssertFalse(
            TomAppSession.textElement(app, "Edit event").exists,
            "the edit save left the sheet standing"
        )

        // The popover closed when the sheet presented (popovers refuse to
        // coexist), so reopen it on this same chip — still no relaunch — and
        // read what the save wrote.
        try TomAppSession.focus(app, identifier: "calendar-event-1")
        try TomAppSession.activate(app)
        let shownStart = Calendar.current.date(bySettingHour: 9, minute: 0, second: 0, of: Date())!
        let shownEnd = Calendar.current.date(bySettingHour: 10, minute: 0, second: 0, of: Date())!
        XCTAssertTrue(
            TomAppSession.textElement(app, "\(shortTime(shownStart)) – \(shortTime(shownEnd))")
                .waitForExistence(timeout: 10),
            "the edit save never gave the endless event its shown one-hour end"
        )
    }

    // The time picker cannot be typed into on this machine (the block comment
    // above records why), so the edit sheet's time contract is proven by
    // identity instead: a save with every field left exactly as it opened must
    // change nothing. That is only true if the pickers prefilled from the row
    // and `edit_event` wrote those same instants back as overrides — had any
    // seed been the sheet's default rather than the event's stored value, this
    // save would move the standup and the popover would say so. The witness is
    // the cheapest reliable one: the reopened popover in the same run, read
    // against a time line computed from the stored UTC instants.
    func testEditSheetUntouchedSaveKeepsTheStoredTimeLineWithoutRelaunch() throws {
        let app = launchChipCalendar()
        defer { app.terminate() }

        // The standup (rowid 1, Ada's) opens its popover, whose time
        // line is the before-picture: the pair of short-locale clock words
        // for 04:30Z and 05:00Z rendered in this machine's own time zone —
        // exactly the string `timeRange(of:)` builds for an event with an end.
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        let start = utc.date(from: DateComponents(year: 2026, month: 8, day: 13, hour: 4, minute: 30))!
        let end = utc.date(from: DateComponents(year: 2026, month: 8, day: 13, hour: 5, minute: 0))!
        let timeLine = "\(shortTime(start)) – \(shortTime(end))"

        try TomAppSession.focus(app, identifier: "calendar-event-1")
        try TomAppSession.activate(app)
        XCTAssertTrue(
            TomAppSession.textElement(app, timeLine).waitForExistence(timeout: 10),
            "the standup's popover never read its stored time line \"\(timeLine)\""
        )

        // The walk's edit door: past the details stop stands this event's
        // `event-edit-1` entry; activating it closes the popover and presents
        // the sheet (popovers refuse to coexist). Nothing is touched on the
        // form — no field changed means nothing needs committing; Save reads
        // @State seeded straight from the event's row.
        try TomAppSession.focus(app, identifier: "event-edit-1")
        try TomAppSession.activate(app)
        XCTAssertTrue(
            TomAppSession.textElement(app, "Edit event").waitForExistence(timeout: 10),
            "activating the edit door opened no edit sheet"
        )
        try TomAppSession.focus(app, identifier: "edit-event-save")
        try TomAppSession.activate(app)
        XCTAssertFalse(
            TomAppSession.textElement(app, "Edit event").exists,
            "the edit save left the sheet standing"
        )

        // Reopened in this same run (no relaunch, no month walk), the popover
        // reads the SAME time line: prefill plus untouched save is an identity
        // on the stored instants — the override write happened (the save ran
        // and closed the sheet), and it carried the row's own times.
        try TomAppSession.focus(app, identifier: "calendar-event-1")
        try TomAppSession.activate(app)
        XCTAssertTrue(
            TomAppSession.textElement(app, timeLine).waitForExistence(timeout: 10),
            "after the untouched edit save the popover no longer reads \"\(timeLine)\""
        )
    }

    func testEditSheetAssignsUnassignedEventAndTheNameSticksWithoutRelaunch() throws {
        let app = launchChipCalendar()
        defer { app.terminate() }

        // Review Focus 4's second door: the class (rowid 2) matched nobody;
        // its popover offers the assign picker, but this test goes through
        // the Edit… door instead — walk details, then `event-edit-2`.
        try TomAppSession.focus(app, identifier: "calendar-event-2")
        try TomAppSession.activate(app)
        XCTAssertTrue(
            TomAppSession.element(app, identifier: "event-assign").waitForExistence(timeout: 10),
            "the unassigned event's popover offers no assign picker"
        )
        try TomAppSession.focus(app, identifier: "event-edit-2")
        try TomAppSession.activate(app)
        XCTAssertTrue(
            TomAppSession.textElement(app, "Edit event").waitForExistence(timeout: 10),
            "activating the unassigned event's edit door opened no edit sheet"
        )

        // The sheet's person picker is empty for it (Choose…), and picking
        // Ada through the popup's own accessibility press fills it — then
        // Save writes the assignment along with the prefilled times.
        let personPicker = TomAppSession.element(app, identifier: "edit-event-person")
        XCTAssertTrue(
            personPicker.waitForExistence(timeout: 10),
            "the edit sheet offers no person picker (edit-event-person)"
        )
        personPicker.click()
        try TomAppSession.pickPopup(app, title: "Ada")
        try TomAppSession.focus(app, identifier: "edit-event-save")
        try TomAppSession.activate(app)

        // The chip's popover, reopened in the same run, names Ada and stops
        // offering the assign picker — the event has a person now, written
        // through the sheet, witnessed without relaunch.
        try TomAppSession.focus(app, identifier: "calendar-event-2")
        try TomAppSession.activate(app)
        XCTAssertTrue(
            TomAppSession.textElement(app, "Ada").waitForExistence(timeout: 10),
            "after the edit assigned Ada the popover never named her"
        )
        XCTAssertFalse(
            TomAppSession.element(app, identifier: "event-assign").exists,
            "the popover still offers an assign picker for an event the sheet assigned"
        )
    }
}
