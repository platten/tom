//! TOM bridge — the FFI surface over `tom_core`.
//!
//! Keeps the FFI concerns here so `tom-core` stays testable with plain
//! `cargo test`. The one surface is `ffi` — a hand-written JSON-over-C ABI
//! (`tom_open`/`tom_call`/`tom_free_string`/`tom_close`) the Swift app
//! consumes; see `include/tom_bridge.h` for the contract.

pub mod ffi;
