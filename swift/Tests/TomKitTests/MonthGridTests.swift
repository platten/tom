import XCTest

@testable import TomKit

/// The month grid is pure arithmetic over Foundation's `Calendar`, so these
/// tests pin the shapes the spec names: a leap February, a month that grows to
/// six rows, the Sunday-first/Saturday-last rule, and the half-open window the
/// grid hands `eventsBetween`. All on a fixed UTC Sunday-first calendar, so a
/// test states the month it means.
final class MonthGridTests: XCTestCase {
    /// A Sunday-first Gregorian calendar pinned to UTC — the grid's contract
    /// calendar in tests (the app passes the user's zone instead).
    private var calendar: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.firstWeekday = 1
        cal.timeZone = TimeZone(identifier: "UTC")!
        return cal
    }

    private func grid(_ year: Int, _ month: Int) -> MonthGrid {
        MonthGrid(year: year, month: month, calendar: calendar)
    }

    func testFebruary2028KeepsTwentyNineDaysAndNeverAThirty() {
        let february = grid(2028, 2)
        XCTAssertEqual(february.cells.count, 35, "leap February fits five rows")
        XCTAssertEqual(february.rowCount, 5)
        let inMonth = february.cells.filter(\.inMonth).map(\.dayOfMonth)
        XCTAssertEqual(inMonth, Array(1...29))
    }

    func testAugust2026StartsSaturdayAndGrowsToSixRows() {
        let august = grid(2026, 8)
        XCTAssertEqual(august.rowCount, 6)
        XCTAssertEqual(august.cells.count, 42)
        let inMonth = august.cells.filter(\.inMonth).map(\.dayOfMonth)
        XCTAssertEqual(inMonth, Array(1...31), "Aug 30 and 31 exist")
        // The leading row is late July, greyed.
        XCTAssertEqual(august.cells.first?.dayOfMonth, 26)
        XCTAssertFalse(august.cells.first!.inMonth)
    }

    func testEveryGridStartsSundayAndEndsSaturday() {
        for (year, month) in [(2028, 2), (2026, 8), (2026, 11), (2037, 2)] {
            let cells = grid(year, month).cells
            XCTAssertEqual(
                calendar.component(.weekday, from: cells.first!.date), 1,
                "\(year)-\(month) starts on Sunday"
            )
            XCTAssertEqual(
                calendar.component(.weekday, from: cells.last!.date), 7,
                "\(year)-\(month) ends on Saturday"
            )
        }
    }

    func testAMonthThatFitsFourRowsStillShowsFive() {
        // February 2037 starts Sunday and holds 28 days: raw arithmetic says
        // four rows, but the grid pads to five so no month reads shorter than
        // the screen's floor.
        let february = grid(2037, 2)
        XCTAssertEqual(february.rowCount, 5)
        XCTAssertEqual(february.cells.count, 35)
        let trailing = february.cells.filter { !$0.inMonth }
        XCTAssertEqual(trailing.map(\.dayOfMonth), [1, 2, 3, 4, 5, 6, 7], "March fills the last row")
    }

    func testRangeIsTheHalfOpenWindowTheGridCovers() {
        let august = grid(2026, 8)
        // First cell is Sunday 2026-07-26; the window ends at the midnight
        // after Saturday 2026-09-05 — the pair eventsBetween takes verbatim.
        XCTAssertEqual(august.rangeStart, utcDate(year: 2026, month: 7, day: 26))
        XCTAssertEqual(august.rangeEnd, utcDate(year: 2026, month: 9, day: 6))
    }

    func testShiftedCrossesYearBoundariesWithCorrectLengths() {
        let december = grid(2026, 12)
        let january = december.shifted(months: 1)
        XCTAssertEqual(january.year, 2027)
        XCTAssertEqual(january.month, 1)
        XCTAssertEqual(january.cells.filter(\.inMonth).count, 31)

        let back = grid(2026, 1).shifted(months: -1)
        XCTAssertEqual(back.year, 2025)
        XCTAssertEqual(back.month, 12)

        // Shifting into a leap February keeps the leap length.
        let february = grid(2028, 1).shifted(months: 1)
        XCTAssertEqual(february.year, 2028)
        XCTAssertEqual(february.month, 2)
        XCTAssertEqual(february.cells.filter(\.inMonth).count, 29)

        // Shifting is round-trippable.
        XCTAssertEqual(december.shifted(months: 1).shifted(months: -1), december)
    }
}
