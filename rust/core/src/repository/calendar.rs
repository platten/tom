//! Calendar feeds and events. The ICS *parsing* lives in the service layer;
//! this module persists parser output and answers "next event for person".

use std::collections::HashSet;
use std::str::FromStr;

use chrono::{DateTime, Duration, Utc};
use nitrite::collection::Document;
use nitrite::errors::{ErrorKind, NitriteError, NitriteResult};
use nitrite::filter::field;

use crate::db::{CALENDAR_EVENTS, CALENDAR_FEEDS, PEOPLE, Store, all_documents};
use crate::domain::{CalendarEvent, CalendarFeed, EventKind, FeedSourceKind, ParsedEvent, fmt_dt};
use crate::error::{Result, TomError};
use crate::repository::{
    find_by_id, get_bool, get_doc, get_dt, get_i64, get_opt_dt, get_opt_i64, get_opt_str,
    get_str, next_id, nocase, people, put_opt_i64, put_opt_str, required_text,
};
use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub struct ImportReport {
    pub inserted: i64,
    pub updated: i64,
}

/// The feed source whose rows are the app's own: a hand-scheduled 1:1 is a
/// row in the built-in local feed, and "local" is that membership, not a
/// key.
pub(crate) const LOCAL_FEED_SOURCE: &str = "tom-local";

/// Storage quotas for synced events, checked at sync commit. A feed is a
/// calendar of upcoming 1:1s, not an archive: without a cap, a feed that
/// keeps minting new uids grows the store without bound — every read scans
/// these documents, so the growth is paid on every screen, forever. The
/// per-feed cap stops one feed from spending the whole space; the total cap
/// stops many feeds together. A sync that would overflow either refuses
/// whole — updates alone never consume quota, so an existing feed keeps
/// syncing until it is at the line, and the refusal names the limit rather
/// than half-applying the feed.
pub(crate) const FEED_EVENT_QUOTA: i64 = 10_000;
pub(crate) const TOTAL_EVENT_QUOTA: i64 = 50_000;

fn attendees_to_db(attendees: &[String]) -> String {
    attendees
        .iter()
        .map(|a| a.trim().to_lowercase())
        .filter(|a| !a.is_empty())
        .collect::<Vec<_>>()
        .join("\n")
}

pub(crate) fn attendees_from_db(s: &str) -> Vec<String> {
    s.split('\n').filter(|a| !a.is_empty()).map(str::to_string).collect()
}

/// A feed as a stored document — every key set, absent optionals `Null`.
/// `last_checked_at` is left for the caller: a restored feed has never been
/// asked by *this* database, and the backup format carries no stamp to honour.
pub(crate) fn feed_to_doc(feed: &CalendarFeed) -> NitriteResult<Document> {
    let mut doc = Document::new();
    doc.put("id", feed.id)?;
    doc.put("label", feed.label.clone())?;
    doc.put("source_kind", feed.source_kind.as_str())?;
    doc.put("source", feed.source.clone())?;
    put_opt_str(&mut doc, "etag", feed.etag.as_deref())?;
    put_opt_str(&mut doc, "last_sync_at", feed.last_sync_at.map(fmt_dt).as_deref())?;
    put_opt_str(&mut doc, "last_checked_at", feed.last_checked_at.map(fmt_dt).as_deref())?;
    Ok(doc)
}

/// A stored document read back into a `CalendarFeed` — one mapper for every
/// feed read, where a value that fails to parse surfaces as itself.
fn doc_to_feed(doc: &Document) -> Result<CalendarFeed> {
    Ok(CalendarFeed {
        id: get_i64(doc, "id")?,
        label: get_str(doc, "label")?,
        source_kind: FeedSourceKind::from_str(&get_str(doc, "source_kind")?)?,
        source: get_str(doc, "source")?,
        etag: get_opt_str(doc, "etag")?,
        last_sync_at: get_opt_dt(doc, "last_sync_at")?,
        last_checked_at: get_opt_dt(doc, "last_checked_at")?,
    })
}

/// A stored document read back into a `CalendarEvent` — the effective person
/// and times (override wins over base, the old select's COALESCEs at read
/// time), and the kind derived from the owning feed's source.
fn doc_to_event(doc: &Document, feeds: &[CalendarFeed]) -> Result<CalendarEvent> {
    let base_person = get_opt_i64(doc, "person_id")?;
    let person_id = get_opt_i64(doc, "person_override_id")?.or(base_person);
    let base_start = get_dt(doc, "start_at")?;
    let start_at = get_opt_dt(doc, "start_override_at")?.unwrap_or(base_start);
    let base_end = get_opt_dt(doc, "end_at")?;
    let end_at = get_opt_dt(doc, "end_override_at")?.or(base_end);
    let feed_id = get_i64(doc, "feed_id")?;
    let kind = match feeds.iter().find(|f| f.id == feed_id) {
        Some(feed) if feed.source == LOCAL_FEED_SOURCE => EventKind::Local,
        _ => EventKind::Feed,
    };
    Ok(CalendarEvent {
        id: get_i64(doc, "id")?,
        feed_id,
        uid: get_str(doc, "uid")?,
        person_id,
        summary: get_str(doc, "summary")?,
        attendees: attendees_from_db(&get_str(doc, "attendees")?),
        start_at,
        end_at,
        kind,
    })
}

fn all_feeds(store: &Store) -> Result<Vec<CalendarFeed>> {
    all_documents(store, CALENDAR_FEEDS)?
        .iter()
        .map(doc_to_feed)
        .collect()
}

fn all_event_docs(store: &Store) -> Result<Vec<CalendarEvent>> {
    let feeds = all_feeds(store)?;
    all_documents(store, CALENDAR_EVENTS)?
        .iter()
        .map(|d| doc_to_event(d, &feeds))
        .collect()
}

/// One event by id, through the ordinary reader — so what the caller reads is
/// what every read will show.
pub fn get_event(store: &Store, id: i64) -> Result<CalendarEvent> {
    let feeds = all_feeds(store)?;
    all_documents(store, CALENDAR_EVENTS)?
        .into_iter()
        .find(|d| d.get("id").ok().and_then(|v| v.as_i64().copied()) == Some(id))
        .map(|d| doc_to_event(&d, &feeds))
        .transpose()?
        .ok_or(TomError::NotFound { entity: "calendar event", id })
}

/// The feed document keyed by (source_kind, source), if one exists.
fn find_feed_doc(store: &Store, kind: FeedSourceKind, source: &str) -> Result<Option<Document>> {
    Ok(all_documents(store, CALENDAR_FEEDS)?
        .into_iter()
        .find(|d| {
            d.get("source_kind")
                .ok()
                .and_then(|v| v.as_string().cloned())
                .as_deref()
                == Some(kind.as_str())
                && d.get("source")
                    .ok()
                    .and_then(|v| v.as_string().cloned())
                    .as_deref()
                    == Some(source)
        }))
}

/// Idempotent per (source_kind, source): re-upserting updates the label only.
pub fn upsert_feed(
    store: &Store,
    label: &str,
    kind: FeedSourceKind,
    source: &str,
) -> Result<i64> {
    let label = required_text(label, "feed label")?;
    let source = required_text(source, "feed source")?;
    if let Some(doc) = find_feed_doc(store, kind, &source)? {
        let id = get_i64(&doc, "id")?;
        let mut update = Document::new();
        update.put("label", label)?;
        store.collection(CALENDAR_FEEDS)?.update(field("id").eq(id), &update)?;
        return Ok(id);
    }
    let id = next_id(store, CALENDAR_FEEDS)?;
    let mut doc = Document::new();
    doc.put("id", id)?;
    doc.put("label", label)?;
    doc.put("source_kind", kind.as_str())?;
    doc.put("source", source)?;
    put_opt_str(&mut doc, "etag", None)?;
    put_opt_str(&mut doc, "last_sync_at", None)?;
    put_opt_str(&mut doc, "last_checked_at", None)?;
    store.collection(CALENDAR_FEEDS)?.insert(doc)?;
    Ok(id)
}

/// An event as a stored document: base columns plus the three override keys,
/// each `Null` until a person corrects it — overrides are never in a backup, so
/// a restored event starts with none. The person match travels: the matching the
/// import pipeline does from attendees has already been done, and the answer is
/// in the file.
pub(crate) fn event_to_doc(event: &CalendarEvent) -> NitriteResult<Document> {
    let mut doc = Document::new();
    doc.put("id", event.id)?;
    doc.put("feed_id", event.feed_id)?;
    doc.put("uid", event.uid.clone())?;
    put_opt_i64(&mut doc, "person_id", event.person_id)?;
    doc.put("summary", event.summary.clone())?;
    doc.put("attendees", attendees_to_db(&event.attendees))?;
    doc.put("start_at", fmt_dt(event.start_at))?;
    put_opt_str(&mut doc, "end_at", event.end_at.map(fmt_dt).as_deref())?;
    put_opt_i64(&mut doc, "person_override_id", None)?;
    put_opt_str(&mut doc, "start_override_at", None)?;
    put_opt_str(&mut doc, "end_override_at", None)?;
    Ok(doc)
}

pub fn get_feed(store: &Store, id: i64) -> Result<CalendarFeed> {
    Ok(doc_to_feed(&get_doc(store, CALENDAR_FEEDS, id, "calendar feed")?)?)
}

/// Every configured feed, by label — so the UI can show what is synced
/// without the caller remembering feed ids.
pub fn list_feeds(store: &Store) -> Result<Vec<CalendarFeed>> {
    let mut feeds = all_feeds(store)?;
    // `ORDER BY label COLLATE NOCASE ASC`
    feeds.sort_by(|a, b| nocase(&a.label).cmp(&nocase(&b.label)));
    Ok(feeds)
}

pub fn set_feed_etag(store: &Store, id: i64, etag: Option<&str>) -> Result<()> {
    let mut update = Document::new();
    put_opt_str(&mut update, "etag", etag)?;
    let result = store.collection(CALENDAR_FEEDS)?.update(field("id").eq(id), &update)?;
    if result.affected_nitrite_ids().is_empty() {
        return Err(TomError::NotFound { entity: "calendar feed", id });
    }
    Ok(())
}

/// Records that the feed's source was asked at `at`, which is *not* the same
/// thing as an import: `upsert_events` stamps `last_sync_at` only when content
/// came in, while this is called after every fetch attempt — a 200, a 304 and a
/// 500 alike. Automatic refresh asks this column whether a feed is due, so
/// stamping failures too is what keeps an unreachable URL from being retried on
/// every tick; the caller may have learned nothing, but it learned it now.
pub fn mark_feed_checked(store: &Store, id: i64, at: DateTime<Utc>) -> Result<()> {
    let mut update = Document::new();
    update.put("last_checked_at", fmt_dt(at))?;
    let result = store.collection(CALENDAR_FEEDS)?.update(field("id").eq(id), &update)?;
    if result.affected_nitrite_ids().is_empty() {
        return Err(TomError::NotFound { entity: "calendar feed", id });
    }
    Ok(())
}

/// Match an event to a person: attendee-equals-email wins over attendee-equals-name.
fn match_person(
    people: &[(i64, String, Option<String>)],
    attendees_lower: &[String],
) -> Option<i64> {
    for p in people {
        if let Some(email) = &p.2
            && attendees_lower.iter().any(|a| a == &email.to_lowercase())
        {
            return Some(p.0);
        }
    }
    people.iter().find_map(|p| {
        let name = p.1.to_lowercase();
        attendees_lower.iter().any(|a| a == &name).then_some(p.0)
    })
}

/// Whether this batch would push the store past a storage quota: counts the
/// events it would *add* — uids the feed does not already hold, once per
/// batch — against both caps. The quota governs growth: a sync that adds
/// nothing never overflows, so an over-quota store (grown by an older
/// version) still updates its own events, it just cannot grow.
fn sync_would_overflow(store: &Store, feed_id: Option<i64>, events: &[ParsedEvent]) -> Result<bool> {
    let mut existing: HashSet<String> = HashSet::new();
    let mut total_events: i64 = 0;
    let mut feed_events: i64 = 0;
    for doc in all_documents(store, CALENDAR_EVENTS)? {
        total_events += 1;
        if doc.get("feed_id").ok().and_then(|v| v.as_i64().copied()) == feed_id
            && let Some(uid) = doc.get("uid").ok().and_then(|v| v.as_string().cloned())
        {
            feed_events += 1;
            existing.insert(uid);
        }
    }
    let mut batch_seen: HashSet<&str> = HashSet::with_capacity(events.len());
    let new_count = events
        .iter()
        .filter(|ev| !existing.contains(&ev.uid) && batch_seen.insert(&ev.uid))
        .count() as i64;
    Ok(new_count > 0
        && (feed_events + new_count > FEED_EVENT_QUOTA
            || total_events + new_count > TOTAL_EVENT_QUOTA))
}

fn quota_refused() -> TomError {
    TomError::Validation(format!(
        "this sync would store more events than the database allows \
         ({FEED_EVENT_QUOTA} per feed, {TOTAL_EVENT_QUOTA} in total) — it was refused"
    ))
}

/// Read-only quota gate for the by-source sync door: resolves the feed the
/// sync would write to *without mutating it*, and refuses a batch that
/// would overflow a quota before the feed row is touched — a refused sync
/// leaves the store exactly as it was: no new feed, no relabelled one.
pub(crate) fn check_sync_quota(
    store: &Store,
    kind: FeedSourceKind,
    source: &str,
    events: &[ParsedEvent],
) -> Result<()> {
    // The same normalization `upsert_feed` applies (`required_text` trims):
    // a source differing only in surrounding whitespace is the stored feed,
    // not a new one — its re-sync must not count as growth.
    let source = source.trim();
    let feed_id = find_feed_doc(store, kind, source)?
        .as_ref()
        .map(|doc| get_i64(doc, "id"))
        .transpose()?;
    if sync_would_overflow(store, feed_id, events)? {
        return Err(quota_refused());
    }
    Ok(())
}

/// Upsert parsed events by (feed_id, uid), stamping last_sync_at.
pub fn upsert_events(store: &Store, feed_id: i64, events: &[ParsedEvent]) -> Result<ImportReport> {
    if find_by_id(store, CALENDAR_FEEDS, feed_id)?.is_none() {
        return Err(TomError::NotFound { entity: "calendar feed", id: feed_id });
    }

    let mut existing: HashSet<String> = HashSet::new();
    for doc in all_documents(store, CALENDAR_EVENTS)? {
        if doc.get("feed_id").ok().and_then(|v| v.as_i64().copied()) == Some(feed_id)
            && let Some(uid) = doc.get("uid").ok().and_then(|v| v.as_string().cloned())
        {
            existing.insert(uid);
        }
    }

    // The quota check happens before the transaction: a sync that would
    // overflow either cap refuses whole, the same all-or-nothing shape the
    // parse-before-write door already has.
    if sync_would_overflow(store, Some(feed_id), events)? {
        return Err(quota_refused());
    }

    let mut people_rows: Vec<(i64, String, Option<String>)> = Vec::new();
    for doc in all_documents(store, PEOPLE)? {
        if get_bool(&doc, "is_archived")? {
            continue;
        }
        people_rows.push((
            get_i64(&doc, "id")?,
            get_str(&doc, "name")?,
            get_opt_str(&doc, "email")?,
        ));
    }

    // New events take consecutive ids up front so the whole import can run in
    // one transaction; an update consumes no id, the way a conflict-update
    // consumes no rowid.
    let base = next_id(store, CALENDAR_EVENTS)?;
    let mut report = ImportReport { inserted: 0, updated: 0 };
    let mut next_new = base;
    let stamp = Utc::now();
    store.transaction(|tx| {
        let events_collection = tx.collection(CALENDAR_EVENTS)?;
        let feeds = tx.collection(CALENDAR_FEEDS)?;
        for ev in events {
            let attendees = attendees_to_db(&ev.attendees);
            // Match against the same strings the newline-joined key holds,
            // taken apart again.
            let attendees_lower: Vec<String> = attendees
                .split('\n')
                .filter(|a| !a.is_empty())
                .map(str::to_string)
                .collect();
            let person_id = match_person(&people_rows, &attendees_lower);
            if existing.contains(&ev.uid) {
                // Update the base columns only — the override keys belong to
                // the person and stay untouched, so the next fetch of the
                // owning feed snaps back nothing a person corrected.
                let mut update = Document::new();
                put_opt_i64(&mut update, "person_id", person_id)?;
                update.put("summary", ev.summary.clone())?;
                update.put("attendees", attendees)?;
                update.put("start_at", fmt_dt(ev.start_at))?;
                put_opt_str(&mut update, "end_at", ev.end_at.map(fmt_dt).as_deref())?;
                events_collection.update(
                    field("feed_id").eq(feed_id).and(field("uid").eq(ev.uid.clone())),
                    &update,
                )?;
                report.updated += 1;
            } else {
                let mut doc = Document::new();
                doc.put("id", next_new)?;
                // Checked: the batch is bounded by the parser's event cap,
                // but a base near the top of the id space must refuse, not
                // wrap.
                next_new = next_new.checked_add(1).ok_or_else(|| {
                    NitriteError::new(
                        "the calendar events id space is exhausted",
                        ErrorKind::InvalidId,
                    )
                })?;
                doc.put("feed_id", feed_id)?;
                doc.put("uid", ev.uid.clone())?;
                put_opt_i64(&mut doc, "person_id", person_id)?;
                doc.put("summary", ev.summary.clone())?;
                doc.put("attendees", attendees)?;
                doc.put("start_at", fmt_dt(ev.start_at))?;
                put_opt_str(&mut doc, "end_at", ev.end_at.map(fmt_dt).as_deref())?;
                put_opt_i64(&mut doc, "person_override_id", None)?;
                put_opt_str(&mut doc, "start_override_at", None)?;
                put_opt_str(&mut doc, "end_override_at", None)?;
                events_collection.insert(doc)?;
                report.inserted += 1;
                existing.insert(ev.uid.clone());
            }
        }
        // The feed's content arrived: stamp the sync, and only the sync.
        let mut feed_update = Document::new();
        feed_update.put("last_sync_at", fmt_dt(stamp))?;
        feeds.update(field("id").eq(feed_id), &feed_update)?;
        Ok(())
    })?;
    Ok(report)
}

/// The next un-started event matched to `person_id`.
pub fn next_event_for_person(
    store: &Store,
    person_id: i64,
    now: DateTime<Utc>,
) -> Result<Option<CalendarEvent>> {
    let mut events: Vec<CalendarEvent> = all_event_docs(store)?
        .into_iter()
        .filter(|e| e.person_id == Some(person_id) && e.start_at > now)
        .collect();
    events.sort_by(|a, b| a.start_at.cmp(&b.start_at));
    Ok(events.into_iter().next())
}

/// All events in `[now, now + within_days)`, soonest first.
pub fn list_upcoming(
    store: &Store,
    now: DateTime<Utc>,
    within_days: i64,
) -> Result<Vec<CalendarEvent>> {
    let end = now + Duration::days(within_days);
    let mut events: Vec<CalendarEvent> = all_event_docs(store)?
        .into_iter()
        .filter(|e| e.start_at > now && e.start_at < end)
        .collect();
    events.sort_by(|a, b| a.start_at.cmp(&b.start_at));
    Ok(events)
}

/// All events whose effective start lies in `[start, end)` — the half-open
/// window shape a month grid hands over. Ordered by effective time.
pub fn list_between(
    store: &Store,
    start: DateTime<Utc>,
    end: DateTime<Utc>,
) -> Result<Vec<CalendarEvent>> {
    let mut events: Vec<CalendarEvent> = all_event_docs(store)?
        .into_iter()
        .filter(|e| e.start_at >= start && e.start_at < end)
        .collect();
    events.sort_by(|a, b| a.start_at.cmp(&b.start_at));
    Ok(events)
}

/// Apply a manual edit: each `None` leaves its field as it stands. Person and
/// times are written to the override keys only — the base columns belong to
/// the attendee matcher and the feed and stay untouched for every event, local
/// included — because overrides win at read time, so one write rule keeps one
/// read path, and the next fetch of the owning feed snaps back nothing a person
/// corrected. A provided `end_at` replaces the stored end: the wire has no way
/// to say "clear the end", and that is accepted. Assigning a person requires
/// the person to exist; `None` never un-assigns.
pub fn edit_event(
    store: &Store,
    id: i64,
    person_id: Option<i64>,
    start_at: Option<DateTime<Utc>>,
    end_at: Option<DateTime<Utc>>,
) -> Result<CalendarEvent> {
    if let Some(pid) = person_id {
        if !people::person_exists(store, pid)? {
            return Err(TomError::NotFound { entity: "person", id: pid });
        }
    }
    // The existence check comes first: an edit with all-`None` arguments is a
    // no-op write, and only the pre-check tells "nothing to change" from
    // "nothing there".
    if find_by_id(store, CALENDAR_EVENTS, id)?.is_none() {
        return Err(TomError::NotFound { entity: "calendar event", id });
    }
    let mut update = Document::new();
    if let Some(pid) = person_id {
        put_opt_i64(&mut update, "person_override_id", Some(pid))?;
    }
    if let Some(start) = start_at {
        put_opt_str(&mut update, "start_override_at", Some(&fmt_dt(start)))?;
    }
    if let Some(end) = end_at {
        put_opt_str(&mut update, "end_override_at", Some(&fmt_dt(end)))?;
    }
    store.collection(CALENDAR_EVENTS)?.update(field("id").eq(id), &update)?;
    get_event(store, id)
}

/// The owning feed's source for one event — `None` when the event does not
/// exist. The delete path asks this to tell a hand-scheduled 1:1 (deletable
/// here) from a feed's row (deletable only in the owning calendar).
pub fn event_feed_source(store: &Store, event_id: i64) -> Result<Option<String>> {
    let Some(doc) = find_by_id(store, CALENDAR_EVENTS, event_id)? else {
        return Ok(None);
    };
    let feed_id = get_i64(&doc, "feed_id")?;
    Ok(find_by_id(store, CALENDAR_FEEDS, feed_id)?
        .and_then(|feed| feed.get("source").ok().and_then(|v| v.as_string().cloned())))
}

/// Delete one stored event by id. A no-row is a `NotFound`, the same refusal
/// every other door in this file gives for a missing id.
pub fn delete_event(store: &Store, id: i64) -> Result<()> {
    if find_by_id(store, CALENDAR_EVENTS, id)?.is_none() {
        return Err(TomError::NotFound { entity: "calendar event", id });
    }
    store.collection(CALENDAR_EVENTS)?.remove(field("id").eq(id), true)?;
    Ok(())
}

/// Every stored event — the export path ignores the upcoming window.
pub fn list_events_all(store: &Store) -> Result<Vec<CalendarEvent>> {
    let mut events = all_event_docs(store)?;
    // `ORDER BY id ASC`
    events.sort_by_key(|e| e.id);
    Ok(events)
}

/// The built-in feed manual events live under, created on first use and
/// reused after. A file feed at a source no path can name ("tom-local"): the
/// Feeds screen shows it honestly as local content, and no fetch will ever
/// overwrite what a person scheduled by hand.
pub fn get_or_create_local_feed(store: &Store) -> Result<i64> {
    if let Some(doc) = find_feed_doc(store, FeedSourceKind::File, LOCAL_FEED_SOURCE)? {
        return Ok(get_i64(&doc, "id")?);
    }
    let id = next_id(store, CALENDAR_FEEDS)?;
    let mut doc = Document::new();
    doc.put("id", id)?;
    doc.put("label", "TOM")?;
    doc.put("source_kind", FeedSourceKind::File.as_str())?;
    doc.put("source", LOCAL_FEED_SOURCE)?;
    put_opt_str(&mut doc, "etag", None)?;
    put_opt_str(&mut doc, "last_sync_at", None)?;
    put_opt_str(&mut doc, "last_checked_at", None)?;
    store.collection(CALENDAR_FEEDS)?.insert(doc)?;
    Ok(id)
}

/// Insert one manually scheduled event under `feed_id`. The person must exist
/// — an event always has one — and is stored straight, because a hand-written
/// event has no attendee list to match against. The row comes back through
/// the ordinary reader, so what the caller reads is what every read will show.
pub fn create_event(
    store: &Store,
    feed_id: i64,
    uid: String,
    person_id: i64,
    summary: &str,
    start_at: DateTime<Utc>,
    end_at: Option<DateTime<Utc>>,
) -> Result<CalendarEvent> {
    let summary = required_text(summary, "event summary")?;
    if !people::person_exists(store, person_id)? {
        return Err(TomError::NotFound { entity: "person", id: person_id });
    }
    let id = next_id(store, CALENDAR_EVENTS)?;
    let doc = manual_event_doc(id, feed_id, uid, person_id, &summary, start_at, end_at)?;
    store.collection(CALENDAR_EVENTS)?.insert(doc)?;
    get_event(store, id)
}

/// The document a hand-scheduled event is stored as: base columns, no
/// attendee list to match, overrides Null until a person corrects them.
/// Shared by `create_event` and the transactional move in
/// `service::move_occurrence`, which writes the same shape through its own
/// transaction.
pub(crate) fn manual_event_doc(
    id: i64,
    feed_id: i64,
    uid: String,
    person_id: i64,
    summary: &str,
    start_at: DateTime<Utc>,
    end_at: Option<DateTime<Utc>>,
) -> NitriteResult<Document> {
    let mut doc = Document::new();
    doc.put("id", id)?;
    doc.put("feed_id", feed_id)?;
    doc.put("uid", uid)?;
    put_opt_i64(&mut doc, "person_id", Some(person_id))?;
    doc.put("summary", summary)?;
    doc.put("attendees", String::new())?;
    doc.put("start_at", fmt_dt(start_at))?;
    put_opt_str(&mut doc, "end_at", end_at.map(fmt_dt).as_deref())?;
    put_opt_i64(&mut doc, "person_override_id", None)?;
    put_opt_str(&mut doc, "start_override_at", None)?;
    put_opt_str(&mut doc, "end_override_at", None)?;
    Ok(doc)
}