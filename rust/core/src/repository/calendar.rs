//! Calendar feeds and events. The ICS *parsing* lives in the service layer;
//! this module persists parser output and answers "next event for person".

use std::collections::HashSet;
use std::str::FromStr;

use chrono::{DateTime, Duration, Utc};
use rusqlite::{Connection, params};

use crate::domain::{CalendarEvent, CalendarFeed, FeedSourceKind, ParsedEvent, fmt_dt, parse_dt};
use crate::error::{Result, TomError};
use crate::repository::required_text;
use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub struct ImportReport {
    pub inserted: i64,
    pub updated: i64,
}

const EVENT_COLS: &str = "id, feed_id, uid, person_id, summary, attendees, start_at, end_at";
const FEED_COLS: &str = "id, label, source_kind, source, etag, last_sync_at, last_checked_at";

fn attendees_to_db(attendees: &[String]) -> String {
    attendees
        .iter()
        .map(|a| a.trim().to_lowercase())
        .filter(|a| !a.is_empty())
        .collect::<Vec<_>>()
        .join("\n")
}

fn attendees_from_db(s: &str) -> Vec<String> {
    s.split('\n').filter(|a| !a.is_empty()).map(str::to_string).collect()
}

/// One row of `EVENT_COLS` read into a `CalendarEvent`, by column name. The
/// column order lives only in the SQL now.
fn row_to_event(r: &rusqlite::Row) -> Result<CalendarEvent> {
    Ok(CalendarEvent {
        id: r.get("id")?,
        feed_id: r.get("feed_id")?,
        uid: r.get("uid")?,
        person_id: r.get("person_id")?,
        summary: r.get("summary")?,
        attendees: attendees_from_db(&r.get::<_, String>("attendees")?),
        start_at: parse_dt(&r.get::<_, String>("start_at")?)?,
        end_at: r.get::<_, Option<String>>("end_at")?.as_deref().map(parse_dt).transpose()?,
    })
}

fn fetch_events(conn: &Connection, sql: &str, ps: &[&dyn rusqlite::ToSql]) -> Result<Vec<CalendarEvent>> {
    let mut stmt = conn.prepare(sql)?;
    let rows = stmt.query_and_then(rusqlite::params_from_iter(ps.iter()), row_to_event)?;
    // query_and_then folds stepping errors into the mapper's own through
    // `TomError`'s From<rusqlite::Error>, so one collect gathers both kinds.
    rows.collect()
}

/// Idempotent per (source_kind, source): re-upserting updates the label only.
pub fn upsert_feed(
    conn: &Connection,
    label: &str,
    kind: FeedSourceKind,
    source: &str,
) -> Result<i64> {
    let label = required_text(label, "feed label")?;
    let source = required_text(source, "feed source")?;
    Ok(conn.query_row(
        "INSERT INTO calendar_feeds (label, source_kind, source) VALUES (?1, ?2, ?3)
         ON CONFLICT(source_kind, source) DO UPDATE SET label = excluded.label
         RETURNING id",
        params![label, kind.as_str(), source],
        |r| r.get(0),
    )?)
}

/// Re-inserting a backed-up feed at its original id, etag and sync stamp:
/// `upsert_feed` keys on `(source_kind, source)` and clears neither, so it
/// cannot reproduce a file's row. See `people::restore` for the shape contract.
///
/// `last_checked_at` is not in the column list, and not because of an
/// oversight: the backup format does not carry it at all (`export_json` leaves
/// it out, so a version-1 file reads the same in either direction), which leaves
/// it NULL here. A restored database then asks its sources again soon instead of
/// honouring the stamp the exporting machine left behind — the honest state for
/// a fetch that has not happened since.
pub fn restore_feed(conn: &Connection, feed: &CalendarFeed) -> Result<()> {
    conn.execute(
        "INSERT INTO calendar_feeds (id, label, source_kind, source, etag, last_sync_at)
         VALUES (?1, ?2, ?3, ?4, ?5, ?6)",
        params![
            feed.id,
            feed.label,
            feed.source_kind.as_str(),
            feed.source,
            feed.etag,
            feed.last_sync_at.map(fmt_dt)
        ],
    )?;
    Ok(())
}

/// Re-inserting a backed-up event, person match and all — the matching the
/// import pipeline does from attendees has already been done, and the answer is
/// in the file.
pub fn restore_event(conn: &Connection, event: &CalendarEvent) -> Result<()> {
    conn.execute(
        "INSERT INTO calendar_events (id, feed_id, uid, person_id, summary, attendees, start_at,
                                      end_at)
         VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8)",
        params![
            event.id,
            event.feed_id,
            event.uid,
            event.person_id,
            event.summary,
            attendees_to_db(&event.attendees),
            fmt_dt(event.start_at),
            event.end_at.map(fmt_dt)
        ],
    )?;
    Ok(())
}

/// One row of `FEED_COLS` read into a `CalendarFeed`, by column name — one
/// mapper for both `get_feed` and `list_feeds`, where two hand-rolled
/// inline decodes used to agree only by habit. A value that fails to parse
/// now surfaces as itself from either door: `get_feed` used to report every
/// trouble, parse failures included, as "not found".
fn row_to_feed(r: &rusqlite::Row) -> Result<CalendarFeed> {
    Ok(CalendarFeed {
        id: r.get("id")?,
        label: r.get("label")?,
        source_kind: FeedSourceKind::from_str(&r.get::<_, String>("source_kind")?)?,
        source: r.get("source")?,
        etag: r.get("etag")?,
        last_sync_at: r.get::<_, Option<String>>("last_sync_at")?.as_deref().map(parse_dt).transpose()?,
        last_checked_at: r.get::<_, Option<String>>("last_checked_at")?.as_deref().map(parse_dt).transpose()?,
    })
}

pub fn get_feed(conn: &Connection, id: i64) -> Result<CalendarFeed> {
    let sql = format!("SELECT {FEED_COLS} FROM calendar_feeds WHERE id = ?1");
    // Only the absent row is "not found" — that sentence is unchanged; every
    // other trouble reports what actually went wrong.
    conn.query_row_and_then(&sql, params![id], row_to_feed)
        .map_err(|e| match e {
            TomError::Db(rusqlite::Error::QueryReturnedNoRows) => {
                TomError::NotFound { entity: "calendar feed", id }
            }
            other => other,
        })
}

/// Every configured feed, by label — so the UI can show what is synced
/// without the caller remembering feed ids.
pub fn list_feeds(conn: &Connection) -> Result<Vec<CalendarFeed>> {
    let sql = format!("SELECT {FEED_COLS} FROM calendar_feeds ORDER BY label COLLATE NOCASE ASC");
    let mut stmt = conn.prepare(&sql)?;
    let rows = stmt.query_and_then([], row_to_feed)?;
    // query_and_then folds stepping errors into the mapper's own through
    // `TomError`'s From<rusqlite::Error>, so one collect gathers both kinds.
    rows.collect()
}

pub fn set_feed_etag(conn: &Connection, id: i64, etag: Option<&str>) -> Result<()> {
    let n = conn.execute(
        "UPDATE calendar_feeds SET etag = ?1 WHERE id = ?2",
        params![etag, id],
    )?;
    if n == 0 {
        return Err(TomError::NotFound { entity: "calendar feed", id });
    }
    Ok(())
}

/// Records that the feed's source was asked at `at`, which is *not* the same
/// thing as an import: `upsert_events` stamps `last_sync_at` only when content
/// came in, while this is called after every fetch attempt — a 200, a 304 and a
/// 500 alike. Automatic refresh asks this column whether a feed is due, so
/// stamping failures too is what keeps an unreachable URL from being retried on
/// every tick; the caller may have learned nothing, but it learned it now.
pub fn mark_feed_checked(conn: &Connection, id: i64, at: DateTime<Utc>) -> Result<()> {
    let n = conn.execute(
        "UPDATE calendar_feeds SET last_checked_at = ?1 WHERE id = ?2",
        params![fmt_dt(at), id],
    )?;
    if n == 0 {
        return Err(TomError::NotFound { entity: "calendar feed", id });
    }
    Ok(())
}

/// Match an event to a person: attendee-equals-email wins over attendee-equals-name.
fn match_person(people: &[(i64, String, Option<String>)], attendees_lower: &[String]) -> Option<i64> {
    for p in people {
        if let Some(email) = &p.2
            && attendees_lower.iter().any(|a| a == &email.to_lowercase())
        {
            return Some(p.0);
        }
    }
    people.iter().find_map(|p| {
        let name = p.1.to_lowercase();
        attendees_lower.iter().any(|a| a == &name).then_some(p.0)
    })
}

/// Upsert parsed events by (feed_id, uid), stamping last_sync_at.
pub fn upsert_events(conn: &Connection, feed_id: i64, events: &[ParsedEvent]) -> Result<ImportReport> {
    let feed_ok: i64 = conn.query_row(
        "SELECT COUNT(*) FROM calendar_feeds WHERE id = ?1",
        params![feed_id],
        |r| r.get(0),
    )?;
    if feed_ok == 0 {
        return Err(TomError::NotFound { entity: "calendar feed", id: feed_id });
    }

    let mut existing: HashSet<String> = HashSet::new();
    {
        let mut stmt = conn.prepare("SELECT uid FROM calendar_events WHERE feed_id = ?1")?;
        let uids = stmt.query_map(params![feed_id], |r| r.get::<_, String>(0))?;
        for u in uids {
            existing.insert(u?);
        }
    }

    let mut people: Vec<(i64, String, Option<String>)> = Vec::new();
    {
        let mut stmt = conn.prepare("SELECT id, name, email FROM people WHERE is_archived = 0")?;
        let rows = stmt.query_map([], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)))?;
        for row in rows {
            people.push(row?);
        }
    }

    let tx = conn.unchecked_transaction()?;
    let mut report = ImportReport { inserted: 0, updated: 0 };
    for ev in events {
        let attendees = attendees_to_db(&ev.attendees);
        // Match against the same strings the newline-joined column holds, taken apart again.
        let attendees_lower: Vec<String> = attendees.split('\n').filter(|a| !a.is_empty()).map(str::to_string).collect();
        let person_id = match_person(&people, &attendees_lower);
        tx.execute(
            "INSERT INTO calendar_events (feed_id, uid, person_id, summary, attendees, start_at, end_at)
             VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7)
             ON CONFLICT(feed_id, uid) DO UPDATE SET
               person_id = excluded.person_id, summary = excluded.summary,
               attendees = excluded.attendees, start_at = excluded.start_at,
               end_at = excluded.end_at",
            params![
                feed_id,
                ev.uid,
                person_id,
                ev.summary,
                attendees,
                fmt_dt(ev.start_at),
                ev.end_at.map(fmt_dt)
            ],
        )?;
        if existing.contains(&ev.uid) {
            report.updated += 1;
        } else {
            // The rows-changed count `execute` returns (1 for insert, 0/1 for a
            // noop update) is deliberately not read; the uid pre-check is
            // authoritative.
            report.inserted += 1;
            existing.insert(ev.uid.clone());
        }
    }
    tx.execute(
        "UPDATE calendar_feeds SET last_sync_at = ?1 WHERE id = ?2",
        params![fmt_dt(Utc::now()), feed_id],
    )?;
    tx.commit()?;
    Ok(report)
}

/// The next un-started event matched to `person_id`.
pub fn next_event_for_person(
    conn: &Connection,
    person_id: i64,
    now: DateTime<Utc>,
) -> Result<Option<CalendarEvent>> {
    let sql = format!(
        "SELECT {EVENT_COLS} FROM calendar_events
         WHERE person_id = ?1 AND start_at > ?2 ORDER BY start_at ASC LIMIT 1"
    );
    Ok(fetch_events(conn, &sql, &[&person_id, &fmt_dt(now)])?.into_iter().next())
}

/// All events in `[now, now + within_days)`, soonest first.
pub fn list_upcoming(
    conn: &Connection,
    now: DateTime<Utc>,
    within_days: i64,
) -> Result<Vec<CalendarEvent>> {
    let end = now + Duration::days(within_days);
    let sql = format!(
        "SELECT {EVENT_COLS} FROM calendar_events
         WHERE start_at > ?1 AND start_at < ?2 ORDER BY start_at ASC"
    );
    fetch_events(conn, &sql, &[&fmt_dt(now), &fmt_dt(end)])
}

/// Every stored event — the export path ignores the upcoming window.
pub fn list_events_all(conn: &Connection) -> Result<Vec<CalendarEvent>> {
    let sql = format!("SELECT {EVENT_COLS} FROM calendar_events ORDER BY id ASC");
    fetch_events(conn, &sql, &[])
}
