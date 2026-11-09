use std::str::FromStr;

use chrono::Utc;
use rusqlite::{Connection, params};

use crate::domain::{ActionItem, ItemStatus, fmt_dt, parse_dt};
use crate::error::{Result, TomError};
use crate::repository::{people, required_text};

pub(crate) const COLS: &str = "id, person_id, source_meeting_id, text, status, carried_from_id, carry_count, \
                    pinned, done_at, created_at, updated_at";

pub(crate) type Raw = (i64, i64, Option<i64>, String, String, Option<i64>, i64, i64, Option<String>, String, String);

pub(crate) fn build(r: Raw) -> Result<ActionItem> {
    Ok(ActionItem {
        id: r.0,
        person_id: r.1,
        source_meeting_id: r.2,
        text: r.3,
        status: ItemStatus::from_str(&r.4)?,
        carried_from_id: r.5,
        carry_count: r.6,
        pinned: r.7 != 0,
        done_at: r.8.as_deref().map(parse_dt).transpose()?,
        created_at: parse_dt(&r.9)?,
        updated_at: parse_dt(&r.10)?,
    })
}

fn fetch_all(conn: &Connection, sql: &str, ps: &[&dyn rusqlite::ToSql]) -> Result<Vec<ActionItem>> {
    let mut stmt = conn.prepare(sql)?;
    let raws = stmt.query_map(rusqlite::params_from_iter(ps.iter()), |r| {
        Ok((
            r.get::<_, i64>(0)?,
            r.get::<_, i64>(1)?,
            r.get::<_, Option<i64>>(2)?,
            r.get::<_, String>(3)?,
            r.get::<_, String>(4)?,
            r.get::<_, Option<i64>>(5)?,
            r.get::<_, i64>(6)?,
            r.get::<_, i64>(7)?,
            r.get::<_, Option<String>>(8)?,
            r.get::<_, String>(9)?,
            r.get::<_, String>(10)?,
        ))
    })?;
    // query_map yields one Result per row; unwrap those before building.
    raws.map(|raw| raw.map_err(TomError::from).and_then(build)).collect()
}

pub fn create(
    conn: &Connection,
    person_id: i64,
    source_meeting_id: Option<i64>,
    text: &str,
) -> Result<ActionItem> {
    let text = required_text(text, "action item")?;
    if !people::person_exists(conn, person_id)? {
        return Err(TomError::NotFound { entity: "person", id: person_id });
    }
    let now = Utc::now();
    conn.execute(
        "INSERT INTO action_items (person_id, source_meeting_id, text, status, carry_count,
                                   pinned, created_at, updated_at)
         VALUES (?1, ?2, ?3, 'open', 0, 0, ?4, ?5)",
        params![person_id, source_meeting_id, text, fmt_dt(now), fmt_dt(now)],
    )?;
    get(conn, conn.last_insert_rowid())
}

/// Re-inserting a backed-up item: status, `done_at`, carry chain and pin all
/// come from the file, where `create` would have started a fresh open item.
/// See `people::restore`.
pub fn restore(conn: &Connection, item: &ActionItem) -> Result<()> {
    conn.execute(
        "INSERT INTO action_items (id, person_id, source_meeting_id, text, status, carried_from_id,
                                   carry_count, pinned, done_at, created_at, updated_at)
         VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11)",
        params![
            item.id,
            item.person_id,
            item.source_meeting_id,
            item.text,
            item.status.as_str(),
            item.carried_from_id,
            item.carry_count,
            i64::from(item.pinned),
            item.done_at.map(fmt_dt),
            fmt_dt(item.created_at),
            fmt_dt(item.updated_at)
        ],
    )?;
    Ok(())
}

pub fn get(conn: &Connection, id: i64) -> Result<ActionItem> {
    let sql = format!("SELECT {COLS} FROM action_items WHERE id = ?1");
    fetch_all(conn, &sql, &[&id])?
        .into_iter()
        .next()
        .ok_or(TomError::NotFound { entity: "action item", id })
}

pub fn list_open_all(conn: &Connection) -> Result<Vec<ActionItem>> {
    let sql = format!(
        "SELECT {COLS} FROM action_items WHERE status = 'open'
         ORDER BY pinned DESC, carry_count DESC, created_at ASC"
    );
    fetch_all(conn, &sql, &[])
}

pub fn list_open_for_person(conn: &Connection, person_id: i64) -> Result<Vec<ActionItem>> {
    let sql = format!(
        "SELECT {COLS} FROM action_items WHERE status = 'open' AND person_id = ?1
         ORDER BY pinned DESC, carry_count DESC, created_at ASC"
    );
    fetch_all(conn, &sql, &[&person_id])
}

/// Completed items, most recently done first — the view a "reopen" affordance
/// needs; open listings deliberately hide them.
pub fn list_done_for_person(conn: &Connection, person_id: i64) -> Result<Vec<ActionItem>> {
    let sql = format!(
        "SELECT {COLS} FROM action_items WHERE status = 'done' AND person_id = ?1
         ORDER BY done_at DESC, id DESC"
    );
    fetch_all(conn, &sql, &[&person_id])
}

/// Every item regardless of status — the export path shows done and carried
/// rows too, unlike the open listings.
pub fn list_all(conn: &Connection) -> Result<Vec<ActionItem>> {
    let sql = format!("SELECT {COLS} FROM action_items ORDER BY id ASC");
    fetch_all(conn, &sql, &[])
}

pub fn open_count_for_person(conn: &Connection, person_id: i64) -> Result<i64> {
    Ok(conn.query_row(
        "SELECT COUNT(*) FROM action_items WHERE status = 'open' AND person_id = ?1",
        params![person_id],
        |r| r.get(0),
    )?)
}

pub fn complete(conn: &Connection, id: i64) -> Result<ActionItem> {
    let item = get(conn, id)?;
    if item.status != ItemStatus::Open {
        return Err(TomError::Validation("only open items can be completed".into()));
    }
    let now = fmt_dt(Utc::now());
    conn.execute(
        "UPDATE action_items SET status = 'done', done_at = ?1, updated_at = ?2 WHERE id = ?3",
        params![now, now, id],
    )?;
    get(conn, id)
}

pub fn reopen(conn: &Connection, id: i64) -> Result<ActionItem> {
    let item = get(conn, id)?;
    if item.status != ItemStatus::Done {
        return Err(TomError::Validation("only done items can be reopened".into()));
    }
    conn.execute(
        "UPDATE action_items SET status = 'open', done_at = NULL, updated_at = ?1 WHERE id = ?2",
        params![fmt_dt(Utc::now()), id],
    )?;
    get(conn, id)
}

/// Defer an open item into the next 1:1: the original flips to `carried` and a
/// fresh open clone links back via `carried_from_id` with an incremented count.
pub fn carry(conn: &Connection, id: i64) -> Result<ActionItem> {
    let item = get(conn, id)?;
    if item.status != ItemStatus::Open {
        return Err(TomError::Validation("only open items can be carried".into()));
    }
    let now = Utc::now();
    let tx = conn.unchecked_transaction()?;
    tx.execute(
        "INSERT INTO action_items (person_id, source_meeting_id, text, status, carried_from_id,
                                   carry_count, pinned, created_at, updated_at)
         VALUES (?1, ?2, ?3, 'open', ?4, ?5, 0, ?6, ?7)",
        params![
            item.person_id,
            item.source_meeting_id,
            item.text,
            id,
            item.carry_count + 1,
            fmt_dt(now),
            fmt_dt(now)
        ],
    )?;
    let new_id = tx.last_insert_rowid();
    tx.execute(
        "UPDATE action_items SET status = 'carried', updated_at = ?1 WHERE id = ?2",
        params![fmt_dt(now), id],
    )?;
    tx.commit()?;
    get(conn, new_id)
}

pub fn set_pinned(conn: &Connection, id: i64, pinned: bool) -> Result<ActionItem> {
    let n = conn.execute(
        "UPDATE action_items SET pinned = ?1, updated_at = ?2 WHERE id = ?3",
        params![i64::from(pinned), fmt_dt(Utc::now()), id],
    )?;
    if n == 0 {
        return Err(TomError::NotFound { entity: "action item", id });
    }
    get(conn, id)
}

pub fn edit_text(conn: &Connection, id: i64, text: &str) -> Result<ActionItem> {
    let text = required_text(text, "action item")?;
    let n = conn.execute(
        "UPDATE action_items SET text = ?1, updated_at = ?2 WHERE id = ?3",
        params![text, fmt_dt(Utc::now()), id],
    )?;
    if n == 0 {
        return Err(TomError::NotFound { entity: "action item", id });
    }
    get(conn, id)
}
