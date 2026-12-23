import Foundation

// The Swift mirror of the Rust wire types (`rust/core/src/domain.rs`). Field
// names are camelCase here and snake_case on the wire; `Bridge`'s configured
// `JSONDecoder` does the `.convertFromSnakeCase` transform, so these structs
// declare the Swift-idiomatic name and the wire name falls out. The golden
// fixtures under `rust/bridge/tests/fixtures/` are decoded by these exact
// types in `TomKitTests` — that pair is the drift gate.

// MARK: - Enums (lowercase strings, matching `#[serde(rename_all = "lowercase")]`)

/// How often TOM nags about a person. `none` means a person who is tracked but
/// never nagged about. The raw values are the strings the database stores.
public enum Cadence: String, Codable, CaseIterable, Sendable {
    case none
    case weekly
    case biweekly
    case monthly
}

/// An action item's place in its life. `carried` is a source item that was
/// rolled forward: the clone that carries forward is `.open`, the original it
/// came from becomes `.carried` so it stops being counted as open but stays
/// visible as the thing the open item grew out of.
public enum ItemStatus: String, Codable, CaseIterable, Sendable {
    case open
    case done
    case carried
}

/// How a calendar feed gets its ICS text: fetched from a URL, or pasted from a
/// file on disk. Only `.url` feeds are fetched on a schedule.
public enum FeedSourceKind: String, Codable, CaseIterable, Sendable {
    case url
    case file
}

/// What an event is: a synced feed's row, a hand-scheduled local row, or a
/// computed occurrence of a person's series. The popover's doors branch on
/// this — a recurring 1:1 is neither editable nor deletable, it is skipped by
/// the day or edited as a series; a feed's row is canceled in its own
/// calendar.
public enum EventKind: String, Codable, CaseIterable, Sendable {
    case feed
    case local
    case recurring
}

// MARK: - Dates on the wire
//
// Two kinds cross the boundary, and they are not the same thing:
//
//  * `NaiveDate` — a calendar day with no instant behind it ("the 28th of
//    February"). It becomes `CalendarDay`, a validated triple, never a `Date`.
//    Collapsing it onto `Date` would drag a timezone in and let "today" drift
//    by a day across a midnight boundary — the very bug this day-versus-instant
//    split was written to avoid.
//  * `DateTime<Utc>` — a real instant, RFC 3339 with a trailing `Z`, fractional
//    seconds only when chrono chose to write them. That becomes a `Date`, via
//    `TomTimestamp`'s hand-written codec (see `Bridge.swift`).

/// A calendar day, exactly the shape chrono calls a `NaiveDate`: year, month,
/// day and nothing else. It never stands for an instant, so it never shifts when
/// the clock changes.
public struct CalendarDay: Equatable, Hashable, Comparable, Sendable, CustomStringConvertible {
    public let year: Int
    public let month: Int
    public let day: Int

    /// A UTC Gregorian calendar, used only to check that the triple names a real
    /// day. Fixing the zone (rather than reading the machine's) is deliberate: a
    /// calendar day means the same thing in every zone.
    ///
    /// A `let`, not a `var`: `Calendar` is a value type — Sendable here — and
    /// the zone is set once during setup, before anyone can observe it.
    private static let utc: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()

    /// Only a real date survives: `2026-02-30` is rejected, not silently rolled
    /// into March. A `DateComponents` interpretation that overflows to another
    /// month fails the round-trip check.
    public init?(year: Int, month: Int, day: Int) {
        var comps = DateComponents()
        comps.year = year
        comps.month = month
        comps.day = day
        guard let date = Self.utc.date(from: comps) else { return nil }
        let back = Self.utc.dateComponents([.year, .month, .day], from: date)
        guard back.year == year, back.month == month, back.day == day else { return nil }
        self.year = year
        self.month = month
        self.day = day
    }

    /// `YYYY-MM-DD`, zero-padded — the wire form and the display form both.
    public var description: String {
        String(format: "%04d-%02d-%02d", year, month, day)
    }

    /// The machine's calendar with the era pinned to Gregorian. The wire's
    /// `YYYY-MM-DD` is proleptic Gregorian — chrono's `NaiveDate` knows no
    /// other era — but the machine may run another: a Buddhist-calendar
    /// user's "today" would otherwise arrive as year 2569 and be refused as
    /// the future. Only the era is pinned; the zone stays the machine's,
    /// because a local day is local.
    static func localCalendar(from base: Calendar = .current) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = base.timeZone
        return calendar
    }

    /// The local midnight of this day — the display-side bridge from a wire
    /// day onto a `Date` picker. Deliberately the *machine's* zone: the
    /// series composes in local time, so the pickers that edit it must read
    /// and write the same local days — with the era pinned, so a wire day
    /// never means another calendar's year.
    public var localDate: Date {
        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = day
        return Self.localCalendar().date(from: components)!
    }

    /// The local calendar day that contains this instant.
    public init(localDate date: Date) {
        let parts = Self.localCalendar().dateComponents([.year, .month, .day], from: date)
        self = CalendarDay(year: parts.year!, month: parts.month!, day: parts.day!)!
    }

    public static func < (lhs: CalendarDay, rhs: CalendarDay) -> Bool {
        (lhs.year, lhs.month, lhs.day) < (rhs.year, rhs.month, rhs.day)
    }

    /// The strict ten-character wire form. Anything else — wrong length, a
    /// non-digit, a misplaced hyphen — is refused rather than repaired.
    init?(wireString string: String) {
        let chars = Array(string)
        guard chars.count == 10, chars[4] == "-", chars[7] == "-" else { return nil }
        func number(_ range: Range<Int>) -> Int? {
            var digits = ""
            for i in range {
                guard chars[i].isNumber else { return nil }
                digits.append(chars[i])
            }
            return Int(digits)
        }
        guard let y = number(0..<4), let m = number(5..<7), let d = number(8..<10) else { return nil }
        self.init(year: y, month: m, day: d)
    }
}

extension CalendarDay: Codable {
    public init(from decoder: Decoder) throws {
        let text = try decoder.singleValueContainer().decode(String.self)
        guard let day = CalendarDay(wireString: text) else {
            throw DecodingError.dataCorrupted(
                .init(codingPath: decoder.codingPath, debugDescription: "not a YYYY-MM-DD date: \(text)")
            )
        }
        self = day
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(description)
    }
}

// MARK: - Wire records

public struct Person: Codable, Equatable, Sendable {
    public var id: Int64
    public var name: String
    public var email: String?
    public var team: String?
    public var cadence: Cadence
    public var cadenceAnchor: CalendarDay?
    /// The series' wall-clock hour, "HH:MM". `nil` means the default, applied
    /// at read time when the core composes occurrences — the wire carries the
    /// absence, not a guessed hour.
    public var seriesTime: String?
    public var colorSeed: Int64
    public var notes: String
    public var isArchived: Bool
    public var createdAt: Date
    public var updatedAt: Date
}

/// One note field of a 1:1, as the meeting's frozen snapshot carries it: the
/// schema field's key and label plus the emailability it was recorded with,
/// and the value the writer typed. `email` opts the field into the recap
/// email; the built-in default marks roses/thorns/help_needed and not other
/// notes. All ride raw — blank means "nothing written there".
public struct MeetingField: Codable, Equatable, Sendable {
    public var key: String
    public var label: String
    public var email: Bool
    public var value: String

    public init(key: String, label: String, email: Bool = false, value: String = "") {
        self.key = key
        self.label = label
        self.email = email
        self.value = value
    }
}

public struct Meeting: Codable, Equatable, Sendable {
    public var id: Int64
    public var personId: Int64
    public var occurredAt: Date
    public var durationMin: Int64?
    public var channel: String?
    public var summary: String
    /// The 1:1's note fields as one frozen snapshot — the schema's fields at
    /// record time, in display order, each carrying its own label, email flag
    /// and value. A later schema edit changes only newly recorded meetings;
    /// this meeting keeps the fields it was written with.
    public var fields: [MeetingField]
    public var createdAt: Date
    public var updatedAt: Date
}

// The four default note keys, as transitional read/write accessors over
// `fields`. The record and edit sheets still name the four by hand until the
// UI renders whatever fields a meeting carries; these keep that vocabulary
// working against the snapshot. A key that is not on the meeting is filled in
// with the default label and email flag; one that is, keeps them.
extension Meeting {
    public func fieldValue(_ key: String) -> String {
        fields.first(where: { $0.key == key })?.value ?? ""
    }

    public var rosesMd: String {
        get { noteValue("roses") }
        set { setNoteValue("roses", label: "Roses", email: true, newValue) }
    }
    public var thornsMd: String {
        get { noteValue("thorns") }
        set { setNoteValue("thorns", label: "Thorns", email: true, newValue) }
    }
    public var helpNeededMd: String {
        get { noteValue("help_needed") }
        set { setNoteValue("help_needed", label: "Help Needed", email: true, newValue) }
    }
    public var otherNotesMd: String {
        get { noteValue("other_notes") }
        set { setNoteValue("other_notes", label: "Other Notes", email: false, newValue) }
    }

    private func noteValue(_ key: String) -> String {
        fields.first(where: { $0.key == key })?.value ?? ""
    }

    private mutating func setNoteValue(_ key: String, label: String, email: Bool, _ value: String) {
        if let index = fields.firstIndex(where: { $0.key == key }) {
            fields[index].value = value
        } else {
            fields.append(MeetingField(key: key, label: label, email: email, value: value))
        }
    }
}

public struct ActionItem: Codable, Equatable, Sendable {
    public var id: Int64
    public var personId: Int64
    public var sourceMeetingId: Int64?
    public var text: String
    public var status: ItemStatus
    /// The item's one free-form note; nil is "no note".
    public var comment: String?
    public var carriedFromId: Int64?
    public var carryCount: Int64
    public var pinned: Bool
    public var doneAt: Date?
    public var createdAt: Date
    public var updatedAt: Date
}

public struct CalendarFeed: Codable, Equatable, Sendable {
    public var id: Int64
    public var label: String
    public var sourceKind: FeedSourceKind
    public var source: String
    public var etag: String?
    public var lastSyncAt: Date?
    public var lastCheckedAt: Date?

    /// Lets a caller (the feeds window's previews, a test) name a feed without a
    /// round trip through the database.
    public init(
        id: Int64 = 0,
        label: String,
        sourceKind: FeedSourceKind,
        source: String,
        etag: String? = nil,
        lastSyncAt: Date? = nil,
        lastCheckedAt: Date? = nil
    ) {
        self.id = id
        self.label = label
        self.sourceKind = sourceKind
        self.source = source
        self.etag = etag
        self.lastSyncAt = lastSyncAt
        self.lastCheckedAt = lastCheckedAt
    }
}

public struct CalendarEvent: Codable, Equatable, Sendable {
    public var id: Int64
    public var feedId: Int64
    public var uid: String
    public var personId: Int64?
    public var summary: String
    public var attendees: [String]
    public var startAt: Date
    public var endAt: Date?
    public var kind: EventKind
}

/// One person whose 1:1 is owed, as `due_report` answers it.
public struct DueEntry: Codable, Equatable, Sendable {
    public var dueOn: CalendarDay
    public var lastMet: CalendarDay?
    public var name: String
    public var personId: Int64
}

// MARK: - Requests (drafts)
//
// The draft types carry what the UI collects before a row exists — they have no
// id or timestamps, because those are the core's to derive. Their optional
// fields may be sent as null or left out entirely; Rust reads either as absent
// (the C ABI's contract, documented in `tom_bridge.h` and `dispatch.rs`).

public struct PersonDraft: Codable, Equatable, Sendable {
    public var name: String
    public var email: String?
    public var team: String?
    public var cadence: Cadence
    public var cadenceAnchor: CalendarDay?
    /// The series' wall-clock hour, "HH:MM"; `nil` leaves the core's default.
    /// May be sent as null or omitted, exactly like the other optionals.
    public var seriesTime: String?
    public var notes: String

    public init(
        name: String,
        email: String? = nil,
        team: String? = nil,
        cadence: Cadence,
        cadenceAnchor: CalendarDay? = nil,
        seriesTime: String? = nil,
        notes: String = ""
    ) {
        self.name = name
        self.email = email
        self.team = team
        self.cadence = cadence
        self.cadenceAnchor = cadenceAnchor
        self.seriesTime = seriesTime
        self.notes = notes
    }
}

public struct MeetingDraft: Codable, Equatable, Sendable {
    public var personId: Int64
    public var occurredAt: Date
    public var durationMin: Int64?
    public var channel: String?
    public var summary: String
    /// The note fields to store, in display order — the schema's fields at
    /// record time, snapshotted onto the meeting.
    public var fields: [MeetingField]
    /// Blank texts among these are skipped silently when the meeting is written
    /// (a stray Enter in the UI's item field); see `meetings.rs`
    /// `create_with_items`.
    public var newActionItems: [String]

    public init(
        personId: Int64,
        occurredAt: Date,
        durationMin: Int64? = nil,
        channel: String? = nil,
        summary: String,
        rosesMd: String = "",
        thornsMd: String = "",
        helpNeededMd: String = "",
        otherNotesMd: String = "",
        newActionItems: [String] = []
    ) {
        self.init(personId: personId, occurredAt: occurredAt, durationMin: durationMin,
                  channel: channel, summary: summary,
                  fields: [
            MeetingField(key: "roses", label: "Roses", email: true, value: rosesMd),
            MeetingField(key: "thorns", label: "Thorns", email: true, value: thornsMd),
            MeetingField(key: "help_needed", label: "Help Needed", email: true, value: helpNeededMd),
            MeetingField(key: "other_notes", label: "Other Notes", email: false, value: otherNotesMd),
        ], newActionItems: newActionItems)
    }

    public init(
        personId: Int64,
        occurredAt: Date,
        durationMin: Int64? = nil,
        channel: String? = nil,
        summary: String,
        fields: [MeetingField],
        newActionItems: [String] = []
    ) {
        self.personId = personId
        self.occurredAt = occurredAt
        self.durationMin = durationMin
        self.channel = channel
        self.summary = summary
        self.fields = fields
        self.newActionItems = newActionItems
    }
}

/// One field of the 1:1 note schema — the fields a new meeting is built from.
/// The schema carries no value: a value belongs to a meeting's snapshot.
public struct SchemaField: Codable, Equatable, Sendable {
    public var key: String
    public var label: String
    public var email: Bool

    public init(key: String, label: String, email: Bool = false) {
        self.key = key
        self.label = label
        self.email = email
    }
}

/// `get_schema`'s answer: the schema's fields, plus the warning the app shows
/// when a schema file exists but could not be used. The wire omits `warning`
/// when there is none, which decodes as nil.
public struct SchemaResponse: Codable, Equatable, Sendable {
    public var fields: [SchemaField]
    public var warning: String?
}

// MARK: - Reports and results

/// What one ICS import touched.
public struct ImportReport: Codable, Equatable, Sendable {
    public var inserted: Int64
    public var updated: Int64
}

/// `sync_feed`'s answer: which feed was written and what came out of it.
public struct SyncOutcome: Codable, Equatable, Sendable {
    public var feedId: Int64
    public var report: ImportReport
}

// Search wraps each hit with its `<mark>`-bearing snippet, so the hit object and
// the highlight travel together (the same shape as `search.rs`).

public struct PersonHit: Codable, Equatable, Sendable {
    public var person: Person
    public var snippet: String
}

public struct MeetingHit: Codable, Equatable, Sendable {
    public var meeting: Meeting
    public var snippet: String
}

public struct ItemHit: Codable, Equatable, Sendable {
    public var item: ActionItem
    public var snippet: String
}

public struct SearchResults: Codable, Equatable, Sendable {
    public var people: [PersonHit]
    public var meetings: [MeetingHit]
    public var items: [ItemHit]
}

/// Row counts per table — the numbers a backup preview shows against the live
/// database.
public struct TableCounts: Codable, Equatable, Sendable {
    public var actionItems: Int64
    public var calendarEvents: Int64
    public var calendarFeeds: Int64
    public var meetings: Int64
    public var people: Int64
}

/// `check_restore_json`'s answer: what is in the file and when it was written.
public struct RestorePreview: Codable, Equatable, Sendable {
    public var counts: TableCounts
    public var exportedAt: String?
}

/// `restore_json`'s answer: what became of the database, and where the copy of
/// what it replaced was left (nil for an in-memory database, which has no
/// directory to write beside).
public struct RestoreReport: Codable, Equatable, Sendable {
    public var backupPath: String?
    public var counts: TableCounts
}
