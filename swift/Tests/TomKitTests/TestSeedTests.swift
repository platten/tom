import Foundation
import XCTest

@testable import TomKit

// The launch seed the XCUITest ports use (`TestHooks.seedJSON`, applied by the
// app at launch through `TestSeed.apply`). The point of applying seeds through
// the *real* service calls is that nothing here bypasses the core: the same
// `create_person` / `create_meeting` / `sync_feed` validation the user's own
// forms run is what a seed runs, so a seed that works in a UI test could not
// hide a wire violation. These tests drive `apply` directly — the app's
// launch wiring is what the XCUITest ports then ride on.
//
// Relative day counts (`anchorDaysAgo`, `occurredDaysAgo`) rather than fixed
// dates are the shape on purpose: a ported old-suite test computed its anchors from
// `DateTime.now().subtract(...)` at run time, and a seed format that keeps
// that property stays deterministic on every future run date.

@MainActor
final class TestSeedTests: XCTestCase {
    /// The day `days` before today, in UTC — how a test states "the
    /// `anchorDaysAgo`th day back" without praying about the machine's zone.
    private func dayMinus(_ days: Int) -> CalendarDay {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let shifted = calendar.date(byAdding: .day, value: -days, to: Date())!
        let parts = calendar.dateComponents([.year, .month, .day], from: shifted)
        // Every shifted day is a real day; a nil would be a broken test.
        return CalendarDay(year: parts.year!, month: parts.month!, day: parts.day!)!
    }

    /// (a) Seeded people land through `create_person` with their cadence and
    /// an anchor `anchorDaysAgo` days back — and the due report agrees, which
    /// is the property the queue ports stand on. The queue reads the fixed
    /// series: a missed slot is due from its own day, so Alice (weekly,
    /// anchored 20 days back) nags for her missed -6 slot and Bob (monthly,
    /// anchored 5 days back) nags for his -5 slot — neither has met since the
    /// series began.
    func testSeededPeopleLandWithTheirCadenceAndRelativeAnchor() throws {
        try skipUnlessBridgeBuilt()
        let service = try TestSupport.makeInMemoryService()
        defer { service.close() }
        let json = """
        {"people":[
          {"name":"Alice","email":"alice@example.com","cadence":"weekly","anchorDaysAgo":20},
          {"name":"Bob","cadence":"monthly","anchorDaysAgo":5}
        ]}
        """
        try TestSeed.apply(json, to: service)

        let people = try service.listPeople()
        XCTAssertEqual(people.map(\.name), ["Alice", "Bob"])
        let alice = people[0]
        XCTAssertEqual(alice.email, "alice@example.com")
        XCTAssertEqual(alice.cadence, .weekly)
        XCTAssertEqual(alice.cadenceAnchor, dayMinus(20))
        // The due report reads the fixed series: both are queued, each for
        // their most recent unsettled slot.
        let due = try service.dueReport(today: utcToday())
        XCTAssertEqual(due.map(\.name), ["Alice", "Bob"])
        XCTAssertEqual(due[0].dueOn, dayMinus(6))
        XCTAssertEqual(due[1].dueOn, dayMinus(5))
    }

    /// (b) A seeded meeting lands on the person named in it, and moving the
    /// last-meeting date is what moves the due date — the widget port's
    /// "1d overdue" comes from a meeting 8 days ago on a weekly person.
    func testSeededMeetingLandsOnItsPersonAndMovesTheLastMetDate() throws {
        try skipUnlessBridgeBuilt()
        let service = try TestSupport.makeInMemoryService()
        defer { service.close() }
        let json = """
        {"people":[{"name":"Alice","cadence":"weekly","anchorDaysAgo":20}],
         "meetings":[{"person":"Alice","occurredDaysAgo":8,"summary":"Sync"}]}
        """
        try TestSeed.apply(json, to: service)

        let alice = try service.listPeople()[0]
        XCTAssertEqual(try service.lastMeetingDate(personId: alice.id), dayMinus(8))
        // The meeting carried its summary, and it is the recent meeting the
        // person screens will list.
        XCTAssertEqual(try service.listRecentMeetings(limit: 1).first?.summary, "Sync")
    }

    /// (c) A seeded feed applies its ICS through the same `sync_feed` call the
    /// feeds screen's paste path drives (no HTTP — pasted text never touches
    /// the network), and the event's attendee email books it onto the person.
    func testSeededFeedBringsItsBookedEventToItsPerson() throws {
        try skipUnlessBridgeBuilt()
        let service = try TestSupport.makeInMemoryService()
        defer { service.close() }
        // The ICS text carries real CRLF line endings, so the seed document
        // is assembled and serialized rather than written as a literal.
        let doc = icsDoc(
            uid: "seed@booked",
            summary: "1:1 Alice",
            attendees: ["alice@example.com"],
            start: utcDate(year: 2027, month: 6, day: 1, hour: 9)
        )
        let payload: [String: Any] = [
            "people": [["name": "Alice", "email": "alice@example.com",
                        "cadence": "weekly", "anchorDaysAgo": 20]],
            "feeds": [["label": "Work", "source": "https://feeds.test/work.ics",
                       "ics": doc]],
        ]
        let data = try JSONSerialization.data(withJSONObject: payload)
        try TestSeed.apply(String(decoding: data, as: UTF8.self), to: service)

        let feeds = try service.listFeeds()
        XCTAssertEqual(feeds.map(\.label), ["Work"])
        XCTAssertEqual(feeds[0].sourceKind, .url)
        let alice = try service.listPeople()[0]
        // The seed also gave Alice a weekly series, whose occurrences now sit
        // ahead of the 2027 feed row in every composed read — so the booking
        // is checked by uid in the day the event lands on, not by "next".
        let day = try service.eventsBetween(
            start: utcDate(year: 2027, month: 6, day: 1, hour: 0),
            end: utcDate(year: 2027, month: 6, day: 2, hour: 0)
        )
        let booked = day.first { $0.uid == "seed@booked" }
        XCTAssertEqual(booked?.summary, "1:1 Alice")
        XCTAssertEqual(booked?.personId, alice.id)
        XCTAssertEqual(booked?.startAt, utcDate(year: 2027, month: 6, day: 1, hour: 9))
    }

    /// (d) A malformed seed throws before anything is written — decode-first
    /// is the guarantee that lets the app NSLog-and-continue at launch
    /// without leaving a half-seeded database behind a loud log line.
    func testMalformedSeedRefusesBeforeWritingAnything() throws {
        try skipUnlessBridgeBuilt()
        let service = try TestSupport.makeInMemoryService()
        defer { service.close() }
        // Not JSON at all…
        XCTAssertThrowsError(try TestSeed.apply("not json", to: service))
        // …and JSON of the wrong shape (a person with no cadence): both are
        // refusals that wrote nothing.
        let message = tomErrorMessage {
            try TestSeed.apply(#"{"people":[{"name":"Solo"}]}"#, to: service)
        }
        XCTAssertNotNil(message)
        XCTAssertTrue(try service.listPeople().isEmpty, "a refused seed wrote people")
    }

    /// (e) A meeting naming someone the seed's own people list does not add
    /// is a refusal — a typo'd name fails loudly instead of silently
    /// attaching the meeting to nobody.
    func testSeededMeetingNamingAnUnknownPersonRefuses() throws {
        try skipUnlessBridgeBuilt()
        let service = try TestSupport.makeInMemoryService()
        defer { service.close() }
        let message = tomErrorMessage {
            try TestSeed.apply(
                #"""
                {"people":[{"name":"Alice","cadence":"weekly","anchorDaysAgo":20}],
                 "meetings":[{"person":"Alicia","occurredDaysAgo":8,"summary":"Sync"}]}
                """#,
                to: service
            )
        }
        XCTAssertNotNil(message)
    }

    /// (f) A person seeded `"archived": true` arrives archived — out of the
    /// active list, out of the due queue, and present only when archived
    /// people are asked for. The flag lands through the real
    /// `set_person_archived` after `create_person`, so the seed's one extra
    /// step stays on the real service path the whole file exists to keep.
    /// This is what lets the archived-disclosure port launch into a collapsed
    /// section instead of driving an archive dialog it has not built yet.
    func testSeededArchivedPersonArrivesArchived() throws {
        try skipUnlessBridgeBuilt()
        let service = try TestSupport.makeInMemoryService()
        defer { service.close() }
        let json = """
        {"people":[
          {"name":"Alice","cadence":"weekly","anchorDaysAgo":20,"archived":true},
          {"name":"Bob","cadence":"monthly","anchorDaysAgo":5}
        ]}
        """
        try TestSeed.apply(json, to: service)

        // The active list never sees her, and neither does the queue — an
        // anchored-20 weekly is exactly the person who *would* be due. Bob's
        // own anchor (5 days back) is an unsettled slot, so he is the one the
        // queue carries; hers stays hidden behind the flag.
        XCTAssertEqual(try service.listPeople().map(\.name), ["Bob"])
        let due = try service.dueReport(today: utcToday())
        XCTAssertEqual(due.map(\.name), ["Bob"])
        XCTAssertEqual(due[0].dueOn, dayMinus(5))
        let everyone = try service.listPeople(includeArchived: true)
        XCTAssertEqual(everyone.map(\.name), ["Alice", "Bob"])
        XCTAssertTrue(everyone[0].isArchived)
        XCTAssertFalse(everyone[1].isArchived)
    }

    /// (g) A seeded meeting carries its fields — duration, channel, notes —
    /// and its items land in the states the seed names: the item without a
    /// `"done"` stays open, the one marked `"done": true` arrives completed
    /// through the real `completeItem` call, so the done state a UI test
    /// sees is the core's own completion transition, not a forged row. Item
    /// matching is by text, first-unmatched (the ledger's Task 11 ruling —
    /// seeds use distinct texts). This seed shape is what lets the
    /// edit_flow port launch into the meeting the old app's test created in setup
    /// instead of driving a record flow it has not built yet.
    func testSeededMeetingCarriesItsFieldsAndItsItemsInTheirStates() throws {
        try skipUnlessBridgeBuilt()
        let service = try TestSupport.makeInMemoryService()
        defer { service.close() }
        let json = """
        {"people":[{"name":"Alice","cadence":"weekly","anchorDaysAgo":20}],
         "meetings":[{"person":"Alice","occurredDaysAgo":8,"summary":"Sync",
                      "durationMin":30,"channel":"meet","notes":"Talked through Q4",
                      "items":[{"text":"Review deck","done":true},{"text":"Book offsite"}]}]}
        """
        try TestSeed.apply(json, to: service)

        let alice = try service.listPeople()[0]
        let meetings = try service.listMeetings(personId: alice.id, offset: 0, limit: 20)
        XCTAssertEqual(meetings.count, 1)
        let meeting = meetings[0]
        XCTAssertEqual(meeting.summary, "Sync")
        XCTAssertEqual(meeting.durationMin, 30)
        XCTAssertEqual(meeting.channel, "meet")
        XCTAssertEqual(meeting.fieldValue("other_notes"), "Talked through Q4")
        XCTAssertEqual(try service.lastMeetingDate(personId: alice.id), dayMinus(8))

        // The un-marked item stays open; the marked one crossed to done by
        // the real call — doneAt set, still attached to its meeting.
        XCTAssertEqual(
            try service.listOpenItemsForPerson(personId: alice.id).map(\.text),
            ["Book offsite"]
        )
        let done = try service.listDoneItemsForPerson(personId: alice.id)
        XCTAssertEqual(done.map(\.text), ["Review deck"])
        XCTAssertEqual(done[0].sourceMeetingId, meeting.id)
        XCTAssertNotNil(done[0].doneAt)
    }

    /// (g2) The three newer note keys map to their own fields, and a seed
    /// that names none of them writes "nothing written" into all four —
    /// the same state every seed predating these keys has always produced.
    func testSeededMeetingNoteKeysMapToTheirFields() throws {
        try skipUnlessBridgeBuilt()
        let service = try TestSupport.makeInMemoryService()
        defer { service.close() }
        let json = """
        {"people":[{"name":"Alice","cadence":"weekly","anchorDaysAgo":20}],
         "meetings":[
           {"person":"Alice","occurredDaysAgo":8,"summary":"With notes",
            "roses":"Ship day","thorns":"CI flake","help":"A review pair",
            "notes":"Old key rides other notes"},
           {"person":"Alice","occurredDaysAgo":2,"summary":"Bare"}
         ]}
        """
        try TestSeed.apply(json, to: service)

        let alice = try service.listPeople()[0]
        let meetings = try service.listMeetings(personId: alice.id, offset: 0, limit: 20)
        XCTAssertEqual(meetings.count, 2)
        let withNotes = meetings.first { $0.summary == "With notes" }
        let bare = meetings.first { $0.summary == "Bare" }
        XCTAssertEqual(withNotes?.fieldValue("roses"), "Ship day")
        XCTAssertEqual(withNotes?.fieldValue("thorns"), "CI flake")
        XCTAssertEqual(withNotes?.fieldValue("help_needed"), "A review pair")
        XCTAssertEqual(withNotes?.fieldValue("other_notes"), "Old key rides other notes")
        // The bare meeting: all four fields "nothing written".
        XCTAssertEqual(bare?.fieldValue("roses"), "")
        XCTAssertEqual(bare?.fieldValue("thorns"), "")
        XCTAssertEqual(bare?.fieldValue("help_needed"), "")
        XCTAssertEqual(bare?.fieldValue("other_notes"), "")
    }

    // Task 14 seeds the check interval directly, because the feeds flow tests
    // cannot drive the interval picker blind AND hold a specific store state:
    // `"minutes": 90` stores the number through the real
    // `setFeedRefreshMinutes`, and `"never": true` stores the CHOSEN nil
    // (written, not deleted — the core's own rule). Two keys because an
    // absent interval and a stored nil are indistinguishable to a reader —
    // "untouched" answers 60, "chose never" answers nil — and the oddball and
    // the never launches need to tell those apart on screen (the ledger's
    // Task 14 ruling).

    /// `"minutes": 90` reaches the store as 90 — on an untouched database
    /// `feedRefreshMinutes` answers the core's default 60, so 90 can only be
    /// the seed's write, never the default.
    func testSeededMinutesStoreTheChosenNumber() throws {
        try skipUnlessBridgeBuilt()
        let service = try TestSupport.makeInMemoryService()
        defer { service.close() }
        try TestSeed.apply(#"{"minutes":90}"#, to: service)
        XCTAssertEqual(try service.feedRefreshMinutes(), 90)
    }

    /// `"never": true` writes the chosen nil — and nil is distinguishable
    /// from untouched precisely because the write happened: untouched answers
    /// 60, a chosen never answers nil.
    func testSeededNeverStoresTheChosenNil() throws {
        try skipUnlessBridgeBuilt()
        let service = try TestSupport.makeInMemoryService()
        defer { service.close() }
        try TestSeed.apply(#"{"never":true}"#, to: service)
        XCTAssertNil(try service.feedRefreshMinutes())
    }

    /// (h) A seed naming `schemaFields` writes them to `schema.json` beside
    /// the store — the record UI reads the schema on the first frame, so the
    /// file lands before a single row — and `service.schema()` reads the
    /// written fields back through the real `get_schema` call, warning-free:
    /// the file the seed wrote is the file the app answers from.
    func testSchemaFieldsWriteTheSchemaFileAndReadBackThroughTheService() throws {
        try skipUnlessBridgeBuilt()
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("tom-seed-schema-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let bridge = try Bridge.load()
        let service = try TomService(
            bridge: bridge,
            handle: bridge.open(path: dir.appendingPathComponent("nitrite").path)
        )
        defer { service.close() }

        let json = """
        {"schemaFields":[
          {"key":"follow_up","label":"Follow up","email":false},
          {"key":"roses","label":"Roses","email":true}
        ]}
        """
        try TestSeed.apply(json, to: service, schemaDirectory: dir.path)

        let schema = try service.schema()
        XCTAssertNil(schema.warning, "the seed's own file must load clean")
        XCTAssertEqual(schema.fields.map(\.key), ["follow_up", "roses"])
        XCTAssertEqual(schema.fields.first?.label, "Follow up")
        XCTAssertEqual(schema.fields.first?.email, false)
        XCTAssertEqual(schema.fields.last?.email, true)
    }

    /// (i) The refusal: a seed naming schema fields with no scratch
    /// directory is refused, not silently skipped — the schema file is the
    /// one thing a seed must never write anywhere but a test's own scratch
    /// space, so "no directory" is a hard stop with the reason in the
    /// message the launch log carries.
    func testSchemaFieldsWithoutAScratchDirectoryAreRefused() throws {
        try skipUnlessBridgeBuilt()
        let service = try TestSupport.makeInMemoryService()
        defer { service.close() }
        let message = tomErrorMessage {
            try TestSeed.apply(
                #"{"schemaFields":[{"key":"k","label":"K","email":false}]}"#,
                to: service
            )
        }
        XCTAssertNotNil(message)
        XCTAssertTrue(message?.contains("schemaFields") ?? false)
    }

    /// (j) A legacy seed payload — no `schemaFields` — touches no schema
    /// file: an in-memory service has no directory and always answers the
    /// built-in default, so every seed predating the key keeps working
    /// exactly as it did.
    func testLegacySeedTouchesNoSchemaFile() throws {
        try skipUnlessBridgeBuilt()
        let service = try TestSupport.makeInMemoryService()
        defer { service.close() }
        try TestSeed.apply(
            #"{"people":[{"name":"Alice","cadence":"weekly","anchorDaysAgo":20}]}"#,
            to: service
        )
        let schema = try service.schema()
        XCTAssertNil(schema.warning)
        XCTAssertEqual(
            schema.fields.map(\.key), ["roses", "thorns", "help_needed", "other_notes"]
        )
    }
}
