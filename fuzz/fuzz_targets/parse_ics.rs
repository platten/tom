//! Fuzz the ICS parser: untrusted calendar text arriving from URL feeds.
//! Oracle: no panic and no abort — an `Err` is a correct answer, a panic is
//! a bug. The in-repo mirror (`rust/core/tests/proptest_ics.rs`) keeps these
//! properties in the stable `cargo test` loop.

#![no_main]

use libfuzzer_sys::fuzz_target;
use tom_core::service::parse_ics;

fuzz_target!(|data: &str| {
    let _ = parse_ics(data);
});
