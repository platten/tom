import Foundation
import XCTest

// Port of the old feeds-flow suite's beats — paste a feed through to the
// person its event books, choose the check interval and watch it stick — plus
// `feed_fetch_test`'s two single-feed lines (fetch, then a conditional
// re-fetch; and a failed fetch that reports the status, records the attempt,
// and keeps its stored events). Refresh-all's joined report and the problem
// card stay with Task 15, per the ledger's scope ruling.
//
// The canned feed server runs INSIDE the app (TomKit's `TestFeedServer`,
// started at launch from `TOM_TEST_FEED_SPEC`) — the ledger's Task 14 ruling:
// the XCUITest runner is sandboxed without `com.apple.security.network.server`
// and cannot bind a port at all (its entitlements are Xcode-synthesized onto
// the outer runner app, beyond a test target's reach), while TOM's debug
// profile has always carried the key. The honesty of the port survives the
// relocation: `FeedFetcher`'s DEBUG origin rewrite — the `TOM_TEST_FEED_BASE`
// hook now answering from the server's own port file — keeps the STORED
// source a `https://` URL while the request arrives at the listener with its
// path verbatim, and a conditional path answers 304 exactly when the recorded
// If-None-Match equals the ETag it offered, the server's own logic rather
// than a scripted flag. The old app read its `sentTokens` from a mock client inside
// the test process; this port reads the same tokens from the other end of the
// socket — the server's seen file in the scratch directory, one JSON line per
// request (the runner's sandbox reads any path read-only).
//
// The old app's assertions against stored rows land UI-side: the stored ETag as the
// SECOND request's recorded If-None-Match (a client that stored nothing asks
// unconditionally), and the check stamp as the row's "checked" subtitle
// segment. The seed's `"never"` key takes every fetch launch off the
// schedule so nothing but the pressed button ever asks ("never stops the
// schedule, not the button"); the paste flow names no feed server at all, so
// `startSchedule`'s own hook rule keeps it inert.
//
// Deterministic ids under each one-purpose seed: the seeded feed is feed 1
// (autoincrement, nothing else creates feeds first). Identifier literals at
// the call sites, as everywhere here. The interval popup operation is the
// ledger's Task 14 ruling: press the popup itself through accessibility and
// pick the item while open — the same press channel that clicks menu-bar
// leaves. It replaced the ruled RED experiment (walk, fire the stop, Return
// to open), whose dumps showed neither Return nor Space opens this popup.

/// The one request the server saw, in arrival order — the path and the
/// `If-None-Match` header the client sent (nil when it sent none), decoded
/// from the server's seen file.
private struct FeedRequest: Equatable {
    var path: String
    var ifNoneMatch: String?
}

@MainActor
final class FeedsFlowTests: XCTestCase {
    /// The server's own record — one JSON line per request, appended inside
    /// the scratch directory. A missing key and an absent header are the
    /// same answer (the server writes `ifNoneMatch` only when present).
    private func readSeen(_ directory: URL) -> [FeedRequest] {
        let url = directory.appendingPathComponent("feed-seen.jsonl")
        guard let data = try? Data(contentsOf: url) else { return [] }
        var seen: [FeedRequest] = []
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
            guard let lineData = line.data(using: .utf8),
                  let entry = (try? JSONSerialization.jsonObject(with: lineData))
                    as? [String: Any]
            else { continue }
            seen.append(FeedRequest(
                path: entry["path"] as? String ?? "",
                ifNoneMatch: entry["ifNoneMatch"] as? String
            ))
        }
        return seen
    }

    /// Waits until the record names at least `count` requests — the attempt
    /// is fired through the menu and its fetch is asynchronous — and answers
    /// with what it finally read, so a shortfall fails showing the record
    /// rather than throwing.
    private func waitSeen(_ directory: URL, atLeast count: Int) -> [FeedRequest] {
        let deadline = Date().addingTimeInterval(10)
        while readSeen(directory).count < count, Date() < deadline {
            usleep(100_000)
        }
        return readSeen(directory)
    }

    /// A one-VEVENT VCALENDAR joined with BARE newlines on purpose: this text
    /// is TYPED into the multiline field, and `typeText` reaches a field
    /// editor as Return per newline — a CRLF pair would arrive as two Returns
    /// and leave blank lines in the field's text. The core's parser splits on
    /// `\n` and strips a trailing `\r` (`ics.rs`), so what gets stored parses
    /// the same either way. `daysFromNow` keeps every event inside the
    /// screen's 14-day window on every future run date.
    private func icsText(
        uid: String, summary: String, attendee: String? = nil, daysFromNow: Int
    ) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let start = calendar.date(
            byAdding: .day, value: daysFromNow,
            to: calendar.date(bySettingHour: 12, minute: 0, second: 0, of: Date())!
        )!
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        formatter.timeZone = TimeZone(identifier: "UTC")!
        var lines = [
            "BEGIN:VCALENDAR",
            "VERSION:2.0",
            "PRODID:-//TOM tests//EN",
            "BEGIN:VEVENT",
            "UID:\(uid)",
            "SUMMARY:\(summary)",
            "DTSTART:\(formatter.string(from: start))",
        ]
        if let attendee {
            lines.append("ATTENDEE;CN=Test Person:mailto:\(attendee)")
        }
        lines.append("END:VEVENT")
        lines.append("END:VCALENDAR")
        return lines.joined(separator: "\n")
    }

    /// The interval picker's current selection — the popup button's own
    /// value, the element that carries the `feed-interval` id itself (an id
    /// on a wrapper would hide it, the 7429dcd finding).
    private func intervalSelection(_ app: XCUIApplication) -> String {
        TomAppSession.text(app, identifier: "feed-interval") ?? ""
    }

    /// Waits for the selection to read `text` — a store write is a synchronous
    /// bridge call, but the redraw lands on the next frame, so this is the
    /// same deadline-poll shape `bringForward` uses.
    private func waitInterval(_ app: XCUIApplication, containing text: String) throws {
        let deadline = Date().addingTimeInterval(10)
        while !intervalSelection(app).contains(text), Date() < deadline {
            usleep(100_000)
        }
        XCTAssertTrue(
            intervalSelection(app).contains(text),
            "the interval picker never showed \"\(text)\" (it read \"\(intervalSelection(app))\")"
        )
    }

    /// Opens the Settings window through the app menu's own leaf — the
    /// interval moved there from the feeds screen in the Liquid Glass
    /// redesign — and waits for its picker. The Batch 0 spike witnessed the
    /// leaf and ⌘, both opening it, and its popup answering the press below.
    private func openSettings(_ app: XCUIApplication) throws {
        try TomAppSession.menu(app, "TOM", "Settings…")
        try TomAppSession.wait(app, identifier: "feed-interval")
    }

    /// Opens the Settings window at the Feeds tab through the View menu's
    /// own leaf — the door the user presses — and waits for the screen.
    /// The feeds screen lives in that window now, so the launch hook that
    /// used to select it at the first frame is gone; the menu leaf is the
    /// honest route.
    private func openFeeds(_ app: XCUIApplication) throws {
        try TomAppSession.menu(app, "View", "Calendar Feeds…")
        try TomAppSession.wait(app, identifier: "feeds")
    }

    /// Opens the Add Feed sheet: the walk's first stop on the feeds tab is
    /// its Add Feed button, and firing it presents the sheet, whose label
    /// takes real focus on its first frame.
    private func openAddFeed(_ app: XCUIApplication) throws {
        try TomAppSession.focus(app, identifier: "add-feed", maxHops: 24)
        try TomAppSession.activate(app)
        try TomAppSession.wait(app, identifier: "feed-label")
    }

    /// The picker operation the ledger ruled: press the popup itself through
    /// accessibility to open it, then click the item by title while the menu
    /// is open — the same press channel that clicks menu-bar leaves (typed
    /// keys do not open a popup on this machine, watched twice over).
    private func chooseInterval(_ app: XCUIApplication, _ title: String) throws {
        try TomAppSession.openPopup(app, identifier: "feed-interval")
        try TomAppSession.pickPopup(app, title: title)
    }

    /// The old app's whole flow: type the label, source, and pasted ICS, sync, and
    /// watch the feed row, the event row, and the person's "Next up" line all
    /// agree — then re-paste the SAME uid under a new summary and the one
    /// event updates instead of doubling. No feed server: nothing fetches,
    /// and the store stays off the schedule via the seed's "never".
    func testPasteFeedMovesAnEventThroughToThePerson() throws {
        // Anchored three days back: her series' next occurrence is four days
        // out, behind the pasted event's three — so the event, not the
        // composed row, is what "Next up" names.
        let app = TomAppSession.launch(
            dbDirectory: TomAppSession.scratch(prefix: "feeds-paste"),
            seed: try seed([
                "people": [[
                    "name": "Alice", "email": "alice@example.com",
                    "cadence": "weekly", "anchorDaysAgo": 3,
                ]],
                "never": true,
            ])
        )
        defer { app.terminate() }
        try openFeeds(app)

        // The add sheet's label holds real focus from the sheet's first
        // frame — the old app's ⌘⇧F landing on it.
        try openAddFeed(app)
        try TomAppSession.enter(app, "Work", identifier: "feed-label")
        // Source and ICS ride the sheet-proven multi-field shape: fire the
        // walk stop (the owner writes real focus), then type into the field
        // that answered it.
        try TomAppSession.focus(app, identifier: "feed-source", maxHops: 24)
        try TomAppSession.activate(app)
        try TomAppSession.enter(app, "https://x/work.ics", identifier: "feed-source")
        try TomAppSession.focus(app, identifier: "feed-ics", maxHops: 24)
        try TomAppSession.activate(app)
        try TomAppSession.enter(
            app,
            icsText(uid: "one@demo", summary: "1:1 Alice",
                    attendee: "alice@example.com", daysFromNow: 3),
            identifier: "feed-ics"
        )
        try TomAppSession.focus(app, identifier: "sync", maxHops: 24)
        try TomAppSession.activate(app)

        // The row shows the old app's subtitle, and the snackbar sentence is on the
        // banner stack.
        XCTAssertTrue(
            TomAppSession.textElementContaining(app, "URL · https://x/work.ics")
                .waitForExistence(timeout: 10),
            "the sync never drew its feed row"
        )
        XCTAssertTrue(
            TomAppSession.textElementContaining(app, "Work: 1 inserted, 0 updated")
                .waitForExistence(timeout: 10),
            "the sync never said the old app's sentence"
        )
        // The event sits on "Next 14 days" under its summary.
        XCTAssertTrue(
            TomAppSession.textElement(app, "1:1 Alice").waitForExistence(timeout: 10),
            "the pasted event never reached the calendar list"
        )

        // Re-paste the same UID with the moved summary — the success path
        // closed the sheet and cleared the ICS field, exactly like the old
        // app's `_ics.clear()`, while the label and source stayed as the
        // screen's draft: reopening the sheet needs only the new ICS.
        try openAddFeed(app)
        XCTAssertEqual(
            TomAppSession.text(app, identifier: "feed-source"), "https://x/work.ics",
            "the reopened sheet lost the feed's source"
        )
        try TomAppSession.focus(app, identifier: "feed-ics", maxHops: 24)
        try TomAppSession.activate(app)
        try TomAppSession.enter(
            app,
            icsText(uid: "one@demo", summary: "1:1 Alice — moved",
                    attendee: "alice@example.com", daysFromNow: 3),
            identifier: "feed-ics"
        )
        try TomAppSession.focus(app, identifier: "sync", maxHops: 24)
        try TomAppSession.activate(app)
        XCTAssertTrue(
            TomAppSession.textElementContaining(app, "Work: 0 inserted, 1 updated")
                .waitForExistence(timeout: 10),
            "the re-sync inserted a second event instead of updating the one"
        )
        XCTAssertTrue(
            TomAppSession.textElement(app, "1:1 Alice — moved").waitForExistence(timeout: 10),
            "the event never took the moved summary"
        )
        // The old app's `upcoming.single`: the old title is gone, not shadowed —
        // the event row's title element carries exactly its words.
        XCTAssertFalse(
            TomAppSession.textElement(app, "1:1 Alice").exists,
            "the updated feed kept the OLD summary on a row of its own"
        )

        // The person beat: the due list answers the meeting — walk Alice's
        // row through the debug leaf (rail clicks are inert on this machine)
        // and the detail says what it is next up on.
        try TomAppSession.menu(app, "TOM Test", "Go to Due List")
        try TomAppSession.focus(app, identifier: "due-1", maxHops: 24)
        try TomAppSession.activate(app)
        XCTAssertTrue(
            TomAppSession.textElementContaining(app, "Next up: 1:1 Alice")
                .waitForExistence(timeout: 10),
            "the person detail never followed the feed through"
        )
    }

    /// The old app's interval test, reshaped for a UI process that cannot read the
    /// store: the untouched choice shows on the picker; a choice made shows
    /// immediately (a dropdown that snapped back would be lying), and shows
    /// again after a RELAUNCH on the same database (the store); and "Never"
    /// is a CHOICE that sticks, not a reset. Policy liveness itself is the
    /// `chooseFeedInterval` unit tests' assertion — the ledger's ruling.
    func testCheckIntervalSticksStoresAndNeverIsChosen() throws {
        let directory = TomAppSession.scratch(prefix: "feeds-interval")
        var app = TomAppSession.launch(dbDirectory: directory, seed: "{}")
        defer { app.terminate() }

        // Untouched answers 60 — the core's default row.
        try openSettings(app)
        try waitInterval(app, containing: "Every hour")

        try chooseInterval(app, "Every 6 hours")
        try waitInterval(app, containing: "Every 6 hours")
        app.terminate()

        // The choice is the STORE's, not the control's: a fresh launch on the
        // same database answers 360. (No feed server and no seed this time —
        // the second launch must not re-apply anything.)
        app = TomAppSession.launch(dbDirectory: directory)
        try openSettings(app)
        try waitInterval(app, containing: "Every 6 hours")

        // "Never" is a written choice — and the control shows it, the old app's
        // snapped-back-dropdown guard.
        try chooseInterval(app, "Never")
        try waitInterval(app, containing: "Never")
    }

    /// The address is the store's, not the control's: an untouched field is
    /// empty (the no-CC reading), and a typed-and-committed one sticks through
    /// a RELAUNCH on the same database — the interval test's shape, for the
    /// recap's CC line. The field commits on Return now (write-on-commit),
    /// and `terminate()` is a kill no commit point survives, so the test
    /// commits with the key before it kills. The field's caret is the form's
    /// own grant on open, which is what `enter` waits for.
    func testTheSettingsAddressSticksStores() throws {
        let directory = TomAppSession.scratch(prefix: "feeds-email")
        var app = TomAppSession.launch(dbDirectory: directory, seed: "{}")
        defer { app.terminate() }

        // Untouched answers nothing: the empty field is the no-CC reading.
        try openSettings(app)
        try TomAppSession.wait(app, identifier: "user-email")
        XCTAssertEqual(TomAppSession.text(app, identifier: "user-email") ?? "", "")

        try TomAppSession.enter(app, "me@example.com", identifier: "user-email")
        let deadline = Date().addingTimeInterval(10)
        while TomAppSession.text(app, identifier: "user-email") != "me@example.com",
              Date() < deadline {
            usleep(100_000)
        }
        XCTAssertEqual(
            TomAppSession.text(app, identifier: "user-email"), "me@example.com")
        // The commit point: Return fires the field's onSubmit, which is the
        // store write — terminate() would kill the process before any of
        // them ran.
        app.typeKey(.return, modifierFlags: [])
        app.terminate()

        // The address is the STORE's: a fresh launch on the same database
        // shows it in the field.
        app = TomAppSession.launch(dbDirectory: directory)
        try openSettings(app)
        XCTAssertEqual(
            TomAppSession.text(app, identifier: "user-email"), "me@example.com")
    }

    /// The old app's oddball: a stored 90 — not one of the list's own rows — shows
    /// AS ITSELF on the control while the ordinary rows (the hour, "never")
    /// stay in the list beside it, and choosing the oddball itself changes
    /// nothing (the store still answers 90 after a relaunch).
    func testOddballIntervalShowsAsItselfAndStaysStored() throws {
        let directory = TomAppSession.scratch(prefix: "feeds-oddball")
        var app = TomAppSession.launch(
            dbDirectory: directory, seed: try seed(["minutes": 90])
        )
        defer { app.terminate() }
        try openSettings(app)
        try waitInterval(app, containing: "Every 90 minutes")

        // Open the list: the ordinary rows are there alongside the oddball —
        // the dump of this exact moment showed them: one titled MenuItem per
        // option under the popup's own Menu, the oddball first and Selected.
        try TomAppSession.openPopup(app, identifier: "feed-interval")
        XCTAssertTrue(
            app.descendants(matching: .menuItem)
                .matching(NSPredicate(format: "title == %@", "Every hour"))
                .firstMatch.waitForExistence(timeout: 10),
            "the opened interval list lost its ordinary hour row"
        )
        // Choose the oddball itself — a no-op that must not move the store.
        try TomAppSession.pickPopup(app, title: "Every 90 minutes")
        try waitInterval(app, containing: "Every 90 minutes")
        app.terminate()

        app = TomAppSession.launch(dbDirectory: directory)
        try openSettings(app)
        try waitInterval(app, containing: "Every 90 minutes")
    }

    /// The old app's fetch pair: the refresh button fetches, the store takes the
    /// body and the ETag, and the SECOND request carries the stored token as
    /// If-None-Match and comes back "up to date" — the token equality itself
    /// read from the server's own record, the port of the old app's `sentTokens`.
    func testFetchThenConditionalRefetch() throws {
        let directory = TomAppSession.scratch(prefix: "feeds-fetch")
        let app = TomAppSession.launch(
            dbDirectory: directory,
            feedSpec: try feedSpec([
                "/feed.ics": [
                    "body": icsText(uid: "e1@fetch", summary: "1:1 Alice", daysFromNow: 4),
                    "etag": "\"v2\"",
                ]
            ]),
            seed: try seed([
                "feeds": [[
                    "label": "Work", "source": "https://x/feed.ics",
                    "ics": icsText(uid: "e1@fetch", summary: "Kickoff", daysFromNow: 3),
                ]],
                "never": true,
            ]),
        )
        defer { app.terminate() }
        try openFeeds(app)

        try TomAppSession.focus(app, identifier: "refresh-1", maxHops: 24)
        try TomAppSession.activate(app)
        XCTAssertTrue(
            TomAppSession.textElementContaining(app, "Work: 0 inserted, 1 updated")
                .waitForExistence(timeout: 10),
            "the fetch never reported the old app's counts"
        )
        XCTAssertTrue(
            TomAppSession.textElement(app, "1:1 Alice").waitForExistence(timeout: 10),
            "the fetched body never replaced the stored event"
        )
        XCTAssertEqual(
            readSeen(directory),
            [FeedRequest(path: "/feed.ics", ifNoneMatch: nil)],
            "the first fetch should have asked unconditionally"
        )

        // Re-fetch: the stored ETag rides along and the server has nothing new.
        try TomAppSession.focus(app, identifier: "refresh-1", maxHops: 24)
        try TomAppSession.activate(app)
        XCTAssertTrue(
            TomAppSession.textElementContaining(app, "Work: up to date")
                .waitForExistence(timeout: 10),
            "the conditional re-fetch never said 'up to date'"
        )
        XCTAssertEqual(
            waitSeen(directory, atLeast: 2).map(\.ifNoneMatch), [nil, "\"v2\""],
            "the second request did not carry the stored ETag"
        )
    }

    /// The old app's failure port: a 500 reports TomKit's sentence (the ORIGINAL
    /// stored URL, `FeedFetchError`'s words, reaching a banner), records the
    /// attempt anyway (the row's subtitle grows its "checked" segment), keeps
    /// the stored events, and stores NO ETag — proven by the next request
    /// still asking unconditionally.
    func testFailedFetchReportsRecordsAndKeepsEvents() throws {
        let directory = TomAppSession.scratch(prefix: "feeds-failed")
        let app = TomAppSession.launch(
            dbDirectory: directory,
            feedSpec: try feedSpec(["/broken.ics": ["status": 500, "body": "nope"]]),
            seed: try seed([
                "feeds": [[
                    "label": "Work", "source": "https://x/broken.ics",
                    "ics": icsText(uid: "k@broken", summary: "Kickoff", daysFromNow: 3),
                ]],
                "never": true,
            ]),
        )
        defer { app.terminate() }
        try openFeeds(app)

        try TomAppSession.focus(app, identifier: "refresh-1", maxHops: 24)
        try TomAppSession.activate(app)
        XCTAssertTrue(
            TomAppSession.textElementContaining(app, "responded with HTTP 500")
                .waitForExistence(timeout: 10),
            "the failed fetch never reached TomKit's sentence on a banner"
        )
        XCTAssertTrue(
            TomAppSession.textElement(app, "Kickoff").exists,
            "a failed fetch lost the stored event"
        )
        XCTAssertTrue(
            TomAppSession.textElementContaining(app, "checked").waitForExistence(timeout: 10),
            "the failed attempt never stamped the row 'checked'"
        )

        // The refusal stored no ETag: the NEXT attempt asks unconditionally.
        try TomAppSession.focus(app, identifier: "refresh-1", maxHops: 24)
        try TomAppSession.activate(app)
        XCTAssertEqual(
            waitSeen(directory, atLeast: 2).map(\.ifNoneMatch), [nil, nil],
            "a failed fetch stored an ETag (a retry asked conditionally)"
        )
    }
}
