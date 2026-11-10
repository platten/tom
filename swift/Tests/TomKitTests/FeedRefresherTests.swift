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

/// A schedule the test drives by hand: every `schedule` is recorded, `fire`
/// runs a live action, `cancel` retires one for good — and nothing here waits
/// on a real clock. Born in this test file; Task 6 promotes it to
/// `TestSupport.swift` once `AppModel` schedules through the same seam.
/// `@unchecked Sendable` records the lock discipline: every field read or
/// write happens under `lock`.
final class FakeScheduler: FeedScheduling, @unchecked Sendable {
    private struct Entry {
        let interval: TimeInterval
        let repeats: Bool
        let action: @Sendable () -> Void
        var live = true
    }

    private let lock = NSLock()
    private var entries: [Entry] = []

    func schedule(
        interval: TimeInterval,
        repeats: Bool,
        action: @escaping @Sendable () -> Void
    ) -> any FeedScheduleCancellation {
        lock.lock()
        let index = entries.count
        entries.append(Entry(interval: interval, repeats: repeats, action: action))
        lock.unlock()
        return Cancellation(scheduler: self, index: index)
    }

    func cancelAll() {
        lock.lock()
        let live = entries.indices.filter { entries[$0].live }
        lock.unlock()
        for index in live { cancel(index) }
    }

    /// What the refresher armed, in order — intervals, once-vs-repeats, and
    /// whether each is still live.
    var scheduled: [(interval: TimeInterval, repeats: Bool, live: Bool)] {
        lock.lock()
        defer { lock.unlock() }
        return entries.map { ($0.interval, $0.repeats, $0.live) }
    }

    /// The test's "the timer went off": runs the `index`th schedule's action
    /// unless it has been cancelled.
    func fire(_ index: Int) {
        lock.lock()
        guard index < entries.count, entries[index].live else {
            lock.unlock()
            return
        }
        let action = entries[index].action
        lock.unlock()
        action()
    }

    private func cancel(_ index: Int) {
        lock.lock()
        entries[index].live = false
        lock.unlock()
    }

    private struct Cancellation: FeedScheduleCancellation {
        let scheduler: FakeScheduler
        let index: Int
        func cancel() { scheduler.cancel(index) }
    }
}

/// The port of `feed_refresh_test.dart`'s meaningful cases: due-by-check-stamp,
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
