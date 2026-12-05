//! The skip table: the days a person chose not to meet.
//!
//! An occurrence is never stored, so "cancel this 1:1" has nothing to delete.
//! The answer is a marker row: occurrence generation lists the series' dates
//! for the window and leaves the marked ones out. A skip is a decision about
//! one calendar day of one person's series, nothing more — the table holds
//! exactly that and no derived state.

use chrono::NaiveDate;
use rusqlite::{Connection, params};

use crate::domain::{fmt_date, parse_date};
use crate::error::{Result, TomError};

/// Mark a day as skipped. Idempotent: skipping the same day twice is the same
/// decision made again, and a second write would only pretend it happened
/// twice.
pub fn skip(conn: &Connection, person_id: i64, date: NaiveDate) -> Result<()> {
    if !crate::repository::people::person_exists(conn, person_id)? {
        return Err(TomError::NotFound { entity: "person", id: person_id });
    }
    conn.execute(
        "INSERT OR IGNORE INTO person_skipped_dates (person_id, date) VALUES (?1, ?2)",
        params![person_id, fmt_date(date)],
    )?;
    Ok(())
}

/// The skipped days for one person, oldest first.
pub fn dates_for(conn: &Connection, person_id: i64) -> Result<Vec<NaiveDate>> {
    let mut stmt = conn.prepare("SELECT date FROM person_skipped_dates WHERE person_id = ?1")?;
    let rows = stmt.query_map(params![person_id], |r| r.get::<_, String>(0))?;
    rows.map(|d| parse_date(&(d?))).collect()
}

/// Every skip in the database, as (person, date) pairs: the backup's
/// `skipped_dates` array is exactly this.
pub fn all(conn: &Connection) -> Result<Vec<(i64, NaiveDate)>> {
    let mut stmt =
        conn.prepare("SELECT person_id, date FROM person_skipped_dates ORDER BY person_id, date")?;
    let rows = stmt.query_map([], |r| {
        Ok((r.get::<_, i64>(0)?, r.get::<_, String>(1)?))
    })?;
    rows.map(|p| {
        let (person_id, d) = p?;
        Ok((person_id, parse_date(&d)?))
    })
    .collect()
}

/// Re-insert the backup's skips: wipe and write, like every other table
/// `service::restore` applies. A restore is a replace, not a merge.
pub fn restore_rows(conn: &Connection, rows: &[(i64, NaiveDate)]) -> Result<()> {
    conn.execute("DELETE FROM person_skipped_dates", [])?;
    for (person_id, date) in rows {
        conn.execute(
            "INSERT INTO person_skipped_dates (person_id, date) VALUES (?1, ?2)",
            params![person_id, fmt_date(*date)],
        )?;
    }
    Ok(())
}
