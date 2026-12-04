//! Property tests over the dispatch boundary — the wire's contract on
//! hostile input.
//!
//! `fuzz/fuzz_targets/tom_call.rs` explores the same ground coverage-
//! guided on nightly; this file keeps the properties in the stable
//! `cargo test` loop, and a shrunk case from the fuzzer lands here as a
//! regression test.

use proptest::prelude::*;
use serde_json::Value;
use tom_bridge::ffi::dispatch;
use tom_bridge::ffi::dispatch::dispatch;
use tom_core::service::Service;

/// The envelope invariant: a reply is valid JSON carrying exactly one of
/// `ok` / `err`, and the flag matches the payload.
fn assert_envelope(outcome: &dispatch::Outcome) {
    let envelope: Value =
        serde_json::from_str(&outcome.json).expect("the reply is always valid JSON");
    let has_ok = envelope.get("ok").is_some();
    let has_err = envelope.get("err").is_some();
    assert!(has_ok ^ has_err, "exactly one of ok/err, got: {envelope}");
    assert_eq!(outcome.ok, has_ok, "status matches envelope");
}

proptest! {
    /// Whatever bytes cross the wire: no panic, and the contract holds.
    #[test]
    fn dispatch_never_panics(data in proptest::collection::vec(any::<u8>(), 0..10_000)) {
        let text = String::from_utf8_lossy(&data);
        let svc = Service::open_in_memory().unwrap();
        assert_envelope(&dispatch(&svc, &text));
    }

    /// A search term is an FTS5 query: hostile terms must answer, not panic.
    #[test]
    fn search_never_panics(query in any::<String>()) {
        let svc = Service::open_in_memory().unwrap();
        let req = serde_json::json!({
            "method": "search",
            "params": { "query": query, "limit": 10 },
        })
        .to_string();
        assert_envelope(&dispatch(&svc, &req));
    }

    /// A restore document is a user-selected file: garbage must be refused
    /// (or accepted on purpose), never panic.
    #[test]
    fn restore_json_never_panics(text in any::<String>()) {
        let svc = Service::open_in_memory().unwrap();
        let req = serde_json::json!({
            "method": "restore_json",
            "params": { "text": text },
        })
        .to_string();
        assert_envelope(&dispatch(&svc, &req));
    }

    /// Feed text is network content: hostile ICS through the real pipeline
    /// must answer, not panic.
    #[test]
    fn sync_feed_never_panics(ics in any::<String>()) {
        let svc = Service::open_in_memory().unwrap();
        let req = serde_json::json!({
            "method": "sync_feed",
            "params": {
                "label": "Fuzz",
                "kind": "url",
                "source": "https://fuzz.invalid/feed.ics",
                "ics_text": ics,
            },
        })
        .to_string();
        assert_envelope(&dispatch(&svc, &req));
    }
}
