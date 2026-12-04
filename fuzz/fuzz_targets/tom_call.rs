//! Fuzz the wire boundary: anything `tom_call` could receive, in one target.
//! Oracles:
//!   1. no panic and no abort — a panic here would unwind into C (the
//!      `catch_unwind` in `tom_call` is what saves the real boundary; this
//!      target runs *inside* that net, so a panic is a real bug);
//!   2. the reply is always a valid JSON envelope carrying exactly one of
//!      `ok` / `err`, matching the reported status.
//!
//! The request text is free-form, so the fuzzer reaches every method —
//! `sync_feed` (ICS through the real pipeline), `restore_json` (a user-
//! selected backup), `search` (an FTS5 query term) — and every malformed
//! shape in between.

#![no_main]

use libfuzzer_sys::fuzz_target;
use serde_json::Value;
use tom_bridge::ffi::dispatch;
use tom_bridge::ffi::dispatch::dispatch;
use tom_core::service::Service;

fuzz_target!(|data: &str| {
    let svc = Service::open_in_memory().expect("an in-memory open cannot fail");
    let outcome = dispatch(&svc, data);
    let envelope: Value =
        serde_json::from_str(&outcome.json).expect("the reply is always valid JSON");
    let has_ok = envelope.get("ok").is_some();
    let has_err = envelope.get("err").is_some();
    assert!(has_ok ^ has_err, "exactly one of ok/err, got: {envelope}");
    assert_eq!(outcome.ok, has_ok, "status matches envelope: {envelope}");
});
