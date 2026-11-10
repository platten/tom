import XCTest

// Port of `widget_test.dart`'s launch smoke: the home screen as one screen a
// launch lands on, seeded with one overdue person whose last meeting moves
// the due date to yesterday. Dart pumped the widget and tapped its way to an
// added person; the add-person half of that test belongs to PeopleView and
// the person form (Task 10), where it will be ported along with the
// cadence-line assertion — this file is the launch smoke and nothing else.
//
// Same ritual as every flow test here: a scratch database (`TOM_TEST_DB_DIR`)
// filled by the launch seed (`TOM_TEST_SEED`) — the meeting eight days back
// arrives through the same `createMeeting` the real form drives, exactly as
// Dart's callback did.

@MainActor
final class WidgetTests: XCTestCase {
    /// The UTC calendar day `days` back, formatted as the app formats a
    /// `CalendarDay` — the string "Last met …" will name.
    private func utcDayString(daysAgo days: Int) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let shifted = calendar.date(byAdding: .day, value: -days, to: Date())!
        let parts = calendar.dateComponents([.year, .month, .day], from: shifted)
        return String(format: "%d-%02d-%02d", parts.year!, parts.month!, parts.day!)
    }

    func testHomeSmoke() throws {
        let payload: [String: Any] = [
            "people": [["name": "Alice", "cadence": "weekly", "anchorDaysAgo": 20]],
            "meetings": [["person": "Alice", "occurredDaysAgo": 8, "summary": "Sync"]],
        ]
        let data = try JSONSerialization.data(withJSONObject: payload)
        let app = TomAppSession.launch(
            dbDirectory: TomAppSession.scratch(prefix: "widget"),
            seed: String(decoding: data, as: UTF8.self)
        )
        defer { app.terminate() }

        // Alice: the counted header and the one-day severity — last met 8
        // days ago on a weekly cadence makes the due date yesterday, which is
        // "1d overdue" whenever this runs. A fresh scratch database numbers
        // its people from one, so her row is `due-1` by construction.
        try TomAppSession.wait(app, identifier: "due-1")
        XCTAssertEqual(TomAppSession.text(app, identifier: "due"), "Due for a 1:1 (1)")
        XCTAssertTrue(
            TomAppSession.textElement(app, "1d overdue").waitForExistence(timeout: 10),
            "a weekly person last met 8 days ago never read as one day overdue"
        )
        XCTAssertTrue(
            TomAppSession.textElementContaining(app, "Last met \(utcDayString(daysAgo: 8))")
                .waitForExistence(timeout: 10),
            "the subtitle never named when the meeting was"
        )
        // Dart's remaining two assertions — the 'weekly · 0 open items'
        // people-list line and the add-person dialog ('Added Bob', then
        // 'Bob') — need PeopleView and the person form, Task 10's port.
    }
}
