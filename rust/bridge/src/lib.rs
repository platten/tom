//! TOM bridge — the flutter_rust_bridge surface over `tom_core`.
//!
//! Keeps the FFI concerns here so `tom-core` stays testable with plain
//! `cargo test`. Everything the Flutter app can touch lives under `api`.

// The `frb` macro machinery tests a `frb_expand` cfg that only exists inside
// frb's own macro-expansion harness.
#![allow(unexpected_cfgs)]

pub mod api;

mod frb_generated;
