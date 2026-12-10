import XCTest

@testable import TomKit

/// The 1:1-time alert: one window read, one diff against what is pending, a
/// sixty-second tick to keep it honest. The fake arming records instead of
/// talking to the system, so these tests pin the diff's arithmetic — which
/// identifier per event, what gets cancelled when the series moves — without
/// a notification center in the picture.
@MainActor
final class OneOnOneNotifierTests: XCTestCase {
    /// Records arms and cancels; `records == false` simulates a denied
    /// authorization, where the system swallows every arm silently.
    final class FakeArming: NotificationArming, @unchecked Sendable {
        struct Armed: Sendable {
            let fireDate: Date
            let title: String
            let body: String
        }

        let records: Bool
        /// Ids the "system" holds from a previous life of the app: the seed
        /// merges them into the ledger before the first diff.
        let seededIDs: Set<String>
        private let lock = NSLock()
        private var armed: [String: Armed] = [:]
        private var cancelled: [String] = []
        private var armCounts: [String: Int] = [:]

        init(records: Bool = true, seededIDs: Set<String> = []) {
            self.records = records
            self.seededIDs = seededIDs
        }

        func arm(identifier: String, fireDate: Date, title: String, body: String) {
            guard records else { return }
            lock.withLock {
                armed[identifier] = Armed(fireDate: fireDate, title: title, body: body)
                armCounts[identifier, default: 0] += 1
            }
        }

        func cancel(identifier: String) {
            lock.withLock {
                cancelled.append(identifier)
                armed[identifier] = nil
            }
        }

        func pendingIdentifiers() -> Set<String> {
            lock.withLock { Set(armed.keys) }
        }

        func seedLedger(completion: @escaping @Sendable () -> Void) {
            lock.withLock {
                for id in seededIDs where armed[id] == nil {
                    armed[id] = Armed(fireDate: .distantFuture, title: "", body: "")
                }
            }
            completion()
        }

        var pending: Set<String> { pendingIdentifiers() }
        var armedNow: [String: Armed] { lock.withLock { armed } }
        var cancelledNow: [String] { lock.withLock { cancelled } }
        var armCountsNow: [String: Int] { lock.withLock { armCounts } }
    }

    /// Records what was scheduled so a tick's shape can be checked; these
    /// tests drive `refresh()` by hand, so no action is ever fired here.
    final class RecordingScheduler: FeedScheduling, @unchecked Sendable {
        private let lock = NSLock()
        private var entries: [(interval: TimeInterval, repeats: Bool)] = []

        func schedule(
            interval: TimeInterval,
            repeats: Bool,
            action: @escaping @Sendable () -> Void
        ) -> any FeedScheduleCancellation {
            lock.withLock { entries.append((interval, repeats)) }
            return NoCancellation()
        }

        func cancelAll() {}

        var scheduled: [(interval: TimeInterval, repeats: Bool)] {
            lock.withLock { entries }
        }
    }

    private final class NoCancellation: FeedScheduleCancellation {
        func cancel() {}
    }

    /// The machine-local calendar day `offset` days from today — the series
    /// composes in local time, so the tests anchor on local days, never on a
    /// fixed instant that a time zone could push out of the window.
    private func localDay(_ offset: Int) -> CalendarDay {
        let calendar = Calendar.current
        let date = calendar.date(byAdding: .day, value: offset, to: Date())!
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return CalendarDay(year: parts.year!, month: parts.month!, day: parts.day!)!
    }

    /// Noon on the machine's local today: with the series composed at local
    /// 09:00, the window `[noon, noon + 7d)` holds exactly the days 1 and 8
    /// of a weekly series started on local day 1 — in every time zone, at
    /// any hour the test happens to run.
    private var localNoon: Date {
        let calendar = Calendar.current
        return calendar.date(byAdding: .hour, value: 12, to: calendar.startOfDay(for: Date()))!
    }

    private func makeNotifier(
        service: TomService,
        arming: FakeArming,
        now: @escaping @Sendable () -> Date = Date.init
    ) -> OneOnOneNotifier {
        OneOnOneNotifier(
            service: service,
            arming: arming,
            scheduler: RecordingScheduler(),
            now: now
        )
    }

    /// A recurring occurrence, a local row and a feed row inside the window
    /// arm exactly one identifier each: the occurrence by its rec- uid, the
    /// stored rows by their ids.
    func testDesiredSetArmsOneIdentifierPerEvent() throws {
        try skipUnlessBridgeBuilt()
        let service = try TestSupport.makeInMemoryService()
        defer { service.close() }
        let person = try service.createPerson(
            draft: PersonDraft(
                name: "Ada", email: "ada@example.com", cadence: .weekly, seriesTime: "09:00"
            )
        )
        try service.setPersonSeries(
            personId: person.id, cadence: .weekly, startDate: localDay(2), seriesTime: "09:00"
        )
        let local = try service.createEvent(
            personId: person.id,
            summary: "Ad hoc",
            startAt: Date().addingTimeInterval(3 * 86_400),
            endAt: nil
        )
        let doc = icsDoc(
            uid: "notifier@feed",
            summary: "Feed meeting",
            attendees: ["ada@example.com"],
            start: Date().addingTimeInterval(4 * 86_400)
        )
        _ = try service.syncFeed(
            label: "Work",
            kind: .url,
            source: "https://feeds.test/notifier.ics",
            icsText: doc,
            etag: nil
        )

        let arming = FakeArming()
        let notifier = makeNotifier(service: service, arming: arming)
        notifier.refresh()

        let rec = arming.armedNow.keys.filter { $0.hasPrefix("tom.rec-") }
        XCTAssertEqual(rec.count, 1, "the occurrence arms its rec- id, got \(arming.armedNow.keys)")
        XCTAssertTrue(
            rec.first?.hasSuffix(localDay(2).description) ?? false,
            "the occurrence id ends with its local day, got \(rec)"
        )
        let evt = arming.armedNow["tom.evt-\(local.id)"]
        XCTAssertNotNil(evt, "the local row arms by id")
        XCTAssertEqual(evt?.title, "Ad hoc")
        let feedIds = arming.armedNow.keys.filter {
            $0.hasPrefix("tom.evt-") && $0 != "tom.evt-\(local.id)"
        }
        XCTAssertEqual(feedIds.count, 1, "the feed row arms by id too")
        // The body is the local short time of the start — never a raw instant.
        let body = evt!.body
        XCTAssertFalse(body.isEmpty)
    }

    /// An event that starts at `now` — or before it — is not a coming 1:1:
    /// the diff arms nothing for it.
    func testEntriesAtOrBeforeNowArmNothing() throws {
        try skipUnlessBridgeBuilt()
        let service = try TestSupport.makeInMemoryService()
        defer { service.close() }
        let now = Date(timeIntervalSinceReferenceDate: 7_000_000).addingTimeInterval(0)
        let person = try service.createPerson(draft: PersonDraft(name: "Ada", cadence: .none))
        _ = try service.createEvent(
            personId: person.id, summary: "Now", startAt: now, endAt: nil
        )
        _ = try service.createEvent(
            personId: person.id, summary: "Past", startAt: now.addingTimeInterval(-1), endAt: nil
        )

        let arming = FakeArming()
        makeNotifier(service: service, arming: arming, now: { now }).refresh()
        XCTAssertTrue(arming.pending.isEmpty)
    }

    /// A skipped day has no occurrence, so no identifier: the diff drops the
    /// skipped day's id and leaves the series' other in-window days armed.
    func testSkipDropsTheDaysIdentifier() throws {
        try skipUnlessBridgeBuilt()
        let service = try TestSupport.makeInMemoryService()
        defer { service.close() }
        let now = localNoon
        let person = try service.createPerson(draft: PersonDraft(name: "Ada", cadence: .weekly))
        try service.setPersonSeries(
            personId: person.id, cadence: .weekly, startDate: localDay(1), seriesTime: "09:00"
        )

        let arming = FakeArming()
        let notifier = makeNotifier(service: service, arming: arming, now: { now })
        notifier.refresh()
        // A weekly series holds at most one occurrence in the 7-day window —
        // occurrences sit exactly 7 days apart — so the skipped day is the
        // whole pending set.
        XCTAssertEqual(arming.pending, ["tom.rec-\(person.id)-\(localDay(1).description)"])

        try service.skipOccurrence(personId: person.id, date: localDay(1))
        notifier.refresh()

        XCTAssertTrue(arming.pending.isEmpty, "the skipped day arms nothing")
        XCTAssertTrue(arming.cancelledNow.contains { $0.hasSuffix(localDay(1).description) })
    }

    /// Moving the series moves the identifiers: the old day's id is cancelled
    /// and the new day's armed on the next pass.
    func testSeriesChangeMovesTheIdentifier() throws {
        try skipUnlessBridgeBuilt()
        let service = try TestSupport.makeInMemoryService()
        defer { service.close() }
        let now = localNoon
        let person = try service.createPerson(draft: PersonDraft(name: "Ada", cadence: .weekly))
        try service.setPersonSeries(
            personId: person.id, cadence: .weekly, startDate: localDay(1), seriesTime: "09:00"
        )

        let arming = FakeArming()
        let notifier = makeNotifier(service: service, arming: arming, now: { now })
        notifier.refresh()
        let before = arming.pending
        XCTAssertEqual(before, ["tom.rec-\(person.id)-\(localDay(1).description)"])

        try service.setPersonSeries(
            personId: person.id, cadence: .weekly, startDate: localDay(2), seriesTime: "09:00"
        )
        notifier.refresh()

        XCTAssertTrue(
            arming.cancelledNow.contains { $0.hasSuffix(localDay(1).description) },
            "the old day is cancelled, got \(arming.cancelledNow)"
        )
        XCTAssertEqual(arming.pending, [
            "tom.rec-\(person.id)-\(localDay(2).description)"
        ])
    }

    /// Deleting a local 1:1 takes its notification with it on the next pass.
    func testDeletedLocalEventIsCancelled() throws {
        try skipUnlessBridgeBuilt()
        let service = try TestSupport.makeInMemoryService()
        defer { service.close() }
        let person = try service.createPerson(draft: PersonDraft(name: "Ada", cadence: .none))
        let event = try service.createEvent(
            personId: person.id,
            summary: "To be deleted",
            startAt: Date().addingTimeInterval(2 * 86_400),
            endAt: nil
        )

        let arming = FakeArming()
        let notifier = makeNotifier(service: service, arming: arming)
        notifier.refresh()
        XCTAssertEqual(arming.pending, ["tom.evt-\(event.id)"])

        try service.deleteEvent(id: event.id)
        notifier.refresh()

        XCTAssertTrue(arming.cancelledNow.contains("tom.evt-\(event.id)"))
        XCTAssertTrue(arming.pending.isEmpty)
    }

    /// A previous life armed two requests the system still holds: the ghost
    /// (its event deleted since) and the live one. `start()` seeds the ledger
    /// from the system before the first diff, so the ghost is cancelled and
    /// the live one — already pending — is re-armed in place (`arm` replaces
    /// by identifier), so exactly one request per event survives.
    func testSeedCancelsGhostsFromAPreviousLife() async throws {
        try skipUnlessBridgeBuilt()
        let service = try TestSupport.makeInMemoryService()
        defer { service.close() }
        let person = try service.createPerson(draft: PersonDraft(name: "Ada", cadence: .none))
        let event = try service.createEvent(
            personId: person.id,
            summary: "Live",
            startAt: Date().addingTimeInterval(2 * 86_400),
            endAt: nil
        )
        let liveID = "tom.evt-\(event.id)"
        let arming = FakeArming(seededIDs: ["tom.ghost", liveID])
        let notifier = makeNotifier(service: service, arming: arming)

        notifier.start()
        // The seeded first pass hops to the main actor from the center's
        // completion; one yield lets it land.
        await Task.yield()

        XCTAssertEqual(arming.cancelledNow, ["tom.ghost"])
        XCTAssertTrue(arming.pending.contains(liveID))
        XCTAssertEqual(
            arming.armCountsNow[liveID], 1,
            "the live one is re-armed in place — add replaces by identifier"
        )
    }

    /// A stored 1:1 moved while its notification stands: the next pass re-arms
    /// it in place (`arm` replaces by identifier), so the banner rings at the
    /// new time instead of ringing stale — the one identifier, the new trigger.
    func testMovedEventRingsAtItsNewTime() throws {
        try skipUnlessBridgeBuilt()
        let service = try TestSupport.makeInMemoryService()
        defer { service.close() }
        let person = try service.createPerson(draft: PersonDraft(name: "Ada", cadence: .none))
        let oldStart = Date().addingTimeInterval(2 * 86_400)
        let event = try service.createEvent(
            personId: person.id,
            summary: "Move",
            startAt: oldStart,
            endAt: nil
        )
        let liveID = "tom.evt-\(event.id)"
        let arming = FakeArming()
        let notifier = makeNotifier(service: service, arming: arming)

        notifier.refresh()
        XCTAssertEqual(arming.armCountsNow[liveID], 1)

        let newStart = oldStart.addingTimeInterval(3600)
        _ = try service.editEvent(id: event.id, personId: nil, startAt: newStart, endAt: nil)
        notifier.refresh()

        XCTAssertEqual(arming.armCountsNow[liveID], 2, "the moved event was not re-armed")
        let armedFireDate = try XCTUnwrap(arming.armedNow[liveID]?.fireDate)
        XCTAssertEqual(
            armedFireDate.timeIntervalSinceReferenceDate,
            newStart.timeIntervalSinceReferenceDate,
            accuracy: 1.0,
            "the banner still rings stale"
        )
    }

    /// A denied authorization means every arm is swallowed: the passes still
    /// run, throw nothing, and stay quiet — the seam has no re-prompt
    /// channel, so nothing here may assume the arms landed.
    func testDeniedAuthorizationArmsNothingAndStaysQuiet() throws {
        try skipUnlessBridgeBuilt()
        let service = try TestSupport.makeInMemoryService()
        defer { service.close() }
        let person = try service.createPerson(draft: PersonDraft(name: "Ada", cadence: .none))
        _ = try service.createEvent(
            personId: person.id,
            summary: "Silent",
            startAt: Date().addingTimeInterval(86_400),
            endAt: nil
        )

        let arming = FakeArming(records: false)
        let notifier = makeNotifier(service: service, arming: arming)
        notifier.refresh()
        notifier.refresh()
        XCTAssertTrue(arming.pending.isEmpty)
    }
}
