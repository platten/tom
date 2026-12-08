//! Connection setup: pragmas and migrations. Tests use `open_in_memory()` so
//! they exercise the exact shipping migration path.

use std::path::Path;

use rusqlite::Connection;

use crate::error::Result;

const MIGRATION_0001: &str = include_str!("migrations/0001_init.sql");
const MIGRATION_0002: &str = include_str!("migrations/0002_feed_check.sql");
const MIGRATION_0003: &str = include_str!("migrations/0003_settings.sql");
const MIGRATION_0004: &str = include_str!("migrations/0004_event_overrides.sql");
const MIGRATION_0005: &str = include_str!("migrations/0005_person_override.sql");
const MIGRATION_0006: &str = include_str!("migrations/0006_recurring_series.sql");
const MIGRATION_0007: &str = include_str!("migrations/0007_item_comment.sql");
const MIGRATION_0008: &str = include_str!("migrations/0008_meeting_note_fields.sql");

fn apply_pragmas(conn: &Connection, file_backed: bool) -> Result<()> {
    conn.pragma_update(None, "foreign_keys", "ON")?;
    conn.pragma_update(None, "busy_timeout", 5000_i64)?;
    if file_backed {
        // WAL only makes sense for file databases (no-op in memory).
        conn.pragma_update(None, "journal_mode", "WAL")?;
        conn.pragma_update(None, "synchronous", "NORMAL")?;
    }
    Ok(())
}

fn apply_migrations(conn: &mut Connection) -> Result<()> {
    let migrations = rusqlite_migration::Migrations::new(vec![
        rusqlite_migration::M::up(MIGRATION_0001),
        rusqlite_migration::M::up(MIGRATION_0002),
        rusqlite_migration::M::up(MIGRATION_0003),
        rusqlite_migration::M::up(MIGRATION_0004),
        rusqlite_migration::M::up(MIGRATION_0005),
        rusqlite_migration::M::up(MIGRATION_0006),
        rusqlite_migration::M::up(MIGRATION_0007),
        rusqlite_migration::M::up(MIGRATION_0008),
    ]);
    migrations.validate()?;
    // `to_latest` handles both file-backed and in-memory connections.
    migrations.to_latest(conn)?;
    Ok(())
}

/// Open (and migrate) an in-memory database. Used by tests and the bridge smoke test.
pub fn open_in_memory() -> Result<Connection> {
    let mut conn = Connection::open_in_memory()?;
    apply_pragmas(&conn, false)?;
    apply_migrations(&mut conn)?;
    Ok(conn)
}

/// Open (and migrate) a file-backed database at `path`.
pub fn open_file(path: &Path) -> Result<Connection> {
    let mut conn = Connection::open(path)?;
    apply_pragmas(&conn, true)?;
    apply_migrations(&mut conn)?;
    Ok(conn)
}

/// Run a migration-path integrity assertion on the FTS external-content tables.
pub fn fts_integrity_check(conn: &Connection) -> Result<()> {
    for table in ["people_fts", "meetings_fts", "action_items_fts"] {
        conn.execute(
            &format!("INSERT INTO {table}({table}) VALUES('integrity-check')"),
            [],
        )?;
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn in_memory_opens_with_all_tables() {
        let conn = open_in_memory().unwrap();
        // Core tables + FTS + migration bookkeeping all exist.
        let count: i64 = conn
            .query_row(
                "SELECT COUNT(*) FROM sqlite_master WHERE type IN ('table','trigger')",
                [],
                |r| r.get(0),
            )
            .unwrap();
        assert!(count >= 13, "expected tables and triggers, got {count}");
        // Named rather than counted, because the number above cannot tell a
        // migration that ran from one that was left out of the list.
        let tables: Vec<String> = conn
            .prepare("SELECT name FROM sqlite_master WHERE type = 'table' ORDER BY name")
            .unwrap()
            .query_map([], |r| r.get(0))
            .unwrap()
            .map(|r| r.unwrap())
            .collect();
        assert!(tables.iter().any(|t| t == "settings"), "{tables:?}");
        fts_integrity_check(&conn).unwrap();
    }

    #[test]
    fn file_database_uses_wal_and_is_reopenable() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("tom.db");

        {
            let conn = open_file(&path).unwrap();
            conn.execute(
                "INSERT INTO people (name, created_at, updated_at) VALUES ('x','2026-01-01T00:00:00Z','2026-01-01T00:00:00Z')",
                [],
            )
            .unwrap();
            let mode: String = conn
                .pragma_query_value(None, "journal_mode", |r| r.get(0))
                .unwrap();
            assert_eq!(mode.to_lowercase(), "wal");
        }

        // Reopening must not re-apply migrations or lose data.
        let conn = open_file(&path).unwrap();
        let name: String = conn
            .query_row("SELECT name FROM people", [], |r| r.get(0))
            .unwrap();
        assert_eq!(name, "x");
    }

    /// The path Review Focus 5 pins: a database whose meetings were written
    /// before `0008` exists, upgraded through the rename, and then searched.
    /// The FTS rebuild in the migration is what keeps old notes findable —
    /// without it the row is there and search cannot see it.
    #[test]
    fn a_pre_0008_meeting_keeps_its_notes_and_stays_searchable() {
        let mut conn = Connection::open_in_memory().unwrap();
        apply_pragmas(&conn, false).unwrap();
        // Through the migration list rather than execute_batch, so the old
        // schema is exactly 0001's and 0008's rename runs against a real row.
        rusqlite_migration::Migrations::new(vec![rusqlite_migration::M::up(MIGRATION_0001)])
            .to_latest(&mut conn)
            .unwrap();
        conn.execute(
            "INSERT INTO people (id, name, created_at, updated_at)
             VALUES (1, 'Ada', '2026-01-01T00:00:00Z', '2026-01-01T00:00:00Z')",
            [],
        )
        .unwrap();
        conn.execute(
            "INSERT INTO meetings (id, person_id, occurred_at, summary, notes_md,
                                   created_at, updated_at)
             VALUES (1, 1, '2026-01-02T10:00:00Z', 'sync', 'shipped the ABI',
                     '2026-01-02T10:40:00Z', '2026-01-02T10:40:00Z')",
            [],
        )
        .unwrap();

        apply_migrations(&mut conn).unwrap();

        // The old notes are now the other notes, untouched…
        let m = crate::repository::meetings::list_recent(&conn, 10)
            .unwrap()
            .remove(0);
        assert_eq!(m.other_notes_md, "shipped the ABI");
        assert_eq!(m.roses_md, "");
        // …and still found by search, through the rebuilt index.
        let hits = crate::repository::search::all(&conn, "ABI", 10).unwrap();
        assert_eq!(hits.meetings.len(), 1);
        assert!(hits.meetings[0].snippet.contains("<mark>ABI</mark>"));
        fts_integrity_check(&conn).unwrap();
    }

    #[test]
    fn a_0001_database_upgrades_without_losing_its_feed_stamps() {
        // The path an existing user actually takes: the file was made under 0001,
        // so 0002's ALTER and its backfill run against rows that are already
        // there. The backfill is the point of the test — leave it out and every
        // feed in an old database reads as never-checked, so the first
        // refresh-aware launch fetches all of them at once.
        let mut conn = Connection::open_in_memory().unwrap();
        apply_pragmas(&conn, false).unwrap();
        // Through the migration list rather than execute_batch, so user_version
        // says 1 like it does in a real old file and 0001 is not replayed.
        rusqlite_migration::Migrations::new(vec![rusqlite_migration::M::up(MIGRATION_0001)])
            .to_latest(&mut conn)
            .unwrap();
        conn.execute(
            "INSERT INTO calendar_feeds (id, label, source_kind, source, etag, last_sync_at)
             VALUES (1, 'Work', 'url', 'https://x/feed.ics', '\"v1\"', '2026-11-01T08:00:00Z'),
                    (2, 'Pasted', 'file', 'work.ics', NULL, '2026-11-02T08:00:00Z')",
            [],
        )
        .unwrap();

        apply_migrations(&mut conn).unwrap();

        let stamp = |id: i64| -> Option<String> {
            conn.query_row(
                "SELECT last_checked_at FROM calendar_feeds WHERE id = ?1",
                rusqlite::params![id],
                |r| r.get(0),
            )
            .unwrap()
        };
        assert_eq!(stamp(1).as_deref(), Some("2026-11-01T08:00:00Z"));
        // A pasted feed gets the same treatment, which costs nothing: only URL
        // feeds are ever refreshed, so its stamp is never consulted.
        assert_eq!(stamp(2).as_deref(), Some("2026-11-02T08:00:00Z"));
        // An ALTER ADD COLUMN does not disturb what is already stored.
        let etag: Option<String> = conn
            .query_row("SELECT etag FROM calendar_feeds WHERE id = 1", [], |r| r.get(0))
            .unwrap();
        assert_eq!(etag.as_deref(), Some("\"v1\""));
    }
}
