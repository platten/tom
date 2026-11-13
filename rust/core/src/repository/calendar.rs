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

type EventRaw = (i64, i64, String, Option<i64>, String, String, String, Option<String>);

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

fn build_event(r: EventRaw) -> Result<CalendarEvent> {
    Ok(CalendarEvent {
        id: r.0,
        feed_id: r.1,
        uid: r.2,
        person_id: r.3,
        summary: r.4,
        attendees: attendees_from_db(&r.5),
        start_at: parse_dt(&r.6)?,
        end_at: r.7.as_deref().map(parse_dt).transpose()?,
    })
}

fn fetch_events(conn: &Connection, sql: &str, ps: &[&dyn rusqlite::ToSql]) -> Result<Vec<CalendarEvent>> {
    let mut stmt = conn.prepare(sql)?;
    let raws = stmt.query_map(rusqlite::params_from_iter(ps.iter()), |r| {
        Ok((
            r.get::<_, i64>(0)?,
            r.get::<_, i64>(1)?,
            r.get::<_, String>(2)?,
            r.get::<_, Option<i64>>(3)?,
            r.get::<_, String>(4)?,
            r.get::<_, String>(5)?,
            r.get::<_, String>(6)?,
            r.get::<_, Option<String>>(7)?,
        ))
    })?;
    // query_map yields one Result per row; unwrap those before building.
    raws.map(|raw| raw.map_err(TomError::from).and_then(build_event)).collect()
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

pub fn get_feed(conn: &Connection, id: i64) -> Result<CalendarFeed> {
    let raw: (String, String, String, Option<String>, Option<String>, Option<String>) = conn
        .query_row(
            "SELECT label, source_kind, source, etag, last_sync_at, last_checked_at
             FROM calendar_feeds WHERE id = ?1",
            params![id],
            |r| {
                Ok((
                    r.get(0)?,
                    r.get(1)?,
                    r.get(2)?,
                    r.get(3)?,
                    r.get(4)?,
                    r.get(5)?,
                ))
            },
        )
        .map_err(|_| TomError::NotFound { entity: "calendar feed", id })?;
    Ok(CalendarFeed {
        id,
        label: raw.0,
        source_kind: FeedSourceKind::from_str(&raw.1)?,
        source: raw.2,
        etag: raw.3,
        last_sync_at: raw.4.as_deref().map(parse_dt).transpose()?,
        last_checked_at: raw.5.as_deref().map(parse_dt).transpose()?,
    })
}

/// Every configured feed, by label — so the UI can show what is synced
/// without the caller remembering feed ids.
pub fn list_feeds(conn: &Connection) -> Result<Vec<CalendarFeed>> {
    let mut stmt = conn.prepare(
        "SELECT id, label, source_kind, source, etag, last_sync_at, last_checked_at
         FROM calendar_feeds ORDER BY label COLLATE NOCASE ASC",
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
    rows.map(|r| {
        let (id, label, kind, source, etag, synced_at, checked_at) = r.map_err(TomError::from)?;
        Ok(CalendarFeed {
            id,
            label,
            source_kind: FeedSourceKind::from_str(&kind)?,
            source,
            etag,
            last_sync_at: synced_at.as_deref().map(parse_dt).transpose()?,
            last_checked_at: checked_at.as_deref().map(parse_dt).transpose()?,
        })
    })
    .collect()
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
