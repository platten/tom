//! TOM core — domain, persistence, and business logic for the 1:1 meeting recorder.
//!
//! This crate has no Flutter or FFI dependencies: everything here compiles and
//! tests with plain `cargo test`. The thin `tom-bridge` crate (M3) exposes it
//! over flutter_rust_bridge.

pub mod db;
pub mod domain;
pub mod error;
pub mod repository;
pub mod service;

pub use error::{Result, TomError};
