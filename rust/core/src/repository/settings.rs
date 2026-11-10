//! Preferences: one small key/value table, read and written through typed
//! functions rather than handed out as strings.
//!
//! Only one preference exists so far — how often to check URL feeds on the app's
//! own schedule — so this module is written for that one and the *table* stays the
//! general part: a second preference adds a function here, not a migration.
//!
//! The three states of a row are the point of the shape (see `0003_settings.sql`):
//! absent means nobody has ever chosen, `NULL` means the user chose "never", and a
//! number means that many minutes.

use rusqlite::types::Value as SqlValue;
use rusqlite::{params, Connection, OptionalExtension};

use crate::error::{Result, TomError};

/// The key the automatic feed check runs on.
const REFRESH_MINUTES_KEY: &str = "feed_refresh_minutes";

/// What a database in which nobody has chosen does: check hourly, which is what
/// every build of this app has done since automatic refresh existed, so upgrading
/// changes nobody's behaviour.
pub const DEFAULT_REFRESH_MINUTES: i64 = 60;

/// The shortest interval that can be *written*. Below it there is no point: a
/// timer that fires every zero minutes is not a schedule but a loop, and the fetch
/// it starts cannot finish faster than it is started.
const MIN_REFRESH_MINUTES: i64 = 1;

/// A week. Beyond that the honest choice is "never" with the buttons still there:
/// a timer whose next tick is next month is not refresh, it is a way of forgetting.
const MAX_REFRESH_MINUTES: i64 = 7 * 24 * 60;

/// Minutes between automatic checks of URL feeds, or `None` for "never on its
/// own".
///
/// A number outside the writable bounds is clamped instead of refused: this value
/// is read on the way to the first frame, and a preference that cannot be read is
/// not worth a launch that fails. The clamp still honors it as far as it can —
/// `0` becomes a minute, not an hour — so a hand-edited row says something about
/// what runs rather than nothing.
pub fn refresh_minutes(conn: &Connection) -> Result<Option<i64>> {
    let stored = conn
        .query_row(
            "SELECT value FROM settings WHERE key = ?1",
            params![REFRESH_MINUTES_KEY],
            |row| row.get::<_, SqlValue>(0),
        )
        .optional()?;
    Ok(match stored {
        None => Some(DEFAULT_REFRESH_MINUTES),
        Some(SqlValue::Null) => None,
        Some(SqlValue::Integer(minutes)) => {
            Some(minutes.clamp(MIN_REFRESH_MINUTES, MAX_REFRESH_MINUTES))
        }
        // Text or real — a row nothing here wrote. INTEGER affinity keeps such a
        // value as it was given, so it has to be answered somehow, and the answer
        // is what an absent row means.
        Some(_) => Some(DEFAULT_REFRESH_MINUTES),
    })
}

/// Stores the choice: a number of minutes, or `None` for the "never" row — which
/// is written, not deleted, precisely so that this function's idea of "no choice"
/// stays the one thing only a fresh database has.
pub fn set_refresh_minutes(conn: &Connection, minutes: Option<i64>) -> Result<()> {
    if minutes.is_some_and(|m| !(MIN_REFRESH_MINUTES..=MAX_REFRESH_MINUTES).contains(&m)) {
        return Err(TomError::Validation(format!(
            "a check interval must be between {MIN_REFRESH_MINUTES} minute and \
             {} days, or never",
            MAX_REFRESH_MINUTES / (24 * 60)
        )));
    }
    conn.execute(
        "INSERT INTO settings (key, value) VALUES (?1, ?2)
         ON CONFLICT(key) DO UPDATE SET value = excluded.value",
        params![REFRESH_MINUTES_KEY, minutes],
    )?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::db;

    #[test]
    fn an_unchosen_interval_reads_as_the_hour_it_always_was() {
        let conn = db::open_in_memory().unwrap();
        assert_eq!(refresh_minutes(&conn).unwrap(), Some(DEFAULT_REFRESH_MINUTES));
        // And the default is the hour every earlier build used, so that a fresh
        // read of an old database cannot change what it does.
        assert_eq!(DEFAULT_REFRESH_MINUTES, 60);
    }

    #[test]
    fn never_is_a_chosen_thing_and_not_an_absent_one() {
        let conn = db::open_in_memory().unwrap();
        set_refresh_minutes(&conn, None).unwrap();
        assert_eq!(refresh_minutes(&conn).unwrap(), None);
        // The row is still there, saying NULL — which is what lets an interval be
        // chosen afterwards without anything having to remember the old one.
        let row: SqlValue = conn
            .query_row(
                "SELECT value FROM settings WHERE key = ?1",
                params![REFRESH_MINUTES_KEY],
                |r| r.get(0),
            )
            .unwrap();
        assert!(matches!(row, SqlValue::Null), "{row:?}");

        set_refresh_minutes(&conn, Some(15)).unwrap();
        assert_eq!(refresh_minutes(&conn).unwrap(), Some(15));
        // One row per key, however often it was rewritten: the upsert replaces.
        let rows: i64 = conn
            .query_row("SELECT COUNT(*) FROM settings", [], |r| r.get(0))
            .unwrap();
        assert_eq!(rows, 1);
    }

    #[test]
    fn an_interval_outside_the_bounds_is_refused_in_words() {
        let conn = db::open_in_memory().unwrap();
        for minutes in [0, -1, MAX_REFRESH_MINUTES + 1] {
            let err = set_refresh_minutes(&conn, Some(minutes)).unwrap_err();
            assert!(
                err.to_string().contains("must be between 1 minute and 7 days"),
                "{minutes}: {err}"
            );
        }
        // Refused means nothing written, so the app keeps its previous answer.
        assert_eq!(refresh_minutes(&conn).unwrap(), Some(DEFAULT_REFRESH_MINUTES));
        // The bounds themselves are writable, and so is "never".
        assert!(set_refresh_minutes(&conn, Some(MIN_REFRESH_MINUTES)).is_ok());
        assert!(set_refresh_minutes(&conn, Some(MAX_REFRESH_MINUTES)).is_ok());
        assert!(set_refresh_minutes(&conn, None).is_ok());
    }

    #[test]
    fn a_row_written_by_hand_is_answered_rather_than_raising() {
        // Written straight in, past this module — how a row gets here if somebody
        // edits the file, or if a future build narrows the bounds. None of these
        // may turn into an error on the way to the first frame.
        let conn = db::open_in_memory().unwrap();
        let cases: [(&str, Option<i64>); 6] = [
            ("0", Some(MIN_REFRESH_MINUTES)),
            ("-4", Some(MIN_REFRESH_MINUTES)),
            ("999999", Some(MAX_REFRESH_MINUTES)),
            ("'abc'", Some(DEFAULT_REFRESH_MINUTES)),
            ("20.5", Some(DEFAULT_REFRESH_MINUTES)),
            ("NULL", None),
        ];
        for (written, expected) in cases {
            conn.execute("DELETE FROM settings", []).unwrap();
            conn.execute(
                &format!(
                    "INSERT INTO settings (key, value) VALUES ('{REFRESH_MINUTES_KEY}', {written})"
                ),
                [],
            )
            .unwrap();
            assert_eq!(refresh_minutes(&conn).unwrap(), expected, "{written}");
        }
    }
}
