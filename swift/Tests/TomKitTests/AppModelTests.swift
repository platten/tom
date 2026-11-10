import Foundation
import XCTest

@testable import TomKit

// The one lifetime object the screens stand on, and the queue they report to.
// What `main.dart` did inline at launch — build the service, read the stored
// policy before the schedule exists, hold the scope that is never disposed,
// start the schedule after everything else — is what these tests pin into a
// type. The queue semantics port as-is per the design's ruling: "brief
// messages stack and appear in order, so back-to-back operations both report."

@MainActor
final class AppModelTests: XCTestCase {
    /// A scratch home a restore can write beside — the undo snapshot slot
    /// exists only for file-backed databases, which `HooksTests` pins both
    /// ways (file-backed writes it, in-memory never does).
    private func tempDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    /// (a) Undo availability is exactly the snapshot slot: a fresh database
    /// greys the command from its first redraw, and a restore un-greys it.
    func testUndoAvailabilityFollowsTheSnapshotSlot() throws {
        try skipUnlessBridgeBuilt()
        // Fresh: `restoreBackupPath()` answers nil, so `AppModel.init` greys
        // the command before anyone refreshes anything.
        let (freshBridge, fresh) = try TestSupport.makeInMemoryPair()
        defer { fresh.close() }
        XCTAssertFalse(
            AppModel(bridge: freshBridge, service: fresh, scheduler: FakeScheduler())
                .router.available(.undoRestore)
        )

        // File-backed: the restore's own safety copy is what puts the command
        // back — and the code that restores is the code that knows to refresh.
        let bridge = try Bridge.load()
        let home = try tempDirectory()
        let service = try openDefaultTom(bridge: bridge, home: home.path)
        defer { service.close() }
        let model = AppModel(bridge: bridge, service: service, scheduler: FakeScheduler())
        XCTAssertFalse(model.router.available(.undoRestore))
        let exported = try service.exportJson()
        // Change the rows first, so the restore really swaps something and the
        // slot really fills.
        try service.createPerson(draft: PersonDraft(name: "After the export", cadence: .none))
        _ = try service.restoreJson(text: exported)
        model.refreshUndoAvailability()
        XCTAssertTrue(model.router.available(.undoRestore))
        // A fresh model against the same database finds the slot at init —
        // next launch, the menu is right before any restore happens.
        XCTAssertTrue(
            AppModel(bridge: bridge, service: service, scheduler: FakeScheduler())
                .router.available(.undoRestore)
        )
    }

    /// (b) The queue: publishing while earlier reports are visible appends
    /// (never replaces), and dismissing the middle drops only the middle.
    func testReportsStackInPublishOrderAndOneDismissalDropsOnlyItsOwn() {
        let queue = ReportQueue()
        let first = Report(text: "Ada added")
        let second = Report(text: "Meeting logged")
        let third = Report(text: "Backup written")
        queue.publish(first)
        queue.publish(second)
        queue.publish(third)
        // Back-to-back operations both report — oldest first, publish order.
        XCTAssertEqual(
            queue.visible.map(\.text),
            ["Ada added", "Meeting logged", "Backup written"]
        )
        queue.dismiss(id: second.id)
        XCTAssertEqual(queue.visible.map(\.text), ["Ada added", "Backup written"])
        XCTAssertEqual(queue.visible.map(\.id), [first.id, third.id])
        // The same words twice are two reports: `Report`s answer to their ids,
        // which is what lets one dismissal leave the neighbour standing.
        queue.publish(Report(text: "Ada added"))
        XCTAssertEqual(
            queue.visible.map(\.text),
            ["Ada added", "Backup written", "Ada added"]
        )
    }

    /// (c) A launched app pointed at a scratch database but given no loopback
    /// feed origin starts nothing: the schedule is the thing that fires with
    /// nobody pressing anything, and it must not fetch the real internet to
    /// service a UI test that only moved the rows.
    func testHookModeWithoutFeedBaseStartsNothing() throws {
        try skipUnlessBridgeBuilt()
        let (bridge, service) = try TestSupport.makeInMemoryPair()
        defer { service.close() }
        // A schedulable stored choice on purpose: were `startSchedule` to
        // reach the refresher, the recorder would see it. The test asserts
        // the refusal, not the empty default.
        try service.setFeedRefreshMinutes(minutes: 30)
        let scheduler = FakeScheduler()
        let model = AppModel(bridge: bridge, service: service, scheduler: scheduler)
        try withEnv("TOM_TEST_DB_DIR", FileManager.default.temporaryDirectory.path) {
            XCTAssertTrue(TestHooks.enabled)
            XCTAssertNil(TestHooks.feedBase)
            model.startSchedule()
        }
        XCTAssertTrue(scheduler.scheduled.isEmpty)
        // Even the policy stayed put — the skip returns before touching the
        // refresher at all, so it keeps the hour it was built with.
        XCTAssertEqual(model.refresher.policy.storedMinutes, 60)
    }

    /// With no hooks, `startSchedule` hands the refresher the stored choice
    /// and arms it: startup once at the fixed delay, then the chosen minutes
    /// repeating — the same pair `FeedRefresherTests` drives by hand.
    func testStartScheduleArmsTheStoredChoiceThroughTheScheduler() throws {
        try skipUnlessBridgeBuilt()
        let (bridge, service) = try TestSupport.makeInMemoryPair()
        defer { service.close() }
        try service.setFeedRefreshMinutes(minutes: 30)
        let scheduler = FakeScheduler()
        let model = AppModel(bridge: bridge, service: service, scheduler: scheduler)
        model.startSchedule()
        XCTAssertEqual(model.refresher.policy.storedMinutes, 30)
        XCTAssertEqual(scheduler.scheduled.map(\.interval), [4, 1_800])
        XCTAssertEqual(scheduler.scheduled.map(\.repeats), [false, true])
        XCTAssertTrue(scheduler.scheduled.allSatisfy(\.live))
    }

    /// `AppModel.publish` reaches the queue the views read — the one call
    /// every screen makes when something finishes.
    func testPublishReachesTheQueueTheViewsRead() throws {
        try skipUnlessBridgeBuilt()
        let (bridge, service) = try TestSupport.makeInMemoryPair()
        defer { service.close() }
        let model = AppModel(bridge: bridge, service: service, scheduler: FakeScheduler())
        model.publish("Backup written")
        XCTAssertEqual(model.reports.visible.map(\.text), ["Backup written"])
    }

    // Task 9 moves the queue screen's two model-side promises into `AppModel`:
    // a due row selects its person over in People (the People screen reads
    // `selectedPersonId` once it exists), and the home-screen ⌘R wording —
    // `home_screen.dart`'s `_refreshFeeds` ported sentence-for-sentence, one
    // test per branch so the sentence that appears pins the branch that fired.

    /// A row press moves the detail to People and remembers which person,
    /// the two halves the UI test can then see (the swap) and read (the id).
    func testShowPersonSelectsPeopleAndRemembersThePerson() throws {
        try skipUnlessBridgeBuilt()
        let (bridge, service) = try TestSupport.makeInMemoryPair()
        defer { service.close() }
        let alice = try service.createPerson(draft: PersonDraft(name: "Alice", cadence: .weekly))
        let model = AppModel(bridge: bridge, service: service, scheduler: FakeScheduler())
        model.showPerson(id: alice.id)
        XCTAssertEqual(model.selection, .people)
        XCTAssertEqual(model.selectedPersonId, alice.id)
    }

    /// Branch 1: "unscheduled" outranks everything — even a database with no
    /// feeds whatsoever reports the missing schedule, not the missing feed,
    /// exactly as the Dart handler checked `scheduled` first.
    func testHomeRefreshWithoutScheduleSaysThereIsNothingToRefresh() async throws {
        try skipUnlessBridgeBuilt()
        let (bridge, service) = try TestSupport.makeInMemoryPair()
        defer { service.close() }
        let model = AppModel(bridge: bridge, service: service, scheduler: FakeScheduler())
        model.refresher.setPolicy(FeedRefreshPolicy(interval: nil))
        await model.refreshFeedsFromHome()
        XCTAssertEqual(
            model.reports.visible.map(\.text),
            ["There is no feed schedule here to refresh"]
        )
    }

    /// Branch 2: a schedule on a database with no URL feed says so plainly —
    /// nothing is fetched, so nothing else is reported.
    func testHomeRefreshWithNoURLFeedSaysThereIsNothingToFetch() async throws {
        try skipUnlessBridgeBuilt()
        let (bridge, service) = try TestSupport.makeInMemoryPair()
        defer { service.close() }
        let model = AppModel(bridge: bridge, service: service, scheduler: FakeScheduler())
        await model.refreshFeedsFromHome()
        XCTAssertEqual(
            model.reports.visible.map(\.text),
            ["No URL feed is stored, so there is nothing to fetch"]
        )
    }

    /// Branch 3: while a pass is already in flight the second press sends the
    /// reader to the feeds screen instead of starting a second pass — and the
    /// first pass's own line lands afterwards, in order, on the same stack.
    func testHomeRefreshWhileAPassRunsSendsYouToTheFeedsScreen() async throws {
        try skipUnlessBridgeBuilt()
        let (bridge, service) = try TestSupport.makeInMemoryPair()
        defer { service.close() }
        let url = "https://feeds.test/work.ics"
        _ = try service.syncFeed(
            label: "Work", kind: .url, source: url,
            icsText: icsDoc(uid: "r@home", summary: "1:1 Alice",
                           start: utcDate(year: 2027, month: 6, day: 1, hour: 9)),
            etag: nil
        )
        let gate = Gate()
        let fetcher = FakeFetcher()
        await fetcher.offer(.result(.notModified), for: url, gate: gate)
        let model = AppModel(
            bridge: bridge, service: service, scheduler: FakeScheduler(), fetcher: fetcher
        )

        let pass = Task { await model.refreshFeedsFromHome() }
        // One request seen and parked at the gate: the pass is genuinely
        // mid-flight, the same way the refresher's overlap test learns it.
        try await fetcher.waitedUntilAtLeast(1)
        await model.refreshFeedsFromHome()
        XCTAssertEqual(
            model.reports.visible.map(\.text),
            ["Already fetching — open the feeds screen to see which"]
        )
        // The first pass finishes and reports its own line beside the refusal.
        await gate.openNow()
        await pass.value
        XCTAssertEqual(
            model.reports.visible.map(\.text),
            [
                "Already fetching — open the feeds screen to see which",
                "Work: up to date",
            ]
        )
    }

    /// Branch 4: every URL feed already checked recently means the due-only
    /// pass attempts nothing — and the home wording says "nothing was
    /// fetched", not the feeds-card wording, because on this screen the card
    /// is the explanation. The fake has no queued answer on purpose: had the
    /// pass forced every feed, its loud "no answer queued" line would land
    /// where this assertion expects the quiet one.
    func testHomeRefreshAfterEveryFeedWasRecentlyCheckedSaysNothingWasFetched() async throws {
        try skipUnlessBridgeBuilt()
        let (bridge, service) = try TestSupport.makeInMemoryPair()
        defer { service.close() }
        let stored = try service.syncFeed(
            label: "Work", kind: .url, source: "https://feeds.test/work.ics",
            icsText: icsDoc(uid: "n@home", summary: "1:1 Alice",
                           start: utcDate(year: 2027, month: 6, day: 1, hour: 9)),
            etag: nil
        )
        try service.markFeedChecked(id: stored.feedId, at: Date())
        let model = AppModel(
            bridge: bridge, service: service, scheduler: FakeScheduler(), fetcher: FakeFetcher()
        )
        await model.refreshFeedsFromHome()
        XCTAssertEqual(
            model.reports.visible.map(\.text),
            ["Nothing was fetched — see the card on this screen"]
        )
    }

    /// Branch 5: failures outrank ordinary lines, and every failed feed is
    /// named — the joined sentence the Dart handler built from
    /// `failed.map(…).join(' · ')`.
    func testHomeRefreshJoinsEveryFailedFeedLine() async throws {
        try skipUnlessBridgeBuilt()
        let (bridge, service) = try TestSupport.makeInMemoryPair()
        defer { service.close() }
        let urlA = "https://feeds.test/a.ics"
        let urlB = "https://feeds.test/b.ics"
        let doc = icsDoc(uid: "j@home", summary: "1:1", start: utcDate(year: 2027, month: 6, day: 1))
        _ = try service.syncFeed(label: "A", kind: .url, source: urlA, icsText: doc, etag: nil)
        _ = try service.syncFeed(label: "B", kind: .url, source: urlB, icsText: doc, etag: nil)
        let fetcher = FakeFetcher()
        await fetcher.offer(.fail(FeedFetchError(url: urlA, status: 500)), for: urlA)
        await fetcher.offer(.fail(FeedFetchError(url: urlB, status: 503)), for: urlB)
        let model = AppModel(
            bridge: bridge, service: service, scheduler: FakeScheduler(), fetcher: fetcher
        )
        await model.refreshFeedsFromHome()
        XCTAssertEqual(
            model.reports.visible.map(\.text),
            [
                "A: feed \(urlA) responded with HTTP 500"
                    + " · B: feed \(urlB) responded with HTTP 503"
            ]
        )
    }

    /// Branch 6: an ordinary pass reports its attempt lines joined the same
    /// way — the inserted/updated sentence, not a problem sentence.
    func testHomeRefreshReportsAnOrdinaryPassLine() async throws {
        try skipUnlessBridgeBuilt()
        let (bridge, service) = try TestSupport.makeInMemoryPair()
        defer { service.close() }
        let url = "https://feeds.test/work.ics"
        _ = try service.syncFeed(
            label: "Work", kind: .url, source: url,
            icsText: icsDoc(uid: "o@home", summary: "1:1 Alice",
                           attendees: ["alice@example.com"],
                           start: utcDate(year: 2027, month: 6, day: 1, hour: 9)),
            etag: nil
        )
        // The pass re-syncs from a fresh fetch: the fake answers with an ICS
        // holding one event the import inserts.
        let fetcher = FakeFetcher()
        await fetcher.offer(
            .result(.fresh(
                text: icsDoc(uid: "new@home", summary: "1:1 Alice",
                             attendees: ["alice@example.com"],
                             start: utcDate(year: 2027, month: 7, day: 1, hour: 9)),
                etag: "e1"
            )),
            for: url
        )
        let model = AppModel(
            bridge: bridge, service: service, scheduler: FakeScheduler(), fetcher: fetcher
        )
        await model.refreshFeedsFromHome()
        XCTAssertEqual(
            model.reports.visible.map(\.text),
            ["Work: 1 inserted, 0 updated"]
        )
    }
}
