import XCTest

@testable import TomKit

/// The helpers ported from the old shared helpers and the old restore dialog are tested
/// prose: their sentences reached the user unchanged for the whole life of the
/// old app, so a test pins each one now. No dylib involved.
final class SupportTests: XCTestCase {
    func testCadenceLabels() {
        XCTAssertEqual(cadenceLabel(.none), "no cadence")
        XCTAssertEqual(cadenceLabel(.weekly), "weekly")
        XCTAssertEqual(cadenceLabel(.biweekly), "biweekly")
        XCTAssertEqual(cadenceLabel(.monthly), "monthly")
    }

    func testCountsSummaryFromTheGoldenCounts() throws {
        let counts = try TestSupport.decodeFixture("table_counts", as: TableCounts.self)
        XCTAssertEqual(
            countsSummary(counts),
            "3 people · 12 meetings · 40 items · 2 feeds · 117 events"
        )
    }

    func testCountsSummaryEdges() {
        // Empty tables drop out; all of them dropping out says so rather than
        // showing a blank.
        let zero = TableCounts(actionItems: 0, calendarEvents: 0, calendarFeeds: 0, meetings: 0, people: 0)
        XCTAssertEqual(countsSummary(zero), "nothing")
        let one = TableCounts(
            actionItems: 0, calendarEvents: 0, calendarFeeds: 0, meetings: 0, people: 1
        )
        XCTAssertEqual(countsSummary(one), "1 person")
    }

    func testRestoredLineReadsTheCountsThenTheWayBack() {
        // The confirmation's sentence: the counts it promised, then where the
        // replaced state went (`_restoredLine` in the old home screen).
        let some = TableCounts(
            actionItems: 1, calendarEvents: 0, calendarFeeds: 0, meetings: 1, people: 1
        )
        XCTAssertEqual(
            restoredLine(what: "Restored", counts: some, backupPath: "/x/before-restore.json"),
            "Restored 1 person · 1 meeting · 1 item · copy saved to /x/before-restore.json"
        )
        // An in-memory database cannot write a copy beside it — the way back is
        // simply not part of the sentence, not an empty promise of one.
        let one = TableCounts(
            actionItems: 0, calendarEvents: 0, calendarFeeds: 0, meetings: 0, people: 1
        )
        XCTAssertEqual(restoredLine(what: "Restored", counts: one, backupPath: nil), "Restored 1 person")
        // The undo says the same sentence with its own word for what happened.
        let two = TableCounts(
            actionItems: 0, calendarEvents: 0, calendarFeeds: 0, meetings: 0, people: 2
        )
        XCTAssertEqual(
            restoredLine(what: "Undid the last restore", counts: two, backupPath: "/x/before-restore.json"),
            "Undid the last restore 2 people · copy saved to /x/before-restore.json"
        )
    }

    func testBackupStamp() {
        XCTAssertEqual(backupStamp(nil), "no timestamp in the file")
        // A real stamp is shown in local time — and the test compares it with
        // `ymdHm` itself, so it holds whatever zone the machine runs in.
        let stamp = "2026-11-09T14:30:00Z"
        XCTAssertEqual(backupStamp(stamp), ymdHm(TomTimestamp.parse(stamp)!))
        // Unparseable text is the file's claim: quote it, do not guess a time.
        XCTAssertEqual(backupStamp("garbage"), "garbage")
        XCTAssertEqual(backupStamp("2026-11-09"), "2026-11-09")
    }

    func testUtcToday() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let parts = calendar.dateComponents([.year, .month, .day], from: Date())
        let today = utcToday()
        XCTAssertEqual(today.year, parts.year!)
        XCTAssertEqual(today.month, parts.month!)
        XCTAssertEqual(today.day, parts.day!)
    }

    func testLocalDateFormatting() {
        // Built from *local* components — `ymd`/`ymdHm` read the machine's zone,
        // so the test feeds them a local moment and expects it back.
        var components = DateComponents()
        components.year = 2026
        components.month = 2
        components.day = 3
        components.hour = 7
        components.minute = 5
        let date = Calendar.current.date(from: components)!
        XCTAssertEqual(ymd(date), "2026-02-03")
        XCTAssertEqual(ymdHm(date), "2026-02-03 07:05")

        // The year is *not* zero-padded here (the old app wrote `%d`), unlike the wire
        // form `CalendarDay` carries.
        components.year = 999
        components.month = 1
        components.day = 2
        components.hour = 0
        components.minute = 0
        let old = Calendar.current.date(from: components)!
        XCTAssertEqual(ymd(old), "999-01-02")
        XCTAssertEqual(CalendarDay(year: 999, month: 1, day: 2)!.description, "0999-01-02")
    }

    /// The save panel's suggested filename carries a stamp of the *local*
    /// clock — a folder of backups a human sorts by name gets the hour they
    /// actually pressed Export, and `yyyyMMdd-HHmmss` sorts as strings the way
    /// it sorts as time. Every component zero-padded (the year to four digits,
    /// unlike `ymd`'s unpadded year) so the name is sortable and filename-safe.
    func testFileStampPadsAndOrdersLocalComponents() {
        let newYork = TimeZone(identifier: "America/New_York")!
        var components = DateComponents()
        components.year = 2026
        components.month = 11
        components.day = 10
        components.hour = 17
        components.minute = 30
        components.second = 5
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = newYork
        let date = calendar.date(from: components)!
        XCTAssertEqual(fileStamp(date, timeZone: newYork), "20261110-173005")
        // Single digits everywhere, padded: 2026-01-02 03:04:05 local.
        components.year = 2026
        components.month = 1
        components.day = 2
        components.hour = 3
        components.minute = 4
        components.second = 5
        let small = calendar.date(from: components)!
        XCTAssertEqual(fileStamp(small, timeZone: newYork), "20260102-030405")
        // The same instant read in another zone prints that zone's clock —
        // the stamp is local time by ruling, not UTC wearing a local name.
        XCTAssertEqual(fileStamp(small, timeZone: TimeZone(identifier: "UTC")!), "20260102-080405")
    }

    func testExportSuggestedNameCarriesTheStamp() {
        let newYork = TimeZone(identifier: "America/New_York")!
        var components = DateComponents()
        components.year = 2026
        components.month = 11
        components.day = 10
        components.hour = 17
        components.minute = 30
        components.second = 5
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = newYork
        let date = calendar.date(from: components)!
        XCTAssertEqual(
            exportSuggestedName(at: date, timeZone: newYork),
            "tom-backup-20261110-173005.json"
        )
    }

    func testCalendarDayCodec() throws {
        let day = CalendarDay(year: 2026, month: 2, day: 28)!
        XCTAssertEqual(
            try makeTomDecoder().decode(
                CalendarDay.self,
                from: Data("\"2026-02-28\"".utf8)
            ),
            day
        )
        XCTAssertEqual(
            String(data: try makeTomEncoder().encode(day), encoding: .utf8),
            "\"2026-02-28\""
        )
        // Rejected, not repaired: wrong order, an impossible day, a missing pad.
        for bad in ["28-02-2026", "2026-02-30", "2026-2-28"] {
            XCTAssertThrowsError(
                try makeTomDecoder().decode(CalendarDay.self, from: Data("\"\(bad)\"".utf8)),
                bad
            )
        }
    }

    func testCalendarDayOrdersAsADay() {
        let days = [
            CalendarDay(year: 2026, month: 3, day: 1)!,
            CalendarDay(year: 2026, month: 2, day: 28)!,
            CalendarDay(year: 2026, month: 2, day: 9)!,
            CalendarDay(year: 2026, month: 1, day: 31)!,
            CalendarDay(year: 2025, month: 12, day: 31)!,
        ]
        XCTAssertEqual(
            days.sorted().map(\.description),
            ["2025-12-31", "2026-01-31", "2026-02-09", "2026-02-28", "2026-03-01"]
        )
    }

    /// The era fix, pinned at the root: a machine running another calendar —
    /// a Buddhist-calendar user's "today" is year 2569 — still crosses the
    /// wire as a Gregorian day, in the machine's zone, because a local day
    /// is local.
    func testLocalCalendarPinsTheEraAndKeepsTheZone() {
        var buddhist = Calendar(identifier: .buddhist)
        buddhist.timeZone = TimeZone(identifier: "Pacific/Kiritimati")!
        let local = CalendarDay.localCalendar(from: buddhist)
        XCTAssertEqual(local.identifier, .gregorian)
        XCTAssertEqual(local.timeZone, buddhist.timeZone)

        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = buddhist.timeZone
        let comps = DateComponents(year: 2026, month: 12, day: 17)
        // A wire day means the Gregorian day — 2026-12-17, not the Buddhist
        // year 2026 (= 1483 CE).
        XCTAssertEqual(local.date(from: comps), gregorian.date(from: comps))
        let noon = gregorian.date(from: DateComponents(year: 2026, month: 12, day: 17, hour: 12))!
        let parts = local.dateComponents([.year, .month, .day], from: noon)
        XCTAssertEqual(parts.year, 2026)
        XCTAssertEqual(parts.month, 12)
        XCTAssertEqual(parts.day, 17)
    }

    func testTomTimestampParsesExactlyWhatChronoWrites() {
        XCTAssertEqual(
            TomTimestamp.parse("2026-11-02T10:00:00Z"),
            utcDate(year: 2026, month: 11, day: 2, hour: 10)
        )
        // No trailing Z, or an offset instead of one: not what chrono writes, so
        // not a guess.
        XCTAssertNil(TomTimestamp.parse("2026-11-02T10:00:00"))
        XCTAssertNil(TomTimestamp.parse("2026-11-02T10:00:00+02:00"))
        // An impossible day the calendar would silently roll over, and an hour
        // that never exists.
        XCTAssertNil(TomTimestamp.parse("2026-02-30T10:00:00Z"))
        XCTAssertNil(TomTimestamp.parse("2026-11-02T24:00:00Z"))
    }

    func testTomTimestampWritesWholeSeconds() {
        let whole = utcDate(year: 2027, month: 6, day: 1, hour: 14, minute: 30)
        XCTAssertEqual(TomTimestamp.format(whole), "2027-06-01T14:30:00Z")
        // Fractional seconds are truncated on the way out — echoing a stored
        // whole-second stamp back cannot invent a fraction.
        XCTAssertEqual(TomTimestamp.format(whole.addingTimeInterval(0.5)), "2027-06-01T14:30:00Z")
        // And a fraction on the way in lands exactly where the whole second plus
        // that fraction lands.
        XCTAssertEqual(
            TomTimestamp.parse("2027-06-01T14:30:00.5Z"),
            whole.addingTimeInterval(0.5)
        )
    }
}
