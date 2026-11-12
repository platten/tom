import Foundation
import XCTest

// Port of the old app's feed-problem beats — the card that appears with nobody
// watching, the joined red banner of a refresh-all that fails twice, and the
// two screens' refusals to pretend there is anything to fetch. The old app drove
// these through `showProblem` snack bars and the home screen's problem card
// (the old home screen's `_feedProblems`, the old feeds screen's `_refreshAll`
// toolbar); the native shell shows the same sentences as stacked banners
// (Task 15's `ReportBanners`) and the same card above DueView's heading.
//
// The canned feed server stays inside the app exactly as in
// `FeedsFlowTests` (the ledger's Task 14 relocation), and this file adds the
// one shape that test could not script: a feed that fails and then heals.
// TomKit's `TestFeedServer` answers the first `failFirst` requests with the
// status and the later ones with the conditional pair — the port of the old app's
// fake fetcher flipping `aIsBroken` mid-test, so the HEAL beat here is a real
// second round trip through a real socket, not a scripted flag.
//
// Deterministic ids under the one-purpose seeds, as next door: the seeded
// feeds are feeds 1 and 2 in seed order (autoincrement), so `refresh-1` is
// Work's fetch and the joined banner names failures in that same order.
// Identifier literals at the call sites, as everywhere in this directory.

/// The one request the server saw, in arrival order — the path and the
/// `If-None-Match` header the client sent (nil when it sent none), decoded
/// from the server's seen file.
private struct FeedRequest: Equatable {
    var path: String
    var ifNoneMatch: String?
}

@MainActor
final class FeedProblemsFlowTests: XCTestCase {
    /// Serializes a seed document, as in `RecordingFlowTests`.
    private func seed(_ payload: [String: Any]) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: payload)
        return String(decoding: data, as: UTF8.self)
    }

    /// A canned-answer document for the app's launch hook — `{"paths": …}`,
    /// the shape TomKit's `TestFeedServer` parses: an entry naming a status
    /// always fails with it, an entry naming a body (and optionally an ETag)
    /// is the conditional pair, and an entry adding `"failFirst"` answers
    /// that many requests with the status before it starts honouring the
    /// body — the heal shape.
    private func feedSpec(_ paths: [String: [String: Any]]) throws -> String {
        try seed(["paths": paths])
    }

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
    /// is fired through the walk and its fetch is asynchronous — and answers
    /// with what it finally read, so a shortfall fails showing the record
    /// rather than throwing.
    private func waitSeen(_ directory: URL, atLeast count: Int) -> [FeedRequest] {
        let deadline = Date().addingTimeInterval(10)
        while readSeen(directory).count < count, Date() < deadline {
            usleep(100_000)
        }
        return readSeen(directory)
    }

    /// A one-VEVENT VCALENDAR joined with BARE newlines — the shape the core's
    /// parser reads, and the shape `FeedsFlowTests` typed; here the text only
    /// ever travels through the seed or the server's body, never a keyboard.
    /// `daysFromNow` keeps every event inside the screen's 14-day window on
    /// every future run date.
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

    /// The old app's unwatched failure, whole: nobody pressed anything — the
    /// scheduled startup pass fetches and the server refuses — and the
    /// complaint appears BY ITSELF on the screen showing the queue built
    /// from the stale events. Tapping it deep-links to the one screen where
    /// a feed can be fetched by hand, the hand fetch answers 200 (the
    /// server's one owed failure was spent by the unwatched pass), and the
    /// healed feed takes its complaint off the home screen again.
    func testProblemCardAppearsUnwatchedAndDeepLinksAndHeals() throws {
        let directory = TomAppSession.scratch(prefix: "feed-problems-heal")
        let ics = icsText(
            uid: "heal@demo", summary: "1:1 Work",
            attendee: "bob@example.com", daysFromNow: 2
        )
        let app = TomAppSession.launch(
            dbDirectory: directory,
            feedSpec: try feedSpec(["/work.ics": [
                "status": 503, "failFirst": 1, "body": ics, "etag": "\"h1\"",
            ]]),
            seed: try seed([
                "feeds": [["label": "Work", "source": "https://x/work.ics", "ics": ics]],
                "minutes": 60,
            ]),
            section: "due"
        )
        defer { app.terminate() }
        try TomAppSession.wait(app, identifier: "due")

        // The pass fires on its own about four seconds after launch; the
        // card must speak without a single press.
        try TomAppSession.wait(app, identifier: "feed-problem", timeout: 20)
        XCTAssertTrue(
            cardSays(app, "Work did not refresh"),
            "the card never named the feed that failed"
        )
        XCTAssertTrue(
            cardSays(app, "HTTP 503"),
            "the card never carried the server's status sentence"
        )

        // The card's tap is the old app's `_openFeeds`: activation deep-links to
        // the feeds screen, selecting no row.
        try TomAppSession.focus(app, identifier: "feed-problem", maxHops: 24)
        try TomAppSession.activate(app)
        try TomAppSession.wait(app, identifier: "feeds")

        // The heal: the walk fires feed 1's fetch, the server's owed failure
        // is spent, and the conditional body arrives — counts, not a status.
        try TomAppSession.focus(app, identifier: "refresh-1", maxHops: 24)
        try TomAppSession.activate(app)
        let healed = app.descendants(matching: .staticText).matching(
            NSPredicate(format: "value CONTAINS %@ AND value CONTAINS %@", "Work: ", "inserted")
        ).firstMatch
        XCTAssertTrue(
            healed.waitForExistence(timeout: 10),
            "the hand fetch never reported its counts"
        )
        let seen = waitSeen(directory, atLeast: 2)
        XCTAssertEqual(seen.count, 2, "the heal was not a second real request")
        XCTAssertEqual(seen.map(\.path), ["/work.ics", "/work.ics"])

        // And what healed is forgotten: back on the queue, the card is gone.
        try TomAppSession.menu(app, "TOM Test", "Go to Due List")
        try TomAppSession.wait(app, identifier: "due")
        XCTAssertFalse(
            TomAppSession.element(app, identifier: "feed-problem").exists,
            "a healed feed kept its complaint on the home screen"
        )
    }

    /// The card's own words, read from the card itself: a Button folds its
    /// nested Text into one AX element on macOS, so the sentences live on
    /// the element's label — which the view names explicitly — and never
    /// as child static text. Polling because the card's label is rewritten
    /// when the failure list changes under it.
    private var lastCardLabel = ""
    private func cardSays(
        _ app: XCUIApplication,
        _ phrase: String,
        timeout: TimeInterval = 10
    ) -> Bool {
        let card = TomAppSession.element(app, identifier: "feed-problem")
        let deadline = Date().addingTimeInterval(timeout)
        lastCardLabel = ""
        while Date() < deadline {
            if card.exists {
                lastCardLabel = card.label
                if lastCardLabel.contains(phrase) { return true }
            }
            usleep(200_000)
        }
        if card.exists { lastCardLabel = card.label }
        return lastCardLabel.contains(phrase)
    }

    /// The old app's refresh-all with both feeds dead: ONE banner naming both
    /// failures joined by " · " (a snackbar per feed would queue for
    /// seconds), and it STACKS rather than replaces — the walk firing a
    /// single-feed retry afterwards puts its line beside the joined one,
    /// not over it. Then the home card shows the whole failure list in
    /// plural form, feed labels in first-seen order — and first-seen here
    /// is label order, because a pass fetches its feeds in the same order
    /// the feeds screen lists them (`list_feeds`' ORDER BY label).
    func testRefreshAllNamesBothFailuresAndCardGoesPlural() throws {
        let directory = TomAppSession.scratch(prefix: "feed-problems-plural")
        let workIcs = icsText(uid: "work@demo", summary: "Work sync", daysFromNow: 2)
        let homeIcs = icsText(uid: "home@demo", summary: "Home sync", daysFromNow: 3)
        let app = TomAppSession.launch(
            dbDirectory: directory,
            feedSpec: try feedSpec([
                "/work.ics": ["status": 500, "body": "nope"],
                "/home.ics": ["status": 500, "body": "nope"],
            ]),
            seed: try seed([
                "feeds": [
                    ["label": "Work", "source": "https://x/work.ics", "ics": workIcs],
                    ["label": "Home", "source": "https://x/home.ics", "ics": homeIcs],
                ],
                "never": true,
            ]),
            section: "feeds"
        )
        defer { app.terminate() }
        try TomAppSession.wait(app, identifier: "feeds")
        try TomAppSession.wait(app, identifier: "refresh-all")

        // One press; two dead feeds; one sentence that names both.
        try TomAppSession.focus(app, identifier: "refresh-all", maxHops: 24)
        try TomAppSession.activate(app)
        let joined = app.descendants(matching: .staticText).matching(
            NSPredicate(format: "value CONTAINS %@ AND value CONTAINS %@", "Work:", "Home:")
        ).firstMatch
        XCTAssertTrue(
            joined.waitForExistence(timeout: 10),
            "no single banner ever named both failed feeds"
        )
        // Every banner carries its own dismissal leaf (the old app's bars timed out;
        // these live until dismissed).
        try TomAppSession.wait(app, identifier: "report-dismiss")

        // A single-feed failure afterwards STACKS: the joined line (the only
        // one naming Home) stays up while the Work-only line arrives beside
        // it — two banners, each holding its own "Work:".
        try TomAppSession.focus(app, identifier: "refresh-1", maxHops: 24)
        try TomAppSession.activate(app)
        let stacked = app.descendants(matching: .staticText).matching(
            NSPredicate(format: "value CONTAINS %@", "Work:")
        )
        let deadline = Date().addingTimeInterval(10)
        while stacked.count < 2, Date() < deadline {
            usleep(100_000)
        }
        XCTAssertEqual(stacked.count, 2, "the banners did not stack two-deep")
        XCTAssertTrue(joined.exists, "the second banner replaced the joined one")

        let seen = waitSeen(directory, atLeast: 3)
        XCTAssertEqual(seen.count, 3, "the forced pass and the retry were not three real requests")

        // The queue's card names the whole failure list, plural, in first-
        // seen order — which is label order here, the order the pass
        // fetched in — and a Work that only keeps failing keeps its place
        // rather than moving to the end.
        try TomAppSession.menu(app, "TOM Test", "Go to Due List")
        try TomAppSession.wait(app, identifier: "due")
        XCTAssertTrue(
            cardSays(app, "2 feeds did not refresh · Home, Work"),
            "the home card never went plural over both dead feeds — card said: \(lastCardLabel)"
        )
    }

    /// The old app's ⌘R with nothing due: the schedule exists and every feed was
    /// just checked by its own startup pass, so a forced nothing is exactly
    /// the case the sentence points at the card — on THIS screen, where the
    /// queue is being read from stale events.
    func testRefreshWithNothingDuePointsAtTheCard() throws {
        let directory = TomAppSession.scratch(prefix: "feed-problems-nothing-due")
        let ics = icsText(uid: "stamp@demo", summary: "Sync sync", daysFromNow: 2)
        let app = TomAppSession.launch(
            dbDirectory: directory,
            feedSpec: try feedSpec(["/work.ics": ["body": ics, "etag": "\"v1\""]]),
            seed: try seed([
                "feeds": [["label": "Work", "source": "https://x/work.ics", "ics": ics]],
                "minutes": 60,
            ]),
            section: "due"
        )
        defer { app.terminate() }
        try TomAppSession.wait(app, identifier: "due")

        // The startup pass makes its one request and stamps the feed; every
        // later manual press meets the freshness rule.
        let first = waitSeen(directory, atLeast: 1)
        XCTAssertEqual(first.count, 1, "the startup pass was not one clean request")

        try TomAppSession.menu(app, "View", "Refresh Feeds Now")
        XCTAssertTrue(
            TomAppSession.textElementContaining(app, "Nothing was fetched — see the card on this screen")
                .waitForExistence(timeout: 10),
            "the nothing-due press never pointed at the card"
        )
        XCTAssertEqual(
            readSeen(directory).count, 1,
            "the unforced pass fetched although every feed was fresh"
        )
    }

    /// Both halves of "there is nothing to fetch" with no URL feed stored:
    /// the toolbar control is not drawn at all (the old app's `if (_feeds.any(url))`
    /// — a sync icon over an empty list is a lie), and the menu command
    /// answers with the refusal sentence instead — as an ordinary report:
    /// a refusal is not a problem, and nothing pressed into a failure.
    func testToolbarRefusesAndButtonHidesWithoutUrlFeeds() throws {
        let app = TomAppSession.launch(
            dbDirectory: TomAppSession.scratch(prefix: "feed-problems-no-url"),
            seed: try seed(["never": true]),
            section: "feeds"
        )
        defer { app.terminate() }
        try TomAppSession.wait(app, identifier: "feeds")
        XCTAssertFalse(
            TomAppSession.element(app, identifier: "refresh-all").exists,
            "the toolbar drew a fetch-all button over a screen with no URL feeds"
        )

        try TomAppSession.menu(app, "View", "Refresh Feeds Now")
        XCTAssertTrue(
            TomAppSession.textElementContaining(app, "No URL feed is stored, so there is nothing to fetch")
                .waitForExistence(timeout: 10),
            "the command never said why there was nothing to fetch"
        )
    }
}
