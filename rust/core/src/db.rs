//! Connection setup: pragmas and migrations. Tests use `open_in_memory()` so
//! they exercise the exact shipping migration path.

use std::path::Path;

use rusqlite::Connection;

use crate::error::Result;

const MIGRATION_0001: &str = include_str!("migrations/0001_init.sql");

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
        assert!(count >= 12, "expected tables and triggers, got {count}");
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
}
