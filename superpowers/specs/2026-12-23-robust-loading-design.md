# Robust loading: per-save backup, auto-restore, SQLite→Nitrite migration

## Intent

Launch failure showed only "TOM could not open its database". The old SQLite `tom.db` and new Nitrite `nitrite/` store coexisted with no migration, no automatic backup, and no recovery path.

## Goals

1. Every mutating write exports a JSON backup; keep latest 2, delete older.
2. On load failure, attempt restore from latest backup before showing error screen.
3. On every `open_file`, if `tom.db` exists beside `nitrite/`, migrate SQLite → Nitrite automatically, then delete `tom.db` (and `-wal`/`-shm`) only after verified import.
4. Cannot-load screen offers: Retry from backup, Initialize new database, Import backup… (NSOpenPanel, restore with migration).
5. Fix all 40 Swift unit test failures (Rust `fields` vs Swift `rosesMd` drift) and run full XCUITest suite.

## Non-goals

- Schema migration beyond SQLite→Nitrite and existing JSON restore legacy shapes.
- Changing backup format version (stays 1; restore already handles `fields` and legacy `*_md`).
- Preserving `tom.db` after successful migration.

## Approaches

A. **Core-owned auto-backup + recovery in `Service::open_file`** (chosen). Backup and migration happen in Rust, closest to store. Swift only presents recovery screen when core reports unrecoverable.
B. **Swift-owned backup in `AppModel`**. Duplicates write detection across dozens of service calls; misses direct service uses in tests.
C. **Backup only on launch**. Cheaper, but loses last session's saves if store corrupts mid-session.

A wins: single owner, testable in Rust, idempotent.

## Design

### Backup on every write

- `Service` wraps mutating methods via internal helper `backup_after_write()` that calls `export_json()` and writes `backups/auto-<timestamp>.json` (UTC, sortable). Keep latest 2 by filename sort; delete older `auto-*.json` only. `before-restore.json` untouched.
- Backup failure is non-fatal: write failure logs via `TomError::Io` but does not fail the mutation (data already saved). Use `let _ =` with comment.
- In-memory services skip backup (no directory).
- Mutations covered: create/update/delete person, set archived, set series, create/update/delete meeting, create/complete/carry/reopen/pin/edit item, create/update/delete event, move/skip occurrence, set feed, set settings, sync feed, restore. Simplest: backup at end of each public mutating method in `service/mod.rs` after successful repo call. No central macro (Rust 2024, keep explicit).

### Load + restore

- `Service::open_file(path)`:
  1. Try `Store::open_file(path)`. If fails, try latest `backups/auto-*.json` (or `before-restore.json` fallback): if exists, open a fresh store at a temp sibling, `restore_json(text)`, then move? Simpler: if primary open fails, attempt restore into a fresh store opened at same path after removing corrupted `nitrite/`? Risky. Alternative: keep `nitrite/` intact, open a staging store at `backups/recovery-<ts>/nitrite`, restore, verify counts, then swap directories atomically via rename. If restore fails, return original error.
  2. After successful open, run SQLite migration (below) if `tom.db` exists.
- Migration runs **after** Nitrite open succeeds, per user request ("migration after loading").

### SQLite→Nitrite migration

- New module `rust/core/src/repository/sqlite_import.rs` using `rusqlite` (already a workspace dep, unused after Nitrite move).
- On `open_file`: if parent dir contains `tom.db` file, open read-only SQLite, run migrations to latest (embed `migrations/*.sql`), read all tables, convert to domain rows (meetings: `*_md` → default four-field snapshot; people: `series_time`; items: `comment`; feeds: `last_sync_at` only; events: override columns → effective values? Keep base columns; overrides stored as separate fields in Nitrite doc? Check calendar repo doc shape first — import must produce docs the repo reads).
- Write into Nitrite via `restore::apply`-style transaction (reuse `Backup` construction). Idempotency: skip if Nitrite `meta` has `sqlite_imported` marker OR if Nitrite already has rows and `tom.db` mtime older than nitrite? Safer: only import into an empty Nitrite (all counts zero); if Nitrite non-empty, skip and leave `tom.db`. After successful import + verification (counts match), delete `tom.db`, `tom.db-wal`, `tom.db-shm`. Marker prevents re-import if deletion fails.
- Import failure: leave `tom.db`, return error? No — migration is best-effort after successful Nitrite open; log? Core has no logger. Return error only if import partially wrote? Use transaction so failure rolls back. On failure, keep `tom.db` and proceed with existing Nitrite (user can retry next launch). Document this.
- Test: build SQLite file via rusqlite migrations in test, open Nitrite store, assert rows, assert `tom.db` deleted, assert second open is no-op.

### Cannot-load screen

- `TomApp.init` failure: keep `model = nil`, but store `loadError` + `storePath` in a `@State`/`@Binding` holder. Better: `AppModel` creation moves to a `LoadState` enum in `TomApp`: `.loaded(AppModel)`, `.failed(String, URL)`.
- Screen shows error text + three buttons:
  - **Retry from backup**: calls new bridge method `restore_latest_backup` (core: finds latest auto backup, restores into fresh store, swaps). On success, rebuild `AppModel` and show root.
  - **Initialize new database**: confirms (alert), deletes `nitrite/` tree, opens fresh empty store, rebuilds.
  - **Import backup…**: `NSOpenPanel`, read JSON, `check_restore_json`, confirm, `restore_json` into fresh store. Reuse `TomRootView.runRestoreBackup` logic factored into `DatabaseRecovery` helper.
- Buttons wired via `@State` in `TomApp` body; rebuilding model requires re-running claim/startSchedule — factor `buildModel(bridge:service:)` into a function.
- Accessibility identifiers: `recovery-retry-backup`, `recovery-initialize`, `recovery-import`.

### Swift `fields` fix (unit tests)

- Rust wire now uses `fields: [MeetingField]`; Swift `Meeting`/`MeetingDraft` still use four `*_md` strings. 40 failures are `rosesMd` keyNotFound.
- Fix: add `MeetingField` struct in Swift `Domain.swift`; `Meeting.fields`, `MeetingDraft.fields`; update `AppModel.saveMeeting/recordMeeting` to build fields from `MeetingNotes` using default schema labels (roses/thorns/help_needed/other_notes, email true/true/true/false); update `MeetingView`, `MeetingEditView`, `RecordView`, `ObsidianSync`, `TestSeed` to read/write via helper `Meeting.fieldValue(key:)`.
- Regenerate fixtures with `UPDATE_FIXTURES=1` if wire shape changes (it already changed in Rust; fixtures already show `fields`).
- `restore.rs` already handles legacy `*_md` backup rows; no change.

## Verification

- `cargo test --workspace`
- `cargo build -p tom-bridge && (cd swift && swift test)` — all pass
- XCUITests full run (screen unlocked, ~1h)
- Manual: launch, corrupt `nitrite/`, relaunch → auto-restore; launch with only `tom.db` → migrates and deletes.

## Risks

- Auto-backup on every write adds I/O; acceptable for local 1:1 app (hundreds of rows).
- Directory swap on recovery is destructive if restore verification is weak; verify counts match backup before swap.
