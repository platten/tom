//! Data access on the Nitrite document store. Every function takes a `&Store`;
//! the service layer owns the `Arc<Mutex<Store>>`. Tests run these against an
//! in-memory store — the same code path the app uses, minus the files.
//!
//! Two shape rules keep the documents honest:
//!
//! * Every document that is referenced by id carries an explicit `id` — the
//!   legacy i64 primary key — handed out as one past the collection's current
//!   maximum, so a restored or imported row keeps its identity and the next
//!   create cannot collide with it.
//! * Every write sets every key it owns; an absent optional is written as
//!   `Value::Null`. Readers answer `None` for Null and for a missing key alike,
//!   which is the state SQL's NULL columns carried: "cleared" and "never had"
//!   read the same, by design.

pub mod calendar;
pub mod import;
pub mod items;
pub mod meetings;
pub mod people;
pub mod search;
pub mod settings;
pub mod skips;

use chrono::{DateTime, NaiveDate, Utc};
use nitrite::collection::Document;
use nitrite::common::Value;
use nitrite::errors::{ErrorKind, NitriteError, NitriteResult};
use nitrite::filter::all;
use nitrite::transaction::NitriteTransaction;

use crate::db::{Store, all_documents};
use crate::domain::{parse_date, parse_dt};
use crate::error::{Result, TomError};
use serde::{Deserialize, Serialize};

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

fn count(store: &Store, collection: &str) -> Result<i64> {
    // Collection names come from the call site's constants, never user input.
    Ok(all_documents(store, collection)?.len() as i64)
}

/// Row counts across every content collection, in one read.
pub fn counts(store: &Store) -> Result<TableCounts> {
    Ok(TableCounts {
        people: count(store, crate::db::PEOPLE)?,
        meetings: count(store, crate::db::MEETINGS)?,
        action_items: count(store, crate::db::ACTION_ITEMS)?,
        calendar_feeds: count(store, crate::db::CALENDAR_FEEDS)?,
        calendar_events: count(store, crate::db::CALENDAR_EVENTS)?,
    })
}

/// Empties every collection a backup is a snapshot *of*.
///
/// `settings` is not in the list, and that is not an oversight: the file is a
/// copy of what the user recorded, and how often this machine asks a server is
/// nothing the user recorded, so a restore leaves the choice they made here
/// rather than replacing it with the exporting machine's.
///
/// There is no index to fall out of step anymore: search reads the documents
/// themselves (see `search`), so emptying a collection empties its search
/// results with it.
pub fn clear_all(store: &Store) -> Result<()> {
    for collection in [
        crate::db::SKIPPED_DATES,
        crate::db::CALENDAR_EVENTS,
        crate::db::CALENDAR_FEEDS,
        crate::db::ACTION_ITEMS,
        crate::db::MEETINGS,
        crate::db::PEOPLE,
    ] {
        store.collection(collection)?.remove(all(), false)?;
    }
    Ok(())
}

// --- Document helpers ------------------------------------------------------
//
// Writes and reads of the two shape rules above, in one place so every
// repository spells them the same way.

/// The next id for a collection: one past its current maximum, so ids survive
/// restores and imports — which insert explicit ids — without colliding.
///
/// Checked: a stored maximum at the top of the id space must refuse, not
/// wrap. Restore and import cap the ids they install at [`MAX_ROW_ID`], so
/// this is the belt, not the suspenders — but a wrapped id would collide
/// with existing rows, and a refusal is the only honest answer.
pub(crate) fn next_id(store: &Store, collection: &str) -> Result<i64> {
    let max = all_documents(store, collection)?
        .iter()
        .filter_map(|d| d.get("id").ok())
        .filter_map(|v| v.as_i64().copied())
        .max();
    max.map_or(Ok(1), |m| {
        m.checked_add(1)
            .map(Ok)
            .unwrap_or_else(|| Err(TomError::Validation("the id space is exhausted".into())))
    })
}

/// The largest id a row may carry. Ids count up from 1 and allocation answers
/// one past the current maximum, so the maximum must leave room for that step
/// — an id at the very top of the space could only ever strand the collection.
pub(crate) const MAX_ROW_ID: i64 = i64::MAX - 1;

/// The next id inside an open transaction — `next_id`'s transaction-shaped
/// twin, for a caller writing as part of a larger transaction, where a read
/// that bypassed the session would see whatever the last commit left and a
/// write would land outside it.
pub(crate) fn next_id_in(tx: &NitriteTransaction, collection: &str) -> NitriteResult<i64> {
    let max = tx
        .collection(collection)?
        .find(all())?
        .filter_map(|d| d.ok())
        .filter_map(|d| d.get("id").ok())
        .filter_map(|v| v.as_i64().copied())
        .max();
    max.map_or(Ok(1), |m| {
        m.checked_add(1).ok_or_else(|| {
            NitriteError::new("the id space is exhausted", ErrorKind::InvalidId)
        })
    })
}

/// One document by its `id` field, if the collection holds one.
pub(crate) fn find_by_id(store: &Store, collection: &str, id: i64) -> Result<Option<Document>> {
    Ok(all_documents(store, collection)?
        .into_iter()
        .find(|d| d.get("id").ok().and_then(|v| v.as_i64().copied()) == Some(id)))
}

/// Fetch-or-404 — the sentence every `get` in this module gives for a missing id.
pub(crate) fn get_doc(
    store: &Store,
    collection: &str,
    id: i64,
    entity: &'static str,
) -> Result<Document> {
    find_by_id(store, collection, id)?.ok_or(TomError::NotFound { entity, id })
}

/// Write an optional string: `None` is the `Value::Null` readers answer `None`
/// for — the cleared-row state SQL's NULL columns carried.
pub(crate) fn put_opt_str(doc: &mut Document, key: &str, value: Option<&str>) -> NitriteResult<()> {
    match value {
        Some(v) => doc.put(key, v.to_string()),
        None => doc.put(key, Value::Null),
    }
}

/// Write an optional number, with the same cleared-row discipline.
pub(crate) fn put_opt_i64(doc: &mut Document, key: &str, value: Option<i64>) -> NitriteResult<()> {
    match value {
        Some(v) => doc.put(key, v),
        None => doc.put(key, Value::Null),
    }
}

/// Read a required string. A key holding something else is a document written
/// by a hand or a bug, and says so rather than guessing.
pub(crate) fn get_str(doc: &Document, key: &str) -> Result<String> {
    match doc.get(key)? {
        Value::String(s) => Ok(s),
        other => Err(TomError::Validation(format!(
            "stored field '{key}' should hold text, found {other:?}"
        ))),
    }
}

pub(crate) fn get_opt_str(doc: &Document, key: &str) -> Result<Option<String>> {
    match doc.get(key)? {
        Value::String(s) => Ok(Some(s)),
        Value::Null => Ok(None),
        other => Err(TomError::Validation(format!(
            "stored field '{key}' should hold text or nothing, found {other:?}"
        ))),
    }
}

pub(crate) fn get_i64(doc: &Document, key: &str) -> Result<i64> {
    match doc.get(key)? {
        Value::I64(i) => Ok(i),
        other => Err(TomError::Validation(format!(
            "stored field '{key}' should hold a number, found {other:?}"
        ))),
    }
}

pub(crate) fn get_opt_i64(doc: &Document, key: &str) -> Result<Option<i64>> {
    match doc.get(key)? {
        Value::I64(i) => Ok(Some(i)),
        Value::Null => Ok(None),
        other => Err(TomError::Validation(format!(
            "stored field '{key}' should hold a number or nothing, found {other:?}"
        ))),
    }
}

pub(crate) fn get_bool(doc: &Document, key: &str) -> Result<bool> {
    match doc.get(key)? {
        Value::Bool(b) => Ok(b),
        other => Err(TomError::Validation(format!(
            "stored field '{key}' should hold a boolean, found {other:?}"
        ))),
    }
}

pub(crate) fn get_dt(doc: &Document, key: &str) -> Result<DateTime<Utc>> {
    parse_dt(&get_str(doc, key)?)
}

pub(crate) fn get_opt_dt(doc: &Document, key: &str) -> Result<Option<DateTime<Utc>>> {
    get_opt_str(doc, key)?.as_deref().map(parse_dt).transpose()
}

pub(crate) fn get_opt_date(doc: &Document, key: &str) -> Result<Option<NaiveDate>> {
    get_opt_str(doc, key)?.as_deref().map(parse_date).transpose()
}

/// SQLite's `COLLATE NOCASE` folds ASCII case; the same fold keeps list
/// ordering identical to the SQL era.
pub(crate) fn nocase(s: &str) -> String {
    s.chars().map(|c| c.to_ascii_lowercase()).collect()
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

    /// The default schema's four fields, as a draft carries them.
    fn sample_fields() -> Vec<crate::domain::MeetingField> {
        use crate::domain::MeetingField;
        vec![
            MeetingField { key: "roses".into(), label: "Roses".into(), email: true, value: String::new() },
            MeetingField { key: "thorns".into(), label: "Thorns".into(), email: true, value: String::new() },
            MeetingField { key: "help_needed".into(), label: "Help Needed".into(), email: true, value: String::new() },
            MeetingField { key: "other_notes".into(), label: "Other Notes".into(), email: false, value: String::new() },
        ]
    }

    #[test]
    fn counts_and_clear_all_across_collections() {
        let store = crate::db::Store::open_in_memory().unwrap();
        let draft = crate::repository::people::PersonDraft {
            name: "Ada".into(),
            email: None,
            team: None,
            cadence: crate::domain::Cadence::Weekly,
            cadence_anchor: None,
            series_time: None,
            notes: String::new(),
        };
        let ada = people::create(&store, &draft).unwrap();
        meetings::create_with_items(
            &store,
            &meetings::MeetingDraft {
                person_id: ada.id,
                occurred_at: chrono::Utc::now(),
                duration_min: None,
                channel: None,
                summary: "sync".into(),
                fields: sample_fields(),
                new_action_items: vec!["ship it".into()],
            },
        )
        .unwrap();

        let full = counts(&store).unwrap();
        assert_eq!((full.people, full.meetings, full.action_items), (1, 1, 1));
        assert_eq!((full.calendar_feeds, full.calendar_events), (0, 0));

        clear_all(&store).unwrap();
        assert_eq!(counts(&store).unwrap(), TableCounts {
            people: 0,
            meetings: 0,
            action_items: 0,
            calendar_feeds: 0,
            calendar_events: 0,
        });
        // Emptying a collection empties its search results with it: search
        // reads the documents themselves, so there is no index to fall out
        // of step.
        assert!(search::all(&store, "Ada", 10).unwrap().people.is_empty());
        assert!(search::all(&store, "ship", 10).unwrap().items.is_empty());
    }

    #[test]
    fn documents_written_outside_the_repositories_stay_searchable() {
        // The scan-era shape of the old restore-desync test: a document
        // written straight into the collection — past whatever wrote the
        // others — is found by search, because there is no index between the
        // two that could miss it.
        let store = crate::db::Store::open_in_memory().unwrap();
        let mut doc = Document::new();
        doc.put("id", 1_i64).unwrap();
        doc.put("name", "Grace").unwrap();
        doc.put("email", Value::Null).unwrap();
        doc.put("team", Value::Null).unwrap();
        doc.put("cadence", "none").unwrap();
        doc.put("cadence_anchor", Value::Null).unwrap();
        doc.put("series_time", Value::Null).unwrap();
        doc.put("color_seed", 7_i64).unwrap();
        doc.put("notes", String::new()).unwrap();
        doc.put("is_archived", false).unwrap();
        doc.put("created_at", "2026-01-01T00:00:00Z").unwrap();
        doc.put("updated_at", "2026-01-01T00:00:00Z").unwrap();
        store.collection(crate::db::PEOPLE).unwrap().insert(doc).unwrap();

        let hits = search::all(&store, "Grace", 10).unwrap().people;
        assert_eq!(hits.len(), 1);
        assert!(hits[0].snippet.contains("<mark>Grace</mark>"), "{}", hits[0].snippet);
    }
}