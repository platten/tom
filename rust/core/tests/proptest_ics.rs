//! Property tests over the ICS parser — the untrusted feed boundary.
//!
//! `fuzz/fuzz_targets/parse_ics.rs` explores the same ground coverage-
//! guided on nightly; this file keeps the properties in the stable
//! `cargo test` loop, and a shrunk case from the fuzzer lands here as a
//! regression test.

use proptest::prelude::*;
use tom_core::service::parse_ics;

proptest! {
    /// Garbage in: the parser must answer — `Err` is fine, a panic is not.
    #[test]
    fn parse_ics_never_panics(data in proptest::collection::vec(any::<u8>(), 0..10_000)) {
        let text = String::from_utf8_lossy(&data);
        let _ = parse_ics(&text);
    }

    /// Events come back sorted by start (ties by uid), whatever the input.
    #[test]
    fn parse_ics_returns_sorted_events(data in proptest::collection::vec(any::<u8>(), 0..10_000)) {
        let text = String::from_utf8_lossy(&data);
        if let Ok(events) = parse_ics(&text) {
            let sorted = events
                .windows(2)
                .all(|w| (w[0].start_at, w[0].uid.clone()) <= (w[1].start_at, w[1].uid.clone()));
            prop_assert!(sorted, "events not sorted by (start, uid)");
        }
    }
}
