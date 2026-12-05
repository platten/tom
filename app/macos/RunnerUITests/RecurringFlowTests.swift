import XCTest

// The recurring 1:1 flows, walk-driven end to end: the add sheet starting a
// series from a cadenced person's own prefill, the popover's per-day doors
// (cancel the day, move one occurrence, edit the series), and the local
// 1:1's cancel. Every beat rides the debug focus router — no synthesized
// mouse reaches window contents on this runner — and every chip is named by
// the id the core itself composes: occurrences carry the stable negative
// `event_id` (`!((person_id << 32) | days_from_ce)`), so a test can address
// today's occurrence without ever having seen it drawn.
//
// The seeds are relative (`anchorDaysAgo`), and 7 is the load-bearing
// number: a weekly series anchored a week back stands on *today* in every
// time zone (the anchor's date plus seven is the anchor's date's week, and
// the grid's cells are local calendar days — same day, every zone), and its
// previous slot sits a full week behind, so "the day before" is never a
// slot no matter what date the suite runs on. No flow ever changes a picker
// value: the add sheet's Repeats prefills from the seeded cadence, and the
// move and series sheets save exactly what they open on.
//
// No assertion watches the system notification banner: the banner is
// system-owned and flaky to witness (the spec's ruling) — the notifier is
// pinned by its own unit tests instead.
//
// `TestSeed` needed no new field for these flows: "09:00" is the core's own
// default hour for a series with no stored `series_time`, so the seed's
// silence reads as the seed's intent — the detail line, the composed
// instants and the move sheet's hour all say 09:00 without a seed path
// existing.

@MainActor
final class RecurringFlowTests: XCTestCase {
    // MARK: - The seed and the ids

    /// Ada weekly, anchored a week back: today is her slot, last week's slot
    /// is a full seven days behind, and the add sheet greets her cadence.
    private var weeklyAdaSeed: String {
        try! seed([
            "people": [["name": "Ada", "cadence": "weekly", "anchorDaysAgo": 7]],
        ])
    }

    /// The machine-local day `offset` days from today.
    private func localDay(_ offset: Int) -> (year: Int, month: Int, day: Int) {
        let calendar = Calendar.current
        let date = calendar.date(byAdding: .day, value: offset, to: Date())!
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return (parts.year!, parts.month!, parts.day!)
    }

    private func ymd(_ day: (year: Int, month: Int, day: Int)) -> String {
        String(format: "%04d-%02d-%02d", day.year, day.month, day.day)
    }

    /// The grid cell's id, the shape `TomIdentifiers.calendarDay` builds.
    private func cellId(_ day: (year: Int, month: Int, day: Int)) -> String {
        "calendar-day-\(ymd(day))"
    }

    /// The chip id the core gives an occurrence: the stable negative
    /// `event_id`, reproduced here exactly as `occurrences::event_id`
    /// computes it — person in the high bits, the day's CE number in the
    /// low, one complement to negative. A fresh person is id 1 in every
    /// seed here.
    private func occurrenceChipId(
        personId: Int64, day: (year: Int, month: Int, day: Int)
    ) -> String {
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = TimeZone(identifier: "UTC")!
        let commonEra = gregorian.date(from: DateComponents(year: 1, month: 1, day: 1))!
        let target = gregorian.date(
            from: DateComponents(year: day.year, month: day.month, day: day.day)
        )!
        let daysFromCE = gregorian.dateComponents([.day], from: commonEra, to: target).day! + 1
        let key = (UInt64(bitPattern: personId) << 32) | UInt64(daysFromCE)
        return "calendar-event-\(Int64(bitPattern: ~key))"
    }

    /// Launches straight to Calendar on the wall-clock month — no pin: every
    /// flow lives on *today's* grid, where `add-today` and the chips share
    /// one month.
    private func launchCalendar(seed document: String) -> XCUIApplication {
        TomAppSession.launch(
            dbDirectory: TomAppSession.scratch(prefix: "recurring"),
            seed: document,
            section: "calendar"
        )
    }

    /// The chip stands in the cell: the frame containment the chip tests
    /// have always used, grown by 2 pt against rounding.
    private func assertChipInCell(
        _ app: XCUIApplication, chipId: String, cell: String, _ why: String
    ) {
        let chip = TomAppSession.element(app, identifier: chipId)
        XCTAssertTrue(
            chip.waitForExistence(timeout: 10), "no chip drew for \(chipId)"
        )
        let cellElement = TomAppSession.element(app, identifier: cell)
        XCTAssertTrue(
            cellElement.waitForExistence(timeout: 10), "no cell drew for \(cell)"
        )
        XCTAssertTrue(
            cellElement.frame.insetBy(dx: -2, dy: -2).contains(chip.frame),
            "\(chipId) was not in \(cell) — \(why)"
        )
    }

    // MARK: - 1. The add sheet starts a series

    /// A cadenced person's add sheet opens on their cadence: nothing typed,
    /// nothing picked — Save writes the person's series with the picked day
    /// (today) as its start and the prefilled 09:00 as its hour. The grid
    /// gains today's occurrence, the old week's slot falls out of the series
    /// that no longer stands, the day before never was a slot of the new one
    /// — and the detail line reads the series back in words.
    func testAddSheetWithCadencedPersonStartsTheSeriesOnThePickedDay() throws {
        let app = launchCalendar(seed: weeklyAdaSeed)
        defer { app.terminate() }

        let today = localDay(0)

        // The create door: the sheet opens prefilled — person (Ada, the only
        // one), day (today), hour (09:00), and Repeats (Weekly, her own).
        try TomAppSession.focus(app, identifier: "add-today")
        try TomAppSession.activate(app)
        XCTAssertTrue(
            TomAppSession.textElement(app, "Add event").waitForExistence(timeout: 10),
            "activating the create door opened no add-event sheet"
        )
        try TomAppSession.focus(app, identifier: "add-event-save")
        try TomAppSession.activate(app)
        XCTAssertFalse(
            TomAppSession.textElement(app, "Add event").exists,
            "the save left the add-event sheet standing"
        )

        // Today's occurrence stands in today's cell, at the series' own id.
        assertChipInCell(
            app,
            chipId: occurrenceChipId(personId: 1, day: today),
            cell: cellId(today),
            "the series' first occurrence"
        )
        // The re-anchor is whole: last week's slot belonged to the old series
        // (anchor minus seven) and the new one starts today, so it is gone.
        XCTAssertFalse(
            TomAppSession.element(app, identifier: occurrenceChipId(personId: 1, day: localDay(-7)))
                .waitForExistence(timeout: 2),
            "the old series' week-old slot survived the re-anchor"
        )
        // …and the day before was never a slot of the new series either.
        XCTAssertFalse(
            TomAppSession.element(app, identifier: occurrenceChipId(personId: 1, day: localDay(-1)))
                .exists,
            "a slot drew on the day before the series starts"
        )

        // The detail line reads the series back: today is now the start and
        // the hour is the core's 09:00 default the seed left unstored. The
        // due row carries the walk over — today's slot is unsettled, so Ada
        // is in the queue.
        try TomAppSession.menu(app, "TOM Test", "Go to Due List")
        try TomAppSession.wait(app, identifier: "due-1")
        try TomAppSession.pressFocused(app, identifier: "due-1")
        XCTAssertTrue(
            TomAppSession.textElement(app, "weekly · starts \(ymd(today)) · 09:00")
                .waitForExistence(timeout: 10),
            "the detail line never read the new series back"
        )
    }

    // MARK: - 2. Cancel the day

    /// Cancel this day marks the day, not a row: today's occurrence stops
    /// being generated and its chip leaves the grid — the week behind and
    /// the week ahead stand exactly where they did.
    func testCancelThisDayRemovesTodayOccurrence() throws {
        let app = launchCalendar(seed: weeklyAdaSeed)
        defer { app.terminate() }

        let today = localDay(0)
        let chipId = occurrenceChipId(personId: 1, day: today)
        assertChipInCell(app, chipId: chipId, cell: cellId(today), "the seeded series' today slot")

        // The chip's doors stand in its walk stops: details, then cancel-day.
        // The per-day door ids are the chip's own event id suffixed to the
        // door's word — `calendar-event-` swapped for the door's prefix.
        let eventId = String(chipId.dropFirst("calendar-event-".count))
        try TomAppSession.focus(app, identifier: chipId)
        try TomAppSession.activate(app)
        XCTAssertTrue(
            TomAppSession.element(app, identifier: "calendar-event-details").waitForExistence(timeout: 10),
            "activating the chip's stop opened no details popover"
        )
        try TomAppSession.focus(app, identifier: "cancel-day-\(eventId)")
        try TomAppSession.activate(app)

        // The day is gone from the grid — and only the day: the popover's
        // generation read simply no longer contains it.
        let chip = TomAppSession.element(app, identifier: chipId)
        XCTAssertFalse(
            chip.waitForExistence(timeout: 2) || chip.exists,
            "the cancelled day still draws its occurrence"
        )
    }

    // MARK: - 3. Move one occurrence

    /// Move… opens on the day after and saves exactly that: today's slot is
    /// skipped, and a single hand-scheduled 1:1 stands in on tomorrow — the
    /// fresh database's first stored row, so its chip is `calendar-event-1`.
    func testMoveOneOccurrenceSkipsTodayAndStandsInTomorrow() throws {
        let app = launchCalendar(seed: weeklyAdaSeed)
        defer { app.terminate() }

        let today = localDay(0)
        let tomorrow = localDay(1)
        let chipId = occurrenceChipId(personId: 1, day: today)
        assertChipInCell(app, chipId: chipId, cell: cellId(today), "the seeded series' today slot")

        try TomAppSession.focus(app, identifier: chipId)
        try TomAppSession.activate(app)
        try TomAppSession.focus(app, identifier: "move-" + String(chipId.dropFirst("calendar-event-".count)))
        try TomAppSession.activate(app)
        XCTAssertTrue(
            TomAppSession.textElement(app, "Move 1:1").waitForExistence(timeout: 10),
            "activating the move door opened no move sheet"
        )
        // The sheet's prefill — the day after — is what the save writes:
        // nothing is touched on the form.
        try TomAppSession.focus(app, identifier: "move-event-save")
        try TomAppSession.activate(app)
        XCTAssertFalse(
            TomAppSession.textElement(app, "Move 1:1").exists,
            "the move save left the sheet standing"
        )

        // Today's slot is the one that went…
        let gone = TomAppSession.element(app, identifier: chipId)
        XCTAssertFalse(
            gone.waitForExistence(timeout: 2) || gone.exists,
            "the moved day still draws its occurrence"
        )
        // …and tomorrow carries the stand-in, the database's first rowid.
        assertChipInCell(app, chipId: "calendar-event-1", cell: cellId(tomorrow), "the move's stand-in")
    }

    // MARK: - 4. Edit the series, untouched

    /// A series sheet opened and saved with nothing touched is an identity:
    /// the same prefilled cadence, start and hour written back put every
    /// occurrence exactly where it stood. The walk's chip set is the witness
    /// — before and after, the same ids in the same grid.
    func testEditSeriesUntouchedSaveLeavesEveryChipWhereItWas() throws {
        let app = launchCalendar(seed: weeklyAdaSeed)
        defer { app.terminate() }

        let before = chipIds(app)
        XCTAssertFalse(before.isEmpty, "the seeded series drew no chips at all")

        let todayChip = occurrenceChipId(personId: 1, day: localDay(0))
        try TomAppSession.focus(app, identifier: todayChip)
        try TomAppSession.activate(app)
        try TomAppSession.focus(
            app,
            identifier: "edit-series-" + String(todayChip.dropFirst("calendar-event-".count))
        )
        try TomAppSession.activate(app)
        XCTAssertTrue(
            TomAppSession.textElement(app, "Edit series").waitForExistence(timeout: 10),
            "activating the edit-series door opened no series sheet"
        )
        try TomAppSession.focus(app, identifier: "series-save")
        try TomAppSession.activate(app)
        XCTAssertFalse(
            TomAppSession.textElement(app, "Edit series").exists,
            "the series save left the sheet standing"
        )

        // The grid, re-read by the save's reload, holds exactly the chips it
        // held: prefill plus untouched save is an identity on the series.
        XCTAssertEqual(chipIds(app), before, "the untouched series save moved a chip")
    }

    // MARK: - 5. Cancel an ad-hoc 1:1

    /// The none-cadence half: the add sheet greets a cadence-less person on
    /// Never, so Save creates the one event — and the local door cancels the
    /// row itself, which the per-day doors never could.
    func testAddSheetWithCadencelessPersonCreatesAnAdHocThatCancelRemoves() throws {
        let seed = try! seed([
            "people": [["name": "Ada", "cadence": "none"]],
        ])
        let app = launchCalendar(seed: seed)
        defer { app.terminate() }

        let today = localDay(0)

        try TomAppSession.focus(app, identifier: "add-today")
        try TomAppSession.activate(app)
        XCTAssertTrue(
            TomAppSession.textElement(app, "Add event").waitForExistence(timeout: 10),
            "activating the create door opened no add-event sheet"
        )
        try TomAppSession.focus(app, identifier: "add-event-save")
        try TomAppSession.activate(app)
        XCTAssertFalse(
            TomAppSession.textElement(app, "Add event").exists,
            "the save left the add-event sheet standing"
        )

        // The ad-hoc is the database's first row: one chip, on today.
        assertChipInCell(app, chipId: "calendar-event-1", cell: cellId(today), "the ad-hoc 1:1")

        try TomAppSession.focus(app, identifier: "calendar-event-1")
        try TomAppSession.activate(app)
        try TomAppSession.focus(app, identifier: "cancel-event-1")
        try TomAppSession.activate(app)

        let chip = TomAppSession.element(app, identifier: "calendar-event-1")
        XCTAssertFalse(
            chip.waitForExistence(timeout: 2) || chip.exists,
            "the cancelled 1:1 still draws its chip"
        )
    }

    // MARK: - Helpers

    /// Every chip id on the grid, in no particular order — the walk set an
    /// identity assertion compares.
    private func chipIds(_ app: XCUIApplication) -> Set<String> {
        let chips = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH %@", "calendar-event-")
        )
        var ids = Set<String>()
        for index in 0..<chips.count {
            ids.insert(chips.element(boundBy: index).identifier)
        }
        return ids
    }
}
