import Foundation

/// A live database, reached over the C ABI. This is the whole reason the app
/// exists: one Swift method per dispatch method, camelCased, with the
/// load-bearing doc comments carried across. It is a plain synchronous type
/// on purpose: calls block, and their errors are thrown, so callers read like
/// the logic they run.
///
/// `@unchecked Sendable` is honest here, not a shrug. The Rust `Service` is an
/// `Arc<Mutex<…>>`, so it serializes concurrent calls itself and moving the
/// handle between threads cannot corrupt it — but this class mutates one handle
/// without locking, so the rule is a single-thread discipline. Call it from
/// the main actor, as the app does.
public final class TomService: @unchecked Sendable {
    private let bridge: Bridge
    private var handle: UInt64

    init(bridge: Bridge, handle: UInt64) {
        self.bridge = bridge
        self.handle = handle
    }

    deinit {
        bridge.close(handle: handle)
    }

    /// Releases the database. Idempotent — a second call, or the implicit one
    /// from `deinit` after an explicit close, sees the zeroed handle and does
    /// nothing, so no path can close the same Rust box twice.
    public func close() {
        guard handle != 0 else { return }
        bridge.close(handle: handle)
        handle = 0
    }

    // MARK: - Call plumbing

    /// Builds a `params` object from literal snake_case keys (see `Bridge`).
    private func params(_ pairs: (String, any Encodable)...) -> [String: AnyEncodable] {
        var object: [String: AnyEncodable] = [:]
        for (key, value) in pairs {
            object[key] = AnyEncodable(value)
        }
        return object
    }

    private func send(_ method: String, _ params: [String: AnyEncodable] = [:]) throws -> String {
        let data = try makeTomEncoder().encode(WireRequest(method: method, params: params))
        guard let request = String(data: data, encoding: .utf8) else {
            throw TomError(message: "the bridge could not encode its own request as UTF-8")
        }
        return try bridge.callRaw(handle: handle, request: request)
    }

    /// A call whose reply must carry a value. A Rust refusal surfaces as `TomError`
    /// during decoding (`WireEnvelope` raises it); a missing value where one was
    /// promised is itself an error, because the caller has nothing to use.
    private func call<Result: Decodable>(
        _ method: String,
        _ params: [String: AnyEncodable] = [:]
    ) throws -> Result {
        let envelope = try makeTomDecoder().decode(
            WireEnvelope<Result>.self,
            from: Data(try send(method, params).utf8)
        )
        guard let value = envelope.ok else {
            throw TomError(message: "the bridge answered \(method) with no value to use")
        }
        return value
    }

    /// A call whose reply may legitimately be `null` — "no person by that name",
    /// "no meeting yet", "no next event", "no undo file". Absence is an answer,
    /// not a failure, so these return an optional.
    private func callOptional<Result: Decodable>(
        _ method: String,
        _ params: [String: AnyEncodable] = [:]
    ) throws -> Result? {
        let envelope = try makeTomDecoder().decode(
            WireEnvelope<Result>.self,
            from: Data(try send(method, params).utf8)
        )
        return envelope.ok
    }

    /// A call that returns `()` — Rust answers `{"ok": null}` and there is nothing
    /// to read back. An error still throws; only the payload is discarded.
    private func callVoid(_ method: String, _ params: [String: AnyEncodable] = [:]) throws {
        _ = try makeTomDecoder().decode(
            WireEnvelope<NoPayload>.self,
            from: Data(try send(method, params).utf8)
        )
    }

    // MARK: - People

    @discardableResult
    public func createPerson(draft: PersonDraft) throws -> Person {
        try call("create_person", params(("draft", draft)))
    }

    /// Overwrites every field the draft carries, including the cadence anchor —
    /// a draft with a nil anchor clears it. This is why the person form is one
    /// form for add and edit and must carry the anchor through, rather than an
    /// edit form that forgets it and silently resets the schedule.
    @discardableResult
    public func updatePerson(id: Int64, draft: PersonDraft) throws -> Person {
        try call("update_person", params(("id", id), ("draft", draft)))
    }

    public func getPerson(id: Int64) throws -> Person {
        try call("get_person", params(("id", id)))
    }

    public func listPeople(includeArchived: Bool = false) throws -> [Person] {
        try call("list_people", params(("include_archived", includeArchived)))
    }

    /// Id of a person by exact (case-insensitive, trimmed) name, or nil.
    public func findPersonByName(name: String) throws -> Int64? {
        try callOptional("find_person_by_name", params(("name", name)))
    }

    public func setPersonArchived(id: Int64, archived: Bool) throws {
        try callVoid("set_person_archived", params(("id", id), ("archived", archived)))
    }

    // MARK: - Meetings

    @discardableResult
    public func createMeeting(draft: MeetingDraft) throws -> Meeting {
        try call("create_meeting", params(("draft", draft)))
    }

    public func getMeeting(id: Int64) throws -> Meeting {
        try call("get_meeting", params(("id", id)))
    }

    /// Writes the meeting back whole. Rust validates it and re-stamps
    /// `updated_at` itself; the caller sends the row it read, edited.
    @discardableResult
    public func updateMeeting(_ meeting: Meeting) throws -> Meeting {
        try call("update_meeting", params(("meeting", meeting)))
    }

    public func deleteMeeting(id: Int64) throws {
        try callVoid("delete_meeting", params(("id", id)))
    }

    public func listMeetings(personId: Int64, offset: Int64, limit: Int64) throws -> [Meeting] {
        try call(
            "list_meetings",
            params(("person_id", personId), ("offset", offset), ("limit", limit))
        )
    }

    public func listRecentMeetings(limit: Int64) throws -> [Meeting] {
        try call("list_recent_meetings", params(("limit", limit)))
    }

    /// Date (UTC) of the most recent meeting with a person, or nil if there are
    /// none — the answer to "last met".
    public func lastMeetingDate(personId: Int64) throws -> CalendarDay? {
        try callOptional("last_meeting_date", params(("person_id", personId)))
    }

    // MARK: - Schema

    /// The 1:1 note fields' schema — the fields a new meeting is built from —
    /// plus the warning when a schema file exists but could not be used.
    public func schema() throws -> SchemaResponse {
        try call("get_schema")
    }

    // MARK: - Action items

    @discardableResult
    public func createItem(personId: Int64, sourceMeetingId: Int64?, text: String) throws -> ActionItem {
        try call(
            "create_item",
            params(("person_id", personId), ("source_meeting_id", sourceMeetingId), ("text", text))
        )
    }

    public func getItem(id: Int64) throws -> ActionItem {
        try call("get_item", params(("id", id)))
    }

    public func listOpenItems() throws -> [ActionItem] {
        try call("list_open_items")
    }

    public func listOpenItemsForPerson(personId: Int64) throws -> [ActionItem] {
        try call("list_open_items_for_person", params(("person_id", personId)))
    }

    /// Completed items, most recently done first.
    public func listDoneItemsForPerson(personId: Int64) throws -> [ActionItem] {
        try call("list_done_items_for_person", params(("person_id", personId)))
    }

    public func openItemCount(personId: Int64) throws -> Int64 {
        try call("open_item_count", params(("person_id", personId)))
    }

    @discardableResult
    public func completeItem(id: Int64) throws -> ActionItem {
        try call("complete_item", params(("id", id)))
    }

    @discardableResult
    public func reopenItem(id: Int64) throws -> ActionItem {
        try call("reopen_item", params(("id", id)))
    }

    /// Rolls an open item forward: the clone comes back `.open` with its carry
    /// count bumped, and the original the caller passed becomes `.carried`.
    @discardableResult
    public func carryItem(id: Int64) throws -> ActionItem {
        try call("carry_item", params(("id", id)))
    }

    @discardableResult
    public func setItemPinned(id: Int64, pinned: Bool) throws -> ActionItem {
        try call("set_item_pinned", params(("id", id), ("pinned", pinned)))
    }

    @discardableResult
    public func editItemText(id: Int64, text: String) throws -> ActionItem {
        try call("edit_item_text", params(("id", id), ("text", text)))
    }

    @discardableResult
    public func setItemComment(id: Int64, comment: String) throws -> ActionItem {
        try call("set_item_comment", params(("id", id), ("comment", comment)))
    }

    // MARK: - Calendar feeds

    /// Imports ICS text into a feed (creating the feed if its source is new).
    /// Throws if the ICS is invalid — nothing is written in that case, so a bad
    /// paste cannot half-update a feed.
    public func syncFeed(
        label: String,
        kind: FeedSourceKind,
        source: String,
        icsText: String,
        etag: String?
    ) throws -> SyncOutcome {
        try call(
            "sync_feed",
            params(("label", label), ("kind", kind), ("source", source), ("ics_text", icsText), ("etag", etag))
        )
    }

    /// Syncs fetched ICS into an *existing* feed, by id — the refresh
    /// path's door. A feed that is gone refuses instead of being
    /// resurrected: `syncFeed`'s by-source upsert would bring back a
    /// feed a restore (or the user) deleted mid-fetch, and stale bytes
    /// must not do that. A successful sync lifts a URL feed's restore
    /// pause, as `syncFeed` does.
    public func syncFeedInto(
        feedId: Int64,
        icsText: String,
        etag: String?
    ) throws -> ImportReport {
        try call(
            "sync_feed_into",
            params(("feed_id", feedId), ("ics_text", icsText), ("etag", etag))
        )
    }

    public func listFeeds() throws -> [CalendarFeed] {
        try call("list_feeds")
    }

    /// The *sources* of the paused feeds: URL feeds a restore installed
    /// with the backup's contents, not with this machine's user —
    /// nothing has asked to fetch them yet. Only a successful sync
    /// lifts a pause, and a sync is the user approving the destination;
    /// scheduled and automatic callers skip every feed whose source
    /// appears here before fetching. File feeds have nothing to fetch
    /// and are never paused.
    public func listPausedFeeds() throws -> [String] {
        try call("list_paused_feeds")
    }

    /// Says "this feed's source was asked at `at`, whichever answer came back".
    /// Called after every fetch attempt — a 200, a 304 and a failed request
    /// alike — because that check stamp, not the sync stamp, is what decides
    /// whether a feed is due; stamping failures too is what keeps an unreachable
    /// URL from being retried on every tick.
    public func markFeedChecked(id: Int64, at: Date) throws {
        try callVoid("mark_feed_checked", params(("id", id), ("at", at)))
    }

    public func getFeed(id: Int64) throws -> CalendarFeed {
        try call("get_feed", params(("id", id)))
    }

    /// The chosen check interval in minutes, or nil for "never". A database nobody
    /// has chosen in answers the hour every earlier build used.
    public func feedRefreshMinutes() throws -> Int64? {
        try callOptional("feed_refresh_minutes")
    }

    /// Records the check interval. Throws on an interval outside the bounds,
    /// leaving the previous answer in place; nil is "never".
    public func setFeedRefreshMinutes(minutes: Int64?) throws {
        try callVoid("set_feed_refresh_minutes", params(("minutes", minutes)))
    }

    /// The user's own email address — the recap's CC — or nil when nobody has
    /// chosen one. Like the interval, a machine choice kept out of the JSON
    /// backup: a restore leaves it alone.
    public func userEmail() throws -> String? {
        try callOptional("user_email")
    }

    /// Records the address. Blank-is-nothing: nil (or a whitespace-only
    /// string, cleaned core-side) writes the chosen-blank row, so clearing
    /// the field is a chosen "no CC", never a deleted row.
    public func setUserEmail(_ email: String?) throws {
        try callVoid("set_user_email", params(("email", email)))
    }

    /// The chosen Obsidian folder's path — where TOM writes its 1:1 markdown
    /// notes — or nil when nobody has chosen one, which is how the export
    /// stays off. Like the address, a machine choice kept out of the JSON
    /// backup: a restore leaves it alone.
    public func obsidianFolder() throws -> String? {
        try callOptional("obsidian_folder")
    }

    /// Records the folder choice. Blank-is-nothing: nil (or a whitespace-only
    /// string, cleaned core-side) writes the chosen-blank row, so turning the
    /// export off is a chosen "no folder", never a deleted row.
    public func setObsidianFolder(_ folder: String?) throws {
        try callVoid("set_obsidian_folder", params(("folder", folder)))
    }

    /// The next not-yet-started event matched to a person, or nil — the
    /// sooner of a stored row and the person's own composed occurrence.
    public func nextEventForPerson(personId: Int64) throws -> CalendarEvent? {
        try callOptional("next_event_for_person", params(("person_id", personId)))
    }

    /// The next stored (booked) event row for a person, or nil — a feed's or
    /// a hand-made local one. The person's own series is the schedule, not a
    /// booking against it, so the due queue's severity reads this.
    public func nextBookedEventForPerson(personId: Int64) throws -> CalendarEvent? {
        try callOptional("next_booked_event_for_person", params(("person_id", personId)))
    }

    public func upcomingEvents(withinDays: Int64) throws -> [CalendarEvent] {
        try call("upcoming_events", params(("within_days", withinDays)))
    }

    /// Schedules a 1:1 by hand. It lands on the built-in local feed, which no
    /// fetch will ever overwrite; a null `endAt` is an event with no declared
    /// end. Throws when the person does not exist — events always have one —
    /// or when the summary is blank.
    public func createEvent(
        personId: Int64,
        summary: String,
        startAt: Date,
        endAt: Date?
    ) throws -> CalendarEvent {
        try call(
            "create_event",
            params(("person_id", personId), ("summary", summary), ("start_at", startAt), ("end_at", endAt))
        )
    }

    /// Changes an event's person and/or effective times. A null field means
    /// "leave it as it stands" — including `personId`, which null never
    /// clears, only sets. Times written here are *overrides*: the next fetch
    /// of a feed never snaps back what a person corrected. A provided `endAt`
    /// replaces the stored end; this wire has no way to say "clear the end".
    public func editEvent(
        id: Int64,
        personId: Int64?,
        startAt: Date?,
        endAt: Date?
    ) throws -> CalendarEvent {
        try call(
            "edit_event",
            params(("id", id), ("person_id", personId), ("start_at", startAt), ("end_at", endAt))
        )
    }

    /// Every event whose effective start lies in the half-open window
    /// `[start, end)`, soonest first — one read for a month grid. Throws on
    /// an inverted or empty window rather than answering with an empty month.
    public func eventsBetween(start: Date, end: Date) throws -> [CalendarEvent] {
        try call("events_between", params(("start", start), ("end", end)))
    }

    /// The series as a whole: one cadence, one start day, one hour. The
    /// person's cadence fields are the series, so this writes all of them; a
    /// `.none` cadence takes the day and the hour with it.
    public func setPersonSeries(
        personId: Int64,
        cadence: Cadence,
        startDate: CalendarDay,
        seriesTime: String
    ) throws -> Person {
        try call(
            "set_person_series",
            params(
                ("person_id", personId), ("cadence", cadence),
                ("start_date", startDate), ("series_time", seriesTime)
            )
        )
    }

    /// Cancel one occurrence: the day is marked and the generation leaves it
    /// out; nothing stored is touched. Idempotent.
    public func skipOccurrence(personId: Int64, date: CalendarDay) throws {
        try callVoid("skip_occurrence", params(("person_id", personId), ("date", date)))
    }

    /// Reschedule one occurrence: the old day is skipped and a single
    /// hand-scheduled 1:1 stands in on the new day, at the series' hour.
    public func moveOccurrence(
        personId: Int64,
        fromDate: CalendarDay,
        toDate: CalendarDay
    ) throws -> CalendarEvent {
        try call(
            "move_occurrence",
            params(
                ("person_id", personId), ("from_date", fromDate), ("to_date", toDate)
            )
        )
    }

    /// Cancel a hand-scheduled 1:1. A feed's row is refused (cancel it in its
    /// calendar); an occurrence is refused (skip the day or edit the series).
    public func deleteEvent(id: Int64) throws {
        try callVoid("delete_event", params(("id", id)))
    }

    public func search(query: String, limit: Int64) throws -> SearchResults {
        try call("search", params(("query", query), ("limit", limit)))
    }

    /// Who is owed a 1:1 as of `today`, the due queue's source.
    public func dueReport(today: CalendarDay) throws -> [DueEntry] {
        try call("due_report", params(("today", today)))
    }

    // MARK: - Backup and restore

    /// The whole database as JSON text, so the UI can hand the string to a native
    /// save panel rather than having the core touch the filesystem.
    public func exportJson() throws -> String {
        try call("export_json")
    }

    /// The saved 1:1s as an Excel workbook — one sheet per person, one row per
    /// 1:1 — as the file's bytes, so the UI can hand them to a save panel the
    /// way it hands the backup its text. `timezone` is the caller's IANA zone
    /// identifier (the core stores UTC and has no local zone of its own); the
    /// app sends `TimeZone.current.identifier`. `from`/`to` are the optional
    /// local-day range — absent or nil means everything, as before. The wire
    /// carries the bytes base64-encoded in a plain string, and a reply that is
    /// not valid base64 is the contract broken, not a state the UI can show.
    public func exportMeetingsXlsx(
        timezone: String, from: CalendarDay? = nil, to: CalendarDay? = nil
    ) throws -> Data {
        let base64Text: String = try call(
            "export_meetings_xlsx", params(("timezone", timezone), ("from", from), ("to", to))
        )
        guard let data = Data(base64Encoded: base64Text) else {
            throw TomError(message: "The export could not be read")
        }
        return data
    }

    /// Reads a backup's shape and counts with nothing written anywhere, so the
    /// user is never asked to confirm a restore that cannot happen — a malformed
    /// or unreadable file throws here, before any dialog.
    public func checkRestoreJson(text: String) throws -> RestorePreview {
        try call("check_restore_json", params(("text", text)))
    }

    public func currentCounts() throws -> TableCounts {
        try call("current_counts")
    }

    /// Either the database becomes what the file says, or it stays exactly as it
    /// was. What it was is written to a copy beside the database first, so the
    /// swap can be undone once.
    public func restoreJson(text: String) throws -> RestoreReport {
        try call("restore_json", params(("text", text)))
    }

    /// The one copy an earlier restore left to undo itself, or nil. Not a failure
    /// when absent: the answer is simply "no file".
    public func restoreBackupPath() throws -> String? {
        try callOptional("restore_backup_path")
    }

    /// Recovery: restore the store at `path` from its latest auto backup.
    /// The caller reopens the store afterwards via `Bridge.open`.
    public func recoverFromBackup(path: String) throws {
        try callVoid("recover_from_backup", params(("path", path)))
    }

    /// Recovery: delete the store at `path` and open a fresh empty one.
    /// The caller reopens the store afterwards via `Bridge.open`.
    public func initializeNewDatabase(path: String) throws {
        try callVoid("initialize_new_database", params(("path", path)))
    }
}
