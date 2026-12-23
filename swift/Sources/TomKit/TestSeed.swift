import Foundation

#if DEBUG
// The launch seed behind `TestHooks.seedJSON`: small JSON that populates a
// scratch database before a UI test sees its first frame, so a test launches
// straight into the state it needs instead of building that state through the
// UI.
//
// Every row lands through the *real* service calls — `createPerson`,
// `setPersonArchived`, `createMeeting`, `syncFeed` — because the point is
// that a seed cannot
// bypass the core: whatever the user's own forms must satisfy, a seed must
// satisfy too. Feeds arrive as pasted ICS text through `syncFeed`, which is
// the pure-import path; a seeded feed therefore never touches HTTP.
//
// The format is deliberately small and relative: day counts, not fixed dates,
// so a seed stays deterministic on every future run date. `TomApp` applies the
// seed with NSLog-and-continue — a malformed seed is a loud launch log line
// and a visibly failing UI test, never a crash of the app under test.
public enum TestSeed {
    private struct Payload: Decodable {
        var people: [PersonSeed]?
        var meetings: [MeetingSeed]?
        var feeds: [FeedSeed]?
        /// The one app-wide check-interval choice, the minutes as the store
        /// keeps them — an oddball like 90 has to be seedable, because that
        /// is the shape the picker must show back as itself.
        var minutes: Int64?
        /// The chosen "never", as a word: `"minutes": null` in a hand-written
        /// seed reads like an accident, not a decision.
        var never: Bool?
        /// The note schema this launch runs under — written to `schema.json`
        /// in the explicitly supplied scratch directory before a single row
        /// lands, because the record UI builds its fields from the schema on
        /// the first frame. Rejected without a scratch directory: a seed
        /// never writes the real home's schema.
        var schemaFields: [SchemaField]?
    }

    private struct PersonSeed: Decodable {
        var name: String
        var email: String?
        var team: String?
        var cadence: Cadence
        var anchorDaysAgo: Int?
        var notes: String?
        /// Someone the ported flow starts *archived* (the disclosure ports):
        /// applied through the real `set_person_archived` after creation, so
        /// the flag lands by the same call the user's own confirm makes.
        var archived: Bool?
    }

    private struct MeetingSeed: Decodable {
        var person: String
        var occurredDaysAgo: Int
        var summary: String
        var durationMin: Int64?
        var channel: String?
        /// Arrives as the meeting's `otherNotesMd` — the key stays "notes" because
        /// that is the word a seed author reaches for.
        var notes: String?
        /// The three newer note fields, optional like `notes`: a seed that
        /// names none of them writes "nothing written" into all four, the
        /// state every seed predating these keys has always produced.
        var roses: String?
        var thorns: String?
        var help: String?
        /// Items the meeting spawned, in the order `newActionItems` takes
        /// them; one marked `"done": true` is completed right after creation.
        var items: [ItemSeed]?
    }

    private struct ItemSeed: Decodable {
        var text: String
        /// Missing or false leaves the item open; true crosses it to done
        /// through the real `completeItem`, so the done state is the core's
        /// own transition (doneAt set, attachment kept) rather than a forged
        /// row a UI test could never have reached on its own.
        var done: Bool?
    }

    private struct FeedSeed: Decodable {
        var label: String
        var source: String
        var ics: String
    }

    /// Decodes the whole document first — so a malformed seed is refused
    /// before a single row is written — then applies people, meetings, and
    /// feeds in that order (meetings name people by name, which only works
    /// once the people exist).
    ///
    /// `schemaDirectory` is where a seed's `schemaFields` land, when it
    /// names any: the scratch directory the store itself was opened under.
    /// Naming schema fields without one is a refusal, not a silent skip —
    /// the schema file is the one thing a seed must never write anywhere
    /// but a test's own scratch space.
    public static func apply(
        _ json: String, to service: TomService, schemaDirectory: String? = nil
    ) throws {
        let payload = try JSONDecoder().decode(Payload.self, from: Data(json.utf8))
        // The schema lands before a single row: the record UI reads it on
        // the first frame, and a meeting's fields are snapshotted from the
        // draft — writing the file first keeps the two reads consistent.
        if let schemaFields = payload.schemaFields {
            guard let schemaDirectory, !schemaDirectory.isEmpty else {
                throw TomError(
                    message: "the seed names schemaFields but no scratch directory "
                        + "was supplied — a seed never writes the real schema"
                )
            }
            try writeSchema(fields: schemaFields, to: schemaDirectory)
        }
        var idsByName: [String: Int64] = [:]
        for seed in payload.people ?? [] {
            let anchor = seed.anchorDaysAgo.map { dayAgo($0) }
            let person = try service.createPerson(
                draft: PersonDraft(
                    name: seed.name,
                    email: seed.email,
                    team: seed.team,
                    cadence: seed.cadence,
                    cadenceAnchor: anchor,
                    notes: seed.notes ?? ""
                )
            )
            if seed.archived == true {
                try service.setPersonArchived(id: person.id, archived: true)
            }
            idsByName[person.name] = person.id
        }
        for seed in payload.meetings ?? [] {
            guard let personId = idsByName[seed.person] else {
                throw TomError(
                    message: "the seed's meeting names \"\(seed.person)\", "
                        + "which its people list does not add"
                )
            }
            let meeting = try service.createMeeting(
                draft: MeetingDraft(
                    personId: personId,
                    occurredAt: instantDaysAgo(seed.occurredDaysAgo),
                    durationMin: seed.durationMin,
                    channel: seed.channel,
                    summary: seed.summary,
                    fields: [
                        MeetingField(key: "roses", label: "Roses", email: true, value: seed.roses ?? ""),
                        MeetingField(key: "thorns", label: "Thorns", email: true, value: seed.thorns ?? ""),
                        MeetingField(key: "help_needed", label: "Help Needed", email: true, value: seed.help ?? ""),
                        MeetingField(key: "other_notes", label: "Other Notes", email: false, value: seed.notes ?? ""),
                    ],
                    newActionItems: (seed.items ?? []).map(\.text)
                )
            )
            // The marked items cross to done through the real call, matched
            // by text against the meeting's own freshly-created rows — each
            // seed text claims the first not-yet-matched open item equal to
            // it, so two same-texted items in one seed stay distinct targets.
            var claimed: Set<Int64> = []
            for item in seed.items ?? [] where item.done == true {
                let match = try service
                    .listOpenItemsForPerson(personId: personId)
                    .first { $0.sourceMeetingId == meeting.id && $0.text == item.text && !claimed.contains($0.id) }
                guard let match else {
                    throw TomError(
                        message: "the seed's done item \"\(item.text)\" did not match "
                            + "a created item"
                    )
                }
                claimed.insert(match.id)
                _ = try service.completeItem(id: match.id)
            }
        }
        for seed in payload.feeds ?? [] {
            _ = try service.syncFeed(
                label: seed.label,
                kind: .url,
                source: seed.source,
                icsText: seed.ics,
                etag: nil
            )
        }
        // The interval choice lands through the real setter, so the core's
        // bounds guard a seed too — a seed naming 0 minutes fails the launch
        // with the same refusal the picker's test pins. "never" wins when
        // both words are named: whoever wrote both said no last, and the
        // store keeps one answer — the chosen nil, not the forgotten number.
        if payload.never == true {
            try service.setFeedRefreshMinutes(minutes: nil)
        } else if let minutes = payload.minutes {
            try service.setFeedRefreshMinutes(minutes: minutes)
        }
    }

    /// The seed's schema, written atomically beside the store: Foundation's
    /// atomic write renames a temp file over `schema.json`, so a launch
    /// under test either sees the whole new schema or the old one — never
    /// a half-written file the default-schema warning would fire on.
    private static func writeSchema(fields: [SchemaField], to directory: String) throws {
        let url = URL(fileURLWithPath: directory, isDirectory: true)
            .appendingPathComponent("schema.json")
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        let data = try JSONEncoder().encode(["fields": fields])
        try data.write(to: url, options: .atomic)
    }

    /// The calendar day `days` back from UTC today — the same seam
    /// `utcToday` reads, so anchor days and due days agree.
    private static func dayAgo(_ days: Int) -> CalendarDay {
        let today = utcToday()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let anchor = DateComponents(calendar: calendar, year: today.year, month: today.month, day: today.day)
        // Subtracting days from a real UTC midnight day is always another real
        // day; a nil would mean the harness has no UTC calendar, and the whole
        // date layer is unusable anyway.
        let shifted = calendar.date(byAdding: .day, value: -days, to: calendar.date(from: anchor)!)!
        let parts = calendar.dateComponents([.year, .month, .day], from: shifted)
        return CalendarDay(year: parts.year!, month: parts.month!, day: parts.day!)!
    }

    /// The instant `days` back — the day itself, at UTC noon, so a ported
    /// test's `ymd` of it lands on that day no matter where the machine's
    /// zone sits.
    private static func instantDaysAgo(_ days: Int) -> Date {
        let day = dayAgo(days)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar.date(
            from: DateComponents(year: day.year, month: day.month, day: day.day, hour: 12)
        )!
    }
}
#endif
