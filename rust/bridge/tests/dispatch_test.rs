//! The drift gate that replaces the generated surface's mirror check: every callable method
//! round-tripped through `dispatch` on an in-memory `Service`, plus golden
//! fixtures of one response per wire type. If a field is renamed, an enum
//! changes shape, or an envelope stops being `{ok}`-xor-`{err}`, a test here
//! fails loudly instead of the Swift decoder failing quietly at runtime —
//! the fixtures are read by both sides (Swift decodes the same bytes).

use std::env;
use std::fs;
use std::path::Path;

use base64::Engine;
use chrono::{DateTime, NaiveDate, TimeZone, Utc};
use serde_json::{Value, json};

use tom_bridge::ffi::dispatch::{self, SyncOutcome};
use tom_core::domain::{
    ActionItem, Cadence, CalendarEvent, CalendarFeed, EventKind, FeedSourceKind, ItemStatus,
    Meeting, MeetingField, Person,
};
use tom_core::service::{
    DueEntry, ImportReport, ItemHit, MeetingHit, PersonHit, RestorePreview, RestoreReport,
    SearchResults, Service, TableCounts,
};

// ---------------------------------------------------------------------------
// Calling helpers: each asserts the envelope invariant — valid JSON, and
// exactly one of `ok`/`err`, agreeing with the outcome's status flag.
// ---------------------------------------------------------------------------

fn ok_raw(service: &Service, request: &str) -> Value {
    let outcome = dispatch::dispatch(service, request);
    let envelope: Value = serde_json::from_str(&outcome.json).expect("envelope is valid JSON");
    assert!(
        outcome.ok && envelope.get("ok").is_some() && envelope.get("err").is_none(),
        "expected an ok envelope, got {}",
        outcome.json
    );
    envelope["ok"].clone()
}

fn ok(service: &Service, request: Value) -> Value {
    ok_raw(service, &request.to_string())
}

fn err_raw(service: &Service, request: &str) -> String {
    let outcome = dispatch::dispatch(service, request);
    let envelope: Value = serde_json::from_str(&outcome.json).expect("envelope is valid JSON");
    assert!(
        !outcome.ok && envelope.get("err").is_some() && envelope.get("ok").is_none(),
        "expected an err envelope, got {}",
        outcome.json
    );
    let message = envelope["err"]
        .as_str()
        .expect("err carries a sentence")
        .to_string();
    assert!(!message.is_empty(), "the error sentence is never empty");
    message
}

fn err(service: &Service, request: Value) -> String {
    err_raw(service, &request.to_string())
}

/// The array side of a payload, so length asserts read as one expression.
fn array(payload: Value) -> Vec<Value> {
    payload.as_array().cloned().expect("payload is an array")
}

// ---------------------------------------------------------------------------
// Wire-shaped inputs, written the way Swift will write them.
// ---------------------------------------------------------------------------

fn ada_draft() -> Value {
    json!({
        "name": "Ada",
        "email": "ada@example.com",
        "team": "Analytical Engines",
        "cadence": "weekly",
        "cadence_anchor": "2026-02-28",
        "notes": "Analytical engine review"
    })
}

fn create_ada(service: &Service) -> Value {
    ok(
        service,
        json!({"method": "create_person", "params": {"draft": ada_draft()}}),
    )
}

fn meeting_draft() -> Value {
    json!({
        "person_id": 1,
        "occurred_at": "2026-11-02T10:00:00Z",
        "duration_min": 30,
        "channel": "video",
        "summary": "November review",
        "fields": [
            {"key": "roses", "label": "Roses", "email": true, "value": ""},
            {"key": "thorns", "label": "Thorns", "email": true, "value": ""},
            {"key": "help_needed", "label": "Help Needed", "email": true, "value": ""},
            {"key": "other_notes", "label": "Other Notes", "email": false, "value": "- ship the ABI"}
        ],
        "new_action_items": ["Write dispatch tests", "Fix the header"]
    })
}

/// RFC 5545 insists on CRLF between lines; the parser folds on it.
fn ics(uid: &str, summary: &str, attendee: &str) -> String {
    [
        "BEGIN:VCALENDAR",
        "VERSION:2.0",
        "PRODID:-//TOM//dispatch test//EN",
        "BEGIN:VEVENT",
        &format!("UID:{uid}@feed"),
        "DTSTAMP:20261109T120000Z",
        &format!("SUMMARY:{summary}"),
        "DTSTART:20270601T140000Z",
        &format!("ATTENDEE:mailto:{attendee}"),
        "END:VEVENT",
        "END:VCALENDAR",
    ]
    .join("\r\n")
}

// ---------------------------------------------------------------------------
// Round trips
// ---------------------------------------------------------------------------

#[test]
fn methods_without_params_send_an_empty_params_object() {
    let service = Service::open_in_memory().unwrap();
    // The chosen rule: `params` is always present, `{}` when there is
    // nothing to send — one uniform shape for the Swift encoder.
    ok(&service, json!({"method": "list_feeds", "params": {}}));
    ok(&service, json!({"method": "list_open_items", "params": {}}));
    ok(&service, json!({"method": "current_counts", "params": {}}));
    ok(&service, json!({"method": "export_json", "params": {}}));
    assert_eq!(
        ok(
            &service,
            json!({"method": "feed_refresh_minutes", "params": {}})
        ),
        json!(60)
    );
    assert_eq!(
        ok(
            &service,
            json!({"method": "user_email", "params": {}})
        ),
        Value::Null
    );
    assert_eq!(
        ok(
            &service,
            json!({"method": "obsidian_folder", "params": {}})
        ),
        Value::Null
    );
    assert_eq!(
        ok(
            &service,
            json!({"method": "restore_backup_path", "params": {}})
        ),
        Value::Null
    );
    // Pinning the direction: dropping `params` altogether is the documented
    // malformed-request path, not a silently equal call.
    assert!(err_raw(&service, r#"{"method":"list_feeds"}"#).contains("malformed request"));
}

#[test]
fn people_meetings_and_items_round_trip() {
    let service = Service::open_in_memory().unwrap();

    let ada = create_ada(&service);
    assert_eq!(ada["id"], json!(1));
    assert_eq!(ada["cadence"], "weekly");
    assert_eq!(ada["cadence_anchor"], "2026-02-28");
    assert_eq!(ada["email"], "ada@example.com");
    assert_eq!(ada["is_archived"], json!(false));
    assert!(
        ada["created_at"].as_str().unwrap().ends_with('Z'),
        "timestamps are UTC: {ada}"
    );

    // Optional draft fields may be *missing*, not just null — and in the
    // reply they answer as explicit nulls (the header's contract).
    let bob = ok(
        &service,
        json!({"method": "create_person", "params": {"draft": {"name": "Bob", "cadence": "none"}}}),
    );
    assert_eq!(bob["email"], Value::Null);
    assert_eq!(bob["team"], Value::Null);
    assert_eq!(bob["cadence_anchor"], Value::Null);
    assert_eq!(bob["notes"], "");
    assert_eq!(bob["cadence"], "none");

    let mut lovelace = ada_draft();
    lovelace["name"] = json!("Ada Lovelace");
    lovelace["cadence"] = json!("biweekly");
    let updated = ok(
        &service,
        json!({"method": "update_person", "params": {"id": 1, "draft": lovelace}}),
    );
    assert_eq!(updated["name"], "Ada Lovelace");
    assert_eq!(updated["cadence"], "biweekly");
    assert_eq!(
        ok(
            &service,
            json!({"method": "get_person", "params": {"id": 1}})
        )["name"],
        "Ada Lovelace"
    );

    // Name lookup trims and ignores case, and says "nobody" as null.
    assert_eq!(
        ok(
            &service,
            json!({"method": "find_person_by_name", "params": {"name": " ada LOVELACE "}})
        ),
        json!(1)
    );
    assert_eq!(
        ok(
            &service,
            json!({"method": "find_person_by_name", "params": {"name": "Nobody"}})
        ),
        Value::Null
    );

    // Archive is a flag, and `include_archived` decides who comes back.
    ok(
        &service,
        json!({"method": "set_person_archived", "params": {"id": 2, "archived": true}}),
    );
    assert_eq!(
        array(ok(
            &service,
            json!({"method": "list_people", "params": {"include_archived": false}})
        ))
        .len(),
        1
    );
    assert_eq!(
        array(ok(
            &service,
            json!({"method": "list_people", "params": {"include_archived": true}})
        ))
        .len(),
        2
    );
    ok(
        &service,
        json!({"method": "set_person_archived", "params": {"id": 2, "archived": false}}),
    );

    // Meetings. The full draft first …
    let meeting = ok(
        &service,
        json!({"method": "create_meeting", "params": {"draft": meeting_draft()}}),
    );
    assert_eq!(meeting["occurred_at"], "2026-11-02T10:00:00Z");
    assert_eq!(meeting["summary"], "November review");
    let meeting_id = meeting["id"].as_i64().unwrap();

    // … the reply edited and handed straight back to `update_meeting` …
    let mut edited = meeting.clone();
    edited["summary"] = json!("November review — updated");
    let updated = ok(
        &service,
        json!({"method": "update_meeting", "params": {"meeting": edited}}),
    );
    assert_eq!(updated["summary"], "November review — updated");
    let fetched = ok(
        &service,
        json!({"method": "get_meeting", "params": {"id": meeting_id}}),
    );
    assert_eq!(fetched["summary"], "November review — updated");

    // … then a draft whose optional fields (text ones included) are simply
    // absent, which can be deleted again.
    let throwaway = ok(
        &service,
        json!({"method": "create_meeting", "params": {"draft": {
            "person_id": 1, "occurred_at": "2026-11-05T09:00:00Z", "summary": "Standup"
        }}}),
    );
    assert_eq!(throwaway["duration_min"], Value::Null);
    assert_eq!(throwaway["channel"], Value::Null);
    // Note fields ride optional: absent from the draft, the reply's field
    // list is empty — a meeting is recorded with exactly the fields its
    // draft carried, and nothing is invented for it.
    assert_eq!(throwaway["fields"], json!([]));
    ok(
        &service,
        json!({"method": "delete_meeting", "params": {"id": throwaway["id"]}}),
    );

    assert_eq!(
        array(ok(
            &service,
            json!({"method": "list_meetings", "params": {"person_id": 1, "offset": 0, "limit": 10}})
        ))
        .len(),
        1
    );
    assert_eq!(
        array(ok(
            &service,
            json!({"method": "list_recent_meetings", "params": {"limit": 5}})
        ))
        .len(),
        1
    );
    assert_eq!(
        ok(
            &service,
            json!({"method": "last_meeting_date", "params": {"person_id": 1}})
        ),
        json!("2026-11-02")
    );
    assert_eq!(
        ok(
            &service,
            json!({"method": "last_meeting_date", "params": {"person_id": 2}})
        ),
        Value::Null
    );

    // The due report reads the fixed series: Ada is *biweekly* by now (the
    // update above), so her slots land on …, 10-24, 11-07, 11-21. The 11-02
    // meeting settles the 10-24 slot (the one it fell into) and nothing
    // after it — so on 11-09 she nags for the missed 11-07 slot, still on
    // 11-16, and the 11-21 slot replaces it exactly on its day. Bob
    // (cadence none, never met) is absent throughout.
    let due = array(ok(
        &service,
        json!({"method": "due_report", "params": {"today": "2026-11-09"}}),
    ));
    assert_eq!(due.len(), 1);
    assert_eq!(due[0]["person_id"], json!(1));
    assert_eq!(due[0]["due_on"], "2026-11-07");
    let due = array(ok(
        &service,
        json!({"method": "due_report", "params": {"today": "2026-11-16"}}),
    ));
    assert_eq!(due.len(), 1);
    assert_eq!(due[0]["person_id"], json!(1));
    assert_eq!(due[0]["name"], "Ada Lovelace");
    assert_eq!(due[0]["last_met"], "2026-11-02");
    assert_eq!(due[0]["due_on"], "2026-11-07");

    // Action items — the meeting pulled two of them, and a third arrives
    // without a source meeting (the optional field simply absent).
    assert_eq!(
        array(ok(
            &service,
            json!({"method": "list_open_items", "params": {}})
        ))
        .len(),
        2
    );
    let item = ok(
        &service,
        json!({"method": "create_item", "params": {"person_id": 1, "text": "Pack the FFI shim"}}),
    );
    assert_eq!(item["status"], "open");
    assert_eq!(item["source_meeting_id"], Value::Null);
    assert_eq!(item["done_at"], Value::Null);
    assert_eq!(item["carried_from_id"], Value::Null);
    assert_eq!(item["carry_count"], json!(0));
    assert_eq!(item["pinned"], json!(false));
    let item_id = item["id"].as_i64().unwrap();
    assert_eq!(
        ok(
            &service,
            json!({"method": "get_item", "params": {"id": item_id}})
        ),
        item
    );
    assert_eq!(
        array(ok(
            &service,
            json!({"method": "list_open_items_for_person", "params": {"person_id": 1}})
        ))
        .len(),
        3
    );
    assert_eq!(
        ok(
            &service,
            json!({"method": "open_item_count", "params": {"person_id": 1}})
        ),
        json!(3)
    );

    // complete → done (with a `done_at` stamp) …
    let done = ok(
        &service,
        json!({"method": "complete_item", "params": {"id": item_id}}),
    );
    assert_eq!(done["status"], "done");
    assert_ne!(done["done_at"], Value::Null);
    assert_eq!(
        array(ok(
            &service,
            json!({"method": "list_done_items_for_person", "params": {"person_id": 1}})
        ))
        .len(),
        1
    );
    assert_eq!(
        ok(
            &service,
            json!({"method": "open_item_count", "params": {"person_id": 1}})
        ),
        json!(2)
    );

    // … reopen → open again …
    let reopened = ok(
        &service,
        json!({"method": "reopen_item", "params": {"id": item_id}}),
    );
    assert_eq!(reopened["status"], "open");
    assert_eq!(reopened["done_at"], Value::Null);

    // … pin and retitle ride along on the row …
    let pinned = ok(
        &service,
        json!({"method": "set_item_pinned", "params": {"id": item_id, "pinned": true}}),
    );
    assert_eq!(pinned["pinned"], json!(true));
    let retitled = ok(
        &service,
        json!({"method": "edit_item_text", "params": {"id": item_id, "text": "Pack the FFI shim, take two"}}),
    );
    assert_eq!(retitled["text"], "Pack the FFI shim, take two");

    // … carry: the answer is a fresh open clone naming the original, which
    // stays behind as `carried`; the open count holds through the swap.
    let carried = ok(
        &service,
        json!({"method": "carry_item", "params": {"id": item_id}}),
    );
    assert_eq!(carried["carried_from_id"], json!(item_id));
    assert_eq!(carried["carry_count"], json!(1));
    assert_eq!(carried["status"], "open");
    assert_eq!(carried["text"], "Pack the FFI shim, take two");
    assert_eq!(
        ok(
            &service,
            json!({"method": "get_item", "params": {"id": item_id}})
        )["status"],
        "carried"
    );
    assert_eq!(
        ok(
            &service,
            json!({"method": "open_item_count", "params": {"person_id": 1}})
        ),
        json!(3)
    );
    assert!(
        err(
            &service,
            json!({"method": "carry_item", "params": {"id": item_id}})
        )
        .contains("only open")
    );
}

#[test]
fn schema_answers_the_default_fields_for_an_in_memory_store() {
    let service = Service::open_in_memory().unwrap();
    // No schema file beside an in-memory store — the built-in default answers,
    // with no warning. The record form builds a new 1:1 from these fields.
    let reply = ok(&service, json!({"method": "get_schema", "params": {}}));
    assert!(
        reply.get("warning").is_none(),
        "a healthy schema carries no warning"
    );
    let fields = reply["fields"].as_array().expect("fields is an array");
    let keys: Vec<&str> = fields.iter().map(|f| f["key"].as_str().unwrap()).collect();
    assert_eq!(keys, vec!["roses", "thorns", "help_needed", "other_notes"]);
    // The recap's three fields are emailable; Other Notes is not — privacy is
    // opt-in, and the default keeps the recap's current three.
    assert_eq!(fields[0]["email"], json!(true));
    assert_eq!(fields[1]["email"], json!(true));
    assert_eq!(fields[2]["email"], json!(true));
    assert_eq!(fields[3]["email"], json!(false));
    // The schema carries no `value` — that belongs to a meeting's snapshot.
    assert!(fields[0].get("value").is_none(), "the schema carries no value");
}

#[test]
fn calendar_feeds_and_schedule_round_trip() {
    let service = Service::open_in_memory().unwrap();
    create_ada(&service);
    // This test is about feed and schedule reads: switch the series off so
    // the schedule answers rows only, not composed occurrences.
    ok(
        &service,
        json!({"method": "set_person_series", "params": {
            "person_id": 1,
            "cadence": "none",
            "start_date": "2026-02-28",
            "series_time": "09:00"
        }}),
    );

    let outcome = ok(
        &service,
        json!({"method": "sync_feed", "params": {
            "label": "Work",
            "kind": "url",
            "source": "https://cal.example/ada.ics",
            "ics_text": ics("e1", "1:1 with Ada", "ada@example.com"),
            "etag": "\"abc123\""
        }}),
    );
    assert_eq!(
        outcome,
        json!({"feed_id": 1, "report": {"inserted": 1, "updated": 0}})
    );

    let feeds = array(ok(&service, json!({"method": "list_feeds", "params": {}})));
    assert_eq!(feeds.len(), 1);
    assert_eq!(feeds[0]["id"], json!(1));
    assert_eq!(feeds[0]["label"], "Work");
    assert_eq!(feeds[0]["source_kind"], "url");
    assert_eq!(feeds[0]["source"], "https://cal.example/ada.ics");
    assert_eq!(feeds[0]["etag"], "\"abc123\"");
    assert_ne!(
        feeds[0]["last_sync_at"],
        Value::Null,
        "a sync stamps when content arrived"
    );
    assert_eq!(
        feeds[0]["last_checked_at"],
        Value::Null,
        "nobody has asked about checking yet"
    );

    // A check stamp is its own column, written for every attempt.
    ok(
        &service,
        json!({"method": "mark_feed_checked", "params": {"id": 1, "at": "2026-11-09T12:00:00Z"}}),
    );
    let feed = ok(&service, json!({"method": "get_feed", "params": {"id": 1}}));
    assert_eq!(feed["last_checked_at"], "2026-11-09T12:00:00Z");
    let feeds = array(ok(&service, json!({"method": "list_feeds", "params": {}})));
    assert_eq!(feed, feeds[0], "get_feed and list_feeds agree row for row");

    // The event: attendee-matched to Ada, and visible to both schedule reads.
    let event = ok(
        &service,
        json!({"method": "next_event_for_person", "params": {"person_id": 1}}),
    );
    assert_eq!(event["summary"], "1:1 with Ada");
    assert_eq!(event["person_id"], json!(1));
    assert_eq!(event["start_at"], "2027-06-01T14:00:00Z");
    assert_eq!(event["end_at"], Value::Null);
    assert_eq!(event["attendees"].as_array().unwrap().len(), 1);

    // The booked read is the stored row alone: Ada's series composes a
    // sooner occurrence and the read above answered with it — the due
    // queue's severity must still see the booking beneath it.
    let booked = ok(
        &service,
        json!({"method": "next_booked_event_for_person", "params": {"person_id": 1}}),
    );
    assert_eq!(booked["summary"], "1:1 with Ada");
    assert_eq!(booked["start_at"], "2027-06-01T14:00:00Z");
    assert_eq!(booked["feed_id"], json!(1));
    assert_eq!(
        array(ok(
            &service,
            json!({"method": "upcoming_events", "params": {"within_days": 7}})
        ))
        .len(),
        0
    );
    assert_eq!(
        array(ok(
            &service,
            // Within the dispatch's window bound (366 days): the wire
            // refuses an enormous span before the service walks it.
            json!({"method": "upcoming_events", "params": {"within_days": 366}})
        ))
        .len(),
        1
    );

    // The check interval: unchosen reads as the default hour; "never" is a
    // written null, not a deleted row; out-of-range refuses.
    assert_eq!(
        ok(
            &service,
            json!({"method": "feed_refresh_minutes", "params": {}})
        ),
        json!(60)
    );
    ok(
        &service,
        json!({"method": "set_feed_refresh_minutes", "params": {"minutes": null}}),
    );
    assert_eq!(
        ok(
            &service,
            json!({"method": "feed_refresh_minutes", "params": {}})
        ),
        Value::Null
    );
    ok(
        &service,
        json!({"method": "set_feed_refresh_minutes", "params": {"minutes": 30}}),
    );
    assert_eq!(
        ok(
            &service,
            json!({"method": "feed_refresh_minutes", "params": {}})
        ),
        json!(30)
    );

    // The user's email: unchosen reads as null; a written address round-trips
    // verbatim; blank-is-nothing writes the chosen-blank null row.
    assert_eq!(
        ok(&service, json!({"method": "user_email", "params": {}})),
        Value::Null
    );
    ok(
        &service,
        json!({"method": "set_user_email", "params": {"email": "  ada@example.com  "}}),
    );
    assert_eq!(
        ok(&service, json!({"method": "user_email", "params": {}})),
        json!("ada@example.com")
    );
    ok(
        &service,
        json!({"method": "set_user_email", "params": {"email": "   "}}),
    );
    assert_eq!(
        ok(&service, json!({"method": "user_email", "params": {}})),
        Value::Null
    );
}

#[test]
fn obsidian_folder_round_trip() {
    let service = Service::open_in_memory().unwrap();
    // Unchosen reads as null — the 1:1 export stays off until a folder is
    // picked.
    assert_eq!(
        ok(&service, json!({"method": "obsidian_folder", "params": {}})),
        Value::Null
    );
    // A written folder round-trips trimmed verbatim; blank-is-nothing writes
    // the chosen-blank null row, turning the export back off — the address's
    // discipline, one preference over.
    ok(
        &service,
        json!({"method": "set_obsidian_folder", "params": {"folder": "  /Users/ada/Vault  "}}),
    );
    assert_eq!(
        ok(&service, json!({"method": "obsidian_folder", "params": {}})),
        json!("/Users/ada/Vault")
    );
    ok(
        &service,
        json!({"method": "set_obsidian_folder", "params": {"folder": "   "}}),
    );
    assert_eq!(
        ok(&service, json!({"method": "obsidian_folder", "params": {}})),
        Value::Null
    );
    // And a null folder turns it off the same way.
    ok(
        &service,
        json!({"method": "set_obsidian_folder", "params": {"folder": "/Users/ada/Vault"}}),
    );
    ok(
        &service,
        json!({"method": "set_obsidian_folder", "params": {"folder": null}}),
    );
    assert_eq!(
        ok(&service, json!({"method": "obsidian_folder", "params": {}})),
        Value::Null
    );
}

#[test]
fn manual_events_round_trip() {
    let service = Service::open_in_memory().unwrap();
    create_ada(&service);
    // Rows only, not composed occurrences: the series is off for this test.
    ok(
        &service,
        json!({"method": "set_person_series", "params": {
            "person_id": 1,
            "cadence": "none",
            "start_date": "2026-02-28",
            "series_time": "09:00"
        }}),
    );

    // A hand-scheduled 1:1 lands on the built-in local feed with a tom- uid;
    // a null end is an event with no declared end, and the wire response
    // carries every field of the ordinary event shape.
    let first = ok(
        &service,
        json!({"method": "create_event", "params": {
            "person_id": 1,
            "summary": "1:1 with Ada",
            "start_at": "2026-12-03T09:00:00Z",
            "end_at": null
        }}),
    );
    assert_eq!(first["person_id"], json!(1));
    assert_eq!(first["summary"], "1:1 with Ada");
    assert_eq!(first["start_at"], "2026-12-03T09:00:00Z");
    assert_eq!(first["end_at"], Value::Null);
    let uid = first["uid"].as_str().unwrap();
    assert!(uid.starts_with("tom-"), "manual events carry a tom- uid, got {uid}");
    let id = first["id"].as_i64().unwrap();

    // A second create reuses the same feed row — one built-in feed for every
    // manual event — and the request side accepts a fractional timestamp.
    let second = ok(
        &service,
        json!({"method": "create_event", "params": {
            "person_id": 1,
            "summary": "Coffee",
            "start_at": "2026-12-10T15:30:00.5Z",
            "end_at": "2026-12-10T16:00:00Z"
        }}),
    );
    assert_eq!(second["feed_id"], first["feed_id"]);
    assert_eq!(second["end_at"], "2026-12-10T16:00:00Z");
    let feeds = array(ok(&service, json!({"method": "list_feeds", "params": {}})));
    assert_eq!(feeds.len(), 1, "one built-in feed row for all manual events");
    assert_eq!(feeds[0]["label"], "TOM");

    // The month window answers with both, soonest first.
    let month = array(ok(
        &service,
        json!({"method": "events_between", "params": {
            "start": "2026-12-01T00:00:00Z",
            "end": "2027-01-01T00:00:00Z"
        }}),
    ));
    assert_eq!(month.len(), 2);
    assert_eq!(month[0]["id"], json!(id));

    // Retime by hand: the null person and null end leave those fields alone,
    // and the window reorders on the edited time.
    let edited = ok(
        &service,
        json!({"method": "edit_event", "params": {
            "id": id,
            "person_id": null,
            "start_at": "2026-12-11T09:00:00Z",
            "end_at": null
        }}),
    );
    assert_eq!(edited["start_at"], "2026-12-11T09:00:00Z");
    assert_eq!(edited["person_id"], json!(1), "a null person leaves the assignment");
    let month = array(ok(
        &service,
        json!({"method": "events_between", "params": {
            "start": "2026-12-01T00:00:00Z",
            "end": "2027-01-01T00:00:00Z"
        }}),
    ));
    assert_eq!(month[1]["id"], json!(id), "the window follows the edited time");

    // The refusals travel the err envelope with their house sentences.
    assert!(
        err(
            &service,
            json!({"method": "events_between", "params": {
                "start": "2027-01-01T00:00:00Z",
                "end": "2026-12-01T00:00:00Z"
            }})
        )
        .contains("start must be before end")
    );
    assert!(
        err(
            &service,
            json!({"method": "create_event", "params": {
                "person_id": 404,
                "summary": "Nowhere",
                "start_at": "2026-12-05T09:00:00Z"
            }})
        )
        .contains("person with id 404 not found")
    );
}

#[test]
fn series_doors_round_trip() {
    let service = Service::open_in_memory().unwrap();
    create_ada(&service);

    // The series as a whole: the person's reply carries the hour, and the
    // anchor travels as a wire date.
    let set = ok(
        &service,
        json!({"method": "set_person_series", "params": {
            "person_id": 1,
            "cadence": "weekly",
            "start_date": "2026-12-02",
            "series_time": "09:30"
        }}),
    );
    assert_eq!(set["cadence"], "weekly");
    assert_eq!(set["cadence_anchor"], "2026-12-02");
    assert_eq!(set["series_time"], "09:30");

    // Cancelling a day and moving one act on the days the series stands on.
    assert_eq!(
        ok(
            &service,
            json!({"method": "skip_occurrence", "params": {
                "person_id": 1,
                "date": "2026-12-02"
            }})
        ),
        Value::Null
    );

    // Moving the 9th to the 11th answers the new local event.
    let moved = ok(
        &service,
        json!({"method": "move_occurrence", "params": {
            "person_id": 1,
            "from_date": "2026-12-09",
            "to_date": "2026-12-11"
        }}),
    );
    assert_eq!(moved["kind"], "local");
    assert_eq!(moved["summary"], "1:1 with Ada");
    assert!(moved["uid"].as_str().unwrap().starts_with("tom-"));

    // A day that is not the series' refuses, with the sentence.
    assert!(
        err(
            &service,
            json!({"method": "move_occurrence", "params": {
                "person_id": 1,
                "from_date": "2026-12-10",
                "to_date": "2026-12-11"
            }})
        )
        .contains("not part of this 1:1's schedule")
    );

    // `none` clears the day and the hour in the same write.
    let cleared = ok(
        &service,
        json!({"method": "set_person_series", "params": {
            "person_id": 1,
            "cadence": "none",
            "start_date": "2026-12-02",
            "series_time": "09:30"
        }}),
    );
    assert_eq!(cleared["cadence_anchor"], Value::Null);
    assert_eq!(cleared["series_time"], Value::Null);

    // delete_event: a local row goes, a feed row refuses, an occurrence
    // points at its own doors.
    let local = ok(
        &service,
        json!({"method": "create_event", "params": {
            "person_id": 1,
            "summary": "extra",
            "start_at": "2027-01-05T09:00:00Z"
        }}),
    );
    assert_eq!(
        ok(
            &service,
            json!({"method": "delete_event", "params": {"id": local["id"]}})
        ),
        Value::Null
    );

    let ics = ics("del", "1:1 with Ada", "ada@example.com");
    ok(
        &service,
        json!({"method": "sync_feed", "params": {
            "label": "Work",
            "kind": "url",
            "source": "https://del/feed.ics",
            "ics_text": ics
        }}),
    );
    let feed_event = array(ok(
        &service,
        json!({"method": "events_between", "params": {
            "start": "2027-06-01T00:00:00Z",
            "end": "2027-06-02T00:00:00Z"
        }}),
    ))
    .into_iter()
    .find(|e| e["uid"] == "del@feed")
    .unwrap();
    assert!(
        err(
            &service,
            json!({"method": "delete_event", "params": {"id": feed_event["id"]}})
        )
        .contains("synced feed")
    );
    assert!(
        err(
            &service,
            json!({"method": "delete_event", "params": {"id": -1}})
        )
        .contains("repeats")
    );
}

#[test]
fn search_and_backup_round_trip() {
    let service = Service::open_in_memory().unwrap();
    create_ada(&service);
    ok(
        &service,
        json!({"method": "create_meeting", "params": {"draft": meeting_draft()}}),
    );

    // FTS5 answers with `<mark>`-wrapped hits, bucketed by table.
    let hits = ok(
        &service,
        json!({"method": "search", "params": {"query": "dispatch", "limit": 20}}),
    );
    assert!(array(hits["people"].clone()).is_empty());
    assert!(array(hits["meetings"].clone()).is_empty());
    let items = array(hits["items"].clone());
    assert_eq!(items.len(), 1);
    assert_eq!(items[0]["item"]["text"], "Write dispatch tests");
    assert!(
        items[0]["snippet"].as_str().unwrap().contains("<mark>"),
        "snippet marks matches: {}",
        items[0]["snippet"]
    );

    let counts = ok(&service, json!({"method": "current_counts", "params": {}}));
    assert_eq!(
        counts,
        json!({"people": 1, "meetings": 1, "action_items": 2, "calendar_feeds": 0, "calendar_events": 0})
    );

    // The export is JSON text *inside* the envelope — parse it out.
    let export = ok(&service, json!({"method": "export_json", "params": {}}))
        .as_str()
        .unwrap()
        .to_string();
    let doc: Value = serde_json::from_str(&export).expect("export is valid JSON");
    assert_eq!(doc["version"], json!(1));
    assert!(doc["exported_at"].as_str().unwrap().ends_with('Z'));
    assert_eq!(array(doc["people"].clone()).len(), 1);

    // A preview promises the same counts the live database has, and writes
    // nothing; a file that is not JSON is refused in words a user can read.
    let preview = ok(
        &service,
        json!({"method": "check_restore_json", "params": {"text": export.clone()}}),
    );
    assert_eq!(preview["counts"], counts);
    assert!(preview["exported_at"].as_str().unwrap().ends_with('Z'));
    assert!(
        err(
            &service,
            json!({"method": "check_restore_json", "params": {"text": "{ not json"}})
        )
        .contains("not a readable TOM backup")
    );

    // The restore rewrites the same counts back; an in-memory database has
    // nowhere to keep a pre-restore copy, so both answers are null.
    let report = ok(
        &service,
        json!({"method": "restore_json", "params": {"text": export}}),
    );
    assert_eq!(report["counts"], counts);
    assert_eq!(report["backup_path"], Value::Null);
    assert_eq!(
        ok(
            &service,
            json!({"method": "restore_backup_path", "params": {}})
        ),
        Value::Null
    );
    assert_eq!(
        ok(&service, json!({"method": "current_counts", "params": {}})),
        counts
    );
}

#[test]
fn failures_answer_as_err_envelopes_not_panics() {
    let service = Service::open_in_memory().unwrap();

    // A service error crosses as its user-facing sentence (TomError Display).
    let message = err(
        &service,
        json!({"method": "get_person", "params": {"id": 999}}),
    );
    assert!(
        message.contains("person") && message.contains("not found"),
        "{message}"
    );

    // An unknown method is a request error that names the method it could not
    // place — the serde tag error lists the request verbatim.
    assert!(
        err(&service, json!({"method": "drop_everything", "params": {}}))
            .contains("drop_everything")
    );

    // Text that is not JSON at all never reaches the Request enum.
    let outcome = dispatch::dispatch(&service, "this is not json");
    assert!(!outcome.ok);
    assert!(
        outcome.json.contains("malformed request"),
        "{}",
        outcome.json
    );

    // Right shape, wrong types; required fields missing; the store's range.
    assert!(
        err(
            &service,
            json!({"method": "get_person", "params": {"id": "nine"}})
        )
        .contains("malformed request")
    );
    assert!(
        err(
            &service,
            json!({"method": "create_person", "params": {"draft": {"cadence": "none"}}})
        )
        .contains("name")
    );
    assert!(
        err(
            &service,
            json!({"method": "set_feed_refresh_minutes", "params": {"minutes": 0}})
        )
        .contains("check interval")
    );

    // And a missing row through the items door, too.
    assert!(
        err(
            &service,
            json!({"method": "reopen_item", "params": {"id": 1}})
        )
        .contains("not found")
    );
}

// ---------------------------------------------------------------------------
// Golden fixtures — one envelope per wire type, byte-pinned for Swift to
// decode. They are built from hand-written struct literals, never from a
// live `Service` call, because live replies carry `Utc::now()` stamps and
// would drift between mint and check. Same bytes, two decoders.
// ---------------------------------------------------------------------------

fn fixture(name: &str, envelope: &Value) {
    let dir = Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("tests")
        .join("fixtures");
    let path = dir.join(format!("{name}.json"));
    // `Value` maps iterate in key order (BTreeMap), so serialization is a
    // deterministic function of the structs below.
    let bytes = format!("{envelope}\n");
    if env::var_os("UPDATE_FIXTURES").is_some_and(|value| value != "0") {
        fs::create_dir_all(&dir).expect("fixtures dir");
        fs::write(&path, bytes).expect("fixture writes");
        return;
    }
    let on_disk = fs::read_to_string(&path).unwrap_or_else(|e| {
        panic!(
            "fixture {} missing ({e}) — mint with UPDATE_FIXTURES=1 cargo test -p tom-bridge",
            path.display()
        )
    });
    assert_eq!(
        on_disk, bytes,
        "fixture {name} drifted — re-mint with UPDATE_FIXTURES=1, then read the diff"
    );
}

fn date(y: i32, m: u32, d: u32) -> NaiveDate {
    NaiveDate::from_ymd_opt(y, m, d).expect("a real calendar date")
}

fn ts(y: i32, mo: u32, d: u32, h: u32, mi: u32, s: u32) -> DateTime<Utc> {
    Utc.with_ymd_and_hms(y, mo, d, h, mi, s)
        .single()
        .expect("a real timestamp")
}

#[test]
fn fixtures_pin_the_wire_shapes() {
    // One consistent little world: Ada, a meeting, an item from it, a feed
    // with her event on it — the same cast the round trips above play.
    let counts = TableCounts {
        people: 3,
        meetings: 12,
        action_items: 40,
        calendar_feeds: 2,
        calendar_events: 117,
    };
    let person = Person {
        id: 1,
        name: "Ada Lovelace".into(),
        // A deliberate `None`: Swift must read the explicit null this writes.
        email: None,
        team: Some("Analytical Engines".into()),
        cadence: Cadence::Biweekly,
        cadence_anchor: Some(date(2026, 2, 28)),
        series_time: Some("10:30".into()),
        color_seed: 7,
        notes: "Analytical engine review".into(),
        is_archived: false,
        created_at: ts(2026, 11, 9, 14, 30, 0),
        updated_at: ts(2026, 11, 9, 14, 30, 0),
    };
    let meeting = Meeting {
        id: 4,
        person_id: 1,
        occurred_at: ts(2026, 11, 2, 10, 0, 0),
        duration_min: Some(30),
        channel: Some("video".into()),
        summary: "November review".into(),
        fields: vec![
            MeetingField { key: "roses".into(), label: "Roses".into(), email: true, value: String::new() },
            MeetingField { key: "thorns".into(), label: "Thorns".into(), email: true, value: String::new() },
            MeetingField { key: "help_needed".into(), label: "Help Needed".into(), email: true, value: String::new() },
            MeetingField { key: "other_notes".into(), label: "Other Notes".into(), email: false, value: "- ship the ABI".into() },
        ],
        created_at: ts(2026, 11, 2, 10, 40, 0),
        updated_at: ts(2026, 11, 2, 10, 40, 0),
    };
    let item = ActionItem {
        id: 8,
        person_id: 1,
        source_meeting_id: Some(4),
        text: "Write dispatch tests".into(),
        status: ItemStatus::Done,
        comment: Some("Tests first, docs after".into()),
        carried_from_id: None,
        carry_count: 0,
        pinned: true,
        done_at: Some(ts(2026, 11, 3, 9, 15, 0)),
        created_at: ts(2026, 11, 2, 10, 40, 0),
        updated_at: ts(2026, 11, 3, 9, 15, 0),
    };
    let feed = CalendarFeed {
        id: 2,
        label: "Work".into(),
        source_kind: FeedSourceKind::Url,
        source: "https://cal.example/ada.ics".into(),
        etag: Some("\"abc123\"".into()),
        last_sync_at: Some(ts(2026, 11, 9, 8, 0, 0)),
        last_checked_at: Some(ts(2026, 11, 9, 8, 0, 5)),
    };
    let event = CalendarEvent {
        id: 5,
        feed_id: 2,
        uid: "e1@feed".into(),
        person_id: Some(1),
        summary: "1:1 with Ada".into(),
        attendees: vec!["ada@example.com".into(), "bob@example.com".into()],
        start_at: ts(2027, 6, 1, 14, 0, 0),
        end_at: Some(ts(2027, 6, 1, 14, 30, 0)),
        kind: EventKind::Feed,
    };
    let report = ImportReport {
        inserted: 3,
        updated: 2,
    };

    fixture("person", &json!({"ok": &person}));
    fixture("meeting", &json!({"ok": &meeting}));
    fixture("action_item", &json!({"ok": &item}));
    fixture("calendar_feed", &json!({"ok": &feed}));
    fixture("calendar_event", &json!({"ok": &event}));
    fixture(
        "due_entry",
        &json!({"ok": [DueEntry {
            person_id: 1,
            name: "Ada Lovelace".into(),
            last_met: Some(date(2026, 11, 2)),
            due_on: date(2026, 11, 9),
        }]}),
    );
    fixture(
        "search_results",
        &json!({"ok": SearchResults {
            people: vec![PersonHit { person: person.clone(), snippet: "…<mark>Ada</mark> Lovelace…" .into() }],
            meetings: vec![MeetingHit { meeting: meeting.clone(), snippet: "November <mark>review</mark>".into() }],
            items: vec![ItemHit { item: item.clone(), snippet: "Write <mark>dispatch</mark> tests".into() }],
        }}),
    );
    fixture("table_counts", &json!({"ok": &counts}));
    fixture(
        "restore_preview",
        &json!({"ok": RestorePreview { exported_at: Some("2026-11-09T14:30:00Z".into()), counts: counts.clone() }}),
    );
    fixture(
        "restore_report",
        &json!({"ok": RestoreReport {
            counts: counts.clone(),
            backup_path: Some("/Users/example/.tom/backups/before-restore.json".into()),
        }}),
    );
    fixture("import_report", &json!({"ok": &report}));
    fixture(
        "sync_outcome",
        &json!({"ok": SyncOutcome { feed_id: 4, report: ImportReport { inserted: 1, updated: 0 } }}),
    );
    // The restore pause's read surface: the paused feed *sources*, the array
    // `list_paused_feeds` answers — the same source the feed above carries.
    fixture("paused_feeds", &json!({"ok": ["https://cal.example/ada.ics"]}));
}

// ---------------------------------------------------------------------------
// The Excel export: one base64 string crosses the wire — no golden fixture,
// because the workbook's bytes are opaque to both sides until one is opened.
// ---------------------------------------------------------------------------

fn exported_meetings_service() -> Service {
    let service = Service::open_in_memory().unwrap();
    ok(&service, json!({"method": "create_person", "params": {"draft": ada_draft()}}));
    ok(
        &service,
        json!({
            "method": "create_meeting",
            "params": {
                "draft": {
                    "person_id": 1,
                    "occurred_at": "2026-11-10T10:30:00Z",
                    "summary": "Sync",
                },
            },
        }),
    );
    service
}

#[test]
fn export_meetings_xlsx_returns_base64_workbook_bytes() {
    let service = exported_meetings_service();
    let payload = ok(
        &service,
        json!({"method": "export_meetings_xlsx", "params": {"timezone": "UTC"}}),
    );
    let b64 = payload.as_str().expect("the payload is the base64 string");
    let bytes = base64::engine::general_purpose::STANDARD
        .decode(b64)
        .expect("the payload is valid base64");
    assert_eq!(&bytes[..2], b"PK", "the workbook is a zip");
}

#[test]
fn export_meetings_xlsx_refuses_an_unknown_timezone() {
    let service = Service::open_in_memory().unwrap();
    let message = err(
        &service,
        json!({"method": "export_meetings_xlsx", "params": {"timezone": "Not/AZone"}}),
    );
    assert!(message.starts_with("Unknown timezone:"), "got {message:?}");
}

#[test]
fn export_meetings_xlsx_requires_its_timezone_param() {
    let service = Service::open_in_memory().unwrap();
    err(&service, json!({"method": "export_meetings_xlsx", "params": {}}));
}

#[test]
fn export_meetings_xlsx_accepts_a_date_range() {
    let service = exported_meetings_service();
    // The seeded meeting is 2026-11-10: a range covering it returns the
    // workbook, a range that misses it says its own sentence.
    let payload = ok(
        &service,
        json!({
            "method": "export_meetings_xlsx",
            "params": {"timezone": "UTC", "from": "2026-11-01", "to": "2026-11-30"},
        }),
    );
    let b64 = payload.as_str().expect("the payload is the base64 string");
    let bytes = base64::engine::general_purpose::STANDARD
        .decode(b64)
        .expect("the payload is valid base64");
    assert_eq!(&bytes[..2], b"PK", "the workbook is a zip");

    let message = err(
        &service,
        json!({
            "method": "export_meetings_xlsx",
            "params": {"timezone": "UTC", "from": "2026-01-01", "to": "2026-01-31"},
        }),
    );
    assert_eq!(message, "No 1:1s in the selected date range");
}

#[test]
fn export_meetings_xlsx_refuses_a_future_range() {
    let service = exported_meetings_service();
    let message = err(
        &service,
        json!({
            "method": "export_meetings_xlsx",
            "params": {"timezone": "UTC", "from": "2035-01-01"},
        }),
    );
    assert!(
        message.starts_with("Dates cannot be in the future"),
        "got {message:?}"
    );
}

#[test]
fn export_meetings_xlsx_refuses_start_after_end() {
    let service = exported_meetings_service();
    let message = err(
        &service,
        json!({
            "method": "export_meetings_xlsx",
            "params": {"timezone": "UTC", "from": "2026-06-02", "to": "2026-06-01"},
        }),
    );
    assert_eq!(message, "The start date is after the end date");
}

#[test]
fn export_meetings_xlsx_refuses_a_malformed_date() {
    let service = exported_meetings_service();
    // A date that is not a date is a malformed request — the envelope, not
    // a crash and not a silent pass-through.
    let message = err(
        &service,
        json!({
            "method": "export_meetings_xlsx",
            "params": {"timezone": "UTC", "from": "not-a-date"},
        }),
    );
    assert!(message.contains("malformed request"), "got {message:?}");
}

#[test]
fn oversized_requests_and_enormous_windows_are_refused() {
    let service = Service::open_in_memory().unwrap();

    // The request byte cap runs before the parse: an oversized request is
    // refused without spending work on it. The padding rides a legitimate
    // field, so the cap is what refuses, not the shape.
    let huge = format!(
        r#"{{"method":"sync_feed","params":{{"label":"Work","kind":"url","source":"https://x/huge.ics","ics_text":"{}"}}}}"#,
        "x".repeat(16 * 1024 * 1024)
    );
    assert!(err_raw(&service, &huge).contains("too large"));

    // The occurrence-window bound: one read must not walk an enormous span,
    // and `now + Duration::days(huge)` is an overflow, not an empty list.
    assert!(err(
        &service,
        json!({"method": "upcoming_events", "params": {"within_days": 367}})
    )
    .contains("between 0 and 366"));
    assert!(err(
        &service,
        json!({"method": "upcoming_events", "params": {"within_days": -1}})
    )
    .contains("between 0 and 366"));
    ok(
        &service,
        json!({"method": "upcoming_events", "params": {"within_days": 366}}),
    );

    // 2026-01-01 → 2027-01-03 is 367 days: past the bound. 364 is under.
    assert!(err(
        &service,
        json!({"method": "events_between", "params": {
            "start": "2026-01-01T00:00:00Z",
            "end": "2027-01-03T00:00:00Z"
        }})
    )
    .contains("longer than 366 days"));
    ok(
        &service,
        json!({"method": "events_between", "params": {
            "start": "2026-01-01T00:00:00Z",
            "end": "2026-12-31T00:00:00Z"
        }}),
    );
}

#[test]
fn sync_feed_into_round_trips_and_refuses_a_gone_feed() {
    let service = Service::open_in_memory().unwrap();

    let outcome = ok(
        &service,
        json!({"method": "sync_feed", "params": {
            "label": "Work",
            "kind": "url",
            "source": "https://cal.example/ada.ics",
            "ics_text": ics("e1", "1:1 with Ada", "ada@example.com")
        }}),
    );
    let feed_id = outcome["feed_id"].as_i64().unwrap();

    // The refresh path's door: sync into the existing feed by id — the
    // response is the report alone, the id already known.
    let outcome = ok(
        &service,
        json!({"method": "sync_feed_into", "params": {
            "feed_id": feed_id,
            "ics_text": ics("e2", "1:1 with Ada", "ada@example.com"),
            "etag": "\"def456\""
        }}),
    );
    assert_eq!(outcome, json!({"inserted": 1, "updated": 0}));
    let feed = ok(&service, json!({"method": "get_feed", "params": {"id": feed_id}}));
    assert_eq!(feed["etag"], "\"def456\"");

    // A feed that is gone refuses: stale bytes never resurrect it — the
    // by-source upsert would, and that is what a restore landing mid-fetch
    // must not run into.
    assert!(err(
        &service,
        json!({"method": "sync_feed_into", "params": {
            "feed_id": 999,
            "ics_text": ics("e3", "1:1 with Ada", "ada@example.com")
        }})
    )
    .contains("not found"));
}

#[test]
fn list_paused_feeds_shows_restored_sources_until_a_sync_lifts_them() {
    // A backup's URL feeds arrive paused: they came with the file's contents,
    // not with this machine's user. The wire shows the paused *sources* so the
    // app's scheduled refresh can skip them before fetching — the source is
    // the pause's own key, and the gate matches a feed's source against it.
    let origin = Service::open_in_memory().unwrap();
    ok(
        &origin,
        json!({"method": "sync_feed", "params": {
            "label": "Work",
            "kind": "url",
            "source": "https://cal.example/ada.ics",
            "ics_text": ics("e1", "1:1 with Ada", "ada@example.com")
        }}),
    );
    let export = ok(&origin, json!({"method": "export_json", "params": {}}))
        .as_str()
        .unwrap()
        .to_string();

    let service = Service::open_in_memory().unwrap();
    ok(&service, json!({"method": "restore_json", "params": {"text": export}}));
    assert_eq!(
        array(ok(&service, json!({"method": "list_paused_feeds", "params": {}}))),
        vec![json!("https://cal.example/ada.ics")]
    );

    // A successful sync is the user approving the destination: the pause
    // lifts, and the feed fetches on its own again. The refresh path's door
    // lifts it here — the by-source door is pinned at the service level.
    let feed_id = array(ok(&service, json!({"method": "list_feeds", "params": {}})))
        .into_iter()
        .find(|feed| feed["source"] == json!("https://cal.example/ada.ics"))
        .unwrap()["id"]
        .as_i64()
        .unwrap();
    ok(
        &service,
        json!({"method": "sync_feed_into", "params": {
            "feed_id": feed_id,
            "ics_text": ics("e2", "1:1 with Ada", "ada@example.com")
        }}),
    );
    assert!(array(ok(&service, json!({"method": "list_paused_feeds", "params": {}}))).is_empty());
}
