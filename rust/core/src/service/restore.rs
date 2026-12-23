//! Reading a JSON backup back into a database — the counterpart to
//! `Service::export_json`.
//!
//! Restore *replaces*, it does not merge. An export is a snapshot of a whole
//! database, so a row the file does not mention is a row the user had deleted,
//! and merging by id would quietly resurrect it. That makes restoring
//! destructive, which is why it arrives as two calls: [`parse`] reports what a
//! file holds without writing a byte, and [`apply`] — after the UI has put those
//! counts beside the live database's — does the swap inside one transaction. A
//! file that fails anywhere in here leaves the database exactly as it was.
//!
//! Reading is strict: `deny_unknown_fields`, all five tables required, every
//! enum and timestamp parsed with the same wire formats `export_json` wrote. A
//! truncated, hand-edited or future-version file should fail here with a
//! sentence, not restore half of itself; requiring the tables rather than
//! defaulting them to empty is deliberate, since a section missing from a
//! hand-edited file would otherwise read as "delete everything in it".

use std::collections::HashSet;
use std::str::FromStr;

use chrono::{Datelike, NaiveDate};
use nitrite::collection::Document;
use nitrite::filter::all as filter_all;
use serde::{Deserialize, Serialize};

use crate::db::Store;
use crate::domain::{
    fmt_date, parse_date, parse_dt, ActionItem, CalendarEvent, CalendarFeed, Cadence, EventKind,
    FeedSourceKind, ItemStatus, Meeting, MeetingField, Person,
};
use crate::error::{Result, TomError};
use crate::repository::{self, MAX_ROW_ID, calendar, items, meetings, people, settings, TableCounts};

/// The backup format this build understands. `export_json` stamps it, so one
/// number governs both directions.
pub const BACKUP_VERSION: i64 = 1;

/// Caps on what a backup file may ask the database to hold. A real backup is
/// kilobytes to low megabytes — a 1:1 tracker's whole history — so the byte
/// cap bounds the file before anything is parsed, the row caps bound what the
/// parsed rows may materialize into (a cheap row is how a file under the byte
/// cap still becomes a million documents), and the field cap bounds one
/// meeting's frozen snapshot, which is the schema's fields rather than a
/// flood. Every refusal names the file's table and row, the same sentences
/// the rest of the check gives.
const MAX_BACKUP_BYTES: usize = 32 * 1024 * 1024;
const MAX_BACKUP_ROWS: usize = 250_000;
const MAX_MEETING_FIELDS: usize = 64;

/// The supported year range for a cadence anchor. Occurrence generation walks
/// forward from the anchor in weekly-or-slower steps, and the due queue reads
/// every slot it walks: an anchor centuries or millennia in the past turns
/// every read into a walk of hundreds of thousands of missed slots. 1970
/// keeps that walk at a few thousand steps for any real series; 9999 is the
/// four-digit year the app's date wire format names.
const MIN_ANCHOR_YEAR: i32 = 1970;
const MAX_ANCHOR_YEAR: i32 = 9999;

/// A backup's contents as reported *before* anything is written.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct RestorePreview {
    /// When the backup was taken, as its export stamped it — `None` only for a
    /// hand-written file that left the field out.
    pub exported_at: Option<String>,
    /// What restoring would write.
    pub counts: TableCounts,
}

// ---------------------------------------------------------------------------
// Reading
// ---------------------------------------------------------------------------

/// Shapes the document in, field for field, as `export_json` wrote it out.
/// Timestamps and dates stay wire strings here on purpose: `domain`'s parsers
/// own those formats, and this reads them with the same code as everywhere else.
#[derive(Debug, Deserialize)]
#[serde(deny_unknown_fields)]
struct Doc {
    version: i64,
    #[serde(default)]
    exported_at: Option<String>,
    people: Vec<PersonRow>,
    meetings: Vec<MeetingRow>,
    action_items: Vec<ItemRow>,
    calendar_feeds: Vec<FeedRow>,
    calendar_events: Vec<EventRow>,
    /// A version-1 file has no such key: nothing was ever skipped, and
    /// `#[serde(default)]` says so without the file having to.
    #[serde(default)]
    skipped_dates: Vec<SkipRow>,
}

#[derive(Debug, Deserialize)]
#[serde(deny_unknown_fields)]
struct SkipRow {
    person_id: i64,
    date: String,
}

#[derive(Debug, Deserialize)]
#[serde(deny_unknown_fields)]
struct PersonRow {
    id: i64,
    name: String,
    email: Option<String>,
    team: Option<String>,
    cadence: String,
    cadence_anchor: Option<String>,
    /// A version-1 file has no such field: the series' hour then reads as the
    /// default, exactly as a NULL column does, so old files restore untouched.
    #[serde(default)]
    series_time: Option<String>,
    color_seed: i64,
    notes: String,
    is_archived: bool,
    created_at: String,
    updated_at: String,
}

#[derive(Debug, Deserialize)]
#[serde(deny_unknown_fields)]
struct MeetingRow {
    id: i64,
    person_id: i64,
    occurred_at: String,
    duration_min: Option<i64>,
    channel: Option<String>,
    summary: String,
    /// A row this build wrote carries the frozen field snapshot — the key,
    /// label, email flag and value of every field the meeting was recorded
    /// with, restored exactly as it stands. A row an older build wrote
    /// carries the four fixed `*_md` columns instead; both shapes restore,
    /// and the legacy one gets the default four-field snapshot — the same
    /// one the legacy SQLite import gives — with the old columns' values.
    #[serde(default)]
    fields: Option<Vec<FieldRow>>,
    /// A version-1 file calls Other Notes `notes_md` and holds none of the
    /// three columns that arrived later: the alias reads the old key into the
    /// renamed one, and `default` lets the rest arrive empty.
    #[serde(default, alias = "notes_md")]
    other_notes_md: Option<String>,
    #[serde(default)]
    roses_md: Option<String>,
    #[serde(default)]
    thorns_md: Option<String>,
    #[serde(default)]
    help_needed_md: Option<String>,
    created_at: String,
    updated_at: String,
}

/// One field of a meeting's frozen snapshot, as a backup file stores it.
#[derive(Debug, Deserialize)]
#[serde(deny_unknown_fields)]
struct FieldRow {
    key: String,
    label: String,
    /// Privacy is opt-in, and a hand-edited file that leaves the flag out
    /// gets the same answer the schema file gives: not emailable.
    #[serde(default)]
    email: bool,
    value: String,
}

#[derive(Debug, Deserialize)]
#[serde(deny_unknown_fields)]
struct ItemRow {
    id: i64,
    person_id: i64,
    source_meeting_id: Option<i64>,
    text: String,
    status: String,
    // `Option` without `#[serde(default)]` still reads missing as `None`,
    // which is what lets a pre-note backup (no `comment` key at all) restore.
    comment: Option<String>,
    carried_from_id: Option<i64>,
    carry_count: i64,
    pinned: bool,
    done_at: Option<String>,
    created_at: String,
    updated_at: String,
}

#[derive(Debug, Deserialize)]
#[serde(deny_unknown_fields)]
struct FeedRow {
    id: i64,
    label: String,
    source_kind: String,
    source: String,
    etag: Option<String>,
    last_sync_at: Option<String>,
}

#[derive(Debug, Deserialize)]
#[serde(deny_unknown_fields)]
struct EventRow {
    id: i64,
    feed_id: i64,
    uid: String,
    person_id: Option<i64>,
    summary: String,
    attendees: Vec<String>,
    start_at: String,
    end_at: Option<String>,
}

/// A backup, decoded: rows as domain values, so writing them reuses the
/// repository's own formatting rather than a second copy of it.
pub(crate) struct Backup {
    pub exported_at: Option<String>,
    pub people: Vec<Person>,
    pub meetings: Vec<Meeting>,
    pub items: Vec<ActionItem>,
    pub feeds: Vec<CalendarFeed>,
    pub events: Vec<CalendarEvent>,
    pub skips: Vec<(i64, NaiveDate)>,
}

impl Backup {
    fn counts(&self) -> TableCounts {
        TableCounts {
            people: self.people.len() as i64,
            meetings: self.meetings.len() as i64,
            action_items: self.items.len() as i64,
            calendar_feeds: self.feeds.len() as i64,
            calendar_events: self.events.len() as i64,
        }
    }

    /// `pub(crate)` because the caller is the parent module: `Service` is the
    /// only thing allowed to hand a preview out.
    pub(crate) fn preview(&self) -> RestorePreview {
        RestorePreview { exported_at: self.exported_at.clone(), counts: self.counts() }
    }
}

/// Where a complaint came from: JSON position, since that is what someone
/// reading the file can find.
fn at(table: &str, index: usize, error: TomError) -> TomError {
    TomError::Restore(format!("{table}[{index}]: {error}"))
}

/// Turns one table's JSON rows into domain rows through `f`, tagging every
/// refusal with the table and JSON position it came from. Rows are mapped in
/// file order and the first refusal wins — the same first-bad-row sentence the
/// five hand-rolled loops this replaces each spelled out.
fn map_rows<T, U, F>(table: &str, rows: Vec<T>, mut f: F) -> Result<Vec<U>>
where
    F: FnMut(T) -> Result<U>,
{
    rows.into_iter()
        .enumerate()
        .map(|(i, row)| f(row).map_err(|e| at(table, i, e)))
        .collect()
}

/// Reads and checks a backup without touching a database.
pub(crate) fn parse(text: &str) -> Result<Backup> {
    // The byte cap is checked before anything is parsed: the file's size is
    // the first thing a hostile file spends.
    if text.len() > MAX_BACKUP_BYTES {
        return Err(TomError::Restore(format!(
            "this backup is too large to read (over {MAX_BACKUP_BYTES} bytes)"
        )));
    }
    let doc: Doc = serde_json::from_str(text)
        .map_err(|e| TomError::Restore(format!("this file is not a readable TOM backup: {e}")))?;
    if doc.version != BACKUP_VERSION {
        return Err(TomError::Restore(format!(
            "this backup is version {}, and this build only understands version {BACKUP_VERSION}",
            doc.version
        )));
    }
    // The row and field caps run after the JSON shape is known and before any
    // row becomes a domain value — the materialization the caps exist to bound.
    check_caps(&doc)?;

    let backup = Backup {
        exported_at: doc.exported_at,
        people: map_rows("people", doc.people, |r| r.into_person())?,
        meetings: map_rows("meetings", doc.meetings, |r| r.into_meeting())?,
        items: map_rows("action_items", doc.action_items, |r| r.into_item())?,
        feeds: map_rows("calendar_feeds", doc.calendar_feeds, |r| r.into_feed())?,
        events: map_rows("calendar_events", doc.calendar_events, |r| r.into_event())?,
        skips: map_rows("skipped_dates", doc.skipped_dates, SkipRow::into_skip)?,
    };
    backup.check()?;
    Ok(backup)
}

/// The row and field caps, checked before any row is materialized into a
/// domain value: a table's rows become domain rows with parsed dates and
/// owned strings, and a million cheap rows are a million of those even under
/// the byte cap.
fn check_caps(doc: &Doc) -> Result<()> {
    for (table, rows) in [
        ("people", doc.people.len()),
        ("meetings", doc.meetings.len()),
        ("action_items", doc.action_items.len()),
        ("calendar_feeds", doc.calendar_feeds.len()),
        ("calendar_events", doc.calendar_events.len()),
        ("skipped_dates", doc.skipped_dates.len()),
    ] {
        if rows > MAX_BACKUP_ROWS {
            return Err(TomError::Restore(format!(
                "{table} has {rows} rows — a backup may hold at most {MAX_BACKUP_ROWS}"
            )));
        }
    }
    // A meeting's frozen snapshot is the schema's fields, in display order —
    // a handful, not a flood.
    for (i, m) in doc.meetings.iter().enumerate() {
        if let Some(fields) = &m.fields
            && fields.len() > MAX_MEETING_FIELDS
        {
            return Err(TomError::Restore(format!(
                "meetings[{i}]: a meeting carries {} note fields — at most {MAX_MEETING_FIELDS}",
                fields.len()
            )));
        }
    }
    Ok(())
}

impl PersonRow {
    fn into_person(self) -> Result<Person> {
        // The anchor's supported range is checked here, where the file's row
        // is still named: an anchor outside it turns every series read into a
        // walk of historic slots (see the constant's why-comment).
        let anchor = self.cadence_anchor.as_deref().map(parse_date).transpose()?;
        if let Some(a) = anchor
            && !(MIN_ANCHOR_YEAR..=MAX_ANCHOR_YEAR).contains(&a.year())
        {
            return Err(TomError::Restore(format!(
                "cadence_anchor names year {}, outside the supported range {MIN_ANCHOR_YEAR} to {MAX_ANCHOR_YEAR}",
                a.year()
            )));
        }
        Ok(Person {
            id: self.id,
            name: self.name,
            email: self.email,
            team: self.team,
            cadence: Cadence::from_str(&self.cadence)?,
            cadence_anchor: anchor,
            series_time: people::clean_series_time(self.series_time.as_deref())?,
            color_seed: self.color_seed,
            notes: self.notes,
            is_archived: self.is_archived,
            created_at: parse_dt(&self.created_at)?,
            updated_at: parse_dt(&self.updated_at)?,
        })
    }
}

impl SkipRow {
    fn into_skip(self) -> Result<(i64, NaiveDate)> {
        Ok((self.person_id, parse_date(&self.date)?))
    }
}

impl MeetingRow {
    fn into_meeting(self) -> Result<Meeting> {
        // The snapshot is restored exactly as written — a restore never
        // rewrites the field metadata a meeting was recorded with. Only a
        // row that predates the snapshot gets metadata built for it, and it
        // gets the defaults, because that is the only metadata a
        // four-column row can honestly be given.
        let fields = match self.fields {
            Some(snapshot) => snapshot
                .into_iter()
                .map(|f| MeetingField {
                    key: f.key,
                    label: f.label,
                    email: f.email,
                    value: f.value,
                })
                .collect(),
            None => vec![
                MeetingField {
                    key: "roses".into(),
                    label: "Roses".into(),
                    email: true,
                    value: self.roses_md.unwrap_or_default(),
                },
                MeetingField {
                    key: "thorns".into(),
                    label: "Thorns".into(),
                    email: true,
                    value: self.thorns_md.unwrap_or_default(),
                },
                MeetingField {
                    key: "help_needed".into(),
                    label: "Help Needed".into(),
                    email: true,
                    value: self.help_needed_md.unwrap_or_default(),
                },
                MeetingField {
                    key: "other_notes".into(),
                    label: "Other Notes".into(),
                    email: false,
                    value: self.other_notes_md.unwrap_or_default(),
                },
            ],
        };
        Ok(Meeting {
            id: self.id,
            person_id: self.person_id,
            occurred_at: parse_dt(&self.occurred_at)?,
            duration_min: self.duration_min,
            channel: self.channel,
            summary: self.summary,
            fields,
            created_at: parse_dt(&self.created_at)?,
            updated_at: parse_dt(&self.updated_at)?,
        })
    }
}

impl ItemRow {
    fn into_item(self) -> Result<ActionItem> {
        Ok(ActionItem {
            id: self.id,
            person_id: self.person_id,
            source_meeting_id: self.source_meeting_id,
            text: self.text,
            status: ItemStatus::from_str(&self.status)?,
            comment: self.comment,
            carried_from_id: self.carried_from_id,
            carry_count: self.carry_count,
            pinned: self.pinned,
            done_at: self.done_at.as_deref().map(parse_dt).transpose()?,
            created_at: parse_dt(&self.created_at)?,
            updated_at: parse_dt(&self.updated_at)?,
        })
    }
}

impl FeedRow {
    fn into_feed(self) -> Result<CalendarFeed> {
        Ok(CalendarFeed {
            id: self.id,
            label: self.label,
            source_kind: FeedSourceKind::from_str(&self.source_kind)?,
            source: self.source,
            etag: self.etag,
            last_sync_at: self.last_sync_at.as_deref().map(parse_dt).transpose()?,
            // No `deny_unknown_fields` conflict here, because the format has no
            // such field to read: fetch bookkeeping is not exported at all. The
            // restored feed has never been asked by *this* database.
            last_checked_at: None,
        })
    }
}

impl EventRow {
    fn into_event(self) -> Result<CalendarEvent> {
        Ok(CalendarEvent {
            id: self.id,
            feed_id: self.feed_id,
            uid: self.uid,
            person_id: self.person_id,
            summary: self.summary,
            attendees: self.attendees,
            start_at: parse_dt(&self.start_at)?,
            end_at: self.end_at.as_deref().map(parse_dt).transpose()?,
            // The file carries no kind: a restored row's kind is whatever its
            // feed makes it at read time (the local feed's rows read back as
            // local), so the write path's placeholder is never a lie that
            // survives a read.
            kind: EventKind::Feed,
        })
    }
}

/// Positive, unique ids. The store would accept `0` and duplicates happily, and
/// then a reference in a later row could mean whichever copy it happened to land
/// on — a backup whose ids are ambiguous is not a snapshot of anything.
/// The ids of a table's rows, gathered for `ids` — the plain projection five
/// hand-collected vecs kept repeating.
fn ids_of<T>(rows: &[T], id: impl Fn(&T) -> i64) -> Vec<i64> {
    rows.iter().map(id).collect()
}

fn ids(table: &str, row_ids: &[i64]) -> Result<()> {
    let mut seen = HashSet::with_capacity(row_ids.len());
    for (i, id) in row_ids.iter().enumerate() {
        if *id <= 0 {
            return Err(TomError::Restore(format!(
                "{table}[{i}]: ids come from a database and must be positive, found {id}"
            )));
        }
        // The supported range stops at one below the top of the id space:
        // allocation answers one past the current maximum, so an id at the
        // very top could only ever strand the collection (see `MAX_ROW_ID`).
        if *id > MAX_ROW_ID {
            return Err(TomError::Restore(format!(
                "{table}[{i}]: id {id} is outside the supported range (at most {MAX_ROW_ID})"
            )));
        }
        if !seen.insert(*id) {
            return Err(TomError::Restore(format!("{table}[{i}]: id {id} appears twice")));
        }
    }
    Ok(())
}

impl Backup {
    /// Everything the database would reject later, checked now: id hygiene, the
    /// two keys that must stay unique, references pointing at rows the file does
    /// not contain, and the text the app assumes exists (an avatar reads the
    /// first letter of a name). The store enforces none of this itself, so
    /// reading first is what lets a refusal name the file and the row instead
    /// of surfacing as a write-time failure with a message about nothing.
    fn check(&self) -> Result<()> {
        ids("people", &ids_of(&self.people, |p| p.id))?;
        ids("meetings", &ids_of(&self.meetings, |m| m.id))?;
        ids("action_items", &ids_of(&self.items, |i| i.id))?;
        ids("calendar_feeds", &ids_of(&self.feeds, |f| f.id))?;
        ids("calendar_events", &ids_of(&self.events, |e| e.id))?;

        for (i, p) in self.people.iter().enumerate() {
            if p.name.trim().is_empty() {
                return Err(TomError::Restore(format!("people[{i}]: a person needs a name")));
            }
        }
        for (i, m) in self.meetings.iter().enumerate() {
            if m.duration_min.is_some_and(|d| d < 0) {
                return Err(TomError::Restore(format!("meetings[{i}]: duration cannot be negative")));
            }
        }
        for (i, item) in self.items.iter().enumerate() {
            if item.text.trim().is_empty() {
                return Err(TomError::Restore(format!("action_items[{i}]: an item needs text")));
            }
            if item.carry_count < 0 {
                return Err(TomError::Restore(format!(
                    "action_items[{i}]: carry_count cannot be negative"
                )));
            }
            // The counter's supported range, the same bound the carry door
            // checks: the carry door can *write* the terminal count (an item
            // carried one below it lands exactly there), so a backup holding
            // it is a snapshot of something real and restores — further
            // carries stay blocked by the carry door. Past it the counter is
            // not a snapshot of anything.
            if item.carry_count > items::MAX_CARRY_COUNT {
                return Err(TomError::Restore(format!(
                    "action_items[{i}]: carry_count {} is outside the supported range",
                    item.carry_count
                )));
            }
        }

        // The database's own unique keys, checked here so the message can name
        // the offending row rather than reporting a constraint failure.
        let mut feed_keys = HashSet::with_capacity(self.feeds.len());
        for (i, f) in self.feeds.iter().enumerate() {
            if f.label.trim().is_empty() {
                return Err(TomError::Restore(format!("calendar_feeds[{i}]: a feed needs a label")));
            }
            if f.source.trim().is_empty() {
                return Err(TomError::Restore(format!(
                    "calendar_feeds[{i}]: a feed needs a URL or a file path"
                )));
            }
            if !feed_keys.insert((f.source_kind.as_str(), f.source.as_str())) {
                return Err(TomError::Restore(format!(
                    "calendar_feeds[{i}]: another feed already reads {} {}",
                    f.source_kind.as_str(),
                    f.source
                )));
            }
        }
        let mut event_keys = HashSet::with_capacity(self.events.len());
        for (i, e) in self.events.iter().enumerate() {
            if !event_keys.insert((e.feed_id, e.uid.as_str())) {
                return Err(TomError::Restore(format!(
                    "calendar_events[{i}]: feed {} already holds an event with uid {}",
                    e.feed_id, e.uid
                )));
            }
        }

        let people_ids: HashSet<i64> = self.people.iter().map(|p| p.id).collect();
        let meeting_ids: HashSet<i64> = self.meetings.iter().map(|m| m.id).collect();
        let item_ids: HashSet<i64> = self.items.iter().map(|i| i.id).collect();
        let feed_ids: HashSet<i64> = self.feeds.iter().map(|f| f.id).collect();

        let dangling = |table: &str, index: usize, entity: &str, id: i64| -> TomError {
            TomError::Restore(format!(
                "{table}[{index}] refers to {entity} {id}, which the backup does not contain"
            ))
        };
        for (i, m) in self.meetings.iter().enumerate() {
            if !people_ids.contains(&m.person_id) {
                return Err(dangling("meetings", i, "person", m.person_id));
            }
        }
        for (i, item) in self.items.iter().enumerate() {
            if !people_ids.contains(&item.person_id) {
                return Err(dangling("action_items", i, "person", item.person_id));
            }
            if let Some(id) = item.source_meeting_id
                && !meeting_ids.contains(&id)
            {
                return Err(dangling("action_items", i, "meeting", id));
            }
            if let Some(id) = item.carried_from_id
                && !item_ids.contains(&id)
            {
                return Err(dangling("action_items", i, "the item it was carried from", id));
            }
        }
        for (i, e) in self.events.iter().enumerate() {
            if !feed_ids.contains(&e.feed_id) {
                return Err(dangling("calendar_events", i, "calendar feed", e.feed_id));
            }
            if let Some(id) = e.person_id
                && !people_ids.contains(&id)
            {
                return Err(dangling("calendar_events", i, "person", id));
            }
        }
        for (i, (person_id, _)) in self.skips.iter().enumerate() {
            if !people_ids.contains(person_id) {
                return Err(dangling("skipped_dates", i, "person", *person_id));
            }
        }
        Ok(())
    }
}

// ---------------------------------------------------------------------------
// Writing
// ---------------------------------------------------------------------------

/// Replaces the database with a backup, in one transaction: either every row is
/// the file's, or the database is untouched.
///
/// A restore is a replace, not a merge — every collection is wiped first, and
/// the file's turns are the only turns that follow. Rows land in file order,
/// which need not respect references: a carried item can be listed before the
/// item it was carried from. The store enforces no references of its own, and
/// `check` has already guaranteed that everything referenced is in here
/// somewhere, so order does not matter. The writes go through the transaction's
/// own collections: a write that bypassed it would land outside the
/// transaction, and a half-committed restore is the one failure this file
/// exists to prevent.
pub(crate) fn apply(store: &Store, backup: &Backup) -> Result<TableCounts> {
    let counts = backup.counts();
    store.transaction(|tx| {
        for name in [
            crate::db::SKIPPED_DATES,
            crate::db::CALENDAR_EVENTS,
            crate::db::CALENDAR_FEEDS,
            crate::db::ACTION_ITEMS,
            crate::db::MEETINGS,
            crate::db::PEOPLE,
        ] {
            tx.collection(name)?.remove(filter_all(), false)?;
        }
        let people_col = tx.collection(crate::db::PEOPLE)?;
        for p in &backup.people {
            people_col.insert(people::person_to_doc(p)?)?;
        }
        let meetings_col = tx.collection(crate::db::MEETINGS)?;
        for m in &backup.meetings {
            meetings_col.insert(meetings::meeting_to_doc(m)?)?;
        }
        let items_col = tx.collection(crate::db::ACTION_ITEMS)?;
        for item in &backup.items {
            items_col.insert(items::item_to_doc(item)?)?;
        }
        let feeds_col = tx.collection(crate::db::CALENDAR_FEEDS)?;
        for f in &backup.feeds {
            let mut doc = calendar::feed_to_doc(f)?;
            // The backup carries no check stamp, so the restored feed has
            // never been asked by *this* database: it answers "never", the
            // honest state for a fetch that has not happened since, and the
            // safe one — this machine fetches rather than trusting wherever
            // the file came from.
            repository::put_opt_str(&mut doc, "last_checked_at", None)?;
            feeds_col.insert(doc)?;
        }
        // URL-sourced feeds arrive with the file's contents, not with this
        // machine's user: install them paused, in the same transaction, so
        // nothing fetches them on its own until the user asks. A successful
        // sync of the feed — a manual fetch, or a paste carrying it in —
        // lifts the pause: the destination, approved. File feeds have no
        // source to fetch and are never paused.
        let url_sources: Vec<String> = backup
            .feeds
            .iter()
            .filter(|f| f.source_kind == FeedSourceKind::Url)
            .map(|f| f.source.clone())
            .collect();
        settings::pause_feed_sources_in(tx, &url_sources)?;
        let events_col = tx.collection(crate::db::CALENDAR_EVENTS)?;
        for e in &backup.events {
            events_col.insert(calendar::event_to_doc(e)?)?;
        }
        let skips_col = tx.collection(crate::db::SKIPPED_DATES)?;
        for (person_id, d) in &backup.skips {
            let mut doc = Document::new();
            doc.put("person_id", *person_id)?;
            doc.put("date", fmt_date(*d))?;
            skips_col.insert(doc)?;
        }
        Ok(())
    })?;
    Ok(counts)
}

#[cfg(test)]
mod tests {
    use serde_json::{Value, json};

    use super::*;
    use crate::repository::skips;
    use crate::service::{MeetingDraft, PersonDraft, Service, RESTORE_SLOT};
    use chrono::{TimeZone, Utc};

    /// A person draft with nothing said about them but the name — the same
    /// helper the service's own tests keep, so a caller writes only the fields
    /// its assertions actually read.
    fn draft(name: &str) -> PersonDraft {
        PersonDraft {
            name: name.into(),
            email: None,
            team: None,
            cadence: Cadence::None,
            cadence_anchor: None,
            series_time: None,
            notes: String::new(),
        }
    }

    /// A database with something in every table: two people (one archived, one
    /// with a cadence anchor), a meeting whose items include a carry chain, and a
    /// feed holding an event matched to a person.
    fn seeded() -> Service {
        let svc = Service::open_in_memory().unwrap();
        let ada = svc
            .create_person(&PersonDraft {
                email: Some("ada@example.com".into()),
                team: Some("platform".into()),
                cadence: Cadence::Weekly,
                cadence_anchor: chrono::NaiveDate::from_ymd_opt(2026, 11, 1),
                notes: "likes rust".into(),
                ..draft("Ada")
            })
            .unwrap();
        svc.create_person(&draft("Old")).unwrap();
        svc.set_person_archived(svc.find_person_by_name("Old").unwrap().unwrap(), true).unwrap();

        let meeting = svc
            .create_meeting(&MeetingDraft {
                person_id: ada.id,
                occurred_at: Utc.with_ymd_and_hms(2026, 10, 20, 10, 0, 0).unwrap(),
                duration_min: Some(30),
                channel: Some("meet".into()),
                summary: "sync".into(),
                fields: vec![
                    MeetingField { key: "roses".into(), label: "Roses".into(), email: true, value: String::new() },
                    MeetingField { key: "thorns".into(), label: "Thorns".into(), email: true, value: String::new() },
                    MeetingField { key: "help_needed".into(), label: "Help Needed".into(), email: true, value: String::new() },
                    MeetingField { key: "other_notes".into(), label: "Other Notes".into(), email: false, value: "went well".into() },
                ],
                new_action_items: vec!["ship it".into(), "document it".into()],
            })
            .unwrap();
        // Find by text, not index: the open listing sorts by pin and carry count,
        // which says nothing about which row was created first.
        let open = svc.list_open_items_for_person(ada.id).unwrap();
        let id_of = |wanted: &str| {
            open.iter()
                .find(|i| i.text == wanted)
                .unwrap_or_else(|| panic!("no {wanted:?} item among open rows"))
                .id
        };
        svc.complete_item(id_of("ship it")).unwrap();
        // Carrying leaves a `carried` original plus an open clone linking back to
        // it: a self-reference inside one table, which a restore has to survive.
        svc.carry_item(id_of("document it")).unwrap();
        // The note rides the item too: the byte-faithful round trip carries it
        // through the export and back without a test of its own.
        svc.set_item_comment(id_of("document it"), "wait on the docs team").unwrap();
        assert_eq!(meeting.id, 1);

        let ics = [
            "BEGIN:VCALENDAR",
            "BEGIN:VEVENT",
            "UID:e1@restore",
            "SUMMARY:1:1 Ada",
            "DTSTART:20270601T140000Z",
            "DTEND:20270601T143000Z",
            "ATTENDEE:mailto:ada@example.com",
            "END:VEVENT",
            "END:VCALENDAR",
        ]
        .join("\r\n");
        svc.sync_feed("Work", FeedSourceKind::Url, "https://x/feed.ics", &ics, Some("etag-1"))
            .unwrap();
        // And asked, as a URL feed on a machine that fetches would be: so the
        // seeded feed carries both stamps, and the round trip can show which of
        // the two does not travel.
        let feed_id = svc.list_feeds().unwrap()[0].id;
        svc.mark_feed_checked(feed_id, Utc.with_ymd_and_hms(2026, 11, 9, 8, 0, 0).unwrap())
            .unwrap();
        svc
    }

    /// What a database's export says, byte-faithful — the stamp included, the
    /// very document `restore_json` is handed when a file is restored whole.
    /// The tests that mangle a document read it through here rather than
    /// spelling the round trip out again.
    fn export_doc(svc: &Service) -> Value {
        serde_json::from_str(&svc.export_json().unwrap()).unwrap()
    }

    /// What a database's export says, minus the one field two exports of
    /// identical data cannot agree on. Rows restored anywhere other than where
    /// they came from show up here as a diff.
    fn exported(svc: &Service) -> Value {
        let mut v = export_doc(svc);
        v.as_object_mut().unwrap().remove("exported_at");
        v
    }

    fn junk(svc: &Service) -> Person {
        svc.create_person(&PersonDraft { cadence: Cadence::Monthly, ..draft("Junk") }).unwrap()
    }

    /// One field of the first row of a table, changed — how a file gets mangled,
    /// and cheaper than hand-writing a whole document.
    fn edited(doc: &Value, path: &str, value: Value) -> String {
        let mut copy: Value = serde_json::from_str(&doc.to_string()).unwrap();
        let (table, key) = path.split_once('.').unwrap();
        copy[table][0][key] = value;
        copy.to_string()
    }

    /// A second row in a table, copied from the first with a few fields changed.
    /// What a duplicated row looks like when someone pastes one in by hand — and
    /// `push` is the only way to make it here, since these exports hold a single
    /// row each, so assigning to index 1 would panic on the test rather than
    /// exercise the code.
    fn duplicated(doc: &Value, table: &str, edits: &[(&str, Value)]) -> String {
        let mut copy: Value = serde_json::from_str(&doc.to_string()).unwrap();
        let mut row = copy[table][0].clone();
        for (key, value) in edits {
            row[key] = value.clone();
        }
        copy[table].as_array_mut().unwrap().push(row);
        copy.to_string()
    }

    fn no_rows() -> TableCounts {
        TableCounts { people: 0, meetings: 0, action_items: 0, calendar_feeds: 0, calendar_events: 0 }
    }

    /// The rows `seeded()` leaves behind — the numbers the preview and restore
    /// are expected to report for it, side by side.
    fn seeded_counts() -> TableCounts {
        TableCounts { people: 2, meetings: 1, action_items: 3, calendar_feeds: 1, calendar_events: 1 }
    }

    #[test]
    fn a_backup_restores_into_an_identical_database() {
        let source = seeded();
        let backup = source.export_json().unwrap();

        let target = Service::open_in_memory().unwrap();
        junk(&target);
        let counts = target.restore_json(&backup).unwrap().counts;
        assert_eq!(counts, seeded_counts());
        assert_eq!(exported(&target), exported(&source));
        // Every id is the file's, so the meeting belongs to the person it always
        // belonged to, and the archive survived instead of being re-derived.
        // `find_person_by_name` answers with the id itself, which is the point
        // here: it is the same id in both databases.
        let ada = target.find_person_by_name("Ada").unwrap().unwrap();
        let old = target.find_person_by_name("Old").unwrap().unwrap();
        assert!(target.get_person(old).unwrap().is_archived);
        assert_eq!(target.list_meetings(ada, 0, 10).unwrap()[0].person_id, ada);
        assert_eq!(target.get_person(ada).unwrap().color_seed, source.get_person(ada).unwrap().color_seed);
        assert_eq!(
            target.get_person(ada).unwrap().cadence_anchor,
            chrono::NaiveDate::from_ymd_opt(2026, 11, 1)
        );
    }

    #[test]
    fn restoring_replaces_rows_and_leaves_search_and_ids_working() {
        let source = seeded();
        let backup = source.export_json().unwrap();
        let target = Service::open_in_memory().unwrap();
        let unwanted = junk(&target);
        target.restore_json(&backup).unwrap();

        // Search reads the restored rows and has forgotten the erased one: the
        // index is rebuilt from the rows as they were written, so it holds
        // exactly what is stored now — nothing restored, nothing erased.
        assert_eq!(target.search("ship", 10).unwrap().items.len(), 1);
        assert_eq!(target.search("Ada", 10).unwrap().people.len(), 1);
        assert!(target.search(&unwanted.name, 10).unwrap().people.is_empty());

        // A person restored archived stays out of the live list.
        assert_eq!(target.list_people(false).unwrap().len(), 1);
        assert_eq!(target.list_people(true).unwrap().len(), 2);

        // Ids are explicit row numbers, so the next row continues from the
        // restored maximum instead of colliding with it.
        let max = target.list_people(true).unwrap().iter().map(|p| p.id).max().unwrap();
        let next = junk(&target);
        assert!(next.id > max, "expected an id above {max}, got {}", next.id);

        // The feed came back usable rather than merely present: etag, matched
        // person and the attendee list that produced the match.
        assert_eq!(target.list_feeds().unwrap()[0].etag.as_deref(), Some("etag-1"));
        // Of its two stamps only the content one travels. The source had asked
        // that URL; the restored copy has not, and cannot claim to have — so it
        // reads as due, which is the honest state and the safe one: the new
        // machine fetches rather than trusting wherever the file came from.
        let source_feed = &source.list_feeds().unwrap()[0];
        assert!(source_feed.last_checked_at.is_some(), "seeded() should have asked its feed");
        let restored = &target.list_feeds().unwrap()[0];
        assert_eq!(restored.last_sync_at, source_feed.last_sync_at);
        assert_eq!(restored.last_checked_at, None);
        let ada = target.find_person_by_name("Ada").unwrap().unwrap();
        // The window now carries the seeded weekly series' occurrences as
        // well; the row under test is the one that is not computed.
        let event = target
            .upcoming_events(3650)
            .unwrap()
            .into_iter()
            .find(|e| e.kind != EventKind::Recurring)
            .unwrap();
        assert_eq!(event.person_id, Some(ada));
        // The parser strips the `mailto:` before storing, so what the file holds
        // is what comes back — the round trip copies, it does not re-parse.
        assert_eq!(event.attendees, vec!["ada@example.com".to_string()]);
    }

    #[test]
    fn an_empty_backup_empties_the_database() {
        // Legal, and worth stating out loud: an empty backup is the snapshot of an
        // empty database. The confirmation dialog shows it the zeros.
        let svc = seeded();
        let empty = json!({
            "version": 1, "exported_at": "2026-11-09T10:00:00Z",
            "people": [], "meetings": [], "action_items": [],
            "calendar_feeds": [], "calendar_events": []
        })
        .to_string();

        let preview = svc.check_restore_json(&empty).unwrap();
        assert_eq!(preview.exported_at.as_deref(), Some("2026-11-09T10:00:00Z"));
        assert_eq!(preview.counts, no_rows());
        assert_eq!(svc.restore_json(&empty).unwrap().counts, no_rows());
        assert_eq!(svc.current_counts().unwrap(), no_rows());
        assert!(svc.list_people(true).unwrap().is_empty());
        assert!(svc.list_recent_meetings(10).unwrap().is_empty());
        assert!(svc.list_open_items().unwrap().is_empty());
        assert!(svc.list_feeds().unwrap().is_empty());
        assert!(svc.upcoming_events(3650).unwrap().is_empty());
        // An emptied database searches to nothing: the scan reads the empty
        // collections and finds what is there — which is nothing.
        assert!(svc.search("Ada", 10).unwrap().people.is_empty());
        assert!(svc.search("ship", 10).unwrap().items.is_empty());
    }

    #[test]
    fn a_preview_writes_nothing() {
        let svc = seeded();
        let before = exported(&svc);
        let other = json!({
            "version": 1,
            "exported_at": "2026-11-09T10:00:00Z",
            "people": [{"id": 7, "name": "Someone", "email": null, "team": null,
                        "cadence": "monthly", "cadence_anchor": null, "color_seed": 12,
                        "notes": "", "is_archived": false,
                        "created_at": "2026-01-01T00:00:00Z",
                        "updated_at": "2026-01-01T00:00:00Z"}],
            "meetings": [], "action_items": [], "calendar_feeds": [], "calendar_events": []
        })
        .to_string();

        let preview = svc.check_restore_json(&other).unwrap();
        assert_eq!(preview.counts.people, 1);
        assert_eq!(preview.counts.meetings, 0);
        // Nothing was written, and the live database reports its own numbers the
        // other way round: these two are what the confirmation shows side by side.
        assert_eq!(svc.current_counts().unwrap().people, 2);
        assert_eq!(svc.current_counts().unwrap().meetings, 1);
        assert_eq!(exported(&svc), before);
    }

    #[test]
    fn a_dangling_reference_is_refused_before_anything_is_written() {
        let svc = seeded();
        let before = exported(&svc);
        let live = export_doc(&svc);

        let cases = [
            ("meetings.person_id", json!(999), "meetings[0] refers to person 999"),
            ("action_items.person_id", json!(998), "action_items[0] refers to person 998"),
            ("action_items.source_meeting_id", json!(404), "action_items[0] refers to meeting 404"),
            ("action_items.carried_from_id", json!(4242), "action_items[0] refers to the item it was carried from 4242"),
            ("calendar_events.feed_id", json!(77), "calendar_events[0] refers to calendar feed 77"),
            ("calendar_events.person_id", json!(55), "calendar_events[0] refers to person 55"),
        ];
        for (path, value, expected) in cases {
            let err = svc.restore_json(&edited(&live, path, value)).unwrap_err().to_string();
            assert!(err.contains(expected), "wanted {expected:?} in {err}");
            assert!(err.contains("does not contain"), "{err}");
            assert_eq!(exported(&svc), before, "{path} was written anyway");
        }
    }

    #[test]
    fn other_versions_are_refused() {
        let svc = seeded();
        let before = exported(&svc);
        for version in [0, 2, 99] {
            let mut doc = export_doc(&svc);
            doc["version"] = json!(version);
            let err = svc.restore_json(&doc.to_string()).unwrap_err().to_string();
            assert!(err.contains(&format!("version {version}")), "{err}");
            assert!(err.contains("version 1"), "{err}");
        }
        assert_eq!(exported(&svc), before);
    }

    #[test]
    fn garbage_and_mangled_rows_are_refused() {
        let svc = seeded();
        let before = exported(&svc);
        let live = export_doc(&svc);

        let cases: Vec<(String, &str)> = vec![
            ("not json at all".into(), "not a readable TOM backup"),
            (String::new(), "not a readable TOM backup"),
            ("[]".into(), "not a readable TOM backup"),
            (r#"{"version":1}"#.into(), "missing field `people`"),
            (r#"{"version":1,"generated_by":"hand","people":[],"meetings":[],
               "action_items":[],"calendar_feeds":[],"calendar_events":[]}"#
                .into(),
             "unknown field `generated_by`"),
            (edited(&live, "people.cadence", json!("daily")), "people[0]"),
            (edited(&live, "people.cadence", json!("daily")), "unknown cadence: daily"),
            (edited(&live, "people.name", json!("   ")), "a person needs a name"),
            (edited(&live, "people.created_at", json!("2026-01-01")), "invalid date/time"),
            (edited(&live, "people.is_archived", json!("yes")), "not a readable TOM backup"),
            (edited(&live, "action_items.status", json!("finished")), "unknown item status"),
            (edited(&live, "action_items.carry_count", json!(-1)), "cannot be negative"),
            (
                edited(&live, "action_items.carry_count", json!(items::MAX_CARRY_COUNT + 1)),
                "outside the supported range",
            ),
            (
                edited(&live, "people.cadence_anchor", json!("1969-01-01")),
                "outside the supported range",
            ),
            (edited(&live, "meetings.duration_min", json!(-5)), "duration cannot be negative"),
            (edited(&live, "calendar_feeds.source", json!("")), "a URL or a file path"),
        ];
        for (text, expected) in cases {
            let err = svc.restore_json(&text).unwrap_err().to_string();
            assert!(err.contains(expected), "wanted {expected:?} in {err}");
        }
        assert_eq!(exported(&svc), before);
    }

    #[test]
    fn duplicate_or_nonpositive_ids_are_refused() {
        let svc = seeded();
        let before = exported(&svc);
        let two_people = |row_ids: [i64; 2]| {
            let rows: Vec<Value> = row_ids
                .iter()
                .map(|id| {
                    json!({"id": id, "name": "Ada", "email": null, "team": null,
                           "cadence": "none", "cadence_anchor": null, "color_seed": 0,
                           "notes": "", "is_archived": false,
                           "created_at": "2026-01-01T00:00:00Z",
                           "updated_at": "2026-01-01T00:00:00Z"})
                })
                .collect();
            json!({"version": 1, "people": rows, "meetings": [], "action_items": [],
                   "calendar_feeds": [], "calendar_events": []})
            .to_string()
        };
        let err = svc.restore_json(&two_people([1, 1])).unwrap_err().to_string();
        assert!(err.contains("id 1 appears twice"), "{err}");
        let err = svc.restore_json(&two_people([1, 0])).unwrap_err().to_string();
        assert!(err.contains("must be positive"), "{err}");
        // An id at the very top of the value space strands the collection —
        // allocation answers one past the maximum — so it refuses too.
        let err = svc.restore_json(&two_people([1, i64::MAX])).unwrap_err().to_string();
        assert!(err.contains("outside the supported range"), "{err}");
        assert_eq!(exported(&svc), before);
    }

    #[test]
    fn oversized_backups_and_row_floods_are_refused() {
        // The byte cap is checked before the file is parsed at all.
        let svc = seeded();
        let before = exported(&svc);
        let huge = "x".repeat(MAX_BACKUP_BYTES + 1);
        let err = svc.restore_json(&huge).unwrap_err().to_string();
        assert!(err.contains("too large"), "{err}");

        // The row cap refuses a table flood — cheap rows under the byte cap
        // are still a flood, and materializing them is the work the cap
        // exists to bound.
        let mut live = export_doc(&svc);
        let rows: Vec<Value> = (0..=MAX_BACKUP_ROWS)
            .map(|_| json!({"person_id": 1, "date": "2026-01-01"}))
            .collect();
        live["skipped_dates"] = Value::Array(rows);
        let err = svc.restore_json(&live.to_string()).unwrap_err().to_string();
        assert!(err.contains("at most"), "{err}");

        // A meeting's frozen snapshot is the schema's fields — a flood of
        // them refuses the same way.
        let mut live = export_doc(&svc);
        let fields: Vec<Value> = (0..=MAX_MEETING_FIELDS)
            .map(|i| json!({"key": format!("k{i}"), "label": "L", "email": false, "value": ""}))
            .collect();
        live["meetings"][0]["fields"] = Value::Array(fields);
        let err = svc.restore_json(&live.to_string()).unwrap_err().to_string();
        assert!(err.contains("note fields"), "{err}");

        assert_eq!(exported(&svc), before);
    }

    #[test]
    fn a_backup_carrying_the_terminal_count_restores() {
        // The carry door can *write* MAX_CARRY_COUNT (carrying an item one
        // below it lands exactly there), so a backup holding the terminal
        // count is a snapshot of something real: restore accepts it, the
        // count survives the round trip, and the carry door still refuses to
        // carry the restored item further.
        let source = Service::open_in_memory().unwrap();
        let ada = source.create_person(&draft("Ada")).unwrap();
        let item = source.create_item(ada.id, None, "ship it").unwrap();
        let text =
            edited(&export_doc(&source), "action_items.carry_count", json!(items::MAX_CARRY_COUNT));

        let target = Service::open_in_memory().unwrap();
        target.restore_json(&text).unwrap();
        let open = target.list_open_items().unwrap();
        assert_eq!(open.len(), 1);
        assert_eq!(open[0].carry_count, items::MAX_CARRY_COUNT);
        let err = target.carry_item(item.id).unwrap_err().to_string();
        assert!(err.contains("carry limit"), "{err}");
    }

    #[test]
    fn restored_url_feeds_arrive_paused_and_a_sync_lifts_it() {
        // A backup's URL feeds arrive with the file's contents, not with this
        // machine's user: nothing fetches them until the user asks.
        let source = seeded();
        let backup = source.export_json().unwrap();
        let target = Service::open_in_memory().unwrap();
        target.restore_json(&backup).unwrap();
        assert_eq!(
            target.paused_feed_sources().unwrap(),
            vec!["https://x/feed.ics".to_string()]
        );

        // A successful sync of the feed is the user approving the
        // destination: the pause lifts, and the feed fetches on its own
        // again.
        let ics = [
            "BEGIN:VCALENDAR",
            "BEGIN:VEVENT",
            "UID:e2@paused",
            "SUMMARY:1:1 Ada",
            "DTSTART:20270701T140000Z",
            "END:VEVENT",
            "END:VCALENDAR",
        ]
        .join("\r\n");
        target
            .sync_feed("Work", FeedSourceKind::Url, "https://x/feed.ics", &ics, None)
            .unwrap();
        assert!(target.paused_feed_sources().unwrap().is_empty());
    }

    /// A hand-written v1-shaped document: the meeting row carries the old
    /// `notes_md` key and none of the snapshot keys this build writes. It
    /// must check and restore with the default four-field snapshot — the old
    /// key's value riding the alias into Other Notes, the three columns the
    /// file never had reading as "nothing written".
    #[test]
    fn a_v1_shaped_meeting_row_restores_with_the_default_field_snapshot() {
        let svc = Service::open_in_memory().unwrap();
        let v1 = json!({"version": 1,
            "people": [{
                "id": 1, "name": "Ada", "email": null, "team": null,
                "cadence": "none", "cadence_anchor": null, "color_seed": 0,
                "notes": "", "is_archived": false,
                "created_at": "2026-01-05T09:00:00Z",
                "updated_at": "2026-01-05T09:00:00Z"}],
            "meetings": [{
                "id": 1, "person_id": 1, "occurred_at": "2026-01-06T10:00:00Z",
                "duration_min": 30, "channel": null, "summary": "sync",
                "notes_md": "went well",
                "created_at": "2026-01-06T10:40:00Z",
                "updated_at": "2026-01-06T10:40:00Z"}],
            "action_items": [], "calendar_feeds": [], "calendar_events": []})
            .to_string();

        // The check is the same read as the restore: a file this shape
        // passes validation, not just the write.
        let preview = svc.check_restore_json(&v1).unwrap();
        assert_eq!(preview.counts.meetings, 1);

        svc.restore_json(&v1).unwrap();
        let m = svc.list_recent_meetings(1).unwrap().remove(0);
        let value_of = |key: &str| m.fields.iter().find(|f| f.key == key).map(|f| f.value.as_str());
        assert_eq!(value_of("other_notes"), Some("went well"), "the old key rides the alias");
        assert_eq!(value_of("roses"), Some(""));
        assert_eq!(value_of("thorns"), Some(""));
        assert_eq!(value_of("help_needed"), Some(""));
        // The snapshot carries the default metadata — a legacy row restores
        // with the fields TOM has always had, not with none.
        assert_eq!(m.fields.len(), 4);
        assert_eq!(m.fields[0].label, "Roses");
        assert!(m.fields[0].email);
        assert!(!m.fields[3].email);
    }

    /// The other half of the dual shape: a row this build wrote carries the
    /// frozen snapshot — custom keys, labels and email flags the default
    /// schema has never heard of — and the restore writes it back exactly as
    /// it stands, never re-deriving the metadata.
    #[test]
    fn a_fields_shaped_row_restores_its_frozen_snapshot_untouched() {
        let svc = Service::open_in_memory().unwrap();
        let doc = json!({"version": 1,
            "people": [{
                "id": 1, "name": "Ada", "email": null, "team": null,
                "cadence": "none", "cadence_anchor": null, "color_seed": 0,
                "notes": "", "is_archived": false,
                "created_at": "2026-01-05T09:00:00Z",
                "updated_at": "2026-01-05T09:00:00Z"}],
            "meetings": [{
                "id": 1, "person_id": 1, "occurred_at": "2026-01-06T10:00:00Z",
                "duration_min": null, "channel": null, "summary": "sync",
                "fields": [
                    {"key": "wins", "label": "Wins", "email": true, "value": "shipped"},
                    {"key": "mood", "label": "Mood", "value": "good"}
                ],
                "created_at": "2026-01-06T10:40:00Z",
                "updated_at": "2026-01-06T10:40:00Z"}],
            "action_items": [], "calendar_feeds": [], "calendar_events": []})
            .to_string();

        svc.restore_json(&doc).unwrap();
        let m = svc.list_recent_meetings(1).unwrap().remove(0);
        assert_eq!(m.fields.len(), 2);
        assert_eq!(
            m.fields[0],
            MeetingField { key: "wins".into(), label: "Wins".into(), email: true, value: "shipped".into() }
        );
        // `email` left out of a hand-edited row reads as the opt-out default.
        assert!(!m.fields[1].email);
        // And the export writes the snapshot back out exactly as it came in —
        // the round trip copies, it does not re-derive.
        let export = export_doc(&svc);
        assert_eq!(export["meetings"][0]["fields"], json!(m.fields));
    }

    #[test]
    fn v1_file_without_new_keys_restores() {
        let svc = seeded();
        // A version-1 document: no `series_time` on the person row, no
        // `skipped_dates` key at all. The new build must read it, default the
        // new fields, and write nothing it cannot see.
        let v1 = json!({"version": 1,
            "people": [{
                "id": 1, "name": "Ada", "email": "ada@example.com", "team": null,
                "cadence": "weekly", "cadence_anchor": "2026-07-09", "color_seed": 3,
                "notes": "", "is_archived": false,
                "created_at": "2026-01-05T09:00:00Z",
                "updated_at": "2026-01-05T09:00:00Z"}],
            "meetings": [], "action_items": [], "calendar_feeds": [], "calendar_events": []})
            .to_string();

        svc.restore_json(&v1).unwrap();
        let p = svc.get_person(1).unwrap();
        assert_eq!(p.cadence, Cadence::Weekly);
        assert_eq!(p.cadence_anchor, Some(NaiveDate::from_ymd_opt(2026, 7, 9).unwrap()));
        assert_eq!(p.series_time, None);
        assert!(skips::dates_for(&svc.store(), 1).unwrap().is_empty());
    }

    #[test]
    fn a_duplicated_feed_or_event_uid_is_refused() {
        let svc = seeded();
        let before = exported(&svc);
        let live = export_doc(&svc);

        // Two feeds reading the same source: `check` refuses the second one
        // before anything is written — the store has no unique key to refuse
        // it mid-write.
        let text = duplicated(&live, "calendar_feeds", &[("id", json!(2)), ("label", json!("Work again"))]);
        let err = svc.restore_json(&text).unwrap_err().to_string();
        assert!(err.contains("calendar_feeds[1]"), "{err}");
        assert!(err.contains("already reads url"), "{err}");

        let text = duplicated(&live, "calendar_events", &[("id", json!(2))]);
        let err = svc.restore_json(&text).unwrap_err().to_string();
        assert!(err.contains("calendar_events[1]"), "{err}");
        assert!(err.contains("already holds an event with uid"), "{err}");

        assert_eq!(exported(&svc), before);
    }

    #[test]
    fn a_self_reference_written_out_of_order_still_restores() {
        // Put the carried clone *before* the item it was carried from: the one
        // ordering a check-at-every-insert would refuse. Foreign keys are deferred
        // for the restore transaction and every referenced row is in the file, so
        // it lands — and lands back in place, since export orders by id.
        let source = seeded();
        let mut backup = export_doc(&source);
        let items = backup["action_items"].as_array().unwrap().clone();
        assert!(items.iter().any(|i| i["carried_from_id"].is_number()));
        backup["action_items"] = Value::Array(items.into_iter().rev().collect());

        let target = Service::open_in_memory().unwrap();
        target.restore_json(&backup.to_string()).unwrap();
        assert_eq!(exported(&target), exported(&source));

        // The chain still behaves: the clone is open, its original is carried.
        let clone = target
            .list_open_items()
            .unwrap()
            .into_iter()
            .find(|i| i.carried_from_id.is_some())
            .expect("the carried clone came back open");
        assert_eq!(clone.carry_count, 1);
        assert_eq!(target.get_item(clone.carried_from_id.unwrap()).unwrap().status, ItemStatus::Carried);
    }

    #[test]
    fn a_preview_reports_exactly_what_a_restore_writes() {
        let source = seeded();
        let backup = source.export_json().unwrap();
        let expected = source.current_counts().unwrap();
        assert_eq!(expected, seeded_counts());

        let svc = Service::open_in_memory().unwrap();
        junk(&svc);
        let preview = svc.check_restore_json(&backup).unwrap();
        assert_eq!(preview.counts, expected);
        assert_eq!(preview.counts, svc.restore_json(&backup).unwrap().counts);
        assert_eq!(svc.current_counts().unwrap(), expected);
        // The preview's stamp came from the file, so the dialog can say when the
        // backup was taken as well as how big it is.
        assert!(preview.exported_at.is_some());
    }

    #[test]
    fn a_missing_stamp_is_reported_as_missing() {
        // `exported_at` is the one field a hand-written file might leave out; the
        // preview says so rather than inventing a date.
        let svc = Service::open_in_memory().unwrap();
        let bare = json!({"version": 1, "people": [], "meetings": [], "action_items": [],
                          "calendar_feeds": [], "calendar_events": []})
        .to_string();
        assert_eq!(
            svc.check_restore_json(&bare).unwrap(),
            RestorePreview { exported_at: None, counts: no_rows() }
        );
        // The version the writer stamps is the version the reader demands.
        assert!(svc.export_json().unwrap().contains(&format!("\"version\": {BACKUP_VERSION}")));
    }

    #[test]
    fn a_restore_does_not_carry_a_check_interval_across() {
        // A preference is not in the file, so there is nothing here to copy — and
        // that is what a restore that respects it looks like. The exporting
        // database chose "never", this one chose six hours, and after the restore
        // this one still says six hours rather than whatever the file's machine
        // liked.
        let source = seeded();
        source.set_feed_refresh_minutes(None).unwrap();
        let backup = source.export_json().unwrap();

        let target = Service::open_in_memory().unwrap();
        junk(&target);
        target.set_feed_refresh_minutes(Some(360)).unwrap();
        target.restore_json(&backup).unwrap();
        assert_eq!(target.feed_refresh_minutes().unwrap(), Some(360));

        // The state most at risk from a format that did carry it is the one worth
        // checking twice: a deliberate "never" must not become an hour again.
        target.set_feed_refresh_minutes(None).unwrap();
        target.restore_json(&backup).unwrap();
        assert_eq!(target.feed_refresh_minutes().unwrap(), None);
    }

    #[test]
    fn an_export_carries_content_and_no_preferences() {
        // Eight keys and no ninth. `settings` has no section, so this build still
        // writes the document an older build can read — the only way a preference
        // could break existing backups would be by becoming a required field.
        // `skipped_dates` is content (a day the user chose not to meet), so it
        // travels like every other recorded row.
        let doc = export_doc(&seeded());
        let mut keys: Vec<&str> = doc.as_object().unwrap().keys().map(String::as_str).collect();
        keys.sort_unstable();
        assert_eq!(
            keys,
            [
                "action_items",
                "calendar_events",
                "calendar_feeds",
                "exported_at",
                "meetings",
                "people",
                "skipped_dates",
                "version",
            ]
        );
    }

    // --------------------------------------------------------------- snapshots

    /// A document without its stamp: two exports of the same rows differ only
    /// there, which is the same reason `exported` exists for a live service.
    fn body(text: &str) -> Value {
        let mut v: Value = serde_json::from_str(text).unwrap();
        v.as_object_mut().unwrap().remove("exported_at");
        v
    }

    /// A file-backed database with two rows in it, in its own temporary
    /// directory — the shape the app actually runs in, since a snapshot has to
    /// live somewhere.
    fn on_disk(dir: &std::path::Path) -> Service {
        let svc = Service::open_file(&dir.join("store")).unwrap();
        let ada = svc.create_person(&PersonDraft { cadence: Cadence::Weekly, ..draft("Ada") }).unwrap();
        svc.create_item(ada.id, None, "ship it").unwrap();
        svc
    }

    #[test]
    fn a_restore_saves_what_it_is_about_to_replace_before_replacing_it() {
        let dir = tempfile::tempdir().unwrap();
        let db = on_disk(dir.path());
        let was_there = db.export_json().unwrap();
        assert_eq!(db.restore_backup_path(), None, "nothing replaced yet, nothing saved");

        // Any valid backup will do; this one comes from elsewhere, so the rows it
        // writes are visibly not the rows it deletes.
        let report = db.restore_json(&seeded().export_json().unwrap()).unwrap();
        let slot = dir.path().join("backups").join(RESTORE_SLOT);
        assert_eq!(report.backup_path, Some(slot.display().to_string()));
        assert_eq!(report.counts.people, 2);

        // What is in the slot is the database as it was a moment ago — not the
        // backup that was just applied, and not an empty document.
        let saved = std::fs::read_to_string(&slot).unwrap();
        assert_eq!(body(&saved), body(&was_there));
        // Nothing half-written is left beside it.
        assert!(!dir.path().join("backups").join(format!("{RESTORE_SLOT}.tmp")).exists());

        // And it is a copy of the *database*, so the preview of it is the state
        // the user had: one person, one item. That is what an "undo" will promise.
        let undo = db.check_restore_json(&saved).unwrap();
        assert_eq!(undo.counts, TableCounts { people: 1, action_items: 1, ..no_rows() });
    }

    #[test]
    fn the_snapshot_undoes_a_restore_through_the_ordinary_restore_path() {
        let dir = tempfile::tempdir().unwrap();
        let db_path = dir.path().join("store");
        let db = on_disk(dir.path());
        // One seed, exported once. A fresh seed stamps its rows with *now*,
        // so a second `seeded()` is the same content with different
        // timestamps — and seconds apart that is a coin flip, which is how
        // this test once failed on a rolled-over wall-clock second. The
        // assertion below wants the very document this restore installed,
        // not a re-seeded lookalike.
        let doc = seeded().export_json().unwrap();
        let saved = db.restore_json(&doc).unwrap().backup_path.unwrap();
        let text = std::fs::read_to_string(&saved).unwrap();

        // Re-opened, as a later launch would find it: the copy is on disk and the
        // database can be asked where it is, with no panel and no remembering.
        drop(db);
        let reopened = Service::open_file(&db_path).unwrap();
        assert_eq!(reopened.list_people(true).unwrap().len(), 2, "the restore took effect");
        assert_eq!(reopened.restore_backup_path().as_deref(), Some(saved.as_str()));

        let undone = reopened.restore_json(&text).unwrap();
        assert_eq!(undone.counts, TableCounts { people: 1, action_items: 1, ..no_rows() });
        let people = reopened.list_people(false).unwrap();
        assert_eq!(people.len(), 1);
        assert_eq!(people[0].name, "Ada");
        let open = reopened.list_open_items().unwrap();
        assert_eq!(open.len(), 1);
        assert_eq!(open[0].text, "ship it");
        // Undoing is itself a restore, so it saved the state it replaced: the way
        // back is reversible rather than a one-shot.
        assert_eq!(body(&std::fs::read_to_string(&saved).unwrap()), body(&doc));
        assert_eq!(reopened.restore_backup_path().as_deref(), Some(saved.as_str()));
    }

    #[test]
    fn an_in_memory_restore_saves_nothing_and_offers_no_undo() {
        // There is no directory beside an in-memory database, and no reason to
        // want a copy of something that ends with the process.
        let svc = Service::open_in_memory().unwrap();
        junk(&svc);
        let report = svc.restore_json(&seeded().export_json().unwrap()).unwrap();
        assert_eq!(report.counts.people, 2, "the restore itself still happens");
        assert_eq!(report.backup_path, None);
        assert_eq!(svc.restore_backup_path(), None);
    }

    #[test]
    fn a_refused_backup_does_not_consume_the_snapshot_slot() {
        let dir = tempfile::tempdir().unwrap();
        let db = on_disk(dir.path());
        db.restore_json(&seeded().export_json().unwrap()).unwrap();
        let slot = dir.path().join("backups").join(RESTORE_SLOT);
        let first = std::fs::read_to_string(&slot).unwrap();

        // A file this build cannot restore must not overwrite the record of the
        // last thing really replaced: parsing comes first, so nothing is written.
        let bad = json!({"version": 99, "people": [], "meetings": [], "action_items": [],
                         "calendar_feeds": [], "calendar_events": []})
        .to_string();
        assert!(db.restore_json(&bad).unwrap_err().to_string().contains("version"));
        assert_eq!(std::fs::read_to_string(&slot).unwrap(), first);
        assert_eq!(db.list_people(true).unwrap().len(), 2, "still the restored rows");
    }

    #[test]
    fn an_oversized_snapshot_refuses_undo_and_touches_nothing() {
        // The undo slot rides the ordinary restore door, decoded caps
        // included: a snapshot of a store that outgrew the 32 MiB backup cap
        // refuses to undo with the clear refusal sentence — the store and
        // the slot both stand, and the user sees the refusal rather than a
        // corrupt state.
        let dir = tempfile::tempdir().unwrap();
        let db = on_disk(dir.path());
        let slot = dir.path().join("backups").join(RESTORE_SLOT);
        std::fs::create_dir_all(slot.parent().unwrap()).unwrap();
        let huge = "x".repeat(MAX_BACKUP_BYTES + 1);
        std::fs::write(&slot, &huge).unwrap();

        let before = db.export_json().unwrap();
        let err = db
            .restore_json(&std::fs::read_to_string(&slot).unwrap())
            .unwrap_err()
            .to_string();
        assert!(err.contains("too large"), "{err}");
        assert_eq!(db.export_json().unwrap(), before, "the store is untouched");
        assert_eq!(std::fs::read_to_string(&slot).unwrap(), huge, "the slot is untouched");
    }

    #[test]
    fn a_snapshot_that_cannot_be_written_stops_the_restore() {
        // The whole point of writing first: if the copy cannot be made, the
        // destructive step never runs. Here the backups folder is a *file*, so
        // there is nowhere to put the slot.
        let dir = tempfile::tempdir().unwrap();
        std::fs::write(dir.path().join("backups"), "not a folder").unwrap();
        let db = on_disk(dir.path());
        let err = db.restore_json(&seeded().export_json().unwrap()).unwrap_err().to_string();
        assert!(err.contains("keep a copy of your database"), "{err}");
        let people = db.list_people(false).unwrap();
        assert_eq!(people.len(), 1, "untouched");
        assert_eq!(people[0].name, "Ada");
        assert_eq!(db.list_open_items().unwrap().len(), 1);
        assert_eq!(db.restore_backup_path(), None, "no half-snapshot was left");
    }
}
