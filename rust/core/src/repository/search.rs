//! Full-text search over the FTS5 indexes (people, meetings, action items).
//!
//! User queries are treated as plain text, never as FTS5 query syntax: each
//! whitespace-separated word is quoted (inner quotes doubled) and given a
//! `*` suffix, and the results are joined with `AND`. That makes stray
//! punctuation harmless and gives prefix matching — "rev" finds "review".
//!
//! Ranking is bm25 via the hidden `rank` column (best first), and every hit
//! carries a `snippet()` with matched words wrapped in `<mark>`/`</mark>` so
//! the UI can highlight them without re-finding the match itself.
//!
//! Semantics: people search skips archived people (like `people::list`);
//! meetings and items are searched unconditionally — history stays
//! searchable after a person is archived.

use rusqlite::{Connection, params};

use crate::domain::{ActionItem, Meeting, Person};
use crate::error::{Result, TomError};
use crate::repository::{items, meetings, people};
use serde::{Deserialize, Serialize};

/// A row plus a `<mark>`-marked snippet of where the query hit.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct PersonHit {
    pub person: Person,
    pub snippet: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct MeetingHit {
    pub meeting: Meeting,
    pub snippet: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ItemHit {
    pub item: ActionItem,
    pub snippet: String,
}

/// The three sections of a unified search, each ranked best-first.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct SearchResults {
    pub people: Vec<PersonHit>,
    pub meetings: Vec<MeetingHit>,
    pub items: Vec<ItemHit>,
}

/// Turn user text into a safe FTS5 query: `"tok"* AND "tok2"*`. Quoting
/// every word means FTS5 operators and punctuation can only ever be literal
/// token text, never syntax.
fn build_match(query: &str) -> Result<String> {
    let terms: Vec<String> = query
        .split_whitespace()
        .map(|t| format!("\"{}\"*", t.replace('"', "\"\"")))
        .collect();
    if terms.is_empty() {
        return Err(TomError::Validation("search query must not be empty".into()));
    }
    Ok(terms.join(" AND "))
}

/// Prefix a bare column list with its table alias (`p`, `m`, `i`) so the
/// join against the content table has no ambiguous names.
fn qualify(cols: &str, alias: &str) -> String {
    cols.split(',')
        .map(|c| format!("{alias}.{}", c.trim()))
        .collect::<Vec<_>>()
        .join(", ")
}

/// `-1` lets FTS5 pick the column with the most matches for the snippet.
const SNIPPET: &str = "snippet(%FTS%, -1, '<mark>', '</mark>', '…', 12)";

fn snippet_of(fts: &str) -> String {
    SNIPPET.replace("%FTS%", fts)
}

fn search_people(conn: &Connection, m: &str, limit: i64) -> Result<Vec<PersonHit>> {
    let sql = format!(
        "SELECT {}, {} \
         FROM people_fts JOIN people p ON p.id = people_fts.rowid \
         WHERE people_fts MATCH ?1 AND p.is_archived = 0 \
         ORDER BY people_fts.rank LIMIT ?2",
        qualify(people::COLS, "p"),
        snippet_of("people_fts"),
    );
    let mut stmt = conn.prepare(&sql)?;
    let rows = stmt.query_map(params![m, limit], |r| {
        let raw = (
            r.get::<_, i64>(0)?,
            r.get::<_, String>(1)?,
            r.get::<_, Option<String>>(2)?,
            r.get::<_, Option<String>>(3)?,
            r.get::<_, String>(4)?,
            r.get::<_, Option<String>>(5)?,
            r.get::<_, i64>(6)?,
            r.get::<_, String>(7)?,
            r.get::<_, i64>(8)?,
            r.get::<_, String>(9)?,
            r.get::<_, String>(10)?,
        );
        Ok((raw, r.get::<_, String>(11)?))
    })?;
    rows.map(|row| {
        row.map_err(TomError::from)
            .and_then(|(raw, snippet)| people::build(raw).map(|person| PersonHit { person, snippet }))
    })
    .collect()
}

fn search_meetings(conn: &Connection, m: &str, limit: i64) -> Result<Vec<MeetingHit>> {
    let sql = format!(
        "SELECT {}, {} \
         FROM meetings_fts JOIN meetings m ON m.id = meetings_fts.rowid \
         WHERE meetings_fts MATCH ?1 \
         ORDER BY meetings_fts.rank LIMIT ?2",
        qualify(meetings::COLS, "m"),
        snippet_of("meetings_fts"),
    );
    let mut stmt = conn.prepare(&sql)?;
    let rows = stmt.query_map(params![m, limit], |r| {
        let raw = (
            r.get::<_, i64>(0)?,
            r.get::<_, i64>(1)?,
            r.get::<_, String>(2)?,
            r.get::<_, Option<i64>>(3)?,
            r.get::<_, Option<String>>(4)?,
            r.get::<_, String>(5)?,
            r.get::<_, String>(6)?,
            r.get::<_, String>(7)?,
            r.get::<_, String>(8)?,
        );
        Ok((raw, r.get::<_, String>(9)?))
    })?;
    rows.map(|row| {
        row.map_err(TomError::from)
            .and_then(|(raw, snippet)| meetings::build(raw).map(|meeting| MeetingHit { meeting, snippet }))
    })
    .collect()
}

fn search_items(conn: &Connection, m: &str, limit: i64) -> Result<Vec<ItemHit>> {
    let sql = format!(
        "SELECT {}, {} \
         FROM action_items_fts JOIN action_items i ON i.id = action_items_fts.rowid \
         WHERE action_items_fts MATCH ?1 \
         ORDER BY action_items_fts.rank LIMIT ?2",
        qualify(items::COLS, "i"),
        snippet_of("action_items_fts"),
    );
    let mut stmt = conn.prepare(&sql)?;
    let rows = stmt.query_map(params![m, limit], |r| {
        let raw = (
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
        );
        Ok((raw, r.get::<_, String>(11)?))
    })?;
    rows.map(|row| {
        row.map_err(TomError::from)
            .and_then(|(raw, snippet)| items::build(raw).map(|item| ItemHit { item, snippet }))
    })
    .collect()
}

/// Search all three indexes with one user query; `limit` caps each section.
pub fn all(conn: &Connection, query: &str, limit: i64) -> Result<SearchResults> {
    let m = build_match(query)?;
    Ok(SearchResults {
        people: search_people(conn, &m, limit)?,
        meetings: search_meetings(conn, &m, limit)?,
        items: search_items(conn, &m, limit)?,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn match_query_quotes_and_prefixes_each_word() {
        assert_eq!(build_match("Ada  deck").unwrap(), "\"Ada\"* AND \"deck\"*");
        // An embedded quote is doubled, per FTS5 string-literal rules.
        assert_eq!(build_match("a\"b").unwrap(), "\"a\"\"b\"*");
        assert!(matches!(build_match("   "), Err(TomError::Validation(_))));
    }

    #[test]
    fn qualify_prefixes_every_column() {
        assert_eq!(qualify("id, name, \n team", "p"), "p.id, p.name, p.team");
    }
}
