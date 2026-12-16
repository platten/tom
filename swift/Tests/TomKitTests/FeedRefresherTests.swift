import Foundation
import XCTest

@testable import TomKit

/// Holds a fetch where nobody can look away: `waitUntilOpen` parks the caller
/// until `openNow`, and stays open afterwards so a late waiter never wedges.
actor Gate {
    private var open = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func openNow() {
        guard !open else { return }
        open = true
        let waiters = waiting
        waiting = []
        for continuation in waiters {
            continuation.resume()
        }
    }

    func waitUntilOpen() async {
        if open { return }
        await withCheckedContinuation { continuation in
            waiting.append(continuation)
        }
    }
}

/// Answers fetches from per-URL queues and records every request, so "which
/// etag went out, in what order" is a fact the test reads back rather than a
/// side effect it has to race.
///
/// `restoreThen` calls the synchronous service from this actor's executor while
/// the refresher awaits mid-pass — the one place these tests leave the main
/// actor. That is accepted deliberately: Rust serializes every call behind its
/// `Arc<Mutex<…>>`, so the overlap cannot corrupt anything; it is exactly the
/// interleaving the "a restore ran while we were fetching" branch exists for.
actor FakeFetcher: FeedFetching {
    enum Behavior: Sendable {
        case result(FeedFetch)
        case fail(any Error & Sendable)
        /// Restore `snapshot` over the database first (deleting the feed row
        /// again), then answer with `result` — the row vanishes between the
        /// fetch and the `mark_feed_checked` that follows it.
        case restoreThen(FeedFetch, TomService, String)
    }

    private var behaviors: [String: [(behavior: Behavior, gate: Gate?)]] = [:]
    private var requests: [(url: String, etag: String?)] = []

    func offer(_ behavior: Behavior, for url: String, gate: Gate? = nil) {
        behaviors[url, default: []].append((behavior, gate))
    }

    func fetch(url: String, etag: String?) async throws -> FeedFetch {
        requests.append((url, etag))
        guard var queue = behaviors[url], !queue.isEmpty else {
            throw TomError(message: "fake fetcher had no answer queued for \(url)")
        }
        let (behavior, gate) = queue.removeFirst()
        behaviors[url] = queue
        if let gate {
            await gate.waitUntilOpen()
        }
        switch behavior {
        case let .result(result):
            return result
        case let .fail(error):
            throw error
        case let .restoreThen(result, service, snapshot):
            _ = try service.restoreJson(text: snapshot)
            return result
        }
    }

    func requestCount() -> Int { requests.count }
    func sentEtags() -> [String?] { requests.map(\.etag) }
    func sentURLs() -> [String] { requests.map(\.url) }

    /// Polls until at least `count` requests have arrived — the way the overlap
    /// test learns a fetch is genuinely in flight (each `await` hops back to the
    /// main actor, so the parked pass keeps its hold on `busyIds`).
    func waitedUntilAtLeast(_ count: Int, timeout: TimeInterval = 5) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while requests.count < count {
            if Date() > deadline {
                throw TomError(message: "fake fetcher saw \(requests.count) of \(count) requests")
            }
            try await Task.sleep(nanoseconds: 2_000_000)
        }
    }
}

/// A clock the test advances by hand, so "two hours later" is a value the
/// test hands back rather than a sleep. Every read and write happens on the
/// main actor — the refresher calls `now()` from its main-thread discipline
/// and the test mutates between awaits — which is what `@unchecked
/// Sendable` records, the same bargain the refresher itself makes.
final class HandClock: @unchecked Sendable {
    var now: Date
    init(_ now: Date) { self.now = now }
}

/// The port of the old refresh suite's meaningful cases: due-by-check-stamp,
/// ask-once-is-enough, 304-and-failures-still-stamp, carry-on-past-failure,
/// healing, never-policy, busy overlap, and the row-vanishing-mid-fetch branch.
/// Passes are called by hand, and since Task 5 the schedule is too: the
/// injected `FakeScheduler` records what was armed and `fire` runs it.
@MainActor
final class FeedRefresherTests: XCTestCase {
    /// A URL feed with one event three days out; returned as the stored row,
    /// so the test reads the stamps the same way the refresher will.
    private func makeFeed(_ service: TomService, label: String, url: String) throws -> CalendarFeed {
        let outcome = try service.syncFeed(
            label: label,
            kind: .url,
            source: url,
            icsText: Self.doc(label: label, daysOut: 3),
            etag: nil
        )
        return try service.getFeed(id: outcome.feedId)
    }

    /// A changed document with the same UID an earlier sync stored — syncing it
    /// is one update, no inserts.
    private static func doc(label: String, daysOut: Double) -> String {
        icsDoc(
            uid: "e-\(label)@feed",
            summary: "1:1 with \(label), moved",
            attendees: ["someone@example.com"],
            start: Date().addingTimeInterval(daysOut * 86400)
        )
    }

    private func plant(_ service: TomService, feed: CalendarFeed, hoursAgo: TimeInterval) throws {
        try service.markFeedChecked(id: feed.id, at: Date().addingTimeInterval(-hoursAgo * 3600))
    }

    func testDueReadsTheCheckStampNotTheSyncStamp() async throws {
        try skipUnlessBridgeBuilt()
        // The rule itself, boundary included (`>=`): an interval with no
        // schedule never fetches, and a feed nobody ever asked is immediately due.
        XCTAssertFalse(isFeedDue(lastCheckedAt: nil, now: Date(), interval: nil))
        XCTAssertTrue(isFeedDue(lastCheckedAt: nil, now: Date(), interval: 3600))
        let now = Date()
        XCTAssertTrue(isFeedDue(lastCheckedAt: now.addingTimeInterval(-3600), now: now, interval: 3600))
        XCTAssertFalse(isFeedDue(lastCheckedAt: now.addingTimeInterval(-3599), now: now, interval: 3600))

        let service = try TestSupport.makeInMemoryService()
        let feed = try makeFeed(service, label: "Work", url: "https://cal.example/a.ics")
        // A fresh sync stamped the sync column and not the check column:
        // freshness of *content* is not what decides the next fetch.
        XCTAssertNotNil(feed.lastSyncAt)
        XCTAssertNil(feed.lastCheckedAt)
        let refresher = FeedRefresher(service: service, fetcher: FakeFetcher())
        XCTAssertTrue(refresher.policy.isDue(feed, now: Date()))

        let fake = FakeFetcher()
        let running = FeedRefresher(service: service, fetcher: fake)
        await fake.offer(.result(.notModified), for: "https://cal.example/a.ics")
        let attempts = await running.refreshPass()
        XCTAssertEqual(attempts.map(\.line), ["Work: up to date"])
        XCTAssertFalse(attempts[0].failed)
        // And stamping it moved it out of the due set for a whole interval.
        let checked = try service.getFeed(id: feed.id)
        XCTAssertNotNil(checked.lastCheckedAt)
        XCTAssertFalse(running.policy.isDue(checked, now: Date()))
    }

    func testFileFeedsAreSkippedEvenWhenForced() async throws {
        try skipUnlessBridgeBuilt()
        let service = try TestSupport.makeInMemoryService()
        let outcome = try service.syncFeed(
            label: "Notes",
            kind: .file,
            source: "notes.ics",
            icsText: Self.doc(label: "Notes", daysOut: 3),
            etag: nil
        )
        let feed = try service.getFeed(id: outcome.feedId)
        try plant(service, feed: feed, hoursAgo: 2)

        let fake = FakeFetcher()
        let refresher = FeedRefresher(service: service, fetcher: fake)
        // Stale by the check stamp, and still skipped: there is nothing to ask.
        XCTAssertTrue(refresher.policy.dueAmong(try service.listFeeds(), now: Date()).isEmpty)
        let attempts = await refresher.refreshPass()
        XCTAssertTrue(attempts.isEmpty)
        // Force means "ask every feed that CAN be asked", not "fetch anything".
        let forced = await refresher.refreshPass(force: true)
        XCTAssertTrue(forced.isEmpty)
        let requests = await fake.requestCount()
        XCTAssertEqual(requests, 0)
    }

    func testAskOnceIsEnough() async throws {
        try skipUnlessBridgeBuilt()
        let url = "https://cal.example/a.ics"
        let service = try TestSupport.makeInMemoryService()
        let feed = try makeFeed(service, label: "Work", url: url)
        let fake = FakeFetcher()
        let refresher = FeedRefresher(service: service, fetcher: fake)

        // Pass 1: fresh text with the same UID — one update, an etag stored,
        // and the attempt stamped.
        await fake.offer(
            .result(.fresh(text: Self.doc(label: "Work", daysOut: 4), etag: "\"v2\"")),
            for: url
        )
        let first = await refresher.refreshPass()
        XCTAssertEqual(first.map(\.line), ["Work: 0 inserted, 1 updated"])
        XCTAssertFalse(first[0].failed)

        // An immediate second pass asks nobody: the stamp, not staleness of
        // content, decided this.
        let second = await refresher.refreshPass()
        XCTAssertTrue(second.isEmpty)
        // (Each `await` on the fake is hoisted out of its assertion — the
        // XCTAssert autoclosures do not suspend.)
        let asked = await fake.requestCount()
        XCTAssertEqual(asked, 1)

        // Plant the check stamp in the past; the server now answers 304.
        try plant(service, feed: feed, hoursAgo: 2)
        await fake.offer(.result(.notModified), for: url)
        let syncStampBefore = try service.getFeed(id: feed.id).lastSyncAt
        let third = await refresher.refreshPass()
        XCTAssertEqual(third.map(\.line), ["Work: up to date"])
        // The etag sent was the one stored — the quiet pass 2 consumed nothing.
        let etags = await fake.sentEtags()
        XCTAssertEqual(etags.count, 2)
        XCTAssertNil(etags[0])
        XCTAssertEqual(etags[1], "\"v2\"")
        // A 304 syncs nothing — the sync stamp is untouched — but it WAS asked,
        // so the check stamp moved. Whole-second stamps mean the check can
        // legitimately land in the same second as the sync (the test runs
        // faster than a second), so "past" is unobservable and not the point;
        // the load-bearing claim is behavioral — the 304 moved the feed out of
        // the due set, which is what "otherwise fetched on every tick" means.
        let after = try service.getFeed(id: feed.id)
        XCTAssertEqual(after.lastSyncAt, syncStampBefore)
        XCTAssertNotNil(after.lastCheckedAt)
        XCTAssertGreaterThanOrEqual(after.lastCheckedAt!, after.lastSyncAt!)
        XCTAssertFalse(refresher.policy.isDue(after, now: Date()))

        // Force reaches a feed nothing considers due; the etag to send still
        // comes from the row as it is now — the 304 pass never touched it.
        await fake.offer(
            .result(.fresh(text: Self.doc(label: "Work", daysOut: 5), etag: "v3")),
            for: url
        )
        let forced = await refresher.refreshPass(force: true)
        XCTAssertEqual(forced.map(\.line), ["Work: 0 inserted, 1 updated"])
        let allEtags = await fake.sentEtags()
        XCTAssertEqual(allEtags.last!, "\"v2\"")
        XCTAssertEqual(try service.getFeed(id: feed.id).etag, "v3")
    }

    func testCarriesOnPastAFailureAndHeals() async throws {
        try skipUnlessBridgeBuilt()
        let urlA = "https://x/a.ics"
        let urlB = "https://x/b.ics"
        let service = try TestSupport.makeInMemoryService()
        let a = try makeFeed(service, label: "A", url: urlA)
        let b = try makeFeed(service, label: "B", url: urlB)
        try plant(service, feed: a, hoursAgo: 2)
        try plant(service, feed: b, hoursAgo: 2)

        let fake = FakeFetcher()
        let refresher = FeedRefresher(service: service, fetcher: fake)
        await fake.offer(
            .fail(FeedFetchError(url: urlA, status: 500)),
            for: urlA
        )
        await fake.offer(
            .result(.fresh(text: Self.doc(label: "B", daysOut: 4), etag: nil)),
            for: urlB
        )
        // One dead URL out of two is no reason to leave the other stale — the
        // pass carries on and reports each feed separately.
        let attempts = await refresher.refreshPass()
        XCTAssertEqual(
            attempts.map(\.line),
            ["A: feed https://x/a.ics responded with HTTP 500", "B: 0 inserted, 1 updated"]
        )
        XCTAssertTrue(attempts[0].failed)
        XCTAssertFalse(attempts[1].failed)

        XCTAssertEqual(refresher.feedProblems.count, 1)
        XCTAssertEqual(
            refresher.feedProblems[0].description,
            "A: feed https://x/a.ics responded with HTTP 500"
        )
        XCTAssertEqual(refresher.feedProblems[0].feedId, a.id)
        // The failure was stamped too: an unreachable URL gets one ask per
        // interval, not one per tick.
        let rowA = try service.getFeed(id: a.id)
        XCTAssertNotNil(rowA.lastCheckedAt)
        XCTAssertNil(rowA.etag)

        // A feed that heals has its complaint taken away.
        try plant(service, feed: a, hoursAgo: 2)
        await fake.offer(
            .result(.fresh(text: Self.doc(label: "A", daysOut: 4), etag: "\"e\"")),
            for: urlA
        )
        let healed = await refresher.refreshOne(a)
        XCTAssertEqual(healed.line, "A: 0 inserted, 1 updated")
        XCTAssertFalse(healed.failed)
        XCTAssertTrue(refresher.feedProblems.isEmpty)
    }

    func testNeverPolicyStopsTheScheduleNotTheButton() async throws {
        try skipUnlessBridgeBuilt()
        // The stored choice and the policy are the same number both ways.
        XCTAssertNil(FeedRefreshPolicy(storedMinutes: nil).storedMinutes)
        XCTAssertFalse(FeedRefreshPolicy(storedMinutes: nil).scheduled)
        XCTAssertEqual(FeedRefreshPolicy(storedMinutes: 5).storedMinutes, 5)
        XCTAssertEqual(FeedRefreshPolicy(storedMinutes: 5).interval, 300)

        let service = try TestSupport.makeInMemoryService()
        let feed = try makeFeed(service, label: "Work", url: "https://cal.example/a.ics")
        try plant(service, feed: feed, hoursAgo: 2)
        let fake = FakeFetcher()
        let refresher = FeedRefresher(
            service: service,
            fetcher: fake,
            policy: FeedRefreshPolicy(storedMinutes: nil)
        )
        // Stale by any other measure, and a scheduled pass fetches nothing.
        let pass = await refresher.refreshPass()
        XCTAssertTrue(pass.isEmpty)
        let asked = await fake.requestCount()
        XCTAssertEqual(asked, 0)
        // The button still works — "never" stops the schedule, not the press.
        await fake.offer(.result(.notModified), for: "https://cal.example/a.ics")
        let forced = await refresher.refreshPass(force: true)
        XCTAssertEqual(forced.map(\.line), ["Work: up to date"])
    }

    func testBusyGuardAnswersInsteadOfDoubleFetching() async throws {
        try skipUnlessBridgeBuilt()
        let url = "https://cal.example/a.ics"
        let service = try TestSupport.makeInMemoryService()
        let feed = try makeFeed(service, label: "Work", url: url)
        let fake = FakeFetcher()
        let refresher = FeedRefresher(service: service, fetcher: fake)
        let gate = Gate()
        await fake.offer(.result(.notModified), for: url, gate: gate)

        // The test cannot observe a pass it is awaiting: while `refreshPass`
        // parks on the gate, the awaiting test is suspended and cannot call
        // anything. So the observing runs in a child — the parked-request
        // check, the overlapping attempt, and the gate release, in that order.
        // The child hands back only `Sendable` facts, because `FeedAttempt`
        // deliberately does not travel, and a `Task`'s result must.
        let observer = Task { () throws -> (busy: Bool, line: String, failed: Bool) in
            try await fake.waitedUntilAtLeast(1)
            // Now the fetch is genuinely in flight: `busyIds` holds the feed,
            // because the insert happened before the request was ever sent.
            let busy = refresher.busyIds.contains(feed.id)
            let overlap = await refresher.refreshOne(feed)
            await gate.openNow()
            return (busy, overlap.line, overlap.failed)
        }
        let attempts = await refresher.refreshPass(force: true)
        let observed = try await observer.value

        XCTAssertTrue(observed.busy)
        XCTAssertEqual(observed.line, "Work: already fetching that one")
        // A refusal, not a failure — nothing went wrong, it simply declined.
        XCTAssertFalse(observed.failed)
        // the overlap fetched nothing — only the parked pass ever asked:
        let asked = await fake.requestCount()
        XCTAssertEqual(asked, 1)

        // The parked pass itself finished normally once the gate opened.
        XCTAssertEqual(attempts.count, 1)
        XCTAssertEqual(attempts[0].line, "Work: up to date")
        XCTAssertTrue(refresher.busyIds.isEmpty)
    }

    func testRowGoneMidFetchSaysSo() async throws {
        try skipUnlessBridgeBuilt()
        let service = try TestSupport.makeInMemoryService()
        // A snapshot from before the feed existed…
        let snapshot = try service.exportJson()
        let feed = try makeFeed(service, label: "Work", url: "https://cal.example/a.ics")
        let fake = FakeFetcher()
        let refresher = FeedRefresher(service: service, fetcher: fake)
        // …restored while the fetch is in flight. The fetch succeeds; the stamp
        // that follows it has no row to write, and the line must say what is
        // actually true rather than what the server said.
        await fake.offer(
            .restoreThen(.notModified, service, snapshot),
            for: "https://cal.example/a.ics"
        )
        let attempt = await refresher.refreshOne(feed)
        XCTAssertTrue(attempt.failed)
        XCTAssertTrue(
            attempt.line.hasPrefix("Work: could not record the attempt ("),
            attempt.line
        )
        XCTAssertTrue(attempt.line.contains("not found"), attempt.line)
        XCTAssertEqual(refresher.feedProblems.count, 1)
        XCTAssertEqual(refresher.feedProblems[0].feedId, feed.id)
    }

    /// The same interleaving with a *fresh* answer: the write door re-reads
    /// by id before syncing, finds the row the restore took away, and writes
    /// nothing — `sync_feed` is an upsert by source, and writing through it
    /// would recreate the feed the user's restore just deleted. The feed
    /// stays gone.
    func testRestoreDuringFetchDoesNotRecreateTheFeed() async throws {
        try skipUnlessBridgeBuilt()
        let service = try TestSupport.makeInMemoryService()
        // A snapshot from before the feed existed…
        let snapshot = try service.exportJson()
        let feed = try makeFeed(service, label: "Work", url: "https://cal.example/a.ics")
        let fake = FakeFetcher()
        let refresher = FeedRefresher(service: service, fetcher: fake)
        // …restored while the fetch is in flight, and the fetch answers
        // fresh: the re-read finds the row gone, so no sync happens.
        await fake.offer(
            .restoreThen(
                .fresh(text: Self.doc(label: "Work", daysOut: 5), etag: nil),
                service, snapshot),
            for: "https://cal.example/a.ics"
        )
        let attempt = await refresher.refreshOne(feed)
        XCTAssertTrue(attempt.failed)
        // The feed was not recreated: no row by id, and no row by source.
        // Two doors stand against that: the re-read finds the row gone
        // before any write, and the write door itself (`sync_feed_into`,
        // by id) refuses a gone feed instead of resurrecting it — pinned
        // separately in the wire suite.
        XCTAssertThrowsError(try service.getFeed(id: feed.id))
        let feeds = try service.listFeeds()
        XCTAssertFalse(
            feeds.contains { $0.id == feed.id || $0.source == "https://cal.example/a.ics" },
            "a restore-deleted feed came back through the sync")
    }

    /// The refusal's stamp contract: when the sync door refuses a feed that
    /// is gone, the pass stamps nothing for it — no last_checked, no etag,
    /// no pause lifted. The door stamps nothing before its id check, and
    /// the check stamp that follows the attempt finds no row either — the
    /// line says so, and the store holds no trace of the ask.
    func testARefusedSyncDoorStampsNothing() async throws {
        try skipUnlessBridgeBuilt()
        let service = try TestSupport.makeInMemoryService()
        // A snapshot from before the feed existed…
        let snapshot = try service.exportJson()
        let feed = try makeFeed(service, label: "Work", url: "https://cal.example/a.ics")
        let fake = FakeFetcher()
        let refresher = FeedRefresher(service: service, fetcher: fake)
        // …restored while the fetch is in flight, and the fetch answers
        // fresh: the row is gone by the time the pass would record it.
        await fake.offer(
            .restoreThen(
                .fresh(text: Self.doc(label: "Work", daysOut: 5), etag: "v9"),
                service, snapshot),
            for: "https://cal.example/a.ics"
        )
        let attempt = await refresher.refreshOne(feed)
        XCTAssertTrue(attempt.failed)
        // The follow-up stamp found no row to write — the refusal is the
        // last word, not a recorded ask.
        XCTAssertTrue(
            attempt.line.hasPrefix("Work: could not record the attempt ("),
            attempt.line)
        XCTAssertTrue(attempt.line.contains("not found"), attempt.line)
        // Nothing was stamped anywhere: no row by id or source carries a
        // check stamp, an etag, or a sync stamp — the store is as the
        // restore left it.
        XCTAssertThrowsError(try service.getFeed(id: feed.id))
        XCTAssertTrue(try service.listFeeds().isEmpty)
    }

    /// A restored feed arrives paused: it came with the backup's contents,
    /// not with this machine's user, so the automatic shape of the pass
    /// skips it before fetching — asking is not approving. The forced
    /// fetch-all stays ungated (the user pressed into it), but a 304
    /// answers nothing that lifts the pause: only a successful *sync*
    /// does, and a manual fetch that gets one is the approval.
    func testTheAutomaticPassSkipsPausedFeedsUntilASyncLiftsThem() async throws {
        try skipUnlessBridgeBuilt()
        // A synced feed, exported, then restored into a fresh service —
        // the restore is what installs the pause.
        let origin = try TestSupport.makeInMemoryService()
        _ = try origin.syncFeed(
            label: "Work",
            kind: .url,
            source: "https://cal.example/a.ics",
            icsText: Self.doc(label: "Work", daysOut: 3),
            etag: nil
        )
        let snapshot = try origin.exportJson()
        origin.close()

        let service = try TestSupport.makeInMemoryService()
        _ = try service.restoreJson(text: snapshot)
        XCTAssertEqual(try service.listPausedFeeds(), ["https://cal.example/a.ics"])

        let fake = FakeFetcher()
        let refresher = FeedRefresher(service: service, fetcher: fake)
        // The feed is due (nothing ever stamped a check), but the gate
        // skips it: no request goes out, and the pause stands.
        let skipped = await refresher.refreshPass(skipPaused: true)
        XCTAssertTrue(skipped.isEmpty)
        let afterSkip = await fake.requestCount()
        XCTAssertEqual(afterSkip, 0)
        XCTAssertEqual(try service.listPausedFeeds(), ["https://cal.example/a.ics"])

        // The forced fetch-all is the user pressing in: it fetches the
        // paused feed — but a 304 syncs nothing, so the pause still
        // stands afterward.
        await fake.offer(.result(.notModified), for: "https://cal.example/a.ics")
        let forced = await refresher.refreshPass(force: true)
        XCTAssertEqual(forced.map(\.line), ["Work: up to date"])
        let afterForced = await fake.requestCount()
        XCTAssertEqual(afterForced, 1)
        XCTAssertEqual(try service.listPausedFeeds(), ["https://cal.example/a.ics"])
    }

    /// The other half of the same rule: a manual sync *is* the approval.
    /// The row button fetches a paused feed ungated, the successful sync
    /// lifts the pause, and the automatic pass fetches the feed from then
    /// on — the gate reads the lift on its next pass.
    func testAManualSyncLiftsThePauseAndTheAutomaticPassFollows() async throws {
        try skipUnlessBridgeBuilt()
        let origin = try TestSupport.makeInMemoryService()
        _ = try origin.syncFeed(
            label: "Work",
            kind: .url,
            source: "https://cal.example/a.ics",
            icsText: Self.doc(label: "Work", daysOut: 3),
            etag: nil
        )
        let snapshot = try origin.exportJson()
        origin.close()

        let service = try TestSupport.makeInMemoryService()
        _ = try service.restoreJson(text: snapshot)
        let feed = try XCTUnwrap(service.listFeeds().first)

        // The clock the pass stamps with, advanced by hand so the next
        // automatic pass finds the feed due again.
        let clock = HandClock(Date())
        let fake = FakeFetcher()
        let refresher = FeedRefresher(service: service, fetcher: fake, now: { clock.now })

        await fake.offer(
            .result(.fresh(text: Self.doc(label: "Work", daysOut: 5), etag: nil)),
            for: "https://cal.example/a.ics")
        let attempt = await refresher.refreshOne(feed)
        XCTAssertFalse(attempt.failed, attempt.line)
        // The sync succeeded: the pause lifted.
        XCTAssertEqual(try service.listPausedFeeds(), [])

        // Two hours later, due again — and no longer paused: the automatic
        // pass fetches it.
        clock.now = clock.now.addingTimeInterval(7200)
        await fake.offer(.result(.notModified), for: "https://cal.example/a.ics")
        let fetched = await refresher.refreshPass(skipPaused: true)
        XCTAssertEqual(fetched.map(\.line), ["Work: up to date"])
        let total = await fake.requestCount()
        XCTAssertEqual(total, 2)
    }

    /// A restore landing mid-pass can hand a queued id to a different,
    /// paused source: the automatic pass re-reads the row's identity and
    /// the pause at the door's own moment, so the replacement stays
    /// unfetched and no pause is lifted by the pass — while the manual
    /// door stays ungated: pressing fetch is the approval.
    func testAnIdReuseReplacementStaysUnfetchedByTheAutomaticPass() async throws {
        try skipUnlessBridgeBuilt()
        // A backup with two feeds, ids 1 and 2…
        let origin = try TestSupport.makeInMemoryService()
        _ = try origin.syncFeed(
            label: "X", kind: .url, source: "https://cal.example/x.ics",
            icsText: Self.doc(label: "X", daysOut: 3), etag: nil)
        _ = try origin.syncFeed(
            label: "Y", kind: .url, source: "https://cal.example/y.ics",
            icsText: Self.doc(label: "Y", daysOut: 3), etag: nil)
        let snapshot = try origin.exportJson()
        origin.close()

        // …and a live database where those ids stand for other sources.
        let service = try TestSupport.makeInMemoryService()
        let one = try makeFeed(service, label: "One", url: "https://cal.example/l1.ics")
        let two = try makeFeed(service, label: "Two", url: "https://cal.example/l2.ics")
        XCTAssertEqual(one.id, 1)
        XCTAssertEqual(two.id, 2)
        try plant(service, feed: one, hoursAgo: 2)
        try plant(service, feed: two, hoursAgo: 2)

        let fake = FakeFetcher()
        let refresher = FeedRefresher(service: service, fetcher: fake)
        // The restore lands while the first feed's fetch is in flight: the
        // database becomes the backup — id 1 now stands for a paused
        // x.ics, id 2 for a paused y.ics, and the live rows are gone.
        await fake.offer(
            .restoreThen(
                .fresh(text: Self.doc(label: "One", daysOut: 5), etag: nil),
                service, snapshot),
            for: "https://cal.example/l1.ics")
        let attempts = await refresher.refreshPass(skipPaused: true)
        XCTAssertEqual(attempts.count, 2)
        XCTAssertTrue(attempts[0].failed)
        // The replaced row is refused before any fetch: the id stands for
        // a source the pass never approved.
        XCTAssertTrue(
            attempts[1].line.hasPrefix("Two: the feed changed while the pass was running"),
            attempts[1].line)
        // Nothing fetched the replacement: only the original first feed
        // was ever asked, and the automatic pass lifted no pause.
        let asked = await fake.sentURLs()
        XCTAssertEqual(asked, ["https://cal.example/l1.ics"])
        XCTAssertEqual(
            Set(try service.listPausedFeeds()),
            Set(["https://cal.example/x.ics", "https://cal.example/y.ics"]))

        // The manual door stays ungated: pressing fetch on the row approves
        // the replacement's source, and the successful sync lifts that
        // pause — the one approval an unattended pass may never make.
        await fake.offer(
            .result(.fresh(text: Self.doc(label: "Y", daysOut: 5), etag: nil)),
            for: "https://cal.example/y.ics")
        let manual = await refresher.refreshOne(two)
        XCTAssertFalse(manual.failed, manual.line)
        XCTAssertEqual(Set(try service.listPausedFeeds()), Set(["https://cal.example/x.ics"]))
    }

    func testStartAndSetPolicyKeepTheirBookkeeping() throws {
        try skipUnlessBridgeBuilt()
        let service = try TestSupport.makeInMemoryService()
        let refresher = FeedRefresher(service: service, fetcher: FakeFetcher())
        // Idempotent: a caller handed one must not add a second timer to it.
        refresher.start()
        refresher.start()
        // Choosing "never" while running takes effect now: no timers survive
        // the change and nothing re-arms. (Nothing fires in this test — the
        // startup delay is 4 s and the pass is never timer-driven.)
        refresher.setPolicy(FeedRefreshPolicy(storedMinutes: nil))
        XCTAssertFalse(refresher.policy.scheduled)
        XCTAssertFalse(refresher.policy.scheduled)
        refresher.dispose()
    }

    /// (a) What `start()` arms: one startup pass at `startupDelay`, then the
    /// interval repeating — and under "never", nothing at all.
    func testStartArmsStartupOnceAndPeriodicRepeat() throws {
        try skipUnlessBridgeBuilt()
        let service = try TestSupport.makeInMemoryService()
        let scheduler = FakeScheduler()
        let refresher = FeedRefresher(
            service: service,
            fetcher: FakeFetcher(),
            policy: FeedRefreshPolicy(storedMinutes: 5),  // 300 s
            scheduler: scheduler
        )
        refresher.start()
        refresher.start()  // idempotent: no second pair
        let armed = scheduler.scheduled
        XCTAssertEqual(armed.count, 2)
        XCTAssertEqual(armed[0].interval, 4)  // the default startupDelay
        XCTAssertFalse(armed[0].repeats)
        XCTAssertEqual(armed[1].interval, 300)
        XCTAssertTrue(armed[1].repeats)

        let neverScheduler = FakeScheduler()
        let never = FeedRefresher(
            service: service,
            fetcher: FakeFetcher(),
            policy: FeedRefreshPolicy(storedMinutes: nil),
            scheduler: neverScheduler
        )
        never.start()
        XCTAssertTrue(neverScheduler.scheduled.isEmpty)
    }

    /// (b) Changing the schedule while running retires the old pair — their
    /// actions can never fire again — and arms a fresh pair on the new interval.
    func testSetPolicyReArmsAndOldActionsNeverFire() async throws {
        try skipUnlessBridgeBuilt()
        let url = "https://cal.example/a.ics"
        let service = try TestSupport.makeInMemoryService()
        let feed = try makeFeed(service, label: "Work", url: url)
        try plant(service, feed: feed, hoursAgo: 2)
        let scheduler = FakeScheduler()
        let fake = FakeFetcher()
        await fake.offer(.result(.notModified), for: url)
        let refresher = FeedRefresher(
            service: service,
            fetcher: fake,
            scheduler: scheduler
        )
        refresher.start()
        refresher.setPolicy(FeedRefreshPolicy(storedMinutes: 5))
        let armed = scheduler.scheduled
        XCTAssertEqual(armed.count, 4)
        XCTAssertEqual(armed.map(\.live), [false, false, true, true])
        XCTAssertEqual(armed[2].interval, 4)
        XCTAssertEqual(armed[3].interval, 300)

        // The retired actions are inert, even fired by hand.
        scheduler.fire(0)
        scheduler.fire(1)
        let askedEarly = await fake.requestCount()
        XCTAssertEqual(askedEarly, 0)

        // The fresh startup action is live: firing it runs a real pass.
        scheduler.fire(2)
        try await fake.waitedUntilAtLeast(1)
        let asked = await fake.requestCount()
        XCTAssertEqual(asked, 1)
    }

    /// (c) Coming back from sleep runs exactly one pass, and that pass still
    /// fetches only what is overdue; under "never" it fetches nothing.
    func testResumeFromSleepRunsOneDueOnlyPass() async throws {
        try skipUnlessBridgeBuilt()
        let urlA = "https://x/a.ics"
        let urlB = "https://x/b.ics"
        let service = try TestSupport.makeInMemoryService()
        let a = try makeFeed(service, label: "A", url: urlA)
        let b = try makeFeed(service, label: "B", url: urlB)
        try plant(service, feed: a, hoursAgo: 2)  // overdue at the 1 h interval
        try plant(service, feed: b, hoursAgo: 0.1)  // fresh
        let fake = FakeFetcher()
        await fake.offer(.result(.notModified), for: urlA)
        let refresher = FeedRefresher(service: service, fetcher: fake)

        await refresher.resumeFromSleep()
        let asked = await fake.sentURLs()
        XCTAssertEqual(asked, [urlA])
        XCTAssertNotNil(refresher.lastPassAt)

        let neverFake = FakeFetcher()
        let never = FeedRefresher(
            service: service,
            fetcher: neverFake,
            policy: FeedRefreshPolicy(storedMinutes: nil)
        )
        await never.resumeFromSleep()
        let neverAsked = await neverFake.requestCount()
        XCTAssertEqual(neverAsked, 0)
    }

    /// (d) With the clock injected, the pass stamps `markFeedChecked` with
    /// exactly that instant, and a second pass at the same instant finds
    /// nothing due — "tomorrow" is a value a test can hand back.
    func testInjectedClockStampsTheInstantItGives() async throws {
        try skipUnlessBridgeBuilt()
        let fakeNow = Date(timeIntervalSince1970: 1_700_000_000)
        let service = try TestSupport.makeInMemoryService()
        let feed = try makeFeed(service, label: "Work", url: "https://cal.example/a.ics")
        let fake = FakeFetcher()
        await fake.offer(.result(.notModified), for: "https://cal.example/a.ics")
        let refresher = FeedRefresher(service: service, fetcher: fake, now: { fakeNow })

        let first = await refresher.refreshPass()
        XCTAssertEqual(first.map(\.line), ["Work: up to date"])
        let checked = try service.getFeed(id: feed.id)
        XCTAssertEqual(checked.lastCheckedAt, fakeNow)
        XCTAssertEqual(refresher.lastPassAt, fakeNow)

        // Same instant again: the stamp we just wrote says "not due yet".
        let second = await refresher.refreshPass()
        XCTAssertTrue(second.isEmpty)
        let asked = await fake.requestCount()
        XCTAssertEqual(asked, 1)
    }

    /// The real scheduler, against a real clock: a startup-style once-timer at
    /// 0.05 s fires its action, through the `@MainActor` hop it owes.
    func testSystemSchedulerFiresOnceOnRealClock() {
        let scheduler = SystemFeedScheduler()
        let fired = XCTestExpectation(description: "startup action fires")
        let cancellation = scheduler.schedule(
            interval: 0.05, repeats: false
        ) { fired.fulfill() }
        wait(for: [fired], timeout: 5)
        cancellation.cancel()  // already spent; must not crash
        scheduler.cancelAll()
    }
}
