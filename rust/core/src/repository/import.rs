//! The one-time import of a pre-Nitrite `tom.db`.
//!
//! The first open of a Nitrite store looks beside itself for the old SQLite
//! database and, when it is there and has not been imported yet, copies every
//! row across — ids verbatim, note columns becoming the default four-field
//! snapshot, preferences keeping their three states. The original file is
//! never opened for writing: the import reads a copy, so `tom.db` stays
//! exactly as it was, safe to delete or keep as a fallback.
//!
//! Runs once: a marker document in `meta` says the import happened, and every
//! open after that skips the work. The marker is written in the same
//! transaction as the import, so a failure halfway writes neither.

use std::path::{Path, PathBuf};
use std::str::FromStr;
use std::time::{SystemTime, UNIX_EPOCH};

use chrono::NaiveDate;
use nitrite::collection::Document;
use nitrite::common::Value;
use nitrite::errors::NitriteResult;
use nitrite::filter::field;
use nitrite::transaction::NitriteTransaction;
use rusqlite::{Connection, types::Value as SqlValue};

use crate::db::{
    ACTION_ITEMS, CALENDAR_EVENTS, CALENDAR_FEEDS, MEETINGS, META, PEOPLE, SETTINGS, Store,
    all_documents,
};
use crate::domain::{
    ActionItem, CalendarEvent, CalendarFeed, Cadence, EventKind, FeedSourceKind, ItemStatus,
    Meeting, MeetingField, Person, parse_date, parse_dt,
};
use crate::error::{Result, TomError};
use crate::repository::calendar::{attendees_from_db, event_to_doc, feed_to_doc};
use crate::repository::items::item_to_doc;
use crate::repository::meetings::meeting_to_doc;
use crate::repository::people::person_to_doc;
use crate::repository::{people, put_opt_i64, put_opt_str, skips};
use crate::schema::Schema;
use serde::{Deserialize, Serialize};

/// The marker document's key in `meta`. Pinned: a changed marker would
/// re-import into a store that already holds the data.
const IMPORT_MARKER: &str = "legacy_import";

/// The marker key holding a *refused* import's reason in `meta`: the legacy
/// file was there, and the import would not take it. A record, not a guard —
/// a later open still retries (a replaced or repaired file must be able to
/// import), and the marker is replaced, never accumulated. Nothing reads it
/// in this build; the store holds the reason for whoever asks (Swift
/// follow-up: surface it where the user can see it).
const REFUSAL_MARKER: &str = "legacy_import_refused";

/// The size bound on the legacy file, checked by metadata before anything is
/// copied: a pre-Nitrite `tom.db` is one person's 1:1 history — kilobytes to
/// low megabytes — so a file past the cap is not that database, and copying
/// it would spend disk and memory on something the import only refuses. The
/// WAL is bounded beside it: SQLite rebuilds state from both, and an
/// unbounded WAL is the same flood through the side door.
const MAX_LEGACY_BYTES: u64 = 32 * 1024 * 1024;

/// The row cap per collection: the legacy database is one person's history,
/// and a file holding at least this many rows of anything is not that — the
/// import refuses it whole rather than materializing a flood of owned rows
/// (the same shape the restore's caps take).
const MAX_LEGACY_ROWS: usize = 250_000;

fn too_many_legacy_rows(table: &str) -> TomError {
    TomError::Validation(format!(
        "the legacy database holds at least {MAX_LEGACY_ROWS} {table} rows — the import was refused"
    ))
}

/// What the import wrote, by collection.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub struct LegacyImportReport {
    pub people: i64,
    pub meetings: i64,
    pub action_items: i64,
    pub calendar_feeds: i64,
    pub calendar_events: i64,
    pub settings: i64,
    pub skipped_dates: i64,
}

/// Import the legacy database beside this store, once.
///
/// `None` when there is nothing to do: an in-memory store, no `tom.db` next
/// to the store, or the marker already in `meta`. The legacy file is copied
/// aside and the copy is read, so the original is never opened for writing —
/// whatever journal mode it is in, its bytes on disk do not change.
pub fn import_legacy_if_present(store: &Store) -> Result<Option<LegacyImportReport>> {
    let Some(dir) = store.directory() else {
        return Ok(None);
    };
    let legacy = dir.join("tom.db");
    // A missing file is the fresh install. A *directory* named `tom.db` is
    // the mid-migration collision — a Fjall store opened at the old file's
    // path — and neither is an import.
    if !legacy.is_file() {
        return Ok(None);
    }
    if legacy_imported(store)? {
        return Ok(None);
    }

    // The import writes legacy ids and settings verbatim, so it may run
    // only into a store with no user documents of its own: a refusal retries
    // on later opens, and live data created since would collide with the rows
    // this writes — the same ids, the same settings keys. Any document in a
    // user collection refuses; `meta` is excluded — the markers live there.
    if store_has_user_documents(store)? {
        return Err(TomError::Validation(
            "the legacy import was refused: this database already holds your own data".into(),
        ));
    }

    // The size bound, by metadata, before anything is copied: a refused file
    // costs one stat. (The caller — `Service::open_file` — treats a refusal
    // as non-fatal: the app opens without the import, and the refusal is
    // recorded in `meta` by `record_legacy_refusal`.)
    for file in [&legacy, &dir.join("tom.db-wal")] {
        if let Ok(meta) = std::fs::metadata(file)
            && meta.len() > MAX_LEGACY_BYTES
        {
            return Err(TomError::Validation(format!(
                "the legacy database is too large to import (over {MAX_LEGACY_BYTES} bytes)"
            )));
        }
    }

    // The scratch directory is cleaned on every path, refusal included — a
    // failed copy or a failed read must not leave the file's bytes behind.
    let scratch = legacy_copy(&legacy)?;
    let result: Result<LegacyImportReport> = (|| {
        let copy = scratch.join("tom.db");
        let conn = Connection::open(&copy)?;
        let data = read_legacy(&conn)?;
        drop(conn);
        store.transaction(|tx| write_imported(&data, tx))
    })();
    let _ = std::fs::remove_dir_all(&scratch);
    result.map(Some)
}

/// Does this store hold any user document? The import's collision guard:
/// it proceeds only into a store with none, because it writes legacy ids and
/// settings verbatim. `meta` is excluded — the import's own markers live
/// there, and a refusal record must not block the retry it describes.
fn store_has_user_documents(store: &Store) -> Result<bool> {
    for collection in [PEOPLE, MEETINGS, ACTION_ITEMS, CALENDAR_FEEDS, CALENDAR_EVENTS, SETTINGS] {
        if !all_documents(store, collection)?.is_empty() {
            return Ok(true);
        }
    }
    Ok(false)
}

/// Records a refused import's reason in `meta`, beside the import's own
/// marker. Best-effort by contract: the caller swallows this too, because a
/// failure to *record* a refusal must never become a failure to open. The
/// marker is replaced, never accumulated — one reason, the latest.
pub fn record_legacy_refusal(store: &Store, reason: &str) -> Result<()> {
    let mut doc = Document::new();
    doc.put("key", REFUSAL_MARKER)?;
    doc.put("value", Value::String(reason.to_string()))?;
    store.transaction(|tx| {
        let collection = tx.collection(META)?;
        collection.remove(field("key").eq(REFUSAL_MARKER), true)?;
        collection.insert(doc)?;
        Ok(())
    })
}

/// The reason the last open refused the legacy import, if it did. A reader
/// for the marker the refusal path writes; nothing in this build calls it.
pub fn legacy_refusal(store: &Store) -> Result<Option<String>> {
    Ok(all_documents(store, META)?.iter().find_map(|d| {
        (d.get("key")
            .ok()
            .and_then(|v| v.as_string().cloned())
            .as_deref()
            == Some(REFUSAL_MARKER))
            .then(|| {
                d.get("value")
                    .ok()
                    .and_then(|v| v.as_string().cloned())
            })
            .flatten()
    }))
}

/// Has this store already seen the import?
fn legacy_imported(store: &Store) -> Result<bool> {
    Ok(all_documents(store, META)?.iter().any(|d| {
        d.get("key")
            .ok()
            .and_then(|v| v.as_string().cloned())
            .as_deref()
            == Some(IMPORT_MARKER)
    }))
}

/// Copy the legacy database (and any un-checkpointed WAL) into a private
/// scratch directory, so the read happens against files the import may write
/// to freely. The `-shm` is not copied: SQLite rebuilds it from the WAL when
/// the copy is opened.
///
/// The directory is created exclusively (`create_dir` refuses an existing
/// path) with owner-only permissions, and the caller removes it whole on
/// every path: the old predictable name in the shared temp directory was a
/// race and symlink target — a hostile process could pre-create the path and
/// have the copy, or SQLite's recovery of it, write through a link. A
/// collision refuses the import instead — the safe direction.
fn legacy_copy(legacy: &Path) -> Result<PathBuf> {
    use std::os::unix::fs::DirBuilderExt;

    // The sequence breaks same-process collisions: two parallel opens can
    // share a PID *and* a nanosecond stamp (observed as a test flake), and
    // the refusal below would turn that into a false failure. Across
    // processes the stamp still stands, and a collision still refuses.
    static SCRATCH_SEQ: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(0);
    let stamp = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_nanos();
    let seq = SCRATCH_SEQ.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
    let dir = std::env::temp_dir().join(format!(
        "tom-legacy-import-{}-{stamp}-{seq}",
        std::process::id()
    ));
    std::fs::DirBuilder::new()
        .mode(0o700)
        .create(&dir)
        .map_err(|e| {
            TomError::Io(format!(
                "the legacy database's scratch directory could not be created: {e}"
            ))
        })?;    let copy = dir.join("tom.db");
    std::fs::copy(legacy, &copy)
        .map_err(|e| TomError::Io(format!("the legacy database could not be copied for reading: {e}")))?;
    let wal = legacy.with_file_name("tom.db-wal");
    if wal.is_file() {
        std::fs::copy(&wal, dir.join("tom.db-wal")).map_err(|e| {
            TomError::Io(format!(
                "the legacy database's write-ahead log could not be copied: {e}"
            ))
        })?;
    }
    Ok(dir)
}

/// Everything the legacy database holds, read into owned values — the write
/// phase then runs inside one Nitrite transaction with no SQLite left in it.
struct LegacyData {
    people: Vec<Person>,
    meetings: Vec<Meeting>,
    action_items: Vec<ActionItem>,
    calendar_feeds: Vec<CalendarFeed>,
    calendar_events: Vec<CalendarEvent>,
    event_overrides: Vec<EventOverrides>,
    settings: Vec<(String, Value)>,
    skipped_dates: Vec<(i64, NaiveDate)>,
}

/// A legacy event's override keys. `CalendarEvent` answers the effective
/// values — override wins over base at read time — so the stored keys have
/// nowhere to live in it and ride beside it instead.
struct EventOverrides {
    event_id: i64,
    person_override_id: Option<i64>,
    start_override_at: Option<String>,
    end_override_at: Option<String>,
}

fn read_legacy(conn: &Connection) -> Result<LegacyData> {
    let mut people = Vec::new();
    let mut stmt = conn.prepare(
        "SELECT id, name, email, team, cadence, cadence_anchor, color_seed, notes, \
         is_archived, created_at, updated_at, series_time \
         FROM people ORDER BY id",
    )?;
    let mut rows = stmt.query([])?;
    while let Some(row) = rows.next()? {
        if people.len() >= MAX_LEGACY_ROWS {
            return Err(too_many_legacy_rows("people"));
        }
        people.push(Person {
            id: row.get("id")?,
            name: row.get("name")?,
            email: row.get("email")?,
            team: row.get("team")?,
            cadence: Cadence::from_str(&row.get::<_, String>("cadence")?)?,
            cadence_anchor: row
                .get::<_, Option<String>>("cadence_anchor")?
                .as_deref()
                .map(parse_date)
                .transpose()?,
            // Validated at the same door the person form uses: a legacy row
            // with a hand-mangled series time refuses here rather than land
            // malformed in the store. Reads tolerate it now (the occurrence
            // composition falls back to the default time), but the door is
            // what keeps stores clean.
            series_time: people::clean_series_time(
                row.get::<_, Option<String>>("series_time")?.as_deref(),
            )?,
            color_seed: row.get("color_seed")?,
            notes: row.get("notes")?,
            is_archived: row.get::<_, i64>("is_archived")? != 0,
            created_at: parse_dt(&row.get::<_, String>("created_at")?)?,
            updated_at: parse_dt(&row.get::<_, String>("updated_at")?)?,
        });
    }

    let mut meetings = Vec::new();
    let mut stmt = conn.prepare(
        "SELECT id, person_id, occurred_at, duration_min, channel, summary, \
         roses_md, thorns_md, help_needed_md, other_notes_md, created_at, updated_at \
         FROM meetings ORDER BY id",
    )?;
    let mut rows = stmt.query([])?;
    while let Some(row) = rows.next()? {
        if meetings.len() >= MAX_LEGACY_ROWS {
            return Err(too_many_legacy_rows("meetings"));
        }
        meetings.push(Meeting {
            id: row.get("id")?,
            person_id: row.get("person_id")?,
            occurred_at: parse_dt(&row.get::<_, String>("occurred_at")?)?,
            duration_min: row.get("duration_min")?,
            channel: row.get("channel")?,
            summary: row.get("summary")?,
            fields: default_snapshot(
                &row.get::<_, String>("roses_md")?,
                &row.get::<_, String>("thorns_md")?,
                &row.get::<_, String>("help_needed_md")?,
                &row.get::<_, String>("other_notes_md")?,
            ),
            created_at: parse_dt(&row.get::<_, String>("created_at")?)?,
            updated_at: parse_dt(&row.get::<_, String>("updated_at")?)?,
        });
    }

    let mut action_items = Vec::new();
    let mut stmt = conn.prepare(
        "SELECT id, person_id, source_meeting_id, text, status, carried_from_id, \
         carry_count, pinned, done_at, created_at, updated_at, comment \
         FROM action_items ORDER BY id",
    )?;
    let mut rows = stmt.query([])?;
    while let Some(row) = rows.next()? {
        if action_items.len() >= MAX_LEGACY_ROWS {
            return Err(too_many_legacy_rows("action_items"));
        }
        action_items.push(ActionItem {
            id: row.get("id")?,
            person_id: row.get("person_id")?,
            source_meeting_id: row.get("source_meeting_id")?,
            text: row.get("text")?,
            status: ItemStatus::from_str(&row.get::<_, String>("status")?)?,
            comment: row.get("comment")?,
            carried_from_id: row.get("carried_from_id")?,
            carry_count: row.get("carry_count")?,
            pinned: row.get::<_, i64>("pinned")? != 0,
            done_at: row
                .get::<_, Option<String>>("done_at")?
                .as_deref()
                .map(parse_dt)
                .transpose()?,
            created_at: parse_dt(&row.get::<_, String>("created_at")?)?,
            updated_at: parse_dt(&row.get::<_, String>("updated_at")?)?,
        });
    }

    let mut calendar_feeds = Vec::new();
    let mut stmt = conn.prepare(
        "SELECT id, label, source_kind, source, etag, last_sync_at, last_checked_at \
         FROM calendar_feeds ORDER BY id",
    )?;
    let mut rows = stmt.query([])?;
    while let Some(row) = rows.next()? {
        if calendar_feeds.len() >= MAX_LEGACY_ROWS {
            return Err(too_many_legacy_rows("calendar_feeds"));
        }
        calendar_feeds.push(CalendarFeed {
            id: row.get("id")?,
            label: row.get("label")?,
            source_kind: FeedSourceKind::from_str(&row.get::<_, String>("source_kind")?)?,
            source: row.get("source")?,
            etag: row.get("etag")?,
            last_sync_at: row
                .get::<_, Option<String>>("last_sync_at")?
                .as_deref()
                .map(parse_dt)
                .transpose()?,
            last_checked_at: row
                .get::<_, Option<String>>("last_checked_at")?
                .as_deref()
                .map(parse_dt)
                .transpose()?,
        });
    }

    let mut calendar_events = Vec::new();
    let mut event_overrides = Vec::new();
    let mut stmt = conn.prepare(
        "SELECT id, feed_id, uid, person_id, summary, attendees, start_at, end_at, \
         start_override_at, end_override_at, person_override_id \
         FROM calendar_events ORDER BY id",
    )?;
    let mut rows = stmt.query([])?;
    while let Some(row) = rows.next()? {
        if calendar_events.len() >= MAX_LEGACY_ROWS {
            return Err(too_many_legacy_rows("calendar_events"));
        }
        let id: i64 = row.get("id")?;
        calendar_events.push(CalendarEvent {
            id,
            feed_id: row.get("feed_id")?,
            uid: row.get("uid")?,
            person_id: row.get("person_id")?,
            summary: row.get("summary")?,
            attendees: attendees_from_db(&row.get::<_, String>("attendees")?),
            start_at: parse_dt(&row.get::<_, String>("start_at")?)?,
            end_at: row
                .get::<_, Option<String>>("end_at")?
                .as_deref()
                .map(parse_dt)
                .transpose()?,
            // The kind is derived from the owning feed's source at read time,
            // so nothing here is ever stored; `Feed` never leaves the read.
            kind: EventKind::Feed,
        });
        event_overrides.push(EventOverrides {
            event_id: id,
            person_override_id: row.get("person_override_id")?,
            start_override_at: row.get("start_override_at")?,
            end_override_at: row.get("end_override_at")?,
        });
    }

    let mut settings = Vec::new();
    let mut stmt = conn.prepare("SELECT key, value FROM settings ORDER BY key")?;
    let mut rows = stmt.query([])?;
    while let Some(row) = rows.next()? {
        if settings.len() >= MAX_LEGACY_ROWS {
            return Err(too_many_legacy_rows("settings"));
        }
        // The old table declared `value INTEGER` but held whatever the app
        // wrote — NULL, text, or integer — and each row's real type is kept,
        // because the readers answer by type.
        let value = match row.get::<_, SqlValue>("value")? {
            SqlValue::Null => Value::Null,
            SqlValue::Integer(i) => Value::I64(i),
            SqlValue::Real(f) => Value::F64(f),
            SqlValue::Text(t) => Value::String(t),
            SqlValue::Blob(b) => Value::Bytes(b),
        };
        settings.push((row.get::<_, String>("key")?, value));
    }

    let mut skipped_dates = Vec::new();
    let mut stmt = conn.prepare(
        "SELECT person_id, date FROM person_skipped_dates ORDER BY person_id, date",
    )?;
    let mut rows = stmt.query([])?;
    while let Some(row) = rows.next()? {
        if skipped_dates.len() >= MAX_LEGACY_ROWS {
            return Err(too_many_legacy_rows("skipped_dates"));
        }
        skipped_dates.push((row.get("person_id")?, parse_date(&row.get::<_, String>("date")?)?));
    }

    Ok(LegacyData {
        people,
        meetings,
        action_items,
        calendar_feeds,
        calendar_events,
        event_overrides,
        settings,
        skipped_dates,
    })
}

/// The frozen snapshot a legacy meeting carries: the built-in default's
/// fields — the same four, with the same labels and email flags — holding the
/// four note columns. This is the snapshot a v1-shaped backup row restores
/// with, so an import and a restore agree on what a legacy meeting is.
fn default_snapshot(
    roses: &str,
    thorns: &str,
    help_needed: &str,
    other_notes: &str,
) -> Vec<MeetingField> {
    Schema::default_schema()
        .fields
        .iter()
        .map(|f| MeetingField {
            key: f.key.clone(),
            label: f.label.clone(),
            email: f.email,
            value: match f.key.as_str() {
                "roses" => roses.to_string(),
                "thorns" => thorns.to_string(),
                "help_needed" => help_needed.to_string(),
                "other_notes" => other_notes.to_string(),
                _ => String::new(),
            },
        })
        .collect()
}

/// Write the imported rows as documents — every mapper is the ordinary one
/// the app writes with, so an imported document is indistinguishable from one
/// the app recorded. The marker rides in the same transaction: the import and
/// the fact that it ran commit together, so a failure halfway writes neither.
fn write_imported(
    data: &LegacyData,
    tx: &NitriteTransaction,
) -> NitriteResult<LegacyImportReport> {
    for person in &data.people {
        tx.collection(PEOPLE)?.insert(person_to_doc(person)?)?;
    }
    for meeting in &data.meetings {
        tx.collection(MEETINGS)?.insert(meeting_to_doc(meeting)?)?;
    }
    for item in &data.action_items {
        tx.collection(ACTION_ITEMS)?.insert(item_to_doc(item)?)?;
    }
    for feed in &data.calendar_feeds {
        tx.collection(CALENDAR_FEEDS)?.insert(feed_to_doc(feed)?)?;
    }
    for event in &data.calendar_events {
        let mut doc = event_to_doc(event)?;
        // The override keys are not part of `CalendarEvent` — the reader
        // answers effective values — so they rode beside it and are patched
        // onto the document here.
        if let Some(overrides) = data.event_overrides.iter().find(|o| o.event_id == event.id) {
            put_opt_i64(&mut doc, "person_override_id", overrides.person_override_id)?;
            put_opt_str(&mut doc, "start_override_at", overrides.start_override_at.as_deref())?;
            put_opt_str(&mut doc, "end_override_at", overrides.end_override_at.as_deref())?;
        }
        tx.collection(CALENDAR_EVENTS)?.insert(doc)?;
    }
    for (key, value) in &data.settings {
        let mut doc = Document::new();
        doc.put("key", key.clone())?;
        doc.put("value", value.clone())?;
        tx.collection(SETTINGS)?.insert(doc)?;
    }
    for (person_id, date) in &data.skipped_dates {
        skips::skip_in(tx, *person_id, *date)?;
    }
    let mut marker = Document::new();
    marker.put("key", IMPORT_MARKER)?;
    marker.put("value", Value::Bool(true))?;
    tx.collection(META)?.insert(marker)?;
    Ok(LegacyImportReport {
        people: data.people.len() as i64,
        meetings: data.meetings.len() as i64,
        action_items: data.action_items.len() as i64,
        calendar_feeds: data.calendar_feeds.len() as i64,
        calendar_events: data.calendar_events.len() as i64,
        settings: data.settings.len() as i64,
        skipped_dates: data.skipped_dates.len() as i64,
    })
}

#[cfg(test)]
mod tests {
    use std::path::Path;
    use std::str::FromStr;

    use rusqlite::Connection;
    use tempfile::TempDir;

    use crate::db::{Store, all_documents, MEETINGS, META, PEOPLE, SETTINGS};
    use crate::domain::{Cadence, FeedSourceKind, ItemStatus, MeetingField, parse_date, parse_dt};
    use crate::repository::people::PersonDraft;
    use crate::repository::{calendar, items, meetings, people, settings, skips};
    use crate::service::Service;

    use super::*;

    /// The legacy database's data tables, column for column as the last SQL
    /// build left them. The FTS5 mirrors are not here because they never were
    /// content — the new search reads the documents themselves.
    const LEGACY_DDL: &str = "
        CREATE TABLE people (
            id INTEGER PRIMARY KEY,
            name TEXT NOT NULL,
            email TEXT,
            team TEXT,
            cadence TEXT NOT NULL,
            cadence_anchor TEXT,
            color_seed INTEGER NOT NULL,
            notes TEXT NOT NULL,
            is_archived INTEGER NOT NULL,
            created_at TEXT NOT NULL,
            updated_at TEXT NOT NULL,
            series_time TEXT
        );
        CREATE TABLE meetings (
            id INTEGER PRIMARY KEY,
            person_id INTEGER NOT NULL,
            occurred_at TEXT NOT NULL,
            duration_min INTEGER,
            channel TEXT,
            summary TEXT NOT NULL,
            other_notes_md TEXT NOT NULL,
            created_at TEXT NOT NULL,
            updated_at TEXT NOT NULL,
            roses_md TEXT NOT NULL,
            thorns_md TEXT NOT NULL,
            help_needed_md TEXT NOT NULL
        );
        CREATE TABLE action_items (
            id INTEGER PRIMARY KEY,
            person_id INTEGER NOT NULL,
            source_meeting_id INTEGER,
            text TEXT NOT NULL,
            status TEXT NOT NULL,
            carried_from_id INTEGER,
            carry_count INTEGER NOT NULL,
            pinned INTEGER NOT NULL,
            done_at TEXT,
            created_at TEXT NOT NULL,
            updated_at TEXT NOT NULL,
            comment TEXT
        );
        CREATE TABLE calendar_feeds (
            id INTEGER PRIMARY KEY,
            label TEXT NOT NULL,
            source_kind TEXT NOT NULL,
            source TEXT NOT NULL,
            etag TEXT,
            last_sync_at TEXT,
            last_checked_at TEXT
        );
        CREATE TABLE calendar_events (
            id INTEGER PRIMARY KEY,
            feed_id INTEGER NOT NULL,
            uid TEXT NOT NULL,
            person_id INTEGER,
            summary TEXT NOT NULL,
            attendees TEXT NOT NULL,
            start_at TEXT NOT NULL,
            end_at TEXT,
            start_override_at TEXT,
            end_override_at TEXT,
            person_override_id INTEGER
        );
        CREATE TABLE settings (
            key TEXT PRIMARY KEY,
            value
        );
        CREATE TABLE person_skipped_dates (
            person_id INTEGER NOT NULL,
            date TEXT NOT NULL,
            PRIMARY KEY (person_id, date)
        );
    ";

    /// A small but thorough legacy database. The ids are deliberately not
    /// 1..n, so an import that renumbered would be caught. Optionals appear
    /// in both states, one event carries overrides, and the settings hold all
    /// three value shapes the real database proved (NULL, text, integer).
    fn write_legacy_database(path: &Path) {
        let conn = Connection::open(path).unwrap();
        conn.execute_batch(LEGACY_DDL).unwrap();
        conn.execute_batch(
            "
            INSERT INTO people VALUES
                (7, 'Ada Lovelace', 'ada@example.com', 'Platform', 'weekly',
                 '2026-01-01', 42, 'notes', 1,
                 '2026-01-01T00:00:00Z', '2026-01-02T00:00:00Z', '09:30'),
                (8, 'Grace Hopper', NULL, NULL, 'none',
                 NULL, 7, '', 0,
                 '2026-01-03T00:00:00Z', '2026-01-03T00:00:00Z', NULL);
            INSERT INTO meetings VALUES
                (9, 7, '2026-01-05T09:00:00Z', 30, 'Zoom', 'Weekly sync',
                 'other notes', '2026-01-05T09:00:00Z', '2026-01-05T10:00:00Z',
                 'roses text', 'thorns text', 'help text'),
                (10, 8, '2026-01-06T09:00:00Z', NULL, NULL, 'First sync',
                 '', '2026-01-06T09:00:00Z', '2026-01-06T09:00:00Z',
                 '', '', '');
            INSERT INTO action_items VALUES
                (11, 7, 9, 'ship it', 'open', NULL, 0, 0, NULL,
                 '2026-01-05T10:00:00Z', '2026-01-05T10:00:00Z', NULL),
                (12, 7, NULL, 'carried task', 'carried', 11, 2, 1, NULL,
                 '2026-01-04T10:00:00Z', '2026-01-05T10:00:00Z', 'a comment');
            INSERT INTO calendar_feeds VALUES
                (13, 'Work Cal', 'url', 'https://example.com/cal.ics',
                 'W/\"etag\"', '2026-01-04T00:00:00Z', '2026-01-04T00:01:00Z');
            INSERT INTO calendar_events VALUES
                (14, 13, 'uid-1', 7, '1:1 with Ada',
                 'ada@example.com' || char(10) || 'other@example.com',
                 '2026-01-06T09:00:00Z', '2026-01-06T09:30:00Z',
                 NULL, NULL, NULL),
                (15, 13, 'uid-2', 7, 'Moved 1:1', 'ada@example.com',
                 '2026-01-07T09:00:00Z', NULL,
                 '2026-01-08T10:00:00Z', NULL, 8);
            INSERT INTO settings (key, value) VALUES
                ('user_email', NULL),
                ('obsidian_folder', '/Users/ada/Vault'),
                ('feed_refresh_minutes', 30);
            INSERT INTO person_skipped_dates VALUES (7, '2026-01-15');
            ",
        )
        .unwrap();
    }

    #[test]
    fn a_legacy_database_imports_verbatim_beside_itself() {
        let dir = TempDir::new().unwrap();
        write_legacy_database(&dir.path().join("tom.db"));
        let store = Store::open_file(&dir.path().join("nitrite")).unwrap();
        import_legacy_if_present(&store).unwrap();

        // People: the legacy ids survive verbatim (7 and 8, not 1 and 2),
        // and the ordinary reader answers them.
        let ada = people::get(&store, 7).unwrap();
        assert_eq!(ada.name, "Ada Lovelace");
        assert_eq!(ada.email.as_deref(), Some("ada@example.com"));
        assert_eq!(ada.team.as_deref(), Some("Platform"));
        assert_eq!(ada.cadence, Cadence::from_str("weekly").unwrap());
        assert_eq!(ada.cadence_anchor, parse_date("2026-01-01").ok());
        assert_eq!(ada.series_time.as_deref(), Some("09:30"));
        assert_eq!(ada.color_seed, 42);
        assert!(ada.is_archived);
        assert_eq!(ada.created_at, parse_dt("2026-01-01T00:00:00Z").unwrap());
        assert_eq!(ada.updated_at, parse_dt("2026-01-02T00:00:00Z").unwrap());

        // The minimal person: every optional Null, and the reader answers None.
        let grace = people::get(&store, 8).unwrap();
        assert_eq!(grace.name, "Grace Hopper");
        assert_eq!(grace.email, None);
        assert_eq!(grace.team, None);
        assert_eq!(grace.cadence, Cadence::from_str("none").unwrap());
        assert_eq!(grace.cadence_anchor, None);
        assert_eq!(grace.series_time, None);
        assert!(!grace.is_archived);

        // Meetings: optionals in both states.
        let weekly = meetings::get(&store, 9).unwrap();
        assert_eq!(weekly.person_id, 7);
        assert_eq!(weekly.occurred_at, parse_dt("2026-01-05T09:00:00Z").unwrap());
        assert_eq!(weekly.duration_min, Some(30));
        assert_eq!(weekly.channel.as_deref(), Some("Zoom"));
        assert_eq!(weekly.summary, "Weekly sync");
        let first = meetings::get(&store, 10).unwrap();
        assert_eq!(first.duration_min, None);
        assert_eq!(first.channel, None);

        // Action items: the carry link, the comment, and both flags.
        let shipped = items::get(&store, 11).unwrap();
        assert_eq!(shipped.text, "ship it");
        assert_eq!(shipped.status, ItemStatus::from_str("open").unwrap());
        assert_eq!(shipped.source_meeting_id, Some(9));
        let carried = items::get(&store, 12).unwrap();
        assert_eq!(carried.status, ItemStatus::from_str("carried").unwrap());
        assert_eq!(carried.carried_from_id, Some(11));
        assert_eq!(carried.carry_count, 2);
        assert!(carried.pinned);
        assert_eq!(carried.comment.as_deref(), Some("a comment"));

        // Feeds keep their stamps; events keep overrides — the override wins
        // at read time, exactly as the app reads it today.
        let feed = calendar::get_feed(&store, 13).unwrap();
        assert_eq!(feed.label, "Work Cal");
        assert_eq!(feed.source_kind, FeedSourceKind::from_str("url").unwrap());
        assert_eq!(feed.etag.as_deref(), Some("W/\"etag\""));
        assert_eq!(feed.last_sync_at, parse_dt("2026-01-04T00:00:00Z").ok());
        assert_eq!(feed.last_checked_at, Some(parse_dt("2026-01-04T00:01:00Z").unwrap()));
        let plain = calendar::get_event(&store, 14).unwrap();
        assert_eq!(plain.uid, "uid-1");
        assert_eq!(plain.person_id, Some(7));
        assert_eq!(
            plain.attendees,
            vec!["ada@example.com".to_string(), "other@example.com".to_string()]
        );
        let moved = calendar::get_event(&store, 15).unwrap();
        assert_eq!(moved.person_id, Some(8), "the person override wins");
        assert_eq!(
            moved.start_at,
            parse_dt("2026-01-08T10:00:00Z").unwrap(),
            "the start override wins"
        );
        assert_eq!(moved.end_at, None);

        // Settings keep their three states: the NULL document, the text
        // document, and the integer document.
        assert_eq!(settings::user_email(&store).unwrap(), None);
        assert_eq!(
            settings::obsidian_folder(&store).unwrap().as_deref(),
            Some("/Users/ada/Vault")
        );
        assert_eq!(settings::refresh_minutes(&store).unwrap(), Some(30));

        // Skips ride across, (person, date) markers with no id.
        assert_eq!(
            skips::dates_for(&store, 7).unwrap(),
            vec![parse_date("2026-01-15").unwrap()]
        );

        // The next create cannot collide with an imported id: one past the
        // highest imported person id.
        let fresh = people::create(
            &store,
            &PersonDraft {
                name: "New Person".into(),
                email: None,
                team: None,
                cadence: Cadence::from_str("none").unwrap(),
                cadence_anchor: None,
                series_time: None,
                notes: String::new(),
            },
        )
        .unwrap();
        assert_eq!(fresh.id, 9);
    }

    #[test]
    fn a_legacy_meeting_carries_the_default_four_field_snapshot() {
        let dir = TempDir::new().unwrap();
        write_legacy_database(&dir.path().join("tom.db"));
        let store = Store::open_file(&dir.path().join("nitrite")).unwrap();
        import_legacy_if_present(&store).unwrap();

        let weekly = meetings::get(&store, 9).unwrap();
        assert_eq!(
            weekly.fields,
            vec![
                MeetingField { key: "roses".into(), label: "Roses".into(), email: true, value: "roses text".into() },
                MeetingField { key: "thorns".into(), label: "Thorns".into(), email: true, value: "thorns text".into() },
                MeetingField { key: "help_needed".into(), label: "Help Needed".into(), email: true, value: "help text".into() },
                MeetingField { key: "other_notes".into(), label: "Other Notes".into(), email: false, value: "other notes".into() },
            ]
        );

        // A meeting whose columns were all empty carries the same snapshot
        // with empty values — the shape, not the content, is what freezes.
        let first = meetings::get(&store, 10).unwrap();
        assert_eq!(first.fields.len(), 4);
        assert!(first.fields.iter().all(|f| f.value.is_empty()));
        assert!(first.fields[0].email);
        assert!(first.fields[1].email);
        assert!(first.fields[2].email);
        assert!(!first.fields[3].email);
    }

    #[test]
    fn the_import_runs_once_and_leaves_the_legacy_file_untouched() {
        let dir = TempDir::new().unwrap();
        let legacy = dir.path().join("tom.db");
        write_legacy_database(&legacy);
        let before = std::fs::read(&legacy).unwrap();

        let store_path = dir.path().join("nitrite");
        let store = Store::open_file(&store_path).unwrap();
        let report = import_legacy_if_present(&store).unwrap().expect("the import ran");
        assert_eq!(report.people, 2);
        assert_eq!(report.meetings, 2);
        assert_eq!(report.action_items, 2);
        assert_eq!(report.calendar_feeds, 1);
        assert_eq!(report.calendar_events, 2);
        assert_eq!(report.settings, 3);
        assert_eq!(report.skipped_dates, 1);

        // The marker is in meta, under the exact key the guard checks — the
        // string is pinned, because a changed marker would re-import into a
        // store that already holds the data.
        let marked = all_documents(&store, META).unwrap();
        assert!(
            marked.iter().any(|d| {
                d.get("key")
                    .ok()
                    .and_then(|v| v.as_string().cloned())
                    .as_deref()
                    == Some("legacy_import")
            }),
            "the marker document is missing from meta"
        );

        // The legacy file is byte-for-byte what it was: the import reads a
        // copy and never opens the original for writing.
        assert_eq!(std::fs::read(&legacy).unwrap(), before);
        store.close().unwrap();

        // The second open is a no-op — and no document is written twice.
        let store = Store::open_file(&store_path).unwrap();
        assert!(import_legacy_if_present(&store).unwrap().is_none());
        assert_eq!(all_documents(&store, PEOPLE).unwrap().len(), 2);
        assert_eq!(all_documents(&store, MEETINGS).unwrap().len(), 2);
        assert_eq!(all_documents(&store, SETTINGS).unwrap().len(), 3);
    }

    #[test]
    fn a_store_without_a_legacy_neighbour_imports_nothing_and_writes_no_marker() {
        let dir = TempDir::new().unwrap();
        let store_path = dir.path().join("nitrite");
        let store = Store::open_file(&store_path).unwrap();
        assert!(import_legacy_if_present(&store).unwrap().is_none());
        assert!(all_documents(&store, PEOPLE).unwrap().is_empty());
        // No marker: a legacy database dropped in later still gets imported —
        // the absence of the marker is what keeps that door open.
        assert!(all_documents(&store, META).unwrap().is_empty());
        store.close().unwrap();

        write_legacy_database(&dir.path().join("tom.db"));
        let store = Store::open_file(&store_path).unwrap();
        assert!(import_legacy_if_present(&store).unwrap().is_some());
        assert_eq!(all_documents(&store, PEOPLE).unwrap().len(), 2);
    }

    #[test]
    fn the_service_open_path_imports_by_itself() {
        let dir = TempDir::new().unwrap();
        write_legacy_database(&dir.path().join("tom.db"));
        let service = Service::open_file(&dir.path().join("nitrite")).unwrap();
        // The import ran off the open path — no call asked for it.
        assert_eq!(service.get_person(7).unwrap().name, "Ada Lovelace");
        assert_eq!(service.get_meeting(9).unwrap().summary, "Weekly sync");
    }

    #[test]
    fn the_scratch_directory_is_private_and_exclusive() {
        // The scratch holds another process's database bytes for the read:
        // owner-only permissions, and a name that refuses a collision —
        // the old predictable temp name was a race and symlink target.
        let dir = TempDir::new().unwrap();
        write_legacy_database(&dir.path().join("tom.db"));
        let legacy = dir.path().join("tom.db");
        let scratch = legacy_copy(&legacy).unwrap();
        assert!(scratch.join("tom.db").is_file());
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            let mode = std::fs::metadata(&scratch).unwrap().permissions().mode();
            assert_eq!(mode & 0o777, 0o700, "the scratch must be owner-only");
        }
        // Exclusive: the same path cannot be taken twice.
        assert!(std::fs::create_dir(&scratch).is_err());
        std::fs::remove_dir_all(&scratch).unwrap();
    }

    #[test]
    fn a_corrupt_legacy_file_is_refused_whole() {
        // Junk where tom.db should be: the copy is read and refused, no row
        // lands, and the failure path leaves no scratch behind.
        let dir = TempDir::new().unwrap();
        std::fs::write(dir.path().join("tom.db"), b"this is not a sqlite database").unwrap();
        let store = Store::open_file(&dir.path().join("nitrite")).unwrap();
        assert!(import_legacy_if_present(&store).is_err());
        assert!(all_documents(&store, PEOPLE).unwrap().is_empty());
        assert!(all_documents(&store, META).unwrap().is_empty());
    }

    #[test]
    fn an_oversized_legacy_file_is_refused_before_it_is_copied() {
        // A file past the cap is not a 1:1 history: one stat refuses it,
        // before any copy spends disk on it.
        let dir = TempDir::new().unwrap();
        std::fs::write(
            dir.path().join("tom.db"),
            vec![0u8; MAX_LEGACY_BYTES as usize + 1],
        )
        .unwrap();
        let store = Store::open_file(&dir.path().join("nitrite")).unwrap();
        let err = import_legacy_if_present(&store).unwrap_err().to_string();
        assert!(err.contains("too large"), "{err}");
    }

    #[test]
    fn a_legacy_series_time_outside_the_valid_shape_is_refused() {
        // The legacy row bypassed the form's door: a hand-mangled series
        // time refuses the import here rather than land malformed in the
        // store (reads fall back to the default time, but the door is what
        // keeps stores clean).
        let dir = TempDir::new().unwrap();
        let legacy = dir.path().join("tom.db");
        {
            let conn = Connection::open(&legacy).unwrap();
            conn.execute_batch(LEGACY_DDL).unwrap();
            conn.execute(
                "INSERT INTO people VALUES
                 (1, 'Ada', NULL, NULL, 'weekly', NULL, 0, '', 0,
                  '2026-01-01T00:00:00Z', '2026-01-01T00:00:00Z', '9:00')",
                [],
            )
            .unwrap();
        }
        let store = Store::open_file(&dir.path().join("nitrite")).unwrap();
        let err = import_legacy_if_present(&store).unwrap_err().to_string();
        assert!(err.contains("HH:MM"), "{err}");
        // The refusal is whole: nothing was imported.
        assert!(all_documents(&store, PEOPLE).unwrap().is_empty());
        assert!(all_documents(&store, META).unwrap().is_empty());
    }

    #[test]
    fn an_import_refuses_a_store_that_already_holds_live_data() {
        // A refused import retries on later opens — and live data created
        // since would collide with the verbatim ids and settings the import
        // writes. The import proceeds only into a store with no user
        // documents; `meta` (the markers) does not count.
        let dir = TempDir::new().unwrap();
        write_legacy_database(&dir.path().join("tom.db"));

        // The proceeding path: an empty store beside the legacy file takes
        // the import.
        let fresh = Store::open_file(&dir.path().join("nitrite")).unwrap();
        assert!(import_legacy_if_present(&fresh).unwrap().is_some());
        drop(fresh);

        // The refusing path: the same file beside a store holding live data
        // is refused whole.
        let live = Store::open_file(&dir.path().join("live")).unwrap();
        people::create(
            &live,
            &PersonDraft {
                name: "Live".into(),
                email: None,
                team: None,
                cadence: Cadence::None,
                cadence_anchor: None,
                series_time: None,
                notes: String::new(),
            },
        )
        .unwrap();
        let err = import_legacy_if_present(&live).unwrap_err().to_string();
        assert!(err.contains("refused"), "{err}");
        // Nothing landed beside the live row.
        assert_eq!(all_documents(&live, PEOPLE).unwrap().len(), 1);
        assert!(all_documents(&live, SETTINGS).unwrap().is_empty());
        drop(live);

        // Through the open door: the open succeeds, the reason rides in
        // `legacy_import_refused`, and the live person is the only one.
        let svc = Service::open_file(&dir.path().join("live")).unwrap();
        let refusal = legacy_refusal(&svc.store()).unwrap().unwrap();
        assert!(refusal.contains("refused"), "{refusal}");
        let people = svc.list_people(true).unwrap();
        assert_eq!(people.len(), 1);
        assert_eq!(people[0].name, "Live");
    }
}