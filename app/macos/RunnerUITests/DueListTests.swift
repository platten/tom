import XCTest

// Port of the old due-list suite — the manager's queue: how overdue someone is,
// and a booked feed event taking precedence over the overdue nag. The old app pumped
// `TomHome` around an in-memory database it filled through service calls and
// the feeds screen's paste form; here the launch seed (`TOM_TEST_SEED`,
// applied by `TestSeed` through those same real service calls) fills the
// scratch database, so the booking is present at the first frame instead of
// typed into a screen whose paste form is Task 14's to build.
//
// Assertions read through `TomAppSession`'s `value`-channel helpers — this
// SDK's content attribute (ShellTests' dump; List rows and Text alike carry
// their words there). Dates are asserted as strings the test computes from
// the same day arithmetic the seed and the product use, so a run on any
// future date expects the same words.

@MainActor
final class DueListTests: XCTestCase {
    /// The instant three days out — UTC noon, so no zone's midnight sits
    /// between the seed's day and what a display of it prints.
    private func dayOutNoon(_ days: Int) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let day = calendar.date(byAdding: .day, value: days, to: Date())!
        let parts = calendar.dateComponents([.year, .month, .day], from: day)
        return calendar.date(
            from: DateComponents(year: parts.year, month: parts.month, day: parts.day, hour: 12)
        )!
    }

    /// The UTC stamp ICS wants (`20270601T120000Z`), from the same instant.
    private func icsStamp(_ date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        return String(
            format: "%04d%02d%02dT%02d%02d00Z",
            parts.year!, parts.month!, parts.day!, parts.hour!, parts.minute!
        )
    }

    /// The booked event's ICS, built as the old app's test built it — CRLF-joined,
    /// no DTEND, an attendee email as the only booker.
    private func bookedIcs(summary: String, start: Date, attendee: String) -> String {
        [
            "BEGIN:VCALENDAR",
            "BEGIN:VEVENT",
            "UID:booked@demo",
            "SUMMARY:\(summary)",
            "DTSTART:\(icsStamp(start))",
            "ATTENDEE:mailto:\(attendee)",
            "END:VEVENT",
            "END:VCALENDAR",
        ].joined(separator: "\r\n")
    }

    /// The people half of every launch here: Alice weekly anchored 20 days
    /// ago → her most recent arrived slot is six days back and unsettled, so
    /// she is six days overdue; Bob monthly anchored 5 days ago WITH a meeting
    /// three days ago — his arrived slot is settled by it, so he stays out of
    /// the queue (the settled-slot rule: a person is due for their most recent
    /// arrived slot that no meeting fell into).
    private func twoPeople() -> [[String: Any]] {
        [
            ["name": "Alice", "email": "alice@example.com",
             "cadence": "weekly", "anchorDaysAgo": 20],
            ["name": "Bob", "cadence": "monthly", "anchorDaysAgo": 5],
        ]
    }

    /// Bob's settling meeting: three days ago, inside his slot's window
    /// ([anchor day, next slot)), so the settled-slot rule reads him as
    /// not due.
    private var settledBobMeetings: [[String: Any]] {
        [["person": "Bob", "occurredDaysAgo": 3, "summary": "Sync"]]
    }

    /// The old app's first beat: the counted header, the overdue severity — and only
    /// Alice in the queue. A fresh scratch database numbers its people from
    /// one, so Alice's row is `due-1` by construction.
    func testOverdueSeverityQueuesOnlyTheOverduePerson() throws {
        let app = TomAppSession.launch(
            dbDirectory: TomAppSession.scratch(prefix: "due-list"),
            seed: try seed(["people": twoPeople(), "meetings": settledBobMeetings])
        )
        defer { app.terminate() }

        try TomAppSession.wait(app, identifier: "due-1")
        XCTAssertEqual(TomAppSession.text(app, identifier: "due"), "Due for a 1:1 (1)")
        XCTAssertTrue(
            TomAppSession.textElement(app, "6d overdue").waitForExistence(timeout: 10),
            "the queue never said how overdue Alice is"
        )
        // Bob stays out of the queue. The old app also found him in the home screen's
        // people list — the split view separates those halves: firing
        // Alice's queue row lands on People with *her* selected, and the
        // list beside her detail has Bob in it. Everyone who is not due
        // still belongs to the list.
        XCTAssertFalse(TomAppSession.textElement(app, "Bob").exists)
        try TomAppSession.pressFocused(app, identifier: "due-1")
        try TomAppSession.wait(app, identifier: "people")
        XCTAssertEqual(TomAppSession.text(app, identifier: "people"), "People")
        XCTAssertTrue(
            TomAppSession.textElement(app, "Bob").waitForExistence(timeout: 10),
            "the people list left out the person who was not due"
        )
    }

    /// The booked-event beat, staged through the seed instead of the paste
    /// form: a booked feed event does not settle Alice's missed slot under
    /// the settled-slot rule — being scheduled does not unqueue her — but the
    /// row's display still reads "scheduled" rather than the overdue nag,
    /// because the queue's booked-beats-overdue is a display rule (any next
    /// event shadows the severity), and the subtitle now names the NEXT
    /// event, which the composed reads answer as her own occurrence a day
    /// out rather than the booking three days out.
    func testBookedFeedEventReplacesTheOverdueNag() throws {
        let start = dayOutNoon(3)
        let payload: [String: Any] = [
            "people": twoPeople(),
            "meetings": settledBobMeetings,
            "feeds": [[
                "label": "Work",
                "source": "https://x/work.ics",
                "ics": bookedIcs(summary: "1:1 Alice", start: start,
                                 attendee: "alice@example.com"),
            ]],
        ]
        let app = TomAppSession.launch(
            dbDirectory: TomAppSession.scratch(prefix: "due-booked"),
            seed: try seed(payload)
        )
        defer { app.terminate() }

        try TomAppSession.wait(app, identifier: "due-1")
        // Booked, still owed — a booking is not a meeting, and a slot is
        // settled only by a meeting in its window.
        XCTAssertEqual(TomAppSession.text(app, identifier: "due"), "Due for a 1:1 (1)")
        XCTAssertFalse(TomAppSession.textElement(app, "6d overdue").exists)
        XCTAssertTrue(
            TomAppSession.textElement(app, "scheduled").waitForExistence(timeout: 10),
            "a booked event never replaced the overdue nag"
        )
        XCTAssertTrue(
            TomAppSession.textElementContaining(app, "1:1 with Alice")
                .waitForExistence(timeout: 10),
            "the subtitle never named the next event"
        )
    }

    /// The row's other half of the old app's test — tapping it opened that person.
    /// The native shell pushes no route: firing the focused row calls
    /// `AppModel.showPerson`, which selects People and carries the person id
    /// (Task 10's PeopleView reads it; until then the detail landing on
    /// People's heading is the observable half). Firing is the façade's
    /// focus contract — the queue owns focus, the test types Return at the
    /// focused row.
    func testFiringTheFocusedRowSelectsThePerson() throws {
        let app = TomAppSession.launch(
            dbDirectory: TomAppSession.scratch(prefix: "due-fire"),
            seed: try seed(["people": [["name": "Alice", "email": "alice@example.com",
                                        "cadence": "weekly", "anchorDaysAgo": 20]]])
        )
        defer { app.terminate() }

        try TomAppSession.wait(app, identifier: "due-1")
        try TomAppSession.pressFocused(app, identifier: "due-1")
        try TomAppSession.wait(app, identifier: "people")
        XCTAssertFalse(TomAppSession.element(app, identifier: "due").exists)
    }

    /// Catch Up opens the record sheet for the due person, titled with
    /// their name, without leaving the Due screen first.
    func testCatchUpOpensTheRecordSheet() throws {
        let app = TomAppSession.launch(
            dbDirectory: TomAppSession.scratch(prefix: "due-catch-up"),
            seed: try seed(["people": [["name": "Alice", "cadence": "weekly", "anchorDaysAgo": 20]]])
        )
        defer { app.terminate() }

        try TomAppSession.wait(app, identifier: "due-1")
        try TomAppSession.focus(app, identifier: "catch-up-1")
        try TomAppSession.activate(app)
        try TomAppSession.wait(app, identifier: "summary")
        XCTAssertTrue(
            TomAppSession.textElement(app, "1:1 with Alice").waitForExistence(timeout: 10),
            "Catch Up never opened the record sheet for Alice"
        )
    }

    /// Dismiss skips the due slot, so the row leaves the queue and the
    /// empty state shows.
    func testDismissRemovesTheDueEntry() throws {
        let app = TomAppSession.launch(
            dbDirectory: TomAppSession.scratch(prefix: "due-dismiss"),
            seed: try seed(["people": [["name": "Alice", "cadence": "weekly", "anchorDaysAgo": 6]]])
        )
        defer { app.terminate() }

        try TomAppSession.wait(app, identifier: "due-1")
        try TomAppSession.focus(app, identifier: "dismiss-due-1")
        try TomAppSession.activate(app)
        XCTAssertFalse(
            TomAppSession.element(app, identifier: "due-1")
                .waitForExistence(timeout: 2),
            "Dismiss left Alice in the queue"
        )
        XCTAssertEqual(TomAppSession.text(app, identifier: "due"), "Due for a 1:1")
        XCTAssertTrue(
            TomAppSession.textElement(app, "Nobody is due. 🎉").waitForExistence(timeout: 10),
            "Dismiss never reached the queue's empty state"
        )
    }

    /// The queue row answers *activation*: it must be typed as a button
    /// vending its drill-in as the default action, the way the old ListTile
    /// vended it and the way a VoiceOver user (or any accessibility client)
    /// opens a row. The release build shipped rows as plain text carrying only
    /// a Return handler, so a mouse click and an activation alike found
    /// nothing — the user's click proved it, and the search rows, which kept
    /// their tap, were the only way in. What automation can pin here is the
    /// vending: a synthesized pointer proves nothing on this machine — a
    /// press ends at "Synthesize event" and no synthesized mouse has ever
    /// landed on this window's contents (`TomAppSession`'s forensics) — so
    /// the row must answer the button query, which the shipped StaticText row
    /// could not. The mouse half of the row's shape (`onTapGesture`) is
    /// machine-untestable and stands proven by the user's own click, on the
    /// search hit row's demonstrated pattern.
    func testTheQueueRowVendsAPressableActivation() throws {
        let app = TomAppSession.launch(
            dbDirectory: TomAppSession.scratch(prefix: "due-press"),
            seed: try seed(["people": [["name": "Alice", "email": "alice@example.com",
                                        "cadence": "weekly", "anchorDaysAgo": 20]]])
        )
        defer { app.terminate() }

        try TomAppSession.wait(app, identifier: "due-1")
        XCTAssertTrue(
            app.buttons["due-1"].waitForExistence(timeout: 10),
            "the queue row vend no activation — no way in for a pointer or a VoiceOver user"
        )
    }
}
