import Foundation

/// One day-cell of a `MonthGrid`.
public struct MonthGridCell: Equatable, Sendable {
    /// Local start-of-day of the cell's date — the same instant a chip's
    /// local-day bucketing compares against.
    public let date: Date
    /// False for the greyed leading/trailing days from the neighbouring months.
    public let inMonth: Bool
    /// The number a person reads in the corner: always the real day-of-month,
    /// greyed or not.
    public let dayOfMonth: Int
}

/// A month laid out as whole Sunday-to-Saturday weeks.
///
/// The grid is pure arithmetic over Foundation's `Calendar`: days-in-month and
/// the first day's weekday come from `range(of:in:for:)` and `component(.weekday…)`,
/// so leap years are Foundation's job, not arithmetic this file could get
/// wrong. Rows pad to a floor of five and grow to six when the month spans six
/// Sunday weeks; a month short enough for four still shows five.
public struct MonthGrid: Equatable, Sendable {
    public let year: Int
    public let month: Int
    /// The calendar the grid was built on — Sunday-first for the screen's
    /// contract, in the user's zone.
    public let calendar: Calendar
    /// Every cell, row-major: the first is a Sunday at-or-before the 1st, the
    /// last a Saturday at-or-after the month's last day.
    public let cells: [MonthGridCell]
    /// `cells.count / 7` — five, or six for a wide month.
    public let rowCount: Int

    /// Creates the grid for `year`-`month` on `calendar`; the screen passes a
    /// Sunday-first Gregorian copy (`firstWeekday = 1`) in the user's zone.
    /// The day arithmetic never assumes which weekday starts the week: leading
    /// days walk back from the 1st's weekday relative to `calendar.firstWeekday`.
    public init(year: Int, month: Int, calendar: Calendar) {
        self.year = year
        self.month = month
        self.calendar = calendar

        let firstOfMonth = DateComponents(year: year, month: month, day: 1)
        // Every (year, month, 1) triple names a real day; a nil here would be
        // a broken call, not a broken month.
        let start = calendar.date(from: firstOfMonth)!
        let weekday = calendar.component(.weekday, from: start)
        let leading = (weekday - calendar.firstWeekday + 7) % 7
        let daysInMonth = calendar.range(of: .day, in: .month, for: start)!.count
        let rawRows = (leading + daysInMonth + 6) / 7
        let rows = max(5, rawRows)

        var built: [MonthGridCell] = []
        built.reserveCapacity(rows * 7)
        // Stepping by calendar days, not by 86_400 seconds: the cell dates
        // survive a DST month with every cell at its own local midnight.
        var cursor = calendar.date(byAdding: .day, value: -leading, to: start)!
        for _ in 0..<(rows * 7) {
            built.append(
                MonthGridCell(
                    date: cursor,
                    inMonth: calendar.isDate(cursor, equalTo: start, toGranularity: .month),
                    dayOfMonth: calendar.component(.day, from: cursor)
                )
            )
            cursor = calendar.date(byAdding: .day, value: 1, to: cursor)!
        }
        self.cells = built
        self.rowCount = rows
        // The first cell is a Sunday at its own local midnight, so the grid's
        // window starts exactly there.
        self.rangeStart = built.first!.date
    }

    /// The window the grid covers, as `eventsBetween` takes it: the first
    /// cell's local midnight …
    public let rangeStart: Date
    /// … through the midnight *after* the last cell — half-open, so a grid's
    /// first cell shows an event exactly at its midnight and the cell after
    /// the last does not swallow one.
    public var rangeEnd: Date {
        calendar.date(byAdding: .day, value: 1, to: cells.last!.date)!
    }

    /// The same grid `months` steps away (negative walks into the past), on
    /// the same calendar — the month/year walk across a year boundary is
    /// month arithmetic, never a date offset that could skip one.
    public func shifted(months: Int) -> MonthGrid {
        let zeroBased = year * 12 + (month - 1) + months
        let newYear = Int(floor(Double(zeroBased) / 12))
        let newMonth = ((zeroBased % 12) + 12) % 12 + 1
        return MonthGrid(year: newYear, month: newMonth, calendar: calendar)
    }
}
