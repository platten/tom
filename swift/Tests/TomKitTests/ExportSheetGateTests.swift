import XCTest

@testable import TomKitUI

/// The export sheet's range gate: the core's own sentence for a reversed
/// range, and the core's own day-only comparison — the pickers hold times
/// within the day, and hours never reverse it. The sheet is `@MainActor`,
/// so the test rides the main actor too, the shell's guarded-door tests'
/// own shape.
@MainActor
final class ExportSheetGateTests: XCTestCase {
    /// A local midnight — the gate's unit, built the way the pickers hold it.
    private func midnight(_ year: Int, _ month: Int, _ day: Int) -> Date {
        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = day
        return Calendar.current.date(from: components)!
    }

    func testRangeGateAllowsEqualDays() {
        XCTAssertNil(
            ExportMeetingsSheet.rangeGate(from: midnight(2026, 12, 17), to: midnight(2026, 12, 17))
        )
    }

    func testRangeGateAllowsFromBeforeTo() {
        XCTAssertNil(
            ExportMeetingsSheet.rangeGate(from: midnight(2026, 12, 10), to: midnight(2026, 12, 17))
        )
    }

    func testRangeGateIgnoresHoursWithinTheSameDay() {
        // The pickers hold times within the day: 23:00 and 01:00 on the same
        // day are not reversed — the gate compares days, the way the core does.
        let from = Calendar.current.date(byAdding: .hour, value: 23, to: midnight(2026, 12, 17))!
        let to = Calendar.current.date(byAdding: .hour, value: 1, to: midnight(2026, 12, 17))!
        XCTAssertNil(ExportMeetingsSheet.rangeGate(from: from, to: to))
    }

    func testRangeGateRefusesFromAfterTo() {
        XCTAssertEqual(
            ExportMeetingsSheet.rangeGate(from: midnight(2026, 12, 17), to: midnight(2026, 12, 10)),
            "The start date is after the end date"
        )
    }
}