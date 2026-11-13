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
    #[serde(default)]
    pub notes: String,
}

pub(crate) const COLS: &str = "id, name, email, team, cadence, cadence_anchor, color_seed, notes, \
                    is_archived, created_at, updated_at";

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

/// Name, email, team, and cadence anchor, ready to store.
type Normalized = (String, Option<String>, Option<String>, Option<String>);

/// Validate a draft into storable values.
fn normalize(draft: &PersonDraft) -> Result<Normalized> {
    Ok((
        required_text(&draft.name, "person name")?,
        clean_email(draft.email.as_deref())?,
        clean_opt(draft.team.as_deref()),
        draft.cadence_anchor.map(fmt_date),
    ))
}

pub fn create(conn: &Connection, draft: &PersonDraft) -> Result<Person> {
    let (name, email, team, anchor) = normalize(draft)?;
    let now = Utc::now();
    conn.execute(
        "INSERT INTO people (name, email, team, cadence, cadence_anchor, color_seed, notes,
                             is_archived, created_at, updated_at)
         VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, 0, ?8, ?9)",
        params![name, email, team, draft.cadence.as_str(), anchor, color_seed_for(&name),
                draft.notes, fmt_dt(now), fmt_dt(now)],
    )?;
    get(conn, conn.last_insert_rowid())
}

pub fn update(conn: &Connection, id: i64, draft: &PersonDraft) -> Result<Person> {
    let (name, email, team, anchor) = normalize(draft)?;
    let now = Utc::now();
    let n = conn.execute(
        "UPDATE people SET name = ?1, email = ?2, team = ?3, cadence = ?4, cadence_anchor = ?5,
                color_seed = ?6, notes = ?7, updated_at = ?8
         WHERE id = ?9",
        params![name, email, team, draft.cadence.as_str(), anchor, color_seed_for(&name),
                draft.notes, fmt_dt(now), id],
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
        "INSERT INTO people (id, name, email, team, cadence, cadence_anchor, color_seed, notes,
                             is_archived, created_at, updated_at)
         VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11)",
        params![
            p.id,
            p.name,
            p.email,
            p.team,
            p.cadence.as_str(),
            p.cadence_anchor.map(fmt_date),
            p.color_seed,
            p.notes,
            i64::from(p.is_archived),
            fmt_dt(p.created_at),
            fmt_dt(p.updated_at)
        ],
    )?;
    Ok(())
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

