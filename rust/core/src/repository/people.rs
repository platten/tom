use std::str::FromStr;

use chrono::{NaiveDate, Utc};
use rusqlite::{Connection, params};

use crate::domain::{Cadence, Person, color_seed_for, fmt_date, fmt_dt, parse_date, parse_dt};
use crate::error::{Result, TomError};
use crate::repository::{clean_email, clean_opt, required_text};
use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct PersonDraft {
    pub name: String,
    // `#[serde(default)]` so a wire request may omit an optional field, not
    // just send it as null (the C ABI's contract; see `tom_bridge.h`).
    #[serde(default)]
    pub email: Option<String>,
    #[serde(default)]
    pub team: Option<String>,
    pub cadence: Cadence,
    #[serde(default)]
    pub cadence_anchor: Option<NaiveDate>,
    /// The series' wall-clock hour, "HH:MM" (the calendar grid and the
    /// 1:1-time alert both read it). `None` on the wire and in the
    /// database means "use the default" — the default is read-time, in
    /// occurrence generation, so an old file and a new one agree without
    /// rewriting history.
    #[serde(default)]
    pub series_time: Option<String>,
    #[serde(default)]
    pub notes: String,
}

pub(crate) const COLS: &str = "id, name, email, team, cadence, cadence_anchor, series_time, \
                    color_seed, notes, is_archived, created_at, updated_at";

/// One row of `COLS` read into a `Person`, by column name. Qualified selects
/// report bare column names, so `search.rs`'s joined query shares this
/// mapper; the column order now lives only in the SQL, and a transposed
/// `String` and `Option<String>` can no longer compile into the wrong field.
pub(crate) fn row_to_person(r: &rusqlite::Row) -> Result<Person> {
    Ok(Person {
        id: r.get("id")?,
        name: r.get("name")?,
        email: r.get("email")?,
        team: r.get("team")?,
        cadence: Cadence::from_str(&r.get::<_, String>("cadence")?)?,
        cadence_anchor: r
            .get::<_, Option<String>>("cadence_anchor")?
            .as_deref()
            .map(parse_date)
            .transpose()?,
        series_time: r.get("series_time")?,
        color_seed: r.get("color_seed")?,
        notes: r.get("notes")?,
        is_archived: r.get("is_archived")?,
        created_at: parse_dt(&r.get::<_, String>("created_at")?)?,
        updated_at: parse_dt(&r.get::<_, String>("updated_at")?)?,
    })
}

fn fetch_all(conn: &Connection, sql: &str, limit_params: &[&dyn rusqlite::ToSql]) -> Result<Vec<Person>> {
    let mut stmt = conn.prepare(sql)?;
    let rows = stmt.query_and_then(rusqlite::params_from_iter(limit_params.iter()), row_to_person)?;
    // query_and_then folds stepping errors into the mapper's own through
    // `TomError`'s From<rusqlite::Error>, so one collect gathers both kinds.
    rows.collect()
}

fn select_sql(where_clause: &str) -> String {
    format!("SELECT {COLS} FROM people {where_clause} ORDER BY name COLLATE NOCASE")
}

pub fn list(conn: &Connection, include_archived: bool) -> Result<Vec<Person>> {
    let sql = select_sql(if include_archived { "" } else { "WHERE is_archived = 0" });
    fetch_all(conn, &sql, &[])
}

pub fn get(conn: &Connection, id: i64) -> Result<Person> {
    let sql = select_sql("WHERE id = ?1");
    fetch_all(conn, &sql, &[&id])?
        .into_iter()
        .next()
        .ok_or(TomError::NotFound { entity: "person", id })
}

/// Name, email, team, cadence anchor, and series time, ready to store.
type Normalized = (
    String,
    Option<String>,
    Option<String>,
    Option<String>,
    Option<String>,
);

/// The series time's strict shape: "HH:MM", hour 00–23, minute 00–59.
/// Whitespace is nothing (like every other optional text field); anything
/// else is a refusal, not a repair — a half-read "9:00" is a guess about
/// whether the user meant 09:00 or 19:00, and the wall clock cannot
/// guess for them.
pub fn clean_series_time(text: Option<&str>) -> Result<Option<String>> {
    let Some(text) = text.map(str::trim).filter(|t| !t.is_empty()) else {
        return Ok(None);
    };
    let (h, m) = text
        .split_once(':')
        .ok_or_else(|| TomError::Validation("the series time must look like HH:MM".into()))?;
    if h.len() != 2 || m.len() != 2 {
        return Err(TomError::Validation("the series time must look like HH:MM".into()));
    }
    let h: u32 = h
        .parse()
        .map_err(|_| TomError::Validation("the series time must look like HH:MM".into()))?;
    let m: u32 = m
        .parse()
        .map_err(|_| TomError::Validation("the series time must look like HH:MM".into()))?;
    if h > 23 || m > 59 {
        return Err(TomError::Validation("the series time must look like HH:MM".into()));
    }
    Ok(Some(text.to_string()))
}

/// Validate a draft into storable values.
fn normalize(draft: &PersonDraft) -> Result<Normalized> {
    Ok((
        required_text(&draft.name, "person name")?,
        clean_email(draft.email.as_deref())?,
        clean_opt(draft.team.as_deref()),
        draft.cadence_anchor.map(fmt_date),
        clean_series_time(draft.series_time.as_deref())?,
    ))
}

pub fn create(conn: &Connection, draft: &PersonDraft) -> Result<Person> {
    let (name, email, team, anchor, series_time) = normalize(draft)?;
    let now = Utc::now();
    conn.execute(
        "INSERT INTO people (name, email, team, cadence, cadence_anchor, series_time, color_seed,
                             notes, is_archived, created_at, updated_at)
         VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, 0, ?9, ?10)",
        params![name, email, team, draft.cadence.as_str(), anchor, series_time,
                color_seed_for(&name), draft.notes, fmt_dt(now), fmt_dt(now)],
    )?;
    get(conn, conn.last_insert_rowid())
}

pub fn update(conn: &Connection, id: i64, draft: &PersonDraft) -> Result<Person> {
    let (name, email, team, anchor, series_time) = normalize(draft)?;
    let now = Utc::now();
    let n = conn.execute(
        "UPDATE people SET name = ?1, email = ?2, team = ?3, cadence = ?4, cadence_anchor = ?5,
                series_time = ?6, color_seed = ?7, notes = ?8, updated_at = ?9
         WHERE id = ?10",
        params![name, email, team, draft.cadence.as_str(), anchor, series_time,
                color_seed_for(&name), draft.notes, fmt_dt(now), id],
    )?;
    if n == 0 {
        return Err(TomError::NotFound { entity: "person", id });
    }
    get(conn, id)
}

/// Re-inserting a backed-up row: its own id, its own colour seed, its own
/// timestamps — everything `create` *derives* (seed from the name, `now` for
/// both timestamps) is taken as given, because a backup carries history rather
/// than creating it. Shape checking is `service::restore`'s job.
pub fn restore(conn: &Connection, p: &Person) -> Result<()> {
    conn.execute(
        "INSERT INTO people (id, name, email, team, cadence, cadence_anchor, series_time,
                             color_seed, notes, is_archived, created_at, updated_at)
         VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12)",
        params![
            p.id,
            p.name,
            p.email,
            p.team,
            p.cadence.as_str(),
            p.cadence_anchor.map(fmt_date),
            p.series_time,
            p.color_seed,
            p.notes,
            i64::from(p.is_archived),
            fmt_dt(p.created_at),
            fmt_dt(p.updated_at)
        ],
    )?;
    Ok(())
}

/// One fixed point of the series: its cadence, its start day, its hour.
/// `Cadence::None` writes NULL for both the anchor and the time — no cadence
/// is no series, and leaving stale values behind would schedule a meeting the
/// person no longer has.
pub fn set_series(
    conn: &Connection,
    person_id: i64,
    cadence: Cadence,
    anchor: Option<NaiveDate>,
    series_time: Option<String>,
) -> Result<Person> {
    let (anchor, series_time) = match cadence {
        Cadence::None => (None, None),
        _ => (anchor, series_time),
    };
    let n = conn.execute(
        "UPDATE people SET cadence = ?1, cadence_anchor = ?2, series_time = ?3, updated_at = ?4
         WHERE id = ?5",
        params![
            cadence.as_str(),
            anchor.map(fmt_date),
            series_time,
            fmt_dt(Utc::now()),
            person_id
        ],
    )?;
    if n == 0 {
        return Err(TomError::NotFound { entity: "person", id: person_id });
    }
    get(conn, person_id)
}

pub fn set_archived(conn: &Connection, id: i64, archived: bool) -> Result<()> {
    let n = conn.execute(
        "UPDATE people SET is_archived = ?1, updated_at = ?2 WHERE id = ?3",
        params![i64::from(archived), fmt_dt(Utc::now()), id],
    )?;
    if n == 0 {
        return Err(TomError::NotFound { entity: "person", id });
    }
    Ok(())
}

/// Convenience for the UI/tests: `id` of a person by exact (case-insensitive) name.
pub fn find_by_name(conn: &Connection, name: &str) -> Result<Option<i64>> {
    match conn.query_row(
        "SELECT id FROM people WHERE lower(name) = lower(?1)",
        params![name.trim()],
        |r| r.get::<_, i64>(0),
    ) {
        Ok(id) => Ok(Some(id)),
        Err(rusqlite::Error::QueryReturnedNoRows) => Ok(None),
        Err(e) => Err(e.into()),
    }
}

pub fn person_exists(conn: &Connection, id: i64) -> Result<bool> {
    Ok(conn
        .query_row("SELECT 1 FROM people WHERE id = ?1", params![id], |r| r.get::<_, i64>(0))
        .is_ok())
}

