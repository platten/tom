import XCTest

// Port of the old widget test's one test, "due list, people list and
// add-person dialog", beat for beat in its order. The queue beat: a launch
// lands on the due list, seeded with one overdue person whose last meeting
// moves the due date to yesterday. The people beat: opening her moves the
// detail to People, where the cadence line reads as the old app's. The dialog beat:
// the add command opens the form, the form focuses its name field (the old app's
// autofocus), a Return fires its default save button, and Bob appears — the
// 'Added Bob' snackbar sentence is Task 15's banners, per the ledgered
// ruling; the row is proof enough today.
//
// Same ritual as every flow test here: a scratch database (`TOM_TEST_DB_DIR`)
// filled by the launch seed (`TOM_TEST_SEED`) — the meeting eight days back
// arrives through the same `createMeeting` the real form drives, exactly as
// The old app's callback did.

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

    func testDueListPeopleListAndAddPersonDialog() throws {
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
        // The people beat: firing the row moves the detail to People, and
        // since Task 11's drill-in it moves one half deeper — onto *Alice's*
        // detail, where the `people` id rides her name line — so the test
        // backs out through the detail's back arrow first, exactly as
        // DueListTests learned to (the walk parks there free of charge).
        // Only then does the list show, with Alice's line in it — the old app's
        // verbatim: cadence label, zero open items, no email segment
        // because the seed gave her none.
        try TomAppSession.pressFocused(app, identifier: "due-1")
        try TomAppSession.wait(app, identifier: "people")
        try TomAppSession.focus(app, identifier: "person-back")
        try TomAppSession.activate(app)
        XCTAssertTrue(
            TomAppSession.textElement(app, "weekly · 0 open items").waitForExistence(timeout: 10),
            "the people list never read Alice's cadence line"
        )

        // The dialog beat: the command opens the form — the menu leaf click
        // is the reliable injection channel (Task 8's rulings) and ⌘N's
        // claim body is the command's — and the form greets a guest by label:
        // add, not save, because nothing was handed to it to edit.
        try TomAppSession.menu(app, "File", "New Person…")
        XCTAssertTrue(
            TomAppSession.textElement(app, "New person").waitForExistence(timeout: 10),
            "the add command opened no form"
        )
        XCTAssertTrue(
            TomAppSession.buttonElement(app, "Add").waitForExistence(timeout: 10),
            "the new-person form did not name its button Add"
        )
        // The old app's typing: its TextField was first and focused; here the form's
        // focus contract puts the caret in `person-name` on open (live's
        // autofocus), so `enter` arrives and the typed Return is met at the
        // field itself — the form wires `onSubmit` on its single-line fields
        // (the Task 11 finding: default-action routing out of a plain-style
        // field is not dependable on this OS; the field handler is).
        try TomAppSession.enter(app, "Bob", identifier: "person-name")
        try TomAppSession.pressFocused(app, identifier: "person-name")
        // The old app snacked 'Added Bob' and then found 'Bob' on the home screen;
        // we are already standing in People, so the row is the assertion —
        // a weekly newcomer anchored today needs no edit to sit in the list.
        XCTAssertTrue(
            TomAppSession.textElement(app, "Bob").waitForExistence(timeout: 10),
            "the added person never appeared in the people list"
        )
    }
}
