# Robust Loading Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Auto-backup on every write (keep 2), auto-restore on load failure, SQLite→Nitrite migration on every open, recovery screen, and all Swift unit tests green.

**Architecture:** Core-owned: `Service` writes `backups/auto-*.json` after mutations; `Service::open_file` tries primary, then staging restore from latest backup, then SQLite import after successful open. Swift `Meeting`/`MeetingDraft` switch from four `*_md` strings to `fields: [MeetingField]` matching Rust wire.

**Tech Stack:** Rust 2024, Nitrite/Fjall, rusqlite, Swift 6, SwiftUI.

**Spec:** `superpowers/specs/2026-12-23-robust-loading-design.md`

## Global Constraints

- Backup format stays version 1; keep latest 2 `auto-*.json`, never delete `before-restore.json`.
- Backup write failure never fails the mutation.
- `tom.db` deleted only after verified SQLite import; migration is no-op when Nitrite non-empty.
- Cannot-load screen: Retry from backup, Initialize new database, Import backup…

## Review Focus

- Backup prune must not delete `before-restore.json` or user exports.
- Recovery swap must verify counts before replacing live `nitrite/`.
- SQLite import with non-empty Nitrite must leave `tom.db` untouched.
- Swift `fields` helper must map legacy keys `roses/thorns/help_needed/other_notes` correctly.

---

### Task 1: Auto-backup on every write

**Files:**
- Modify: `rust/core/src/service/mod.rs`
- Test: `rust/core/src/service/mod.rs` tests

**Interfaces:**
- Produces: `fn backup_after_write(&self)` (private), `fn latest_auto_backup(&self) -> Option<PathBuf>` (pub(crate)).

- [ ] **Step 1: Write failing test** `auto_backup_writes_and_keeps_latest_two`: open file store in tempdir, create person, assert `backups/auto-*.json` exists and parses, create second person, assert count ≤ 2 after 3 writes.
- [ ] **Step 2: Run** `cargo test -p tom-core auto_backup` → FAIL.
- [ ] **Step 3:** Implement `backup_after_write`: if `self.path` is None, return. `let Ok(text) = self.export_json() else { return }`. Write `backups/auto-<UTC %Y%m%dT%H%M%S%.3f>.json` via tmp+rename. Prune sorted `auto-*.json` to latest 2.
- [ ] **Step 4:** Call `backup_after_write()` at end of every public mutating method in `service/mod.rs` (create/update/delete person, set archived/series, create/update/delete meeting, item ops, event ops, skip/move, set feed/settings, sync_feed, restore_json). No-op on error return paths.
- [ ] **Step 5:** Run `cargo test -p tom-core` → PASS.

### Task 2: SQLite→Nitrite migration

**Files:**
- Create: `rust/core/src/repository/sqlite_import.rs`
- Modify: `rust/core/src/repository/mod.rs` (pub mod), `rust/core/src/service/mod.rs` (call in open_file), `rust/core/src/db.rs` (doc fix)

**Interfaces:**
- Produces: `pub fn import_sqlite_if_present(store: &Store, parent: &Path) -> Result<bool>` — returns true if imported.

- [ ] **Step 1: Write failing test** `sqlite_import_moves_rows_and_deletes_tom_db`: build SQLite via `rusqlite` + embedded migrations in tempdir, insert 1 person + 1 meeting with `*_md`, open Nitrite store at `dir/nitrite`, call import, assert counts, assert `tom.db` gone, assert second call returns false.
- [ ] **Step 2: Run** → FAIL (module missing).
- [ ] **Step 3:** Implement: open `tom.db` read-only, apply migrations to latest (include_str! migrations), read tables into `restore::Backup` equivalent, write via `restore::apply` transaction. Meetings `*_md` → default four-field snapshot. Guard: if any Nitrite collection non-empty, return Ok(false) without touching `tom.db`. On success, delete `tom.db*` files.
- [ ] **Step 4:** Wire into `Service::open_file` after `Store::open_file` succeeds; on import error, ignore (keep `tom.db`, proceed).
- [ ] **Step 5:** Run `cargo test -p tom-core sqlite_import` → PASS.

### Task 3: Auto-restore on load failure

**Files:**
- Modify: `rust/core/src/service/mod.rs`
- Test: `rust/core/src/service/mod.rs`

**Interfaces:**
- Produces: `pub fn restore_latest_backup(path: &Path) -> Result<Self>` — staging restore + swap.

- [ ] **Step 1: Write failing test** `open_file_restores_from_latest_auto_backup_when_primary_fails`: create file store, create person (auto-backup), corrupt `nitrite/` (remove keyspaces), call `Service::open_file`, assert person restored.
- [ ] **Step 2: Run** → FAIL.
- [ ] **Step 3:** Implement `open_file_with_recovery`: try `Store::open_file`; on Err, find latest `auto-*.json` (fallback `before-restore.json`), open staging store at `backups/recovery-<ts>/nitrite`, `restore_json`, verify `current_counts` matches preview, close staging, rename live `nitrite/` → `nitrite.corrupt-<ts>` then staging → `nitrite/`, return Service. On any failure return original error.
- [ ] **Step 4:** `Service::open_file` delegates to recovery version.
- [ ] **Step 5:** Run test → PASS.

### Task 4: Bridge recovery methods

**Files:**
- Modify: `rust/bridge/src/ffi/dispatch.rs`, `swift/Sources/TomKit/TomService.swift`

**Interfaces:**
- Produces: wire `restore_latest_backup { path }`, `initialize_new_database { path }` (deletes nitrite/, opens fresh).

- [ ] **Step 1:** Add dispatch variants calling Task 3 helpers; regenerate fixtures if needed.
- [ ] **Step 2:** Add Swift `restoreLatestBackup(path:)`, `initializeNewDatabase(path:)` wrappers.
- [ ] **Step 3:** `cargo test -p tom-bridge` → PASS.

### Task 5: Swift fields migration (fix 40 tests)

**Files:**
- Modify: `swift/Sources/TomKit/Domain.swift`, `AppModel.swift`, `TestSeed.swift`, `ObsidianSync.swift`, `swift/Sources/TomKitUI/MeetingView.swift`, `MeetingEditView.swift`, `RecordView.swift`, `swift/Tests/TomKitTests/*`

**Interfaces:**
- Produces: `struct MeetingField: Codable { key, label, email, value }`; `Meeting.fields`, `MeetingDraft.fields`; helper `func fieldValue(_ key: String) -> String`.

- [ ] **Step 1:** Run `cargo build -p tom-bridge && (cd swift && swift test)` → record 40 failures (baseline).
- [ ] **Step 2:** Migrate Domain + AppModel + views + ObsidianSync + TestSeed to `fields`. Build fields from `MeetingNotes` with default labels/email flags.
- [ ] **Step 3:** Update all Swift tests referencing `rosesMd` etc. to use `fields` helper.
- [ ] **Step 4:** Regenerate fixtures `UPDATE_FIXTURES=1 cargo test -p tom-bridge`.
- [ ] **Step 5:** `swift test` → 0 failures.

### Task 6: Recovery screen

**Files:**
- Modify: `app/macos/Runner/TomApp.swift`, `swift/Sources/TomKit/Support.swift`, `swift/Sources/TomKitUI/TomRootView.swift` (factor restore panel), `swift/Sources/TomKitUI/TomIdentifiers.swift`

**Interfaces:**
- Produces: `LoadState` enum, `DatabaseRecoveryView` with `recovery-retry-backup`, `recovery-initialize`, `recovery-import`.

- [ ] **Step 1:** Refactor `TomApp.init` into `buildModel()` returning `Result<AppModel, LoadFailure>` where `LoadFailure { message, storeDirectory: URL }`.
- [ ] **Step 2:** Body shows `DatabaseRecoveryView` when failed; retry calls `restoreLatestBackup`, initialize confirms then `initializeNewDatabase`, import uses `NSOpenPanel` + `checkRestoreJson` + `restoreJson` into fresh store.
- [ ] **Step 3:** Build `xcodebuild Debug` → BUILD SUCCEEDED.
- [ ] **Step 4:** Manual launch with corrupted `nitrite/` → recovery screen; Retry restores.

### Task 7: Verify + XCUITests

- [ ] **Step 1:** `./tool/dev.sh` → all green.
- [ ] **Step 2:** Run full `RunnerUITests` (~1h, screen unlocked). Fix failures.
- [ ] **Step 3:** Update `DESIGN.md` with backup/migration/recovery rules.
