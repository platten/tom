//! The skip collection: the days a person chose not to meet.
//!
//! An occurrence is never stored, so "cancel this 1:1" has nothing to delete.
//! The answer is a marker document: occurrence generation lists the series'
//! dates for the window and leaves the marked ones out. A skip is a decision
//! about one calendar day of one person's series, nothing more — the
//! collection holds exactly that and no derived state. Skips are never
//! referenced by id, so their documents carry no `id` field.

use chrono::NaiveDate;
use nitrite::collection::Document;
use nitrite::errors::NitriteResult;
use nitrite::transaction::NitriteTransaction;
use std::collections::HashMap;

use crate::db::{SKIPPED_DATES, Store, all_documents};
use crate::domain::{fmt_date, parse_date};
use crate::error::{Result, TomError};
use crate::repository::people;

/// Mark a day as skipped. Idempotent: skipping the same day twice is the same
/// decision made again, and a second write would only pretend it happened
/// twice.
pub fn skip(store: &Store, person_id: i64, date: NaiveDate) -> Result<()> {
    if !people::person_exists(store, person_id)? {
        return Err(TomError::NotFound { entity: "person", id: person_id });
    }
    let date_str = fmt_date(date);
    let already = all_documents(store, SKIPPED_DATES)?.iter().any(|d| {
        d.get("person_id").ok().and_then(|v| v.as_i64().copied()) == Some(person_id)
            && d
                .get("date")
                .ok()
                .as_ref()
                .is_some_and(|v| v.as_string() == Some(&date_str))
    });
    if already {
        return Ok(());
    }
    let mut doc = Document::new();
    doc.put("person_id", person_id)?;
    doc.put("date", date_str)?;
    store.collection(SKIPPED_DATES)?.insert(doc)?;
    Ok(())
}

/// Mark the day skipped inside an open transaction — the write half of
/// `skip`, for a caller already holding a transaction. The person check and
/// the idempotency check belong to the caller: `service::move_occurrence`
/// has established both before it opens the transaction, and the store's
/// lock is held for the whole call, so no other writer can slip a marker in
/// between.
pub(crate) fn skip_in(
    tx: &NitriteTransaction,
    person_id: i64,
    date: NaiveDate,
) -> NitriteResult<()> {
    let mut doc = Document::new();
    doc.put("person_id", person_id)?;
    doc.put("date", fmt_date(date))?;
    tx.collection(SKIPPED_DATES)?.insert(doc)?;
    Ok(())
}

/// The skipped days for one person, oldest first.
pub fn dates_for(store: &Store, person_id: i64) -> Result<Vec<NaiveDate>> {
    let mut dates: Vec<NaiveDate> = all_documents(store, SKIPPED_DATES)?
        .iter()
        .filter(|d| d.get("person_id").ok().and_then(|v| v.as_i64().copied()) == Some(person_id))
        .map(|d| {
            let raw = d
                .get("date")
                .ok()
                .and_then(|v| v.as_string().cloned())
                .ok_or_else(|| TomError::Validation("a skip without a date".into()))?;
            parse_date(&raw)
        })
        .collect::<Result<_>>()?;
    dates.sort();
    Ok(dates)
}

/// The skipped days grouped by person, each person's oldest first — one read
/// of the collection for callers that loop over people (the due queue and the
/// composed-event reads), where a per-person `dates_for` would rescan the
/// whole collection each time.
pub fn dates_by_person(store: &Store) -> Result<HashMap<i64, Vec<NaiveDate>>> {
    // `all` sorts by (person, date), so each person's dates arrive oldest
    // first, the same order `dates_for` gives.
    let mut map: HashMap<i64, Vec<NaiveDate>> = HashMap::new();
    for (person_id, date) in all(store)? {
        map.entry(person_id).or_default().push(date);
    }
    Ok(map)
}

/// Every skip in the database, as (person, date) pairs: the backup's
/// `skipped_dates` array is exactly this.
pub fn all(store: &Store) -> Result<Vec<(i64, NaiveDate)>> {
    let mut rows: Vec<(i64, NaiveDate)> = all_documents(store, SKIPPED_DATES)?
        .iter()
        .map(|d| {
            let person_id = d
                .get("person_id")
                .ok()
                .and_then(|v| v.as_i64().copied())
                .ok_or_else(|| TomError::Validation("a skip without a person".into()))?;
            let raw = d
                .get("date")
                .ok()
                .and_then(|v| v.as_string().cloned())
                .ok_or_else(|| TomError::Validation("a skip without a date".into()))?;
            Ok((person_id, parse_date(&raw)?))
        })
        .collect::<Result<_>>()?;
    // `ORDER BY person_id, date`
    rows.sort();
    Ok(rows)
}