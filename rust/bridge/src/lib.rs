//! TOM bridge — the FFI surface over `tom_core`.
//!
//! Keeps the FFI concerns here so `tom-core` stays testable with plain
//! `cargo test`. Two surfaces live side by side until the Swift migration
//! deletes the Dart one:
//!
//! - `api` — the flutter_rust_bridge surface the Flutter app consumes.
//! - `ffi` — a hand-written JSON-over-C ABI (`tom_open`/`tom_call`/
//!   `tom_free_string`/`tom_close`) the Swift app will consume; see
//!   `include/tom_bridge.h` for the contract.

// The `frb` macro machinery tests a `frb_expand` cfg that only exists inside
// frb's own macro-expansion harness.
#![allow(unexpected_cfgs)]

pub mod api;
pub mod ffi;

mod frb_generated;
