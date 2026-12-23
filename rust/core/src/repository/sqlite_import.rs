//! One-time import of a pre-Nitrite SQLite `tom.db` into a Nitrite store.
//!
//! Runs on every `Service::open_file` after the Nitrite store opens. If
//! `tom.db` sits beside the store directory and the Nitrite store is still
//! empty, all rows are read from SQLite (migrating to latest first) and
//! written through the same transaction shape as a restore. Only after a
//! verified write are `tom.db`, `tom.db-wal`, and `tom.db-shm` deleted.
//! A non-empty Nitrite store leaves `tom.db` untouched — importing over
//! live data would destroy the newer copy.

use std::path::Path;
use std::str::FromStr;

use chrono::{NaiveDate, Utc};
use rusqlite::Connection;

use crate::db::Store;
use crate::domain::{
    fmt_date, parse_date, parse_dt, ActionItem, CalendarEvent, CalendarFeed, Cadence, EventKind,
    FeedSourceKind, ItemStatus, Meeting, MeetingField, Person,
};
use crate::error::{Result, TomError};
use crate::repository::{calendar, items, meetings, people, TableCounts};

const MIGRATIONS: &[&str] = &[
    include_str!("../migrations/0001_init.sql"),
    include_str!("../migrations/0002_feed_check.sql"),
    include_str!("../migrations/0003_settings.sql"),
    include_str!("../migrations/0004_event_overrides.sql"),
    include_str!("../migrations/0005_person_override.sql"),
    include_str!("../migrations/0006_recurring_series.sql"),
    include_str!("../migrations/0007_item_comment.sql"),
    include_str!("../migrations/0008_meeting_note_fields.sql"),
];

fn migrate(conn: &mut Connection) -> Result<()> {
    let migrations = rusqlite_migration::Migrations::new(
        MIGRATIONS
            .iter()
            .map(|sql| rusqlite_migration::M::up(sql))
            .collect(),
    );
    migrations.validate()?;
    migrations.to_latest(conn)?;
    Ok(())
}

fn default_fields(
    roses: &str,
    thorns: &str,
    help: &str,
    other: &str,
) -> Vec<MeetingField> {
    vec![
        MeetingField { key: "roses".into(), label: "Roses".into(), email: true, value: roses.into() },
        MeetingField { key: "thorns".into(), label: "Thorns".into(), email: true, value: thorns.into() },
        MeetingField { key: "help_needed".into(), label: "Help Needed".into(), email: true, value: help.into() },
        MeetingField { key: "other_notes".into(), label: "Other Notes".into(), email: false, value: other.into() },
    ]
}

fn opt_str(v: Option<String>) -> Option<String> {
    v.filter(|s| !s.is_empty())
}

fn read_people(conn: &Connection) -> Result<Vec<Person>> {
    let mut stmt = conn.prepare(
        "SELECT id, name, email, team, cadence, cadence_anchor, color_seed, notes, is_archived, created_at, updated_at, series_time FROM people ORDER BY id",
    )?;
    let rows = stmt.query_map([], |r| {
        Ok((
            r.get::<_, i64>(0)?,
            r.get::<_, String>(1)?,
            r.get::<_, Option<String>>(2)?,
            r.get::<_, Option<String>>(3)?,
            r.get::<_, String>(4)?,
            r.get::<_, Option<String>>(5)?,
            r.get::<_, i64>(6)?,
            r.get::<_, String>(7)?,
            r.get::<_, i64>(8)?,
            r.get::<_, String>(9)?,
            r.get::<_, String>(10)?,
            r.get::<_, Option<String>>(11)?,
        ))
    })?;
    let mut out = Vec::new();
    for row in rows {
        let (id, name, email, team, cadence, anchor, color_seed, notes, archived, created, updated, series_time) = row?;
        out.push(Person {
            id,
            name,
            email: opt_str(email),
            team: opt_str(team),
            cadence: Cadence::from_str(&cadence)?,
            cadence_anchor: anchor.as_deref().map(parse_date).transpose()?,
            series_time: opt_str(series_time),
            color_seed,
            notes,
            is_archived: archived != 0,
            created_at: parse_dt(&created)?,
            updated_at: parse_dt(&updated)?,
        });
    }
    Ok(out)
}

fn read_meetings(conn: &Connection) -> Result<Vec<Meeting>> {
    let mut stmt = conn.prepare(
        "SELECT id, person_id, occurred_at, duration_min, channel, summary, other_notes_md, created_at, updated_at, roses_md, thorns_md, help_needed_md FROM meetings ORDER BY id",
    )?;
    let rows = stmt.query_map([], |r| {
        Ok((
            r.get::<_, i64>(0)?,
            r.get::<_, i64>(1)?,
            r.get::<_, String>(2)?,
            r.get::<_, Option<i64>>(3)?,
            r.get::<_, Option<String>>(4)?,
            r.get::<_, String>(5)?,
            r.get::<_, Option<String>>(6)?,
            r.get::<_, String>(7)?,
            r.get::<_, String>(8)?,
            r.get::<_, Option<String>>(9)?,
            r.get::<_, Option<String>>(10)?,
            r.get::<_, Option<String>>(11)?,
        ))
    })?;
    let mut out = Vec::new();
    for row in rows {
        let (id, person_id, occurred, duration, channel, summary, other, created, updated, roses, thorns, help) = row?;
        out.push(Meeting {
            id,
            person_id,
            occurred_at: parse_dt(&occurred)?,
            duration_min: duration,
            channel: opt_str(channel),
            summary,
            fields: default_fields(
                roses.as_deref().unwrap_or_default(),
                thorns.as_deref().unwrap_or_default(),
                help.as_deref().unwrap_or_default(),
                other.as_deref().unwrap_or_default(),
            ),
            created_at: parse_dt(&created)?,
            updated_at: parse_dt(&updated)?,
        });
    }
    Ok(out)
}

fn read_items(conn: &Connection) -> Result<Vec<ActionItem>> {
    let mut stmt = conn.prepare(
        "SELECT id, person_id, source_meeting_id, text, status, comment, carried_from_id, carry_count, pinned, done_at, created_at, updated_at FROM action_items ORDER BY id",
    )?;
    let rows = stmt.query_map([], |r| {
        Ok((
            r.get::<_, i64>(0)?,
            r.get::<_, i64>(1)?,
            r.get::<_, Option<i64>>(2)?,
            r.get::<_, String>(3)?,
            r.get::<_, String>(4)?,
            r.get::<_, Option<String>>(5)?,
            r.get::<_, Option<i64>>(6)?,
            r.get::<_, i64>(7)?,
            r.get::<_, i64>(8)?,
            r.get::<_, Option<String>>(9)?,
            r.get::<_, String>(10)?,
            r.get::<_, String>(11)?,
        ))
    })?;
    let mut out = Vec::new();
    for row in rows {
        let (id, person_id, source, text, status, comment, carried_from, carry_count, pinned, done_at, created, updated) = row?;
        out.push(ActionItem {
            id,
            person_id,
            source_meeting_id: source,
            text,
            status: ItemStatus::from_str(&status)?,
            comment: opt_str(comment),
            carried_from_id: carried_from,
            carry_count,
            pinned: pinned != 0,
            done_at: done_at.as_deref().map(parse_dt).transpose()?,
            created_at: parse_dt(&created)?,
            updated_at: parse_dt(&updated)?,
        });
    }
    Ok(out)
}

fn read_feeds(conn: &Connection) -> Result<Vec<CalendarFeed>> {
    let mut stmt = conn.prepare(
        "SELECT id, label, source_kind, source, etag, last_sync_at, last_checked_at FROM calendar_feeds ORDER BY id",
    )?;
    let rows = stmt.query_map([], |r| {
        Ok((
            r.get::<_, i64>(0)?,
            r.get::<_, String>(1)?,
            r.get::<_, String>(2)?,
            r.get::<_, String>(3)?,
            r.get::<_, Option<String>>(4)?,
            r.get::<_, Option<String>>(5)?,
            r.get::<_, Option<String>>(6)?,
        ))
    })?;
    let mut out = Vec::new();
    for row in rows {
        let (id, label, kind, source, etag, last_sync, last_checked) = row?;
        out.push(CalendarFeed {
            id,
            label,
            source_kind: FeedSourceKind::from_str(&kind)?,
            source,
            etag: opt_str(etag),
            last_sync_at: last_sync.as_deref().map(parse_dt).transpose()?,
            last_checked_at: last_checked.as_deref().map(parse_dt).transpose()?,
        });
    }
    Ok(out)
}

fn read_events(conn: &Connection) -> Result<Vec<CalendarEvent>> {
    let mut stmt = conn.prepare(
        "SELECT id, feed_id, uid, person_id, summary, attendees, start_at, end_at, start_override_at, end_override_at, person_override_id FROM calendar_events ORDER BY id",
    )?;
    let rows = stmt.query_map([], |r| {
        Ok((
            r.get::<_, i64>(0)?,
            r.get::<_, i64>(1)?,
            r.get::<_, String>(2)?,
            r.get::<_, Option<i64>>(3)?,
            r.get::<_, String>(4)?,
            r.get::<_, String>(5)?,
            r.get::<_, String>(6)?,
            r.get::<_, Option<String>>(7)?,
            r.get::<_, Option<String>>(8)?,
            r.get::<_, Option<String>>(9)?,
            r.get::<_, Option<i64>>(10)?,
        ))
    })?;
    let mut out = Vec::new();
    for row in rows {
        let (id, feed_id, uid, person_id, summary, attendees, start, end, start_override, end_override, person_override) = row?;
        out.push(CalendarEvent {
            id,
            feed_id,
            uid,
            person_id: person_override.or(person_id),
            summary,
            attendees: attendees.split('\n').filter(|a| !a.is_empty()).map(|a| a.to_string()).collect(),
            start_at: start_override
                .as_deref()
                .map(parse_dt)
                .transpose()?
                .unwrap_or_else(|| parse_dt(&start).unwrap()),
            end_at: end_override
                .as_deref()
                .map(parse_dt)
                .transpose()?
                .or_else(|| end.as_deref().and_then(|s| parse_dt(s).ok())),
            kind: EventKind::Feed,
        });
    }
    Ok(out)
}

fn read_skips(conn: &Connection) -> Result<Vec<(i64, NaiveDate)>> {
    let mut stmt = conn.prepare("SELECT person_id, date FROM person_skipped_dates ORDER BY person_id, date")?;
    let rows = stmt.query_map([], |r| Ok((r.get::<_, i64>(0)?, r.get::<_, String>(1)?)))?;
    let mut out = Vec::new();
    for row in rows {
        let (person_id, date) = row?;
        out.push((person_id, parse_date(&date)?));
    }
    Ok(out)
}

fn read_all(conn: &mut Connection) -> Result<(Vec<Person>, Vec<Meeting>, Vec<ActionItem>, Vec<CalendarFeed>, Vec<CalendarEvent>, Vec<(i64, NaiveDate)>)> {
    Ok((
        read_people(conn)?,
        read_meetings(conn)?,
        read_items(conn)?,
        read_feeds(conn)?,
        read_events(conn)?,
        read_skips(conn)?,
    ))
}

/// Import `tom.db` beside the Nitrite store at `store_path` if present and
/// the store is empty. Returns true when an import happened.
pub fn import_sqlite_if_present(store: &Store, store_path: &Path) -> Result<bool> {
    let Some(parent) = store_path.parent() else { return Ok(false) };
    let tom_db = parent.join("tom.db");
    if !tom_db.is_file() {
        return Ok(false);
    }
    // Only into an empty store — importing over live data would lose it.
    let counts = crate::repository::counts(store)?;
    if counts.people > 0 || counts.meetings > 0 || counts.action_items > 0
        || counts.calendar_feeds > 0 || counts.calendar_events > 0
    {
        return Ok(false);
    }
    let mut conn = Connection::open(&tom_db)?;
    migrate(&mut conn)?;
    let (people, meetings, items, feeds, events, skips) = read_all(&mut conn)?;
    drop(conn);
    // Verify before writing: at least one row means the file is real.
    if people.is_empty() && meetings.is_empty() && items.is_empty() && feeds.is_empty() && events.is_empty() && skips.is_empty() {
        // Empty SQLite: still delete it — migration is complete (nothing to move).
        for suffix in ["", "-wal", "-shm"] {
            let _ = std::fs::remove_file(parent.join(format!("tom.db{suffix}")));
        }
        return Ok(true);
    }
    store.transaction(|tx| {
        let people_col = tx.collection(crate::db::PEOPLE)?;
        for p in &people {
            people_col.insert(people::person_to_doc(p)?)?;
        }
        let meetings_col = tx.collection(crate::db::MEETINGS)?;
        for m in &meetings {
            meetings_col.insert(meetings::meeting_to_doc(m)?)?;
        }
        let items_col = tx.collection(crate::db::ACTION_ITEMS)?;
        for i in &items {
            items_col.insert(items::item_to_doc(i)?)?;
        }
        let feeds_col = tx.collection(crate::db::CALENDAR_FEEDS)?;
        for f in &feeds {
            feeds_col.insert(calendar::feed_to_doc(f)?)?;
        }
        let events_col = tx.collection(crate::db::CALENDAR_EVENTS)?;
        for e in &events {
            events_col.insert(calendar::event_to_doc(e)?)?;
        }
        let skips_col = tx.collection(crate::db::SKIPPED_DATES)?;
        for (person_id, d) in &skips {
            let mut doc = nitrite::collection::Document::new();
            doc.put("person_id", *person_id)?;
            doc.put("date", fmt_date(*d))?;
            skips_col.insert(doc)?;
        }
        Ok(())
    })?;
    // Verify counts before deleting the source.
    let after = crate::repository::counts(store)?;
    let expected = TableCounts {
        people: people.len() as i64,
        meetings: meetings.len() as i64,
        action_items: items.len() as i64,
        calendar_feeds: feeds.len() as i64,
        calendar_events: events.len() as i64,
    };
    if after != expected {
        return Err(TomError::Io(format!(
            "SQLite import verification failed: expected {expected:?}, got {after:?}; tom.db kept"
        )));
    }
    for suffix in ["", "-wal", "-shm"] {
        let _ = std::fs::remove_file(parent.join(format!("tom.db{suffix}")));
    }
    Ok(true)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::db::Store;

    fn seed_sqlite(path: &Path) {
        let mut conn = Connection::open(path).unwrap();
        migrate(&mut conn).unwrap();
        conn.execute(
            "INSERT INTO people (id, name, cadence, cadence_anchor, color_seed, notes, is_archived, created_at, updated_at, series_time) VALUES (1, 'Ada', 'weekly', '2026-07-09', 42, '', 0, '2026-07-09T09:00:00Z', '2026-07-09T09:00:00Z', '09:00')",
            [],
        ).unwrap();
        conn.execute(
            "INSERT INTO meetings (id, person_id, occurred_at, duration_min, channel, summary, other_notes_md, created_at, updated_at, roses_md, thorns_md, help_needed_md) VALUES (1, 1, '2026-07-09T10:00:00Z', 30, NULL, 'Sync', 'other', '2026-07-09T10:00:00Z', '2026-07-09T10:00:00Z', 'rose', 'thorn', 'help')",
            [],
        ).unwrap();
    }

    #[test]
    fn sqlite_import_moves_rows_and_deletes_tom_db() {
        let dir = tempfile::tempdir().unwrap();
        seed_sqlite(&dir.path().join("tom.db"));
        let store_path = dir.path().join("nitrite");
        let store = Store::open_file(&store_path).unwrap();
        assert!(import_sqlite_if_present(&store, &store_path).unwrap());
        let counts = crate::repository::counts(&store).unwrap();
        assert_eq!(counts.people, 1);
        assert_eq!(counts.meetings, 1);
        assert!(!dir.path().join("tom.db").exists());
        assert!(!import_sqlite_if_present(&store, &store_path).unwrap());
    }

    #[test]
    fn sqlite_import_leaves_tom_db_when_store_nonempty() {
        let dir = tempfile::tempdir().unwrap();
        seed_sqlite(&dir.path().join("tom.db"));
        let store_path = dir.path().join("nitrite");
        let store = Store::open_file(&store_path).unwrap();
        let mut doc = nitrite::collection::Document::new();
        doc.put("id", 99_i64).unwrap();
        doc.put("name", "Existing").unwrap();
        store.collection(crate::db::PEOPLE).unwrap().insert(doc).unwrap();
        assert!(!import_sqlite_if_present(&store, &store_path).unwrap());
        assert!(dir.path().join("tom.db").exists());
    }
}
