//! Data access. Every function takes `&Connection`; the service layer owns
//! the `Arc<Mutex<Connection>>`. Tests run these against real migrations.

pub mod calendar;
pub mod items;
pub mod meetings;
pub mod people;
pub mod search;
pub mod settings;
pub mod skips;

use rusqlite::Connection;
use serde::{Deserialize, Serialize};

use crate::error::{Result, TomError};

/// How many rows each table holds. The same shape serves as a backup's contents
/// (what the file would write) and as the live database's size (what a restore
/// would erase), which is exactly why the restore confirmation can put the two
/// side by side. Content only, and `settings` is deliberately not in it: a
/// preference would be a number in that comparison that changes for neither
/// side, and the two columns would stop meaning "what you would lose".
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub struct TableCounts {
    pub people: i64,
    pub meetings: i64,
    pub action_items: i64,
    pub calendar_feeds: i64,
    pub calendar_events: i64,
}

fn count(conn: &Connection, table: &str) -> Result<i64> {
    // Table names come from the call site's literals, never from user input.
    Ok(conn.query_row(&format!("SELECT COUNT(*) FROM {table}"), [], |r| r.get(0))?)
}

/// Row counts across every content table, in one read.
pub fn counts(conn: &Connection) -> Result<TableCounts> {
    Ok(TableCounts {
        people: count(conn, "people")?,
        meetings: count(conn, "meetings")?,
        action_items: count(conn, "action_items")?,
        calendar_feeds: count(conn, "calendar_feeds")?,
        calendar_events: count(conn, "calendar_events")?,
    })
}

/// Empties every table a backup is a snapshot *of*. `DELETE`, never `DROP`: the
/// FTS `*_ad` triggers are what keep the search index in step, and dropping a
/// table would skip them and leave stale index entries behind. Children
/// first, so the foreign-key pragma never has an excuse to complain.
///
/// `settings` is not in the list, and that is not an oversight: the file is a
/// copy of what the user recorded, and how often this machine asks a server is
/// nothing the user recorded, so a restore leaves the choice they made here
/// rather than replacing it with the exporting machine's.
pub fn clear_all(conn: &Connection) -> Result<()> {
    for table in [
        "person_skipped_dates",
        "calendar_events",
        "calendar_feeds",
        "action_items",
        "meetings",
        "people",
    ] {
        conn.execute(&format!("DELETE FROM {table}"), [])?;
    }
    Ok(())
}

/// Rebuilds the three search indexes from the content tables — the post-condition
/// of a restore. Doing this rather than *checking* is deliberate: an FTS5
/// external-content table answers `COUNT(*)` with its **content table's** row
/// count, so comparing the two numbers is a tautology that cannot fail, and
/// `integrity-check` reports no error for the desyncs we care about (a ghost
/// index entry, or a content row the index never saw). Only reading the ghost
/// row complains, at query time, with "missing row … from content table".
/// A rebuild costs a full re-read of rows that were just written anyway, and
/// leaves the index as a copy of what is actually stored.
pub fn rebuild_search_indexes(conn: &Connection) -> Result<()> {
    for index in ["people_fts", "meetings_fts", "action_items_fts"] {
        conn.execute(&format!("INSERT INTO {index}({index}) VALUES('rebuild')"), [])?;
    }
    Ok(())
}

/// Trim to `None` when blank, `Some(trimmed)` otherwise.
pub(crate) fn clean_opt(s: Option<&str>) -> Option<String> {
    s.map(str::trim).filter(|v| !v.is_empty()).map(str::to_string)
}

/// Trim; error when blank.
pub(crate) fn required_text(value: &str, field: &str) -> Result<String> {
    let v = value.trim();
    if v.is_empty() {
        Err(TomError::Validation(format!("{field} must not be empty")))
    } else {
        Ok(v.to_string())
    }
}

/// Validate an optional email: blank → `None`; must contain `@` and no whitespace.
pub(crate) fn clean_email(email: Option<&str>) -> Result<Option<String>> {
    match clean_opt(email) {
        None => Ok(None),
        Some(e) if e.contains('@') && !e.chars().any(char::is_whitespace) => Ok(Some(e)),
        Some(_) => Err(TomError::Validation("email must contain @ and no spaces".into())),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn clean_opt_trims_and_blanks() {
        assert_eq!(clean_opt(Some("  hi ")).as_deref(), Some("hi"));
        assert_eq!(clean_opt(Some("   ")), None);
        assert_eq!(clean_opt(None), None);
    }

    #[test]
    fn required_text_errors_on_blank() {
        assert_eq!(required_text(" ok ", "f").unwrap(), "ok");
        assert!(matches!(required_text("  ", "f"), Err(TomError::Validation(_))));
    }

    #[test]
    fn email_rules() {
        assert_eq!(clean_email(Some(" a@b.co ")).unwrap().as_deref(), Some("a@b.co"));
        assert_eq!(clean_email(Some("")).unwrap(), None);
        assert!(matches!(clean_email(Some("nope")), Err(TomError::Validation(_))));
        assert!(matches!(clean_email(Some("a @b.co")), Err(TomError::Validation(_))));
    }

    #[test]
    fn counts_and_clear_all_across_tables() {
        let conn = crate::db::open_in_memory().unwrap();
        let draft = crate::repository::people::PersonDraft {
            name: "Ada".into(),
            email: None,
            team: None,
            cadence: crate::domain::Cadence::Weekly,
            cadence_anchor: None,
            series_time: None,
            notes: String::new(),
        };
        let ada = people::create(&conn, &draft).unwrap();
        meetings::create_with_items(
            &conn,
            &meetings::MeetingDraft {
                person_id: ada.id,
                occurred_at: chrono::Utc::now(),
                duration_min: None,
                channel: None,
                summary: "sync".into(),
                roses_md: String::new(),
                thorns_md: String::new(),
                help_needed_md: String::new(),
                other_notes_md: String::new(),
                new_action_items: vec!["ship it".into()],
            },
        )
        .unwrap();

        let full = counts(&conn).unwrap();
        assert_eq!((full.people, full.meetings, full.action_items), (1, 1, 1));
        assert_eq!((full.calendar_feeds, full.calendar_events), (0, 0));

        clear_all(&conn).unwrap();
        assert_eq!(counts(&conn).unwrap(), TableCounts {
            people: 0,
            meetings: 0,
            action_items: 0,
            calendar_feeds: 0,
            calendar_events: 0,
        });
        // Emptying through DELETE (not DROP) leaves the index empty as well:
        // search answers "no hits" instead of erroring on a ghost entry.
        assert!(search::all(&conn, "Ada", 10).unwrap().people.is_empty());
        assert!(search::all(&conn, "ship", 10).unwrap().items.is_empty());
        // Rebuilding an already-consistent database is a no-op, not a corruption.
        rebuild_search_indexes(&conn).unwrap();
        crate::db::fts_integrity_check(&conn).unwrap();
    }

    #[test]
    fn rebuild_search_indexes_makes_restored_rows_searchable() {
        // A row written while its `*_ai` trigger is absent is the desync a
        // restore has to survive: the row is there, search cannot see it, and
        // neither `COUNT(*)` nor `integrity-check` says so (see the function).
        let conn = crate::db::open_in_memory().unwrap();
        conn.execute_batch("DROP TRIGGER people_fts_ai").unwrap();
        conn.execute(
            "INSERT INTO people (name, created_at, updated_at)
             VALUES ('Grace', '2026-01-01T00:00:00Z', '2026-01-01T00:00:00Z')",
            [],
        )
        .unwrap();
        assert_eq!(counts(&conn).unwrap().people, 1);
        assert!(search::all(&conn, "Grace", 10).unwrap().people.is_empty());

        rebuild_search_indexes(&conn).unwrap();

        let hits = search::all(&conn, "Grace", 10).unwrap().people;
        assert_eq!(hits.len(), 1);
        assert!(hits[0].snippet.contains("<mark>Grace</mark>"), "{}", hits[0].snippet);
        crate::db::fts_integrity_check(&conn).unwrap();
    }
}
