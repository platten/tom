use std::str::FromStr;

use chrono::{NaiveDate, Utc};
use nitrite::collection::Document;
use nitrite::common::Value;
use nitrite::errors::NitriteResult;
use nitrite::filter::field;

use crate::db::{PEOPLE, Store, all_documents};
use crate::domain::{Cadence, Person, color_seed_for, fmt_date, fmt_dt};
use crate::error::{Result, TomError};
use crate::repository::{
    clean_email, clean_opt, find_by_id, get_bool, get_doc, get_dt, get_i64, get_opt_date,
    get_opt_str, get_str, next_id, nocase, put_opt_str, required_text,
};
use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct PersonDraft {
    pub name: String,
    // `#[serde(default)]` so a wire request may omit an optional field, not
    // just send it as null (the C ABI's contract; see `tom_bridge.h`).
    #[serde(default)]
    pub email: Option<String>,
    #[serde(default)]
    pub team: Option<String>,
    pub cadence: Cadence,
    #[serde(default)]
    pub cadence_anchor: Option<NaiveDate>,
    /// The series' wall-clock hour, "HH:MM" (the calendar grid and the
    /// 1:1-time alert both read it). `None` on the wire and in the
    /// database means "use the default" — the default is read-time, in
    /// occurrence generation, so an old file and a new one agree without
    /// rewriting history.
    #[serde(default)]
    pub series_time: Option<String>,
    #[serde(default)]
    pub notes: String,
}

/// A person as a stored document: every key set, absent optionals `Null` —
/// the shape rule the whole store keeps.
pub(crate) fn person_to_doc(p: &Person) -> NitriteResult<Document> {
    let mut doc = Document::new();
    doc.put("id", p.id)?;
    doc.put("name", p.name.clone())?;
    put_opt_str(&mut doc, "email", p.email.as_deref())?;
    put_opt_str(&mut doc, "team", p.team.as_deref())?;
    doc.put("cadence", p.cadence.as_str())?;
    put_opt_str(&mut doc, "cadence_anchor", p.cadence_anchor.map(fmt_date).as_deref())?;
    put_opt_str(&mut doc, "series_time", p.series_time.as_deref())?;
    doc.put("color_seed", p.color_seed)?;
    doc.put("notes", p.notes.clone())?;
    doc.put("is_archived", p.is_archived)?;
    doc.put("created_at", fmt_dt(p.created_at))?;
    doc.put("updated_at", fmt_dt(p.updated_at))?;
    Ok(doc)
}

/// A stored document read back into a `Person` — the old row mapper's shape,
/// key for key.
pub(crate) fn doc_to_person(doc: &Document) -> Result<Person> {
    Ok(Person {
        id: get_i64(doc, "id")?,
        name: get_str(doc, "name")?,
        email: get_opt_str(doc, "email")?,
        team: get_opt_str(doc, "team")?,
        cadence: Cadence::from_str(&get_str(doc, "cadence")?)?,
        cadence_anchor: get_opt_date(doc, "cadence_anchor")?,
        series_time: get_opt_str(doc, "series_time")?,
        color_seed: get_i64(doc, "color_seed")?,
        notes: get_str(doc, "notes")?,
        is_archived: get_bool(doc, "is_archived")?,
        created_at: get_dt(doc, "created_at")?,
        updated_at: get_dt(doc, "updated_at")?,
    })
}

pub fn list(store: &Store, include_archived: bool) -> Result<Vec<Person>> {
    let mut people = all_documents(store, PEOPLE)?
        .iter()
        .map(doc_to_person)
        .collect::<Result<Vec<_>>>()?;
    if !include_archived {
        people.retain(|p| !p.is_archived);
    }
    // `ORDER BY name COLLATE NOCASE` — the same ASCII fold, ties left in
    // storage order the way the old rowid order left them.
    people.sort_by(|a, b| nocase(&a.name).cmp(&nocase(&b.name)));
    Ok(people)
}

pub fn get(store: &Store, id: i64) -> Result<Person> {
    Ok(doc_to_person(&get_doc(store, PEOPLE, id, "person")?)?)
}

/// Name, email, team, cadence anchor, and series time, ready to store.
type Normalized = (
    String,
    Option<String>,
    Option<String>,
    Option<String>,
    Option<String>,
);

/// The series time's strict shape: "HH:MM", hour 00–23, minute 00–59.
/// Whitespace is nothing (like every other optional text field); anything
/// else is a refusal, not a repair — a half-read "9:00" is a guess about
/// whether the user meant 09:00 or 19:00, and the wall clock cannot
/// guess for them.
pub fn clean_series_time(text: Option<&str>) -> Result<Option<String>> {
    let Some(text) = text.map(str::trim).filter(|t| !t.is_empty()) else {
        return Ok(None);
    };
    let (h, m) = text
        .split_once(':')
        .ok_or_else(|| TomError::Validation("the series time must look like HH:MM".into()))?;
    if h.len() != 2 || m.len() != 2 {
        return Err(TomError::Validation("the series time must look like HH:MM".into()));
    }
    let h: u32 = h
        .parse()
        .map_err(|_| TomError::Validation("the series time must look like HH:MM".into()))?;
    let m: u32 = m
        .parse()
        .map_err(|_| TomError::Validation("the series time must look like HH:MM".into()))?;
    if h > 23 || m > 59 {
        return Err(TomError::Validation("the series time must look like HH:MM".into()));
    }
    Ok(Some(text.to_string()))
}

/// Validate a draft into storable values.
fn normalize(draft: &PersonDraft) -> Result<Normalized> {
    Ok((
        required_text(&draft.name, "person name")?,
        clean_email(draft.email.as_deref())?,
        clean_opt(draft.team.as_deref()),
        draft.cadence_anchor.map(fmt_date),
        clean_series_time(draft.series_time.as_deref())?,
    ))
}

pub fn create(store: &Store, draft: &PersonDraft) -> Result<Person> {
    let (name, email, team, _anchor, series_time) = normalize(draft)?;
    let now = Utc::now();
    let id = next_id(store, PEOPLE)?;
    // Built as a `Person` first so the document shape lives in one place
    // (`person_to_doc`); the anchor rides its original date and is formatted
    // on the way in, exactly as a read formats it on the way out.
    let person = Person {
        id,
        name: name.clone(),
        email,
        team,
        cadence: draft.cadence,
        cadence_anchor: draft.cadence_anchor,
        series_time,
        color_seed: color_seed_for(&name),
        notes: draft.notes.clone(),
        is_archived: false,
        created_at: now,
        updated_at: now,
    };
    store.collection(PEOPLE)?.insert(person_to_doc(&person)?)?;
    get(store, id)
}

pub fn update(store: &Store, id: i64, draft: &PersonDraft) -> Result<Person> {
    let (name, email, team, anchor, series_time) = normalize(draft)?;
    // The old `UPDATE ... SET` list, key for key — merge semantics mean a
    // partial document updates exactly these keys and leaves the rest
    // (id, created_at, is_archived) as they stand. The seed is computed
    // before `name` moves into the document below.
    let color_seed = color_seed_for(&name);
    let mut update = Document::new();
    update.put("name", name)?;
    put_opt_str(&mut update, "email", email.as_deref())?;
    put_opt_str(&mut update, "team", team.as_deref())?;
    update.put("cadence", draft.cadence.as_str())?;
    put_opt_str(&mut update, "cadence_anchor", anchor.as_deref())?;
    put_opt_str(&mut update, "series_time", series_time.as_deref())?;
    update.put("color_seed", color_seed)?;
    update.put("notes", draft.notes.clone())?;
    update.put("updated_at", fmt_dt(Utc::now()))?;
    let result = store.collection(PEOPLE)?.update(field("id").eq(id), &update)?;
    if result.affected_nitrite_ids().is_empty() {
        return Err(TomError::NotFound { entity: "person", id });
    }
    get(store, id)
}

/// One fixed point of the series: its cadence, its start day, its hour.
/// `Cadence::None` writes Null for both the anchor and the time — no cadence
/// is no series, and leaving stale values behind would schedule a meeting the
/// person no longer has.
pub fn set_series(
    store: &Store,
    person_id: i64,
    cadence: Cadence,
    anchor: Option<NaiveDate>,
    series_time: Option<String>,
) -> Result<Person> {
    let (anchor, series_time) = match cadence {
        Cadence::None => (None, None),
        _ => (anchor, series_time),
    };
    let mut update = Document::new();
    update.put("cadence", cadence.as_str())?;
    put_opt_str(&mut update, "cadence_anchor", anchor.map(fmt_date).as_deref())?;
    put_opt_str(&mut update, "series_time", series_time.as_deref())?;
    update.put("updated_at", fmt_dt(Utc::now()))?;
    let result = store.collection(PEOPLE)?.update(field("id").eq(person_id), &update)?;
    if result.affected_nitrite_ids().is_empty() {
        return Err(TomError::NotFound { entity: "person", id: person_id });
    }
    get(store, person_id)
}

pub fn set_archived(store: &Store, id: i64, archived: bool) -> Result<()> {
    let mut update = Document::new();
    update.put("is_archived", archived)?;
    update.put("updated_at", fmt_dt(Utc::now()))?;
    let result = store.collection(PEOPLE)?.update(field("id").eq(id), &update)?;
    if result.affected_nitrite_ids().is_empty() {
        return Err(TomError::NotFound { entity: "person", id });
    }
    Ok(())
}

/// Convenience for the UI/tests: `id` of a person by exact (case-insensitive)
/// name — the same ASCII fold `COLLATE NOCASE` used.
pub fn find_by_name(store: &Store, name: &str) -> Result<Option<i64>> {
    let wanted = nocase(name.trim());
    for doc in all_documents(store, PEOPLE)? {
        if let Ok(Value::String(n)) = doc.get("name") {
            if nocase(&n) == wanted {
                if let Ok(Value::I64(id)) = doc.get("id") {
                    return Ok(Some(id));
                }
            }
        }
    }
    Ok(None)
}

pub fn person_exists(store: &Store, id: i64) -> Result<bool> {
    Ok(find_by_id(store, PEOPLE, id)?.is_some())
}