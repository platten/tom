//! The request half of the C ABI: one JSON-in, JSON-out call that reaches
//! every `Service` method, forwarded straight through. A `Request` enum
//! covers the same surface method-for-method; `open_in_memory`/`open_file`
//! are absent because those belong to `tom_open`, not to a request.
//!
//! Wire conventions — the Swift side mirrors these exactly, and the fixtures
//! in `tests/fixtures` pin them:
//!
//! - Request: `{"method":"create_person","params":{"draft":{…}}}`. Method
//!   names and parameter fields are the snake_case Rust names. `params` is
//!   always present — `{}` when the method takes no parameters. (Chosen over
//!   "omit it": serde's adjacently-tagged enum wants fieldless variants to
//!   *omit* `params` and struct variants to *carry* a map, and one always
//!   present is the simpler rule for both sides to hold to.)
//! - Envelope: success `{"ok": …}`, failure `{"err": "one sentence"}`. The
//!   error message is `TomError`'s Display text — written to be shown to the
//!   user, not to be parsed by anyone.
//! - Optional response fields always serialize, as `null` when absent.
//!   Deliberate: Swift's `decodeIfPresent` reads a missing key and a `null`
//!   alike and serde reads `null` back into `Option`, so explicit nulls cost
//!   nothing, while `skip_serializing_if` would make a response's *key set*
//!   depend on its data — a worse contract for a decoder to hold still.
//!   Optional *request* fields accept both shapes (serde's `Option` reads
//!   null or missing; `#[serde(default)]` covers the missing case).
//! - Enums serialize as the same lowercase strings `as_str` writes ("weekly",
//!   "open", "url"). Dates are "YYYY-MM-DD"; timestamps are ISO-8601 UTC with
//!   fractional seconds present only when nonzero (chrono's serde default),
//!   so readers must accept both `…:14:30Z` and `…:14:30.5Z`.

use base64::Engine;
use chrono::{DateTime, NaiveDate, Utc};
use serde::Serialize;
use serde_json::{Value, json};

use tom_core::domain::{Cadence, FeedSourceKind, Meeting};
use tom_core::error::{Result, TomError};
use tom_core::schema::SchemaField;
use tom_core::service::{ImportReport, MeetingDraft, PersonDraft, Service};

/// One feed's result from `sync_feed`; owned here rather than in core because
/// it is a wire type, not a domain or service concept.
#[derive(Debug, Serialize)]
pub struct SyncOutcome {
    pub feed_id: i64,
    pub report: ImportReport,
}

/// The request byte cap: the wire is the app's own JSON over C, but the
/// boundary still bounds — a request bigger than the largest legitimate one
/// is refused before parsing, so a stray or hostile buffer cannot spend
/// unbounded memory and CPU on `from_str`. The largest legitimate request
/// is a restore-sized payload: the 32 MiB decoded backup cap
/// (`restore::MAX_BACKUP_BYTES`) escaping into JSON at the control-character
/// worst case — each byte becomes `\u00XX`, six characters — is ~192 MiB,
/// and the undo snapshot rides this same door. 256 MiB is that arithmetic
/// (32 MiB × 6 + envelope margin) rounded up. The per-payload decoded caps
/// (backup bytes, ICS bytes, row counts) stay the real guards; this
/// pre-parse cap only stops trivially unbounded input.
const MAX_REQUEST_BYTES: usize = 256 * 1024 * 1024;

/// The occurrence-window bound: the reads that compose series occurrences
/// walk the window day by day, so an unbounded `within_days` — or an
/// enormous `[start, end)` span — turns one read into unbounded work, and
/// `now + Duration::days(huge)` is an overflow, not an empty list. The
/// app's own reads are small (two weeks on the feeds screen, one month on
/// the grid); a year is past anything legitimate by an order of magnitude.
const MAX_WINDOW_DAYS: i64 = 366;

/// Every callable method, tagged by its snake_case wire name. Struct fields
/// are the parameters; `#[serde(default)]` marks the optional ones.
#[derive(Debug, serde::Deserialize)]
#[serde(tag = "method", content = "params", rename_all = "snake_case")]
pub enum Request {
    // People ----------------------------------------------------------------
    CreatePerson {
        draft: PersonDraft,
    },
    UpdatePerson {
        id: i64,
        draft: PersonDraft,
    },
    GetPerson {
        id: i64,
    },
    ListPeople {
        include_archived: bool,
    },
    FindPersonByName {
        name: String,
    },
    SetPersonArchived {
        id: i64,
        archived: bool,
    },
    /// The series as a whole: one cadence, one start day, one hour. The
    /// person's cadence fields are the series, so this writes all of them —
    /// a `none` cadence takes the day and the hour with it.
    SetPersonSeries {
        person_id: i64,
        cadence: Cadence,
        start_date: NaiveDate,
        series_time: String,
    },

    // Meetings ----------------------------------------------------------------
    CreateMeeting {
        draft: MeetingDraft,
    },
    GetMeeting {
        id: i64,
    },
    UpdateMeeting {
        meeting: Meeting,
    },
    DeleteMeeting {
        id: i64,
    },
    ListMeetings {
        person_id: i64,
        offset: i64,
        limit: i64,
    },
    ListRecentMeetings {
        limit: i64,
    },
    LastMeetingDate {
        person_id: i64,
    },
    /// The 1:1 note fields' schema — the fields the record form builds a new
    /// meeting from, plus the warning when a schema file could not be used.
    GetSchema {},

    // Action items ------------------------------------------------------------
    CreateItem {
        person_id: i64,
        #[serde(default)]
        source_meeting_id: Option<i64>,
        text: String,
    },
    GetItem {
        id: i64,
    },
    ListOpenItems {},
    ListOpenItemsForPerson {
        person_id: i64,
    },
    ListDoneItemsForPerson {
        person_id: i64,
    },
    OpenItemCount {
        person_id: i64,
    },
    CompleteItem {
        id: i64,
    },
    ReopenItem {
        id: i64,
    },
    CarryItem {
        id: i64,
    },
    SetItemPinned {
        id: i64,
        pinned: bool,
    },
    EditItemText {
        id: i64,
        text: String,
    },
    SetItemComment {
        id: i64,
        comment: String,
    },

    // Calendar ----------------------------------------------------------------
    SyncFeed {
        label: String,
        kind: FeedSourceKind,
        source: String,
        ics_text: String,
        #[serde(default)]
        etag: Option<String>,
    },
    /// Sync fetched ICS into an *existing* feed, by id — the refresh path's
    /// door. A feed that is gone answers not-found: stale bytes never
    /// resurrect it, which the by-source upsert above would.
    SyncFeedInto {
        feed_id: i64,
        ics_text: String,
        #[serde(default)]
        etag: Option<String>,
    },
    ListFeeds {},
    /// The *sources* of the paused feeds: URL feeds a restore installed with
    /// the backup's contents, not with this machine's user — nothing has
    /// asked to fetch them yet. Only a successful sync of a feed lifts its
    /// pause, and a sync is the user approving the destination (the manual
    /// fetch or the pasted ICS; `sync_feed` by source and `sync_feed_into`
    /// by id both lift). Scheduled and automatic callers must skip every
    /// feed whose source appears here before fetching — the sync that lifts
    /// the pause is the approval path that lets a feed fetch on its own
    /// again. File feeds have nothing to fetch and are never paused.
    ListPausedFeeds {},
    MarkFeedChecked {
        id: i64,
        at: DateTime<Utc>,
    },
    GetFeed {
        id: i64,
    },
    FeedRefreshMinutes {},
    SetFeedRefreshMinutes {
        #[serde(default)]
        minutes: Option<i64>,
    },
    /// The user's own email address (the recap's CC), or null when nobody has
    /// chosen one. A settings read — like the interval, outside the JSON
    /// backup.
    UserEmail {},
    SetUserEmail {
        #[serde(default)]
        email: Option<String>,
    },
    /// The chosen Obsidian vault folder, or null when nobody has chosen one —
    /// TOM's 1:1 markdown export stays off until a folder is picked. A
    /// settings read — like the address, outside the JSON backup.
    ObsidianFolder {},
    SetObsidianFolder {
        #[serde(default)]
        folder: Option<String>,
    },
    NextEventForPerson {
        person_id: i64,
    },
    /// The stored row only — the person's composed series never counts as a
    /// booking, so this is the read the due queue's severity stands on.
    NextBookedEventForPerson {
        person_id: i64,
    },
    UpcomingEvents {
        within_days: i64,
    },
    /// Schedule a 1:1 by hand; lands on the built-in local feed (core
    /// `Service::create_event`). `end_at` may be null — a manual event with
    /// no declared end.
    CreateEvent {
        person_id: i64,
        summary: String,
        start_at: DateTime<Utc>,
        #[serde(default)]
        end_at: Option<DateTime<Utc>>,
    },
    /// Change an event's person and/or effective times. A null field means
    /// "leave as it stands" — including `person_id`, which null never clears,
    /// only sets (an event can gain a person here, never lose one). A
    /// provided `end_at` replaces the stored end: this wire has no way to say
    /// "clear the end", and that is accepted.
    EditEvent {
        id: i64,
        #[serde(default)]
        person_id: Option<i64>,
        #[serde(default)]
        start_at: Option<DateTime<Utc>>,
        #[serde(default)]
        end_at: Option<DateTime<Utc>>,
    },
    /// Every event whose effective start lies in the half-open window
    /// `[start, end)`, soonest first — one read for a month grid.
    EventsBetween {
        start: DateTime<Utc>,
        end: DateTime<Utc>,
    },
    /// Cancel one occurrence of a series: the day is marked, the generation
    /// leaves it out, and nothing stored is touched.
    SkipOccurrence {
        person_id: i64,
        date: NaiveDate,
    },
    /// Reschedule one occurrence: the old day is skipped and a single
    /// hand-scheduled 1:1 stands in on the new day, at the series' hour.
    MoveOccurrence {
        person_id: i64,
        from_date: NaiveDate,
        to_date: NaiveDate,
    },
    /// Cancel a hand-scheduled 1:1. A feed's row is refused (cancel it in
    /// its calendar); an occurrence is refused (skip the day or edit the
    /// series).
    DeleteEvent {
        id: i64,
    },

    // Search ------------------------------------------------------------------
    Search {
        query: String,
        limit: i64,
    },

    // Due report --------------------------------------------------------------
    DueReport {
        today: NaiveDate,
    },

    // Backup ------------------------------------------------------------------
    ExportJson {},
    /// The saved 1:1s as an Excel workbook, one sheet per person. The bytes
    /// ride base64-encoded so the wire stays JSON-with-text-only; the
    /// timezone names the local zone the caller's clock runs on (the core
    /// stores UTC and has none of its own). `from`/`to` are the optional
    /// local-day range (`"YYYY-MM-DD"`); absent or null means everything.
    ExportMeetingsXlsx {
        timezone: String,
        #[serde(default)]
        from: Option<NaiveDate>,
        #[serde(default)]
        to: Option<NaiveDate>,
    },
    CheckRestoreJson {
        text: String,
    },
    CurrentCounts {},
    RestoreJson {
        text: String,
    },
    RestoreBackupPath {},
    /// Recovery: restore the store at `path` from its latest auto backup.
    /// Returns a fresh handle for the recovered store (the caller closes
    /// the old one first). Implemented as a dispatch-level open because
    /// `Service::open_file` already recovers; this variant exists so the
    /// recovery screen can retry without a second `tom_open` round trip
    /// through Swift's `openTom`.
    RecoverFromBackup { path: String },
    /// Recovery: delete the store at `path` and open a fresh empty one.
    InitializeNewDatabase { path: String },
}

/// A finished call: which envelope, and its serialized bytes. The C shim
/// writes `json` and returns `ok` as the status code; nothing prefixes or
/// re-reads the string to decide.
pub struct Outcome {
    pub ok: bool,
    pub json: String,
}

impl Outcome {
    /// A refusal: `ok: false` carrying the `err` envelope for that sentence.
    /// Every refusal on the FFI surface is built here — dispatch's own, and
    /// the four `tom_call` builds from before the request ever reaches
    /// dispatch — so the envelope's shape is spoken in one place.
    pub(crate) fn err(message: &str) -> Self {
        Self { ok: false, json: err_json(message) }
    }
}

/// Parse `request_json` and run it. Never fails at the envelope level: a
/// malformed request, an unknown method, or a service error all come back as
/// an `err` envelope carrying the one-sentence message.
pub fn dispatch(service: &Service, request_json: &str) -> Outcome {
    // The cap runs before the parse: an oversized request is refused without
    // spending work on it.
    if request_json.len() > MAX_REQUEST_BYTES {
        return Outcome::err(&format!(
            "request is too large to process (over {MAX_REQUEST_BYTES} bytes)"
        ));
    }
    let result = serde_json::from_str::<Request>(request_json)
        .map_err(|e| format!("malformed request: {e}"))
        .and_then(|request| call(service, request).map_err(|e| e.to_string()));
    match result {
        Ok(value) => Outcome {
            ok: true,
            json: json!({ "ok": value }).to_string(),
        },
        Err(message) => Outcome::err(&message),
    }
}

/// The `{"err": …}` envelope. Serialization escapes the message, so a quote
/// or newline inside an error sentence cannot break the envelope itself —
/// which is also why a panic message goes through here.
fn err_json(message: &str) -> String {
    json!({ "err": message }).to_string()
}

/// A service result as envelope payload. The `?` inside lifts a
/// `serde_json::Error` into `TomError` (its `#[from]` arm); serialization of
/// these plain structs cannot actually fail, but the shape keeps every arm
/// honest without a `panic` on serialization error.
fn wire<T: Serialize>(value: T) -> Result<Value> {
    Ok(serde_json::to_value(value)?)
}

/// `get_schema`'s answer: the schema's fields — key, label, email, and no
/// value, which belongs to a meeting's frozen snapshot — plus the warning the
/// app shows when a schema file exists but could not be used. The warning is
/// omitted when absent, so a healthy schema answers `{fields: …}` alone.
#[derive(serde::Serialize)]
struct SchemaReply {
    fields: Vec<SchemaField>,
    #[serde(skip_serializing_if = "Option::is_none")]
    warning: Option<String>,
}

/// Every callable method, one match arm each, in the order `Request` declares
/// them. Results serialize straight into the envelope; `()` becomes JSON `null`.
fn call(service: &Service, request: Request) -> Result<Value> {
    // Recovery opens a different store than the one dispatch was given;
    // handle those two before the shared-service match.
    match &request {
        Request::RecoverFromBackup { path } => {
            let _ = service;
            Service::recover_from_backup(std::path::Path::new(path))?;
            return Ok(json!({ "recovered": true }));
        }
        Request::InitializeNewDatabase { path } => {
            let _ = service;
            Service::initialize_new(std::path::Path::new(path))?;
            return Ok(json!({ "initialized": true }));
        }
        _ => {}
    }
    use Request::*;
    match request {
        CreatePerson { draft } => wire(service.create_person(&draft)?),
        UpdatePerson { id, draft } => wire(service.update_person(id, &draft)?),
        GetPerson { id } => wire(service.get_person(id)?),
        ListPeople { include_archived } => wire(service.list_people(include_archived)?),
        FindPersonByName { name } => wire(service.find_person_by_name(&name)?),
        SetPersonArchived { id, archived } => {
            service.set_person_archived(id, archived)?;
            Ok(Value::Null)
        }
        SetPersonSeries {
            person_id,
            cadence,
            start_date,
            series_time,
        } => wire(
            service.set_person_series(person_id, cadence, start_date, series_time)?,
        ),

        CreateMeeting { draft } => wire(service.create_meeting(&draft)?),
        GetMeeting { id } => wire(service.get_meeting(id)?),
        UpdateMeeting { meeting } => wire(service.update_meeting(&meeting)?),
        DeleteMeeting { id } => {
            service.delete_meeting(id)?;
            Ok(Value::Null)
        }
        ListMeetings {
            person_id,
            offset,
            limit,
        } => wire(service.list_meetings(person_id, offset, limit)?),
        ListRecentMeetings { limit } => wire(service.list_recent_meetings(limit)?),
        LastMeetingDate { person_id } => wire(service.last_meeting_date(person_id)?),
        GetSchema {} => {
            let (schema, warning) = service.schema();
            wire(SchemaReply {
                fields: schema.fields,
                warning,
            })
        }

        CreateItem {
            person_id,
            source_meeting_id,
            text,
        } => wire(service.create_item(person_id, source_meeting_id, &text)?),
        GetItem { id } => wire(service.get_item(id)?),
        ListOpenItems {} => wire(service.list_open_items()?),
        ListOpenItemsForPerson { person_id } => {
            wire(service.list_open_items_for_person(person_id)?)
        }
        ListDoneItemsForPerson { person_id } => {
            wire(service.list_done_items_for_person(person_id)?)
        }
        OpenItemCount { person_id } => wire(service.open_item_count(person_id)?),
        CompleteItem { id } => wire(service.complete_item(id)?),
        ReopenItem { id } => wire(service.reopen_item(id)?),
        CarryItem { id } => wire(service.carry_item(id)?),
        SetItemPinned { id, pinned } => wire(service.set_item_pinned(id, pinned)?),
        EditItemText { id, text } => wire(service.edit_item_text(id, &text)?),
        SetItemComment { id, comment } => wire(service.set_item_comment(id, &comment)?),

        SyncFeed {
            label,
            kind,
            source,
            ics_text,
            etag,
        } => {
            let (feed_id, report) =
                service.sync_feed(&label, kind, &source, &ics_text, etag.as_deref())?;
            wire(SyncOutcome { feed_id, report })
        }
        SyncFeedInto {
            feed_id,
            ics_text,
            etag,
        } => wire(service.sync_feed_into(feed_id, &ics_text, etag.as_deref())?),
        ListFeeds {} => wire(service.list_feeds()?),
        ListPausedFeeds {} => wire(service.paused_feed_sources()?),
        MarkFeedChecked { id, at } => {
            service.mark_feed_checked(id, at)?;
            Ok(Value::Null)
        }
        GetFeed { id } => wire(service.get_feed(id)?),
        FeedRefreshMinutes {} => wire(service.feed_refresh_minutes()?),
        SetFeedRefreshMinutes { minutes } => {
            service.set_feed_refresh_minutes(minutes)?;
            Ok(Value::Null)
        }
        UserEmail {} => wire(service.user_email()?),
        SetUserEmail { email } => {
            service.set_user_email(email.as_deref())?;
            Ok(Value::Null)
        }
        ObsidianFolder {} => wire(service.obsidian_folder()?),
        SetObsidianFolder { folder } => {
            service.set_obsidian_folder(folder.as_deref())?;
            Ok(Value::Null)
        }
        NextEventForPerson { person_id } => wire(service.next_event_for_person(person_id)?),
        NextBookedEventForPerson { person_id } => {
            wire(service.next_booked_event_for_person(person_id)?)
        }
        UpcomingEvents { within_days } => {
            if !(0..=MAX_WINDOW_DAYS).contains(&within_days) {
                return Err(TomError::Validation(format!(
                    "within_days must be between 0 and {MAX_WINDOW_DAYS}"
                )));
            }
            wire(service.upcoming_events(within_days)?)
        }
        CreateEvent {
            person_id,
            summary,
            start_at,
            end_at,
        } => wire(service.create_event(person_id, &summary, start_at, end_at)?),
        EditEvent {
            id,
            person_id,
            start_at,
            end_at,
        } => wire(service.edit_event(id, person_id, start_at, end_at)?),
        EventsBetween { start, end } => {
            // The bound runs before the service: an enormous span would
            // otherwise walk every day of it composing occurrences.
            if end - start > chrono::Duration::days(MAX_WINDOW_DAYS) {
                return Err(TomError::Validation(format!(
                    "the window is longer than {MAX_WINDOW_DAYS} days"
                )));
            }
            wire(service.events_between(start, end)?)
        }
        SkipOccurrence { person_id, date } => {
            service.skip_occurrence(person_id, date)?;
            Ok(Value::Null)
        }
        MoveOccurrence {
            person_id,
            from_date,
            to_date,
        } => wire(service.move_occurrence(person_id, from_date, to_date)?),
        DeleteEvent { id } => {
            service.delete_event(id)?;
            Ok(Value::Null)
        }

        Search { query, limit } => wire(service.search(&query, limit)?),

        DueReport { today } => wire(service.due_report(today)?),

        ExportJson {} => wire(service.export_json()?),
        ExportMeetingsXlsx {
            timezone,
            from,
            to,
        } => wire(
            base64::engine::general_purpose::STANDARD
                .encode(service.export_meetings_xlsx(&timezone, from, to)?),
        ),
        CheckRestoreJson { text } => wire(service.check_restore_json(&text)?),
        CurrentCounts {} => wire(service.current_counts()?),
        RestoreJson { text } => wire(service.restore_json(&text)?),
        // Not a `Result`: the answer is simply "no file", and "no file" is a
        // fact the home screen reads on every refresh, not an error.
        RestoreBackupPath {} => Ok(json!(service.restore_backup_path())),
        RecoverFromBackup { .. } | InitializeNewDatabase { .. } => {
            unreachable!("recovery variants handled before the match")
        }
    }
}

#[cfg(test)]
mod tests {
    use super::MAX_REQUEST_BYTES;

    #[test]
    fn the_pre_parse_cap_leaves_room_for_an_escaped_backup() {
        // Pin the arithmetic the cap exists for: a 32 MiB decoded backup
        // (the restore cap) escaping into JSON at the control-character
        // worst case — six characters per byte — still fits inside the
        // request, with envelope margin. Pinned as a constant, not
        // allocated: the cap bounds allocation, it is not one to allocate
        // against.
        const DECODED_BACKUP_CAP: usize = 32 * 1024 * 1024;
        assert_eq!(MAX_REQUEST_BYTES, 256 * 1024 * 1024);
        assert!(MAX_REQUEST_BYTES >= DECODED_BACKUP_CAP * 6 + 1024 * 1024);
    }
}
