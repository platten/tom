import XCTest

@testable import TomKit

/// The drift gate that replaced the generated surface's mirrors: every golden
/// fixture Rust writes is decoded here and each field is asserted against the
/// bytes in the file. If either side changes a wire type without the other,
/// this suite says so. (No dylib needed — these are pure decodes.)
@MainActor
final class FixtureTests: XCTestCase {
    func testPerson() throws {
        let person = try TestSupport.decodeFixture("person", as: Person.self)
        XCTAssertEqual(person.id, 1)
        XCTAssertEqual(person.name, "Ada Lovelace")
        XCTAssertNil(person.email)
        XCTAssertEqual(person.team, "Analytical Engines")
        XCTAssertEqual(person.cadence, .biweekly)
        XCTAssertEqual(person.cadenceAnchor, CalendarDay(year: 2026, month: 2, day: 28))
        // The series' wall-clock hour travels as a plain string, the picker's
        // own shape — the core owns the 09:00 default, not the wire.
        XCTAssertEqual(person.seriesTime, "10:30")
        XCTAssertEqual(person.colorSeed, 7)
        XCTAssertEqual(person.notes, "Analytical engine review")
        XCTAssertFalse(person.isArchived)
        XCTAssertEqual(person.createdAt, TomTimestamp.parse("2026-11-09T14:30:00Z"))
        XCTAssertEqual(person.updatedAt, TomTimestamp.parse("2026-11-09T14:30:00Z"))
    }

    func testMeeting() throws {
        let meeting = try TestSupport.decodeFixture("meeting", as: Meeting.self)
        XCTAssertEqual(meeting.id, 4)
        XCTAssertEqual(meeting.personId, 1)
        XCTAssertEqual(meeting.occurredAt, TomTimestamp.parse("2026-11-02T10:00:00Z"))
        XCTAssertEqual(meeting.durationMin, 30)
        XCTAssertEqual(meeting.channel, "video")
        XCTAssertEqual(meeting.summary, "November review")
        // The note fields ride as one frozen snapshot — the schema's fields at
        // record time, each carrying its own key, label, email flag and value.
        XCTAssertEqual(meeting.fields.map { $0.key }, ["roses", "thorns", "help_needed", "other_notes"])
        XCTAssertEqual(meeting.fields.map { $0.label }, ["Roses", "Thorns", "Help Needed", "Other Notes"])
        XCTAssertEqual(meeting.fields.map { $0.email }, [true, true, true, false])
        XCTAssertEqual(meeting.fields.map { $0.value }, ["", "", "", "- ship the ABI"])
        // The four default keys stay readable by their long-standing names.
        XCTAssertEqual(meeting.rosesMd, "")
        XCTAssertEqual(meeting.thornsMd, "")
        XCTAssertEqual(meeting.helpNeededMd, "")
        XCTAssertEqual(meeting.otherNotesMd, "- ship the ABI")
        XCTAssertEqual(meeting.createdAt, TomTimestamp.parse("2026-11-02T10:40:00Z"))
    }

    func testActionItem() throws {
        let item = try TestSupport.decodeFixture("action_item", as: ActionItem.self)
        XCTAssertEqual(item.id, 8)
        XCTAssertEqual(item.personId, 1)
        XCTAssertEqual(item.sourceMeetingId, 4)
        XCTAssertEqual(item.text, "Write dispatch tests")
        XCTAssertEqual(item.status, .done)
        XCTAssertNil(item.carriedFromId)
        XCTAssertEqual(item.carryCount, 0)
        XCTAssertTrue(item.pinned)
        XCTAssertEqual(item.doneAt, TomTimestamp.parse("2026-11-03T09:15:00Z"))
    }

    func testCalendarFeed() throws {
        let feed = try TestSupport.decodeFixture("calendar_feed", as: CalendarFeed.self)
        XCTAssertEqual(feed.id, 2)
        XCTAssertEqual(feed.label, "Work")
        XCTAssertEqual(feed.sourceKind, .url)
        XCTAssertEqual(feed.source, "https://cal.example/ada.ics")
        // The stored etag keeps its quotes — the server wrote them, we echo them.
        XCTAssertEqual(feed.etag, "\"abc123\"")
        XCTAssertEqual(feed.lastSyncAt, TomTimestamp.parse("2026-11-09T08:00:00Z"))
        // Both stamps exist and differ by five seconds: `mark_feed_checked`
        // writes its own column, it does not mirror the sync stamp.
        XCTAssertEqual(feed.lastCheckedAt, TomTimestamp.parse("2026-11-09T08:00:05Z"))
        XCTAssertNotEqual(feed.lastSyncAt, feed.lastCheckedAt)
    }

    func testCalendarEvent() throws {
        let event = try TestSupport.decodeFixture("calendar_event", as: CalendarEvent.self)
        XCTAssertEqual(event.id, 5)
        XCTAssertEqual(event.feedId, 2)
        XCTAssertEqual(event.personId, 1)
        XCTAssertEqual(event.uid, "e1@feed")
        XCTAssertEqual(event.summary, "1:1 with Ada")
        XCTAssertEqual(event.attendees, ["ada@example.com", "bob@example.com"])
        XCTAssertEqual(event.startAt, TomTimestamp.parse("2027-06-01T14:00:00Z"))
        XCTAssertEqual(event.endAt, TomTimestamp.parse("2027-06-01T14:30:00Z"))
        // A feed's row is a feed: the kind is the doors' branch, and the
        // fixture's event comes off a synced source.
        XCTAssertEqual(event.kind, .feed)
    }

    func testDueEntry() throws {
        let entries = try TestSupport.decodeFixture("due_entry", as: [DueEntry].self)
        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(entries[0].personId, 1)
        XCTAssertEqual(entries[0].name, "Ada Lovelace")
        XCTAssertEqual(entries[0].dueOn, CalendarDay(year: 2026, month: 11, day: 9))
        XCTAssertEqual(entries[0].lastMet, CalendarDay(year: 2026, month: 11, day: 2))
    }

    func testImportReport() throws {
        let report = try TestSupport.decodeFixture("import_report", as: ImportReport.self)
        XCTAssertEqual(report, ImportReport(inserted: 3, updated: 2))
    }

    func testSyncOutcome() throws {
        let outcome = try TestSupport.decodeFixture("sync_outcome", as: SyncOutcome.self)
        XCTAssertEqual(outcome, SyncOutcome(feedId: 4, report: ImportReport(inserted: 1, updated: 0)))
    }

    func testPausedFeeds() throws {
        // The paused sources as plain strings: the gate matches a feed's
        // `source` against them, and the source is the pause's own key.
        let sources = try TestSupport.decodeFixture("paused_feeds", as: [String].self)
        XCTAssertEqual(sources, ["https://cal.example/ada.ics"])
    }

    func testSearchResults() throws {
        let results = try TestSupport.decodeFixture("search_results", as: SearchResults.self)
        // The `<mark>` markers travel in the snippet, unmatched text around them
        // stays — the UI highlights these strings and nothing else.
        XCTAssertEqual(results.people.count, 1)
        XCTAssertEqual(results.people[0].snippet, "…<mark>Ada</mark> Lovelace…")
        XCTAssertEqual(results.meetings.count, 1)
        XCTAssertEqual(results.meetings[0].snippet, "November <mark>review</mark>")
        XCTAssertEqual(results.items.count, 1)
        XCTAssertEqual(results.items[0].snippet, "Write <mark>dispatch</mark> tests")
        // The hit records are the same bytes the standalone fixtures decode to.
        XCTAssertEqual(results.people[0].person, try TestSupport.decodeFixture("person", as: Person.self))
        XCTAssertEqual(results.meetings[0].meeting, try TestSupport.decodeFixture("meeting", as: Meeting.self))
        XCTAssertEqual(results.items[0].item, try TestSupport.decodeFixture("action_item", as: ActionItem.self))
    }

    func testTableCounts() throws {
        let counts = try TestSupport.decodeFixture("table_counts", as: TableCounts.self)
        XCTAssertEqual(counts.people, 3)
        XCTAssertEqual(counts.meetings, 12)
        XCTAssertEqual(counts.actionItems, 40)
        XCTAssertEqual(counts.calendarFeeds, 2)
        XCTAssertEqual(counts.calendarEvents, 117)
    }

    func testRestorePreview() throws {
        let preview = try TestSupport.decodeFixture("restore_preview", as: RestorePreview.self)
        XCTAssertEqual(preview.counts, try TestSupport.decodeFixture("table_counts", as: TableCounts.self))
        // The stamp stays a string here: it is the file's claim, shown, not a
        // clock (`backupStamp` formats it, verbatim when it cannot).
        XCTAssertEqual(preview.exportedAt, "2026-11-09T14:30:00Z")
    }

    func testRestoreReport() throws {
        let report = try TestSupport.decodeFixture("restore_report", as: RestoreReport.self)
        XCTAssertEqual(report.backupPath, "/Users/example/.tom/backups/before-restore.json")
        XCTAssertEqual(report.counts, try TestSupport.decodeFixture("table_counts", as: TableCounts.self))
    }

    /// A decoded record must re-encode to the same bytes it came from — the
    /// request half of the contract (`update_meeting` sends a whole `Meeting`
    /// back, `update_person` a whole `Person`… well, a draft, but every record
    /// type this app round-trips must survive a decode/encode pair).
    func testRoundTrips() throws {
        let meeting = try TestSupport.decodeFixture("meeting", as: Meeting.self)
        let meetingData = try makeTomEncoder().encode(meeting)
        XCTAssertEqual(try makeTomDecoder().decode(Meeting.self, from: meetingData), meeting)

        let person = try TestSupport.decodeFixture("person", as: Person.self)
        let personData = try makeTomEncoder().encode(person)
        XCTAssertEqual(try makeTomDecoder().decode(Person.self, from: personData), person)

        let item = try TestSupport.decodeFixture("action_item", as: ActionItem.self)
        let itemData = try makeTomEncoder().encode(item)
        XCTAssertEqual(try makeTomDecoder().decode(ActionItem.self, from: itemData), item)
    }

    /// chrono writes a fraction only when the instant is not a whole second —
    /// the exact form Foundation's stock ISO-8601 formatter refuses, which is
    /// why `TomTimestamp` exists.
    func testFractionalTimestamp() throws {
        let whole = try XCTUnwrap(TomTimestamp.parse("2027-06-01T14:30:00Z"))
        let fraction = try XCTUnwrap(TomTimestamp.parse("2027-06-01T14:30:00.123456Z"))
        XCTAssertEqual(fraction, whole.addingTimeInterval(0.123456))
    }

    func testErrorEnvelopeSurfacesAsTomError() throws {
        // The bridge's refusal arrives as `{"err": …}`; decoding raises it as a
        // `TomError` carrying the message verbatim.
        do {
            _ = try makeTomDecoder().decode(
                WireEnvelope<Person>.self,
                from: Data(#"{"err":"boom"}"#.utf8)
            )
            XCTFail("an err envelope must not decode into a value")
        } catch let error as TomError {
            XCTAssertEqual(error.message, "boom")
        }
    }

    func testEnvelopeWithNeitherKeyIsCorrupt() {
        // Not a value, not a refusal: a reply with neither key is a broken
        // bridge, and decoding must say so rather than hand back a nil quietly.
        XCTAssertThrowsError(
            try makeTomDecoder().decode(
                WireEnvelope<Person>.self,
                from: Data(#"{"nope":true}"#.utf8)
            )
        )
    }
}
