use chrono::{DateTime, NaiveDate, Utc};
use rusqlite::{Connection, params};

use crate::domain::{Meeting, fmt_dt, parse_date, parse_dt};
use crate::error::{Result, TomError};
use crate::repository::{clean_opt, items, people, required_text};
use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct MeetingDraft {
    pub person_id: i64,
    pub occurred_at: DateTime<Utc>,
    // `#[serde(default)]` so a wire request may omit an optional field, not
    // just send it as null (the C ABI's contract; see `tom_bridge.h`).
    #[serde(default)]
    pub duration_min: Option<i64>,
    #[serde(default)]
    pub channel: Option<String>,
    pub summary: String,
    #[serde(default)]
    pub notes_md: String,
    #[serde(default)]
    pub new_action_items: Vec<String>,
}

pub(crate) const COLS: &str = "id, person_id, occurred_at, duration_min, channel, summary, notes_md, \
                    created_at, updated_at";

pub(crate) type Raw = (i64, i64, String, Option<i64>, Option<String>, String, String, String, String);

pub(crate) fn build(r: Raw) -> Result<Meeting> {
    Ok(Meeting {
        id: r.0,
        person_id: r.1,
        occurred_at: parse_dt(&r.2)?,
        duration_min: r.3,
        channel: r.4,
        summary: r.5,
        notes_md: r.6,
        created_at: parse_dt(&r.7)?,
        updated_at: parse_dt(&r.8)?,
    })
}

fn fetch_all(conn: &Connection, sql: &str, ps: &[&dyn rusqlite::ToSql]) -> Result<Vec<Meeting>> {
    let mut stmt = conn.prepare(sql)?;
    let raws = stmt.query_map(rusqlite::params_from_iter(ps.iter()), |r| {
        Ok((
            r.get::<_, i64>(0)?,
            r.get::<_, i64>(1)?,
            r.get::<_, String>(2)?,
            r.get::<_, Option<i64>>(3)?,
            r.get::<_, Option<String>>(4)?,
            r.get::<_, String>(5)?,
            r.get::<_, String>(6)?,
            r.get::<_, String>(7)?,
            r.get::<_, String>(8)?,
        ))
    })?;
    // query_map yields one Result per row; unwrap those before building.
    raws.map(|raw| raw.map_err(TomError::from).and_then(build)).collect()
}

fn validate(duration_min: Option<i64>, person_id: i64, summary: &str, conn: &Connection) -> Result<String> {
    if duration_min.is_some_and(|d| d < 0) {
        return Err(TomError::Validation("duration must not be negative".into()));
    }
    if !people::person_exists(conn, person_id)? {
        return Err(TomError::NotFound { entity: "person", id: person_id });
    }
    required_text(summary, "meeting summary")
}

/// Insert a meeting and (atomically) any new action items that came from it.
/// Blank item texts are silently skipped (e.g. a stray Enter in the UI field).
pub fn create_with_items(conn: &Connection, draft: &MeetingDraft) -> Result<Meeting> {
    let summary = validate(draft.duration_min, draft.person_id, &draft.summary, conn)?;
    let channel = clean_opt(draft.channel.as_deref());
    let now = Utc::now();

    let tx = conn.unchecked_transaction()?;
    tx.execute(
        "INSERT INTO meetings (person_id, occurred_at, duration_min, channel, summary, notes_md,
                               created_at, updated_at)
         VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8)",
        params![
            draft.person_id,
            fmt_dt(draft.occurred_at),
            draft.duration_min,
            channel,
            summary,
            draft.notes_md,
            fmt_dt(now),
            fmt_dt(now)
        ],
    )?;
    let meeting_id = tx.last_insert_rowid();
    for text in &draft.new_action_items {
        if text.trim().is_empty() {
            continue;
        }
        items::create(&tx, draft.person_id, Some(meeting_id), text)?;
    }
    tx.commit()?;
    get(conn, meeting_id)
}

/// Re-inserting a backed-up meeting at its original id, timestamps included
/// (`create_with_items` stamps those fresh; a backup carries them). See
/// `people::restore` — the reference checks happened in `service::restore`.
pub fn restore(conn: &Connection, m: &Meeting) -> Result<()> {
    conn.execute(
        "INSERT INTO meetings (id, person_id, occurred_at, duration_min, channel, summary,
                               notes_md, created_at, updated_at)
         VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9)",
        params![
            m.id,
            m.person_id,
            fmt_dt(m.occurred_at),
            m.duration_min,
            m.channel,
            m.summary,
            m.notes_md,
            fmt_dt(m.created_at),
            fmt_dt(m.updated_at)
        ],
    )?;
    Ok(())
}

pub fn get(conn: &Connection, id: i64) -> Result<Meeting> {
    let sql = format!("SELECT {COLS} FROM meetings WHERE id = ?1");
    fetch_all(conn, &sql, &[&id])?
        .into_iter()
        .next()
        .ok_or(TomError::NotFound { entity: "meeting", id })
}

pub fn update(conn: &Connection, m: &Meeting) -> Result<Meeting> {
    let summary = validate(m.duration_min, m.person_id, &m.summary, conn)?;
    let n = conn.execute(
        "UPDATE meetings SET person_id = ?1, occurred_at = ?2, duration_min = ?3, channel = ?4,
                summary = ?5, notes_md = ?6, updated_at = ?7
         WHERE id = ?8",
        params![
            m.person_id,
            fmt_dt(m.occurred_at),
            m.duration_min,
            clean_opt(m.channel.as_deref()),
            summary,
            m.notes_md,
            fmt_dt(Utc::now()),
            m.id
        ],
    )?;
    if n == 0 {
        return Err(TomError::NotFound { entity: "meeting", id: m.id });
    }
    get(conn, m.id)
}

pub fn delete(conn: &Connection, id: i64) -> Result<()> {
    let n = conn.execute("DELETE FROM meetings WHERE id = ?1", params![id])?;
    if n == 0 {
        return Err(TomError::NotFound { entity: "meeting", id });
    }
    Ok(())
}

pub fn list_for_person(conn: &Connection, person_id: i64, offset: i64, limit: i64) -> Result<Vec<Meeting>> {
    let sql = format!(
        "SELECT {COLS} FROM meetings WHERE person_id = ?1 ORDER BY occurred_at DESC LIMIT ?2 OFFSET ?3"
    );
    fetch_all(conn, &sql, &[&person_id, &limit, &offset])
}

pub fn list_recent(conn: &Connection, limit: i64) -> Result<Vec<Meeting>> {
    let sql = format!("SELECT {COLS} FROM meetings ORDER BY occurred_at DESC LIMIT ?1");
    fetch_all(conn, &sql, &[&limit])
}

/// Every meeting in the table — the export path wants all rows, not a page.
pub fn list_all(conn: &Connection) -> Result<Vec<Meeting>> {
    let sql = format!("SELECT {COLS} FROM meetings ORDER BY id ASC");
    fetch_all(conn, &sql, &[])
}

/// Date portion (UTC) of the most recent meeting with this person.
pub fn last_meeting_date(conn: &Connection, person_id: i64) -> Result<Option<NaiveDate>> {
    let raw: Option<String> = conn.query_row(
        "SELECT MAX(occurred_at) FROM meetings WHERE person_id = ?1",
        params![person_id],
        |r| r.get(0),
    )?;
    match raw {
        None => Ok(None),
        Some(s) => {
            let prefix: String = s.chars().take(10).collect();
            if prefix.len() < 10 {
                return Err(TomError::Validation(format!("stored timestamp too short: {s}")));
            }
            Ok(Some(parse_date(&prefix)?))
        }
    }
}
