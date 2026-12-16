use std::collections::HashSet;
use std::str::FromStr;

use chrono::{DateTime, Utc};
use nitrite::collection::Document;
use nitrite::common::Value;
use nitrite::errors::NitriteResult;
use nitrite::filter::field;
use nitrite::transaction::NitriteTransaction;

use crate::db::{ACTION_ITEMS, MEETINGS, Store, all_documents};
use crate::domain::{ActionItem, ItemStatus, fmt_dt};
use crate::error::{Result, TomError};
use crate::repository::{
    get_bool, get_doc, get_dt, get_i64, get_opt_dt, get_opt_i64, get_opt_str, get_str, next_id,
    people, put_opt_i64, put_opt_str, required_text,
};

/// The carry counter's supported ceiling. A carry count is a small human
/// number — a task deferred meeting after meeting — so a million is past any
/// real chain by orders of magnitude; the bound keeps the open listing's sort
/// key an honest integer and leaves the clone's `+ 1` room to be checked
/// against something. Restore refuses a counter at or past it, so the bound
/// is the same on the way in as on the way up.
pub(crate) const MAX_CARRY_COUNT: i64 = 1_000_000;

/// The document a fresh open item starts as — `create` and `carry`'s clone
/// both start here; the carry adds its link fields on top. Built from domain
/// values only, so it lives inside transaction closures too.
pub(crate) fn fresh_item_doc(
    id: i64,
    person_id: i64,
    source_meeting_id: Option<i64>,
    text: &str,
    now: DateTime<Utc>,
) -> NitriteResult<Document> {
    let mut doc = Document::new();
    doc.put("id", id)?;
    doc.put("person_id", person_id)?;
    put_opt_i64(&mut doc, "source_meeting_id", source_meeting_id)?;
    doc.put("text", text.to_string())?;
    doc.put("status", "open")?;
    put_opt_str(&mut doc, "comment", None)?;
    put_opt_i64(&mut doc, "carried_from_id", None)?;
    doc.put("carry_count", 0_i64)?;
    doc.put("pinned", false)?;
    put_opt_str(&mut doc, "done_at", None)?;
    doc.put("created_at", fmt_dt(now))?;
    doc.put("updated_at", fmt_dt(now))?;
    Ok(doc)
}

/// An item as a stored document — every key set, absent optionals `Null`.
pub(crate) fn item_to_doc(item: &ActionItem) -> NitriteResult<Document> {
    let mut doc = Document::new();
    doc.put("id", item.id)?;
    doc.put("person_id", item.person_id)?;
    put_opt_i64(&mut doc, "source_meeting_id", item.source_meeting_id)?;
    doc.put("text", item.text.clone())?;
    doc.put("status", item.status.as_str())?;
    put_opt_str(&mut doc, "comment", item.comment.as_deref())?;
    put_opt_i64(&mut doc, "carried_from_id", item.carried_from_id)?;
    doc.put("carry_count", item.carry_count)?;
    doc.put("pinned", item.pinned)?;
    put_opt_str(&mut doc, "done_at", item.done_at.map(fmt_dt).as_deref())?;
    doc.put("created_at", fmt_dt(item.created_at))?;
    doc.put("updated_at", fmt_dt(item.updated_at))?;
    Ok(doc)
}

/// A stored document read back into an `ActionItem` — the old row mapper's
/// shape, key for key.
pub(crate) fn doc_to_item(doc: &Document) -> Result<ActionItem> {
    Ok(ActionItem {
        id: get_i64(doc, "id")?,
        person_id: get_i64(doc, "person_id")?,
        source_meeting_id: get_opt_i64(doc, "source_meeting_id")?,
        text: get_str(doc, "text")?,
        status: ItemStatus::from_str(&get_str(doc, "status")?)?,
        comment: get_opt_str(doc, "comment")?,
        carried_from_id: get_opt_i64(doc, "carried_from_id")?,
        carry_count: get_i64(doc, "carry_count")?,
        pinned: get_bool(doc, "pinned")?,
        done_at: get_opt_dt(doc, "done_at")?,
        created_at: get_dt(doc, "created_at")?,
        updated_at: get_dt(doc, "updated_at")?,
    })
}

/// All items of a collection as domain values, in storage order.
fn all_items(store: &Store) -> Result<Vec<ActionItem>> {
    all_documents(store, ACTION_ITEMS)?
        .iter()
        .map(doc_to_item)
        .collect()
}

pub fn create(
    store: &Store,
    person_id: i64,
    source_meeting_id: Option<i64>,
    text: &str,
) -> Result<ActionItem> {
    let text = required_text(text, "action item")?;
    if !people::person_exists(store, person_id)? {
        return Err(TomError::NotFound { entity: "person", id: person_id });
    }
    let now = Utc::now();
    let id = next_id(store, ACTION_ITEMS)?;
    store.collection(ACTION_ITEMS)?.insert(fresh_item_doc(
        id,
        person_id,
        source_meeting_id,
        &text,
        now,
    )?)?;
    get(store, id)
}

pub fn get(store: &Store, id: i64) -> Result<ActionItem> {
    Ok(doc_to_item(&get_doc(store, ACTION_ITEMS, id, "action item")?)?)
}

/// `ORDER BY pinned DESC, carry_count DESC, created_at ASC` — the open
/// listing's shape, kept key for key.
fn sort_open(items: &mut [ActionItem]) {
    items.sort_by(|a, b| {
        b.pinned
            .cmp(&a.pinned)
            .then(b.carry_count.cmp(&a.carry_count))
            .then(a.created_at.cmp(&b.created_at))
    });
}

pub fn list_open_all(store: &Store) -> Result<Vec<ActionItem>> {
    let mut items: Vec<ActionItem> = all_items(store)?
        .into_iter()
        .filter(|i| i.status == ItemStatus::Open)
        .collect();
    sort_open(&mut items);
    Ok(items)
}

pub fn list_open_for_person(store: &Store, person_id: i64) -> Result<Vec<ActionItem>> {
    let mut items: Vec<ActionItem> = all_items(store)?
        .into_iter()
        .filter(|i| i.status == ItemStatus::Open && i.person_id == person_id)
        .collect();
    sort_open(&mut items);
    Ok(items)
}

/// Completed items, most recently done first — the view a "reopen" affordance
/// needs; open listings deliberately hide them. `done_at DESC` puts the
/// never-done last, the way the old ordering left NULLs.
pub fn list_done_for_person(store: &Store, person_id: i64) -> Result<Vec<ActionItem>> {
    let mut items: Vec<ActionItem> = all_items(store)?
        .into_iter()
        .filter(|i| i.status == ItemStatus::Done && i.person_id == person_id)
        .collect();
    items.sort_by(|a, b| b.done_at.cmp(&a.done_at).then(b.id.cmp(&a.id)));
    Ok(items)
}

/// Every item regardless of status — the export path shows done and carried
/// rows too, unlike the open listings.
pub fn list_all(store: &Store) -> Result<Vec<ActionItem>> {
    let mut items = all_items(store)?;
    items.sort_by_key(|i| i.id);
    Ok(items)
}

pub fn open_count_for_person(store: &Store, person_id: i64) -> Result<i64> {
    Ok(all_items(store)?
        .into_iter()
        .filter(|i| i.status == ItemStatus::Open && i.person_id == person_id)
        .count() as i64)
}

pub fn complete(store: &Store, id: i64) -> Result<ActionItem> {
    let item = get(store, id)?;
    if item.status != ItemStatus::Open {
        return Err(TomError::Validation("only open items can be completed".into()));
    }
    let now = fmt_dt(Utc::now());
    let mut update = Document::new();
    update.put("status", "done")?;
    put_opt_str(&mut update, "done_at", Some(&now))?;
    update.put("updated_at", now)?;
    let result = store.collection(ACTION_ITEMS)?.update(field("id").eq(id), &update)?;
    if result.affected_nitrite_ids().is_empty() {
        return Err(TomError::NotFound { entity: "action item", id });
    }
    get(store, id)
}

pub fn reopen(store: &Store, id: i64) -> Result<ActionItem> {
    let item = get(store, id)?;
    if item.status != ItemStatus::Done {
        return Err(TomError::Validation("only done items can be reopened".into()));
    }
    let mut update = Document::new();
    update.put("status", "open")?;
    // The cleared `done_at` is the Null the readers answer `None` for.
    put_opt_str(&mut update, "done_at", None)?;
    update.put("updated_at", fmt_dt(Utc::now()))?;
    let result = store.collection(ACTION_ITEMS)?.update(field("id").eq(id), &update)?;
    if result.affected_nitrite_ids().is_empty() {
        return Err(TomError::NotFound { entity: "action item", id });
    }
    get(store, id)
}

/// Defer an open item into the next 1:1: the original flips to `carried` and a
/// fresh open clone links back via `carried_from_id` with an incremented
/// count. Both writes happen in one transaction, the all-or-nothing shape the
/// old `unchecked_transaction` gave.
pub fn carry(store: &Store, id: i64) -> Result<ActionItem> {
    let item = get(store, id)?;
    if item.status != ItemStatus::Open {
        return Err(TomError::Validation("only open items can be carried".into()));
    }
    // The carry counter is checked both ways before anything is written: a
    // counter at or past the supported ceiling refuses (a hostile or
    // hand-written store must not be able to carry forever), and the clone's
    // count is the original's plus one, checked — the write refuses instead
    // of wrapping even if the ceiling and the top of the value space ever
    // meet.
    if item.carry_count >= MAX_CARRY_COUNT {
        return Err(TomError::Validation(format!(
            "this item has been carried {MAX_CARRY_COUNT} times — the carry limit is reached"
        )));
    }
    let new_carry_count = item
        .carry_count
        .checked_add(1)
        .ok_or_else(|| TomError::Validation("this item's carry count is out of range".into()))?;
    let now = Utc::now();
    let new_id = next_id(store, ACTION_ITEMS)?;
    store.transaction(|tx| {
        let collection = tx.collection(ACTION_ITEMS)?;
        // The clone: a fresh open item linked back to the original.
        let mut clone = fresh_item_doc(
            new_id,
            item.person_id,
            item.source_meeting_id,
            &item.text,
            now,
        )?;
        put_opt_i64(&mut clone, "carried_from_id", Some(id))?;
        clone.put("carry_count", new_carry_count)?;
        collection.insert(clone)?;
        // The original flips to `carried`.
        let mut update = Document::new();
        update.put("status", "carried")?;
        update.put("updated_at", fmt_dt(now))?;
        collection.update(field("id").eq(id), &update)?;
        Ok(())
    })?;
    get(store, new_id)
}

/// Sets the item's free-form note; a blank after trim stores Null, which is
/// what makes "cleared" and "never had one" the same readable state.
pub fn set_comment(store: &Store, id: i64, comment: &str) -> Result<ActionItem> {
    let comment = comment.trim();
    let comment: Option<String> = (!comment.is_empty()).then(|| comment.to_string());
    let mut update = Document::new();
    put_opt_str(&mut update, "comment", comment.as_deref())?;
    update.put("updated_at", fmt_dt(Utc::now()))?;
    let result = store.collection(ACTION_ITEMS)?.update(field("id").eq(id), &update)?;
    if result.affected_nitrite_ids().is_empty() {
        return Err(TomError::NotFound { entity: "action item", id });
    }
    get(store, id)
}

pub fn set_pinned(store: &Store, id: i64, pinned: bool) -> Result<ActionItem> {
    let mut update = Document::new();
    update.put("pinned", pinned)?;
    update.put("updated_at", fmt_dt(Utc::now()))?;
    let result = store.collection(ACTION_ITEMS)?.update(field("id").eq(id), &update)?;
    if result.affected_nitrite_ids().is_empty() {
        return Err(TomError::NotFound { entity: "action item", id });
    }
    get(store, id)
}

pub fn edit_text(store: &Store, id: i64, text: &str) -> Result<ActionItem> {
    let text = required_text(text, "action item")?;
    let mut update = Document::new();
    update.put("text", text)?;
    update.put("updated_at", fmt_dt(Utc::now()))?;
    let result = store.collection(ACTION_ITEMS)?.update(field("id").eq(id), &update)?;
    if result.affected_nitrite_ids().is_empty() {
        return Err(TomError::NotFound { entity: "action item", id });
    }
    get(store, id)
}

/// Clears the `source_meeting_id` links pointing at `meeting_id`, inside the
/// caller's transaction. A meeting deletion runs this with the delete itself:
/// an item outliving its meeting's link is a dangling reference, and a
/// dangling reference is what makes an export fail its own restore validation.
pub(crate) fn clear_source_links(tx: &NitriteTransaction, meeting_id: i64) -> NitriteResult<()> {
    let mut update = Document::new();
    update.put("source_meeting_id", Value::Null)?;
    tx.collection(ACTION_ITEMS)?
        .update(field("source_meeting_id").eq(meeting_id), &update)?;
    Ok(())
}

/// Heals the dangling `source_meeting_id` links a meeting deletion left behind
/// before the deletion cleared them in its own transaction: an item pointing
/// at a meeting the store no longer holds. Stores written before that
/// discipline still carry those rows, and a dangling link makes the app's own
/// backup fail restore validation — so the link is cleared at open, before any
/// read or export trusts it. The scan is one read of each collection; once
/// healed there is nothing to find, and the write transaction only runs when
/// something dangles.
pub fn repair_dangling_source_links(store: &Store) -> Result<usize> {
    let meeting_ids: HashSet<i64> = all_documents(store, MEETINGS)?
        .iter()
        .filter_map(|d| d.get("id").ok())
        .filter_map(|v| v.as_i64().copied())
        .collect();
    let dangling: Vec<i64> = all_documents(store, ACTION_ITEMS)?
        .iter()
        .filter_map(|d| d.get("source_meeting_id").ok())
        .filter_map(|v| v.as_i64().copied())
        .filter(|id| !meeting_ids.contains(id))
        .collect();
    if dangling.is_empty() {
        return Ok(0);
    }
    let mut healed = 0;
    store.transaction(|tx| {
        for id in &dangling {
            let mut update = Document::new();
            update.put("source_meeting_id", Value::Null)?;
            let result =
                tx.collection(ACTION_ITEMS)?.update(field("source_meeting_id").eq(*id), &update)?;
            healed += result.affected_nitrite_ids().len();
        }
        Ok(())
    })?;
    Ok(healed)
}

#[cfg(test)]
mod tests {
    use super::*;

    /// An item document carrying only what the heal reads: the link and the
    /// id. The repair is a link fixer, not a row validator.
    fn item_with_link(store: &Store, id: i64, meeting: i64) {
        let mut doc = Document::new();
        doc.put("id", id).unwrap();
        doc.put("source_meeting_id", meeting).unwrap();
        store.collection(ACTION_ITEMS).unwrap().insert(doc).unwrap();
    }

    fn link_of(store: &Store, id: i64) -> Option<i64> {
        all_documents(store, ACTION_ITEMS)
            .unwrap()
            .into_iter()
            .find(|d| d.get("id").ok().and_then(|v| v.as_i64().copied()) == Some(id))
            .and_then(|d| d.get("source_meeting_id").ok())
            .and_then(|v| v.as_i64().copied())
    }

    #[test]
    fn repair_clears_links_to_meetings_that_are_gone() {
        let store = Store::open_in_memory().unwrap();
        // A meeting exists, and two items point at meetings — one real, one
        // not.
        let mut meeting = Document::new();
        meeting.put("id", 5i64).unwrap();
        store.collection(MEETINGS).unwrap().insert(meeting).unwrap();
        item_with_link(&store, 1, 5);
        item_with_link(&store, 2, 999);

        assert_eq!(repair_dangling_source_links(&store).unwrap(), 1);
        assert_eq!(link_of(&store, 1), Some(5), "the live link stands");
        assert_eq!(link_of(&store, 2), None, "the dangling link is cleared");

        // Healed once, there is nothing left to find: the second pass is a
        // no-op, not a rewrite.
        assert_eq!(repair_dangling_source_links(&store).unwrap(), 0);
    }

    #[test]
    fn repair_on_a_clean_store_writes_nothing() {
        let store = Store::open_in_memory().unwrap();
        item_with_link(&store, 1, 7);
        let mut meeting = Document::new();
        meeting.put("id", 7i64).unwrap();
        store.collection(MEETINGS).unwrap().insert(meeting).unwrap();
        assert_eq!(repair_dangling_source_links(&store).unwrap(), 0);
        assert_eq!(link_of(&store, 1), Some(7));
    }

    #[test]
    fn carry_refuses_once_the_supported_ceiling_is_reached() {
        let store = Store::open_in_memory().unwrap();
        // An item one below the ceiling: the carry lands exactly on it.
        let mut doc = fresh_item_doc(1, 1, None, "ship it", Utc::now()).unwrap();
        doc.put("carry_count", MAX_CARRY_COUNT - 1).unwrap();
        store.collection(ACTION_ITEMS).unwrap().insert(doc).unwrap();

        let carried = carry(&store, 1).unwrap();
        assert_eq!(carried.carry_count, MAX_CARRY_COUNT);

        // At the ceiling, the door refuses: a hostile or hand-written store
        // must not be able to carry forever, and the clone's count is the
        // original's plus one, checked.
        let err = carry(&store, carried.id).unwrap_err().to_string();
        assert!(err.contains("carry limit"), "{err}");
    }
}