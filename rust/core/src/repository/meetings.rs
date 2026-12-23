use chrono::{DateTime, NaiveDate, Utc};
use nitrite::collection::Document;
use nitrite::common::Value;
use nitrite::errors::NitriteResult;
use nitrite::filter::field;
use std::collections::HashMap;

use crate::db::{ACTION_ITEMS, MEETINGS, Store, all_documents};
use crate::domain::{Meeting, MeetingField, fmt_dt, parse_dt};
use crate::error::{Result, TomError};
use crate::repository::{
    clean_opt, find_by_id, get_bool, get_doc, get_dt, get_i64, get_opt_i64, get_opt_str, get_str,
    items, next_id, people, put_opt_i64, put_opt_str, required_text,
};
use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct MeetingDraft {
    pub person_id: i64,
    pub occurred_at: DateTime<Utc>,
    // `#[serde(default)]` so a wire request may omit an optional field, not
    // just send it as null (the C ABI's contract; see `tom_bridge.h`).
    #[serde(default)]
    pub duration_min: Option<i64>,
    #[serde(default)]
    pub channel: Option<String>,
    pub summary: String,
    /// The note fields to store, in display order — the schema's fields at
    /// record time, snapshotted onto the meeting so a later schema edit
    /// changes only new meetings (see `domain::MeetingField`).
    #[serde(default)]
    pub fields: Vec<MeetingField>,
    #[serde(default)]
    pub new_action_items: Vec<String>,
}

/// The meeting's fields as one stored value: an array of embedded documents,
/// each carrying the frozen key/label/email snapshot plus the value itself.
fn fields_to_value(fields: &[MeetingField]) -> NitriteResult<Value> {
    let mut out = Vec::with_capacity(fields.len());
    for f in fields {
        let mut d = Document::new();
        d.put("key", f.key.clone())?;
        d.put("label", f.label.clone())?;
        d.put("email", f.email)?;
        d.put("value", f.value.clone())?;
        out.push(Value::Document(d));
    }
    Ok(Value::Array(out))
}

/// The stored array read back into fields — the frozen snapshot comes back
/// exactly as it was recorded, labels and email flags included.
fn value_to_fields(value: &Value) -> Result<Vec<MeetingField>> {
    let Value::Array(items) = value else {
        return Err(TomError::Validation(
            "a meeting's fields should hold a list of field objects".into(),
        ));
    };
    items
        .iter()
        .map(|v| {
            let Value::Document(d) = v else {
                return Err(TomError::Validation("a meeting field should be an object".into()));
            };
            Ok(MeetingField {
                key: get_str(d, "key")?,
                label: get_str(d, "label")?,
                email: get_bool(d, "email")?,
                value: get_str(d, "value")?,
            })
        })
        .collect()
}

/// A meeting as a stored document — every key set, absent optionals `Null`.
pub(crate) fn meeting_to_doc(m: &Meeting) -> NitriteResult<Document> {
    let mut doc = Document::new();
    doc.put("id", m.id)?;
    doc.put("person_id", m.person_id)?;
    doc.put("occurred_at", fmt_dt(m.occurred_at))?;
    put_opt_i64(&mut doc, "duration_min", m.duration_min)?;
    put_opt_str(&mut doc, "channel", m.channel.as_deref())?;
    doc.put("summary", m.summary.clone())?;
    doc.put("fields", fields_to_value(&m.fields)?)?;
    doc.put("created_at", fmt_dt(m.created_at))?;
    doc.put("updated_at", fmt_dt(m.updated_at))?;
    Ok(doc)
}

/// A stored document read back into a `Meeting` — the old row mapper's shape,
/// key for key, with the fields array becoming the frozen snapshot.
pub(crate) fn doc_to_meeting(doc: &Document) -> Result<Meeting> {
    Ok(Meeting {
        id: get_i64(doc, "id")?,
        person_id: get_i64(doc, "person_id")?,
        occurred_at: get_dt(doc, "occurred_at")?,
        duration_min: get_opt_i64(doc, "duration_min")?,
        channel: get_opt_str(doc, "channel")?,
        summary: get_str(doc, "summary")?,
        fields: value_to_fields(&doc.get("fields")?)?,
        created_at: get_dt(doc, "created_at")?,
        updated_at: get_dt(doc, "updated_at")?,
    })
}

fn validate(
    duration_min: Option<i64>,
    person_id: i64,
    summary: &str,
    store: &Store,
) -> Result<String> {
    if duration_min.is_some_and(|d| d < 0) {
        return Err(TomError::Validation("duration must not be negative".into()));
    }
    if !people::person_exists(store, person_id)? {
        return Err(TomError::NotFound { entity: "person", id: person_id });
    }
    required_text(summary, "meeting summary")
}

/// Insert a meeting and (atomically) any new action items that came from it.
/// Blank item texts are silently skipped (e.g. a stray Enter in the UI field);
/// the non-blank ones take consecutive ids up front so the whole write happens
/// inside one transaction.
pub fn create_with_items(store: &Store, draft: &MeetingDraft) -> Result<Meeting> {
    let summary = validate(draft.duration_min, draft.person_id, &draft.summary, store)?;
    let channel = clean_opt(draft.channel.as_deref());
    let now = Utc::now();
    let meeting_id = next_id(store, MEETINGS)?;
    let texts: Vec<&str> = draft
        .new_action_items
        .iter()
        .map(String::as_str)
        .filter(|t| !t.trim().is_empty())
        .collect();
    let item_base = next_id(store, ACTION_ITEMS)?;

    let meeting = Meeting {
        id: meeting_id,
        person_id: draft.person_id,
        occurred_at: draft.occurred_at,
        duration_min: draft.duration_min,
        channel,
        summary: summary.clone(),
        fields: draft.fields.clone(),
        created_at: now,
        updated_at: now,
    };
    store.transaction(|tx| {
        tx.collection(MEETINGS)?.insert(meeting_to_doc(&meeting)?)?;
        let items_collection = tx.collection(ACTION_ITEMS)?;
        for (k, text) in texts.iter().enumerate() {
            items_collection.insert(items::fresh_item_doc(
                item_base + k as i64,
                meeting.person_id,
                Some(meeting_id),
                text,
                now,
            )?)?;
        }
        Ok(())
    })?;
    get(store, meeting_id)
}

pub fn get(store: &Store, id: i64) -> Result<Meeting> {
    Ok(doc_to_meeting(&get_doc(store, MEETINGS, id, "meeting")?)?)
}

pub fn update(store: &Store, m: &Meeting) -> Result<Meeting> {
    let summary = validate(m.duration_min, m.person_id, &m.summary, store)?;
    // The old `UPDATE ... SET` list, key for key — merge semantics leave
    // `id` and `created_at` as they stand.
    let mut update = Document::new();
    update.put("person_id", m.person_id)?;
    update.put("occurred_at", fmt_dt(m.occurred_at))?;
    put_opt_i64(&mut update, "duration_min", m.duration_min)?;
    put_opt_str(&mut update, "channel", clean_opt(m.channel.as_deref()).as_deref())?;
    update.put("summary", summary)?;
    update.put("fields", fields_to_value(&m.fields)?)?;
    update.put("updated_at", fmt_dt(Utc::now()))?;
    let result = store.collection(MEETINGS)?.update(field("id").eq(m.id), &update)?;
    if result.affected_nitrite_ids().is_empty() {
        return Err(TomError::NotFound { entity: "meeting", id: m.id });
    }
    get(store, m.id)
}

pub fn delete(store: &Store, id: i64) -> Result<()> {
    if find_by_id(store, MEETINGS, id)?.is_none() {
        return Err(TomError::NotFound { entity: "meeting", id });
    }
    // One transaction: the meeting and the links to it go together. An item
    // outliving its meeting's `source_meeting_id` link is a dangling
    // reference — the app's own export would then fail restore validation on
    // its own backup — so the links are cleared where the meeting is removed,
    // not left for a later pass to find. (Links already dangling in stores
    // written before this discipline are healed at open; see
    // `items::repair_dangling_source_links`.)
    store.transaction(|tx| {
        tx.collection(MEETINGS)?.remove(field("id").eq(id), true)?;
        items::clear_source_links(tx, id)?;
        Ok(())
    })
}

pub fn list_for_person(
    store: &Store,
    person_id: i64,
    offset: i64,
    limit: i64,
) -> Result<Vec<Meeting>> {
    let mut meetings: Vec<Meeting> = all_documents(store, MEETINGS)?
        .iter()
        // The person filter runs at the document level, before the full row
        // mapping — a page read must not pay to parse every other person's
        // meetings.
        .filter(|d| d.get("person_id").ok().and_then(|v| v.as_i64().copied()) == Some(person_id))
        .map(doc_to_meeting)
        .collect::<Result<Vec<_>>>()?;
    // `ORDER BY occurred_at DESC LIMIT ?2 OFFSET ?3`
    meetings.sort_by(|a, b| b.occurred_at.cmp(&a.occurred_at));
    Ok(meetings
        .into_iter()
        .skip(offset.max(0) as usize)
        .take(limit.max(0) as usize)
        .collect())
}

pub fn list_recent(store: &Store, limit: i64) -> Result<Vec<Meeting>> {
    let mut meetings: Vec<Meeting> = all_documents(store, MEETINGS)?
        .iter()
        .map(doc_to_meeting)
        .collect::<Result<Vec<_>>>()?;
    // `ORDER BY occurred_at DESC LIMIT ?1`
    meetings.sort_by(|a, b| b.occurred_at.cmp(&a.occurred_at));
    Ok(meetings.into_iter().take(limit.max(0) as usize).collect())
}

/// Every meeting in the collection — the export path wants all rows, not a page.
pub fn list_all(store: &Store) -> Result<Vec<Meeting>> {
    let mut meetings = all_documents(store, MEETINGS)?
        .iter()
        .map(doc_to_meeting)
        .collect::<Result<Vec<_>>>()?;
    // `ORDER BY id ASC`
    meetings.sort_by_key(|m| m.id);
    Ok(meetings)
}

/// Every meeting's UTC occurrence date grouped by person — one read of the
/// collection for the due queue's per-person loop, where a per-person
/// `list_for_person` would map and sort every other person's rows too.
/// Only `person_id` and `occurred_at` are read; the rest of the row is none
/// of this caller's business.
pub fn occurred_dates_by_person(store: &Store) -> Result<HashMap<i64, Vec<NaiveDate>>> {
    let mut map: HashMap<i64, Vec<NaiveDate>> = HashMap::new();
    for doc in all_documents(store, MEETINGS)? {
        let person_id = doc
            .get("person_id")
            .ok()
            .and_then(|v| v.as_i64().copied())
            .ok_or_else(|| TomError::Validation("a meeting without a person".into()))?;
        let raw = doc
            .get("occurred_at")
            .ok()
            .and_then(|v| v.as_string().cloned())
            .ok_or_else(|| TomError::Validation("a meeting without a time".into()))?;
        let date = parse_dt(&raw)?.date_naive();
        map.entry(person_id).or_default().push(date);
    }
    Ok(map)
}

/// Date portion (UTC) of the most recent meeting with this person.
pub fn last_meeting_date(store: &Store, person_id: i64) -> Result<Option<NaiveDate>> {
    // `fmt_dt` writes fixed-width UTC ISO-8601, so the stored strings sort
    // lexicographically exactly as the instants do: take the string max and
    // parse only the winner.
    let latest = all_documents(store, MEETINGS)?
        .iter()
        .filter(|d| d.get("person_id").ok().and_then(|v| v.as_i64().copied()) == Some(person_id))
        .filter_map(|d| d.get("occurred_at").ok())
        .filter_map(|v| v.as_string().cloned())
        .max()
        .map(|s| parse_dt(&s))
        .transpose()?;
    // A stored timestamp is `fmt_dt`'s UTC ISO-8601, so the day it names is
    // just the parsed instant's UTC date part — no manual prefix surgery.
    Ok(latest.map(|dt| dt.date_naive()))
}