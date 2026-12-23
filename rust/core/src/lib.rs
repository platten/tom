//! TOM core — domain, persistence, and business logic for the 1:1 meeting recorder.
//!
//! This crate has no FFI dependencies: everything here compiles and
//! tests with plain `cargo test`. The thin `tom-bridge` crate (M3) exposes it
//! over a hand-written JSON-over-C ABI.

pub mod db;
pub mod domain;
pub mod error;
pub mod repository;
pub mod schema;
pub mod service;

pub use error::{Result, TomError};
