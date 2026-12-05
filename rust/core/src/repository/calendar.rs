//! Calendar feeds and events. The ICS *parsing* lives in the service layer;
//! this module persists parser output and answers "next event for person".

use std::collections::HashSet;
use std::str::FromStr;

use chrono::{DateTime, Duration, Utc};
use rusqlite::{Connection, params};

use crate::domain::{
    CalendarEvent, CalendarFeed, EventKind, FeedSourceKind, ParsedEvent, fmt_dt, parse_dt,
};
use crate::error::{Result, TomError};
use crate::repository::required_text;
use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub struct ImportReport {
    pub inserted: i64,
    pub updated: i64,
}

/// The `calendar_events` columns every event read selects. The person and the
/// two times are the *effective* ones: a manual override hides the feed's own
/// value (`0004_event_overrides.sql`, `0005_person_override.sql`), and an
/// event nobody has touched reads byte-identically to before the override
/// columns existed — which is what keeps the wire shape and the golden
/// fixtures untouched.
const EVENT_COLS: &str = "id, feed_id, uid, \
    COALESCE(person_override_id, person_id) AS person_id, summary, attendees, \
    COALESCE(start_override_at, start_at) AS start_at, \
    COALESCE(end_override_at, end_at) AS end_at, \
    (SELECT source FROM calendar_feeds WHERE id = calendar_events.feed_id) AS feed_source";

/// The feed source whose rows are the app's own: a hand-scheduled 1:1 is a
/// row in the built-in local feed, and "local" is that membership, not a
/// column. Composed in the select so every read sharing `EVENT_COLS` learns
/// the kind with no per-query change.
pub(crate) const LOCAL_FEED_SOURCE: &str = "tom-local";

/// The effective-start expression, spelled out wherever a query filters or
/// orders on it — the same value `EVENT_COLS` reports, so a window never
/// filters on one clock while showing another. (`idx_events_start` indexes the
/// base column and can no longer serve these scans; the table holds one
/// person's 1:1s, so a full scan is the honest plan.)
const EFFECTIVE_START: &str = "COALESCE(start_override_at, start_at)";
/// The effective-person expression, spelled out wherever a query filters on
/// it — the same value `EVENT_COLS` reports, so a person's own next 1:1 never
/// hides an event the calendar screen shows them as owning.
const EFFECTIVE_PERSON: &str = "COALESCE(person_override_id, person_id)";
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
        kind: match r.get::<_, Option<String>>("feed_source")? {
            Some(source) if source == LOCAL_FEED_SOURCE => EventKind::Local,
            _ => EventKind::Feed,
        },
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
         WHERE {EFFECTIVE_PERSON} = ?1 AND {EFFECTIVE_START} > ?2 ORDER BY {EFFECTIVE_START} ASC LIMIT 1"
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
         WHERE {EFFECTIVE_START} > ?1 AND {EFFECTIVE_START} < ?2 ORDER BY {EFFECTIVE_START} ASC"
    );
    fetch_events(conn, &sql, &[&fmt_dt(now), &fmt_dt(end)])
}

/// All events whose effective start lies in `[start, end)` — the half-open
/// window shape a month grid hands over. Ordered by effective time.
/// `idx_events_start` indexes the base column and stays as is, an
/// approximation for the ordered scans: this table holds one person's 1:1s,
/// so no second index is earned for that.
pub fn list_between(
    conn: &Connection,
    start: DateTime<Utc>,
    end: DateTime<Utc>,
) -> Result<Vec<CalendarEvent>> {
    let sql = format!(
        "SELECT {EVENT_COLS} FROM calendar_events
         WHERE {EFFECTIVE_START} >= ?1 AND {EFFECTIVE_START} < ?2 ORDER BY {EFFECTIVE_START} ASC"
    );
    fetch_events(conn, &sql, &[&fmt_dt(start), &fmt_dt(end)])
}

/// Apply a manual edit: each `None` leaves its field as it stands. Person and
/// times are written to the override columns only — the base columns belong to
/// the attendee matcher and the feed and stay untouched for every event, local
/// included — because overrides win at read time (this file's `EVENT_COLS`),
/// so one write rule keeps one read path, and the next fetch of the owning
/// feed snaps back nothing a person corrected. A provided `end_at` replaces
/// the stored end: the wire has no way to say "clear the end", and that is
/// accepted. Assigning a person requires the person to exist; `None` never
/// un-assigns.
pub fn edit_event(
    conn: &Connection,
    id: i64,
    person_id: Option<i64>,
    start_at: Option<DateTime<Utc>>,
    end_at: Option<DateTime<Utc>>,
) -> Result<CalendarEvent> {
    if let Some(pid) = person_id {
        let person_ok: i64 = conn.query_row(
            "SELECT COUNT(*) FROM people WHERE id = ?1",
            params![pid],
            |r| r.get(0),
        )?;
        if person_ok == 0 {
            return Err(TomError::NotFound { entity: "person", id: pid });
        }
    }
    let n = conn.execute(
        "UPDATE calendar_events
         SET person_override_id = COALESCE(?1, person_override_id),
             start_override_at = COALESCE(?2, start_override_at),
             end_override_at = COALESCE(?3, end_override_at)
         WHERE id = ?4",
        params![person_id, start_at.map(fmt_dt), end_at.map(fmt_dt), id],
    )?;
    if n == 0 {
        return Err(TomError::NotFound { entity: "calendar event", id });
    }
    fetch_events(conn, &format!("SELECT {EVENT_COLS} FROM calendar_events WHERE id = ?1"), &[&id])?
        .into_iter()
        .next()
        .ok_or(TomError::NotFound { entity: "calendar event", id })
}

/// Delete one stored event by id. A no-row is a `NotFound`, the same refusal
/// every other door in this file gives for a missing id.
pub fn delete_event(conn: &Connection, id: i64) -> Result<()> {
    let n = conn.execute("DELETE FROM calendar_events WHERE id = ?1", [id])?;
    if n == 0 {
        return Err(TomError::NotFound { entity: "calendar event", id });
    }
    Ok(())
}

/// Every stored event — the export path ignores the upcoming window.
pub fn list_events_all(conn: &Connection) -> Result<Vec<CalendarEvent>> {
    let sql = format!("SELECT {EVENT_COLS} FROM calendar_events ORDER BY id ASC");
    fetch_events(conn, &sql, &[])
}

/// The built-in feed manual events live under, created on first use and
/// reused after. A file feed at a source no path can name ("tom-local"): the
/// Feeds screen shows it honestly as local content, and no fetch will ever
/// overwrite what a person scheduled by hand. The no-op `DO UPDATE` keeps the
/// row's own label — the conflict still has to yield a `RETURNING` id.
pub fn get_or_create_local_feed(conn: &Connection) -> Result<i64> {
    Ok(conn.query_row(
        "INSERT INTO calendar_feeds (label, source_kind, source) VALUES ('TOM', 'file', 'tom-local')
         ON CONFLICT(source_kind, source) DO UPDATE SET label = calendar_feeds.label
         RETURNING id",
        [],
        |r| r.get(0),
    )?)
}

/// Insert one manually scheduled event under `feed_id`. The person must exist
/// — an event always has one — and is stored straight, because a hand-written
/// event has no attendee list to match against. The row comes back through
/// the ordinary mapper, so what the caller reads is what every read will show.
pub fn create_event(
    conn: &Connection,
    feed_id: i64,
    uid: String,
    person_id: i64,
    summary: &str,
    start_at: DateTime<Utc>,
    end_at: Option<DateTime<Utc>>,
) -> Result<CalendarEvent> {
    let summary = required_text(summary, "event summary")?;
    let person_ok: i64 = conn.query_row(
        "SELECT COUNT(*) FROM people WHERE id = ?1",
        params![person_id],
        |r| r.get(0),
    )?;
    if person_ok == 0 {
        return Err(TomError::NotFound { entity: "person", id: person_id });
    }
    let id: i64 = conn.query_row(
        "INSERT INTO calendar_events (feed_id, uid, person_id, summary, attendees, start_at, end_at)
         VALUES (?1, ?2, ?3, ?4, '', ?5, ?6) RETURNING id",
        params![feed_id, uid, person_id, summary, fmt_dt(start_at), end_at.map(fmt_dt)],
        |r| r.get(0),
    )?;
    fetch_events(conn, &format!("SELECT {EVENT_COLS} FROM calendar_events WHERE id = ?1"), &[&id])?
        .into_iter()
        .next()
        .ok_or(TomError::NotFound { entity: "calendar event", id })
}
