import XCTest

@testable import TomKit

/// The service round-trip over a real Rust core: every test opens a fresh
/// in-memory database through the loaded dylib — the old bridge smoke test
/// trick (dlopen the debug cdylib), with typed calls instead of a smoke ping.
/// Nothing here touches the real `~/.tom`.
///
/// These calls run on the main actor; Rust serializes them behind its
/// `Arc<Mutex<…>>` anyway, which is what makes the single-thread discipline of
/// `TomService` satisfied here by construction.
@MainActor
final class BridgeAndServiceTests: XCTestCase {
    func testPersonCreateUpdateAndOverwriteSemantics() throws {
        try skipUnlessBridgeBuilt()
        let service = try TestSupport.makeInMemoryService()
        let alice = try service.createPerson(
            draft: PersonDraft(
                name: "Alice",
                email: "alice@example.com",
                cadence: .weekly,
                cadenceAnchor: CalendarDay(year: 2026, month: 10, day: 1)
            )
        )
        XCTAssertEqual(alice.id, 1)
        XCTAssertEqual(alice.name, "Alice")
        XCTAssertEqual(alice.email, "alice@example.com")
        XCTAssertEqual(alice.cadence, .weekly)
        XCTAssertEqual(alice.cadenceAnchor, CalendarDay(year: 2026, month: 10, day: 1))
        XCTAssertFalse(alice.isArchived)

        // A draft replaces, it does not merge: omitting the anchor clears it.
        // This is the load-bearing behavior the person form is built around.
        let updated = try service.updatePerson(
            id: 1,
            draft: PersonDraft(name: "Alice B.", cadence: .weekly)
        )
        XCTAssertEqual(updated.name, "Alice B.")
        XCTAssertNil(updated.email)
        XCTAssertNil(updated.cadenceAnchor)
        XCTAssertEqual(try service.getPerson(id: 1), updated)
    }

    func testMeetingWithNewItemsAndTheDueReport() throws {
        try skipUnlessBridgeBuilt()
        let service = try TestSupport.makeInMemoryService()
        try service.createPerson(
            draft: PersonDraft(
                name: "Alice",
                cadence: .weekly,
                cadenceAnchor: CalendarDay(year: 2026, month: 10, day: 1)
            )
        )
        let meeting = try service.createMeeting(
            draft: MeetingDraft(
                personId: 1,
                occurredAt: utcDate(year: 2026, month: 11, day: 1, hour: 10),
                summary: "Coffee plans",
                // A stray Enter and a field of spaces: blanks are skipped
                // silently when the meeting is written.
                newActionItems: ["First thing", "", "  ", "Second thing"]
            )
        )
        XCTAssertEqual(meeting.summary, "Coffee plans")
        let open = try service.listOpenItemsForPerson(personId: 1)
        XCTAssertEqual(open.count, 2)
        XCTAssertEqual(try service.openItemCount(personId: 1), 2)
        XCTAssertEqual(
            try service.lastMeetingDate(personId: 1),
            CalendarDay(year: 2026, month: 11, day: 1)
        )

        // Weekly from 2026-10-01: the 11-01 meeting settles the slot it fell
        // into, 10-29 — and nothing after, so on 11-09 the missed 11-05 slot
        // is the one owed.
        let due = try service.dueReport(today: CalendarDay(year: 2026, month: 11, day: 9)!)
        XCTAssertEqual(due.count, 1)
        XCTAssertEqual(due[0].personId, 1)
        XCTAssertEqual(due[0].name, "Alice")
        XCTAssertEqual(due[0].lastMet, CalendarDay(year: 2026, month: 11, day: 1))
        XCTAssertEqual(due[0].dueOn, CalendarDay(year: 2026, month: 11, day: 5))
    }

    func testItemLifecycle() throws {
        try skipUnlessBridgeBuilt()
        let service = try TestSupport.makeInMemoryService()
        try service.createPerson(draft: PersonDraft(name: "Alice", cadence: .none))
        let item = try service.createItem(personId: 1, sourceMeetingId: nil, text: "Ship the ABI")
        XCTAssertEqual(item.status, .open)
        XCTAssertNil(item.doneAt)
        XCTAssertNil(item.comment)

        let done = try service.completeItem(id: item.id)
        XCTAssertEqual(done.status, .done)
        XCTAssertNotNil(done.doneAt)
        var refusal = tomErrorMessage { _ = try service.completeItem(id: item.id) }
        XCTAssertNotNil(refusal)
        XCTAssertTrue(refusal!.contains("only open items can be completed"), refusal!)

        let reopened = try service.reopenItem(id: item.id)
        XCTAssertEqual(reopened.status, .open)
        XCTAssertNil(reopened.doneAt)
        refusal = tomErrorMessage { _ = try service.reopenItem(id: item.id) }
        XCTAssertTrue(refusal!.contains("only done items can be reopened"), refusal!)

        // Carry: the clone comes back open with its count bumped; the original
        // becomes `carried`, which stops it counting as open. (The item is
        // already open here — the refusal above changed nothing.)
        let clone = try service.carryItem(id: item.id)
        XCTAssertEqual(clone.status, .open)
        XCTAssertEqual(clone.carryCount, 1)
        XCTAssertEqual(clone.carriedFromId, item.id)
        XCTAssertEqual(try service.getItem(id: item.id).status, .carried)

        let second = try service.createItem(personId: 1, sourceMeetingId: nil, text: "Another")
        _ = try service.completeItem(id: second.id)
        refusal = tomErrorMessage { _ = try service.carryItem(id: second.id) }
        XCTAssertTrue(refusal!.contains("only open items can be carried"), refusal!)
        XCTAssertEqual(try service.openItemCount(personId: 1), 1)

        let pinned = try service.setItemPinned(id: clone.id, pinned: true)
        XCTAssertTrue(pinned.pinned)
        let edited = try service.editItemText(id: clone.id, text: "Ship the C ABI")
        XCTAssertEqual(edited.text, "Ship the C ABI")

        // The note round-trips trimmed, and a blank clears it back to none.
        let noted = try service.setItemComment(id: clone.id, comment: "  hold for review  ")
        XCTAssertEqual(noted.comment, "hold for review")
        let cleared = try service.setItemComment(id: clone.id, comment: "   ")
        XCTAssertNil(cleared.comment)
    }

    func testSearchSnippetsAndBlanks() throws {
        try skipUnlessBridgeBuilt()
        let service = try TestSupport.makeInMemoryService()
        try service.createPerson(draft: PersonDraft(name: "Alice", cadence: .none))
        try service.createMeeting(
            draft: MeetingDraft(
                personId: 1,
                occurredAt: utcDate(year: 2026, month: 11, day: 1, hour: 10),
                summary: "Coffee plans"
            )
        )
        let hits = try service.search(query: "cof", limit: 10)
        XCTAssertEqual(hits.meetings.count, 1)
        // The `<mark>` markers arrive in the snippet (the exact surrounding
        // punctuation is the core's snippet business; the marker is the rule).
        XCTAssertTrue(hits.meetings[0].snippet.contains("<mark>Coffee</mark>"))
        XCTAssertTrue(hits.people.isEmpty)
        XCTAssertTrue(hits.items.isEmpty)

        let miss = try service.search(query: "zzz-miss", limit: 10)
        XCTAssertTrue(miss.people.isEmpty)
        XCTAssertTrue(miss.meetings.isEmpty)
        XCTAssertTrue(miss.items.isEmpty)

        // A blank query is refused, not answered with everything.
        let refusal = tomErrorMessage { _ = try service.search(query: "   ", limit: 10) }
        XCTAssertNotNil(refusal)
        XCTAssertTrue(refusal!.contains("must not be empty"), refusal!)
    }

    func testFeedSyncEventsAndTheCheckStampRule() throws {
        try skipUnlessBridgeBuilt()
        let service = try TestSupport.makeInMemoryService()
        let bob = try service.createPerson(
            draft: PersonDraft(name: "Bob", email: "bob@example.com", cadence: .none)
        )
        let start = Date().addingTimeInterval(3 * 86400)
        let doc = icsDoc(
            uid: "e1@feed",
            summary: "1:1 with Bob",
            attendees: ["bob@example.com"],
            start: start,
            end: start.addingTimeInterval(1800)
        )
        let outcome = try service.syncFeed(
            label: "Work",
            kind: .url,
            source: "https://cal.example/work.ics",
            icsText: doc,
            etag: nil
        )
        XCTAssertEqual(outcome.feedId, 1)
        XCTAssertEqual(outcome.report, ImportReport(inserted: 1, updated: 0))

        // The attendee email matched the person (the core compares lowercased).
        let events = try service.upcomingEvents(withinDays: 14)
        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(events[0].personId, bob.id)
        XCTAssertEqual(events[0].attendees, ["bob@example.com"])
        XCTAssertEqual(try service.nextEventForPerson(personId: bob.id), events[0])

        let feed = try service.getFeed(id: 1)
        XCTAssertNotNil(feed.lastSyncAt)
        XCTAssertNil(feed.etag)
        // `sync_feed` does not stamp the check: a new feed is immediately due,
        // which is what makes the refresher's first pass fetch it.
        XCTAssertNil(feed.lastCheckedAt)
    }

    func testSyncFeedIntoSyncsByIdAndRefusesAGoneFeed() throws {
        try skipUnlessBridgeBuilt()
        let service = try TestSupport.makeInMemoryService()
        let start = Date().addingTimeInterval(3 * 86400)
        let outcome = try service.syncFeed(
            label: "Work",
            kind: .url,
            source: "https://cal.example/work.ics",
            icsText: icsDoc(
                uid: "e1@feed", summary: "1:1 with Bob",
                attendees: ["bob@example.com"],
                start: start, end: start.addingTimeInterval(1800)
            ),
            etag: nil
        )
        // The refresh path's door: sync into the existing feed by id — the
        // response is the report alone, the id already known. A changed
        // document with the same UID is one update, no inserts, and the
        // etag rides the row.
        let changed = icsDoc(
            uid: "e1@feed", summary: "1:1 with Bob, moved",
            attendees: ["bob@example.com"],
            start: start, end: start.addingTimeInterval(1800)
        )
        XCTAssertEqual(
            try service.syncFeedInto(feedId: outcome.feedId, icsText: changed, etag: "\"abc\""),
            ImportReport(inserted: 0, updated: 1))
        XCTAssertEqual(try service.getFeed(id: outcome.feedId).etag, "\"abc\"")

        // A feed that is gone refuses: stale bytes never resurrect it — the
        // by-source upsert would, and that is what a restore landing
        // mid-fetch must not run into.
        do {
            _ = try service.syncFeedInto(feedId: 999, icsText: changed, etag: nil)
            XCTFail("a gone feed must refuse the sync")
        } catch let error as TomError {
            XCTAssertTrue(error.message.contains("not found"), error.message)
        }
        // And nothing came back: the refusal writes no row.
        XCTAssertFalse(try service.listFeeds().contains { $0.id == 999 })
    }

    func testManualEventCreateWindowAndEdit() throws {
        try skipUnlessBridgeBuilt()
        let service = try TestSupport.makeInMemoryService()
        let alice = try service.createPerson(
            draft: PersonDraft(name: "Alice", cadence: .none)
        )
        let start = utcDate(year: 2026, month: 12, day: 3, hour: 9)
        let created = try service.createEvent(
            personId: alice.id,
            summary: "1:1 with Alice",
            startAt: start,
            endAt: nil
        )
        XCTAssertEqual(created.personId, alice.id)
        XCTAssertEqual(created.summary, "1:1 with Alice")
        XCTAssertEqual(created.startAt, start)
        XCTAssertNil(created.endAt)
        XCTAssertTrue(created.uid.hasPrefix("tom-"), created.uid)

        // The month window finds it; a create for nobody refuses with the
        // core's own sentence — events always have a person.
        let month = try service.eventsBetween(
            start: utcDate(year: 2026, month: 12, day: 1),
            end: utcDate(year: 2027, month: 1, day: 1)
        )
        XCTAssertEqual(month.map(\.id), [created.id])
        let refusal = tomErrorMessage {
            _ = try service.createEvent(personId: 404, summary: "Nowhere", startAt: start, endAt: nil)
        }
        XCTAssertNotNil(refusal)
        XCTAssertTrue(refusal!.contains("person with id 404 not found"), refusal!)

        // A null in an edit means "leave it as it stands": retiming only
        // leaves the person and the absent end exactly where they were.
        let moved = try service.editEvent(
            id: created.id,
            personId: nil,
            startAt: utcDate(year: 2026, month: 12, day: 11, hour: 9),
            endAt: nil
        )
        XCTAssertEqual(moved.personId, alice.id)
        XCTAssertNil(moved.endAt)
        XCTAssertEqual(moved.startAt, utcDate(year: 2026, month: 12, day: 11, hour: 9))
    }

    func testMissingRowNamesItself() throws {
        try skipUnlessBridgeBuilt()
        let service = try TestSupport.makeInMemoryService()
        let refusal = tomErrorMessage { _ = try service.getPerson(id: 999_999) }
        XCTAssertNotNil(refusal)
        // The message is written to be shown — it should name what is missing.
        XCTAssertTrue(refusal!.contains("999999"), refusal!)
    }

    func testRefreshIntervalChoices() throws {
        try skipUnlessBridgeBuilt()
        let service = try TestSupport.makeInMemoryService()
        // A database nobody has chosen in answers the hour every earlier build
        // used.
        XCTAssertEqual(try service.feedRefreshMinutes(), 60)
        try service.setFeedRefreshMinutes(minutes: 5)
        XCTAssertEqual(try service.feedRefreshMinutes(), 5)
        try service.setFeedRefreshMinutes(minutes: nil)
        XCTAssertNil(try service.feedRefreshMinutes())
        let refusal = tomErrorMessage { try service.setFeedRefreshMinutes(minutes: 0) }
        XCTAssertNotNil(refusal)
        XCTAssertTrue(refusal!.contains("must be between 1 minute and 7 days"), refusal!)
        // A refused store leaves the previous answer in place.
        XCTAssertNil(try service.feedRefreshMinutes())
    }

    func testUserEmailChoices() throws {
        try skipUnlessBridgeBuilt()
        let service = try TestSupport.makeInMemoryService()
        // A database nobody has chosen in answers no address.
        XCTAssertNil(try service.userEmail())
        try service.setUserEmail("ada@example.com")
        XCTAssertEqual(try service.userEmail(), "ada@example.com")
        // Blank-is-nothing: the clear writes the chosen-blank row, so the
        // read answers nil — the same discipline the interval's "never" keeps.
        try service.setUserEmail(nil)
        XCTAssertNil(try service.userEmail())
        try service.setUserEmail("   ")
        XCTAssertNil(try service.userEmail())
        // And the write trims: the screen never has to.
        try service.setUserEmail("  ada@example.com  ")
        XCTAssertEqual(try service.userEmail(), "ada@example.com")
    }

    func testMalformedRequestAndClosedHandle() throws {
        try skipUnlessBridgeBuilt()
        let bridge = try Bridge.load()
        let handle = try bridge.open(path: nil)

        // The dispatch writes an error envelope even for nonsense — it is the
        // envelope, not the return code, that says so.
        let nonsense = try bridge.callRaw(handle: handle, request: "{\"method\":\"nonsense\",\"params\":{}}")
        var refusal = tomErrorMessage {
            _ = try makeTomDecoder().decode(WireEnvelope<NoPayload>.self, from: Data(nonsense.utf8))
        }
        XCTAssertNotNil(refusal)
        XCTAssertTrue(refusal!.hasPrefix("malformed request"), refusal!)

        // Even a closed or null handle answers with an envelope rather than
        // saying nothing.
        let closed = try bridge.callRaw(handle: 0, request: "{\"method\":\"list_people\",\"params\":{}}")
        refusal = tomErrorMessage {
            _ = try makeTomDecoder().decode(WireEnvelope<[Person]>.self, from: Data(closed.utf8))
        }
        XCTAssertNotNil(refusal)
        XCTAssertTrue(refusal!.contains("tom_call on a closed or null handle"), refusal!)
        bridge.close(handle: handle)
    }

    func testCloseIsIdempotent() throws {
        try skipUnlessBridgeBuilt()
        let service = try TestSupport.makeInMemoryService()
        service.close()
        service.close()  // the zeroed handle is a no-op — no double-free path
        // Calls after close surface the bridge's own refusal, not a crash.
        let refusal = tomErrorMessage { _ = try service.listPeople() }
        XCTAssertNotNil(refusal)
        XCTAssertTrue(refusal!.contains("tom_call on a closed or null handle"), refusal!)
    }

    func testArchiveRoundTrip() throws {
        try skipUnlessBridgeBuilt()
        let service = try TestSupport.makeInMemoryService()
        try service.createPerson(draft: PersonDraft(name: "Alice", cadence: .none))
        // Exact match, trimmed and case-insensitive.
        XCTAssertEqual(try service.findPersonByName(name: "  ALICE "), 1)
        XCTAssertNil(try service.findPersonByName(name: "nobody"))

        try service.setPersonArchived(id: 1, archived: true)
        XCTAssertTrue(try service.listPeople().isEmpty)
        let withArchived = try service.listPeople(includeArchived: true)
        XCTAssertEqual(withArchived.count, 1)
        XCTAssertTrue(withArchived[0].isArchived)

        try service.setPersonArchived(id: 1, archived: false)
        XCTAssertEqual(try service.listPeople().count, 1)
    }

    func testExportCheckRestoreRoundTrip() throws {
        try skipUnlessBridgeBuilt()
        let service = try TestSupport.makeInMemoryService()
        try service.createPerson(
            draft: PersonDraft(name: "Alice", cadence: .weekly)
        )
        try service.createMeeting(
            draft: MeetingDraft(
                personId: 1,
                occurredAt: utcDate(year: 2026, month: 11, day: 1, hour: 10),
                summary: "Coffee plans",
                newActionItems: ["First thing", "Second thing"]
            )
        )
        let text = try service.exportJson()
        let preview = try service.checkRestoreJson(text: text)
        XCTAssertEqual(preview.counts, try service.currentCounts())
        XCTAssertNotNil(preview.exportedAt)

        let report = try service.restoreJson(text: text)
        XCTAssertEqual(report.counts, preview.counts)
        // An in-memory database has no directory to write a copy beside.
        XCTAssertNil(report.backupPath)
        XCTAssertNil(try service.restoreBackupPath())
        // The database is what the file said: the same rows, the same counts.
        XCTAssertEqual(try service.listPeople().count, 1)
        XCTAssertEqual(try service.openItemCount(personId: 1), 2)
    }

    func testExportMeetingsXlsxReturnsTheWorkbookBytes() throws {
        try skipUnlessBridgeBuilt()
        let service = try TestSupport.makeInMemoryService()
        try service.createPerson(draft: PersonDraft(name: "Alice", cadence: .weekly))
        try service.createMeeting(
            draft: MeetingDraft(
                personId: 1,
                occurredAt: utcDate(year: 2026, month: 11, day: 1, hour: 10),
                summary: "Sync"
            )
        )
        // The base64 string the wire carries, decoded: a workbook is a zip.
        let data = try service.exportMeetingsXlsx(timezone: "UTC")
        XCTAssertGreaterThan(data.count, 0)
        XCTAssertEqual(data.prefix(2), Data([0x50, 0x4B]))
    }

    func testExportMeetingsXlsxHonorsTheOptionalDateRange() throws {
        try skipUnlessBridgeBuilt()
        let service = try TestSupport.makeInMemoryService()
        try service.createPerson(draft: PersonDraft(name: "Alice", cadence: .weekly))
        try service.createMeeting(
            draft: MeetingDraft(
                personId: 1,
                occurredAt: utcDate(year: 2026, month: 11, day: 1, hour: 10),
                summary: "Sync"
            )
        )
        // A range covering the seeded meeting returns the workbook; the
        // no-range call still returns bytes — the defaults ride.
        let ranged = try service.exportMeetingsXlsx(
            timezone: "UTC",
            from: CalendarDay(year: 2026, month: 10, day: 1),
            to: CalendarDay(year: 2026, month: 11, day: 30)
        )
        XCTAssertEqual(ranged.prefix(2), Data([0x50, 0x4B]))
        XCTAssertGreaterThan(try service.exportMeetingsXlsx(timezone: "UTC").count, 0)

        // A range that matches nothing throws the core's sentence.
        do {
            _ = try service.exportMeetingsXlsx(
                timezone: "UTC",
                from: CalendarDay(year: 2020, month: 1, day: 1),
                to: CalendarDay(year: 2020, month: 12, day: 31)
            )
            XCTFail("a range that matches nothing must refuse")
        } catch let error as TomError {
            XCTAssertEqual(error.message, "No 1:1s in the selected date range")
        }

        // A future range is refused — a year ahead, so no midnight race.
        do {
            _ = try service.exportMeetingsXlsx(
                timezone: "UTC", from: CalendarDay(year: 2035, month: 1, day: 1)
            )
            XCTFail("a future range must refuse")
        } catch let error as TomError {
            XCTAssertEqual(error.message, "Dates cannot be in the future")
        }
    }
}
