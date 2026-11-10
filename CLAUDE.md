# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this is

TOM: a local-first 1:1 meeting recorder (people, cadences, meetings, action items, calendar feeds, FTS5 search). Rust core over SQLite; a Flutter macOS app is the live UI, and a native Swift app is being built to replace it (in progress, uncommitted).

**README.md is the load-bearing design document.** It records the *why* behind feed refresh scheduling, menus/keys, restore/undo semantics, signing, and the sandbox layout, in deliberate detail. Read the relevant section before changing an area it covers, and update it when behavior it documents changes — the commit style ("...and write it down") reflects that.

## Commands

All commands from the repo root unless noted. Toolchain pins: flutter_rust_bridge **2.13.0** everywhere (codegen binary on PATH, Rust dep, Dart package). Rust is edition 2024 on stable.

```sh
./tool/dev.sh                             # the whole loop, in the one order that works
```

Pieces, in that order:

```sh
flutter_rust_bridge_codegen generate      # REQUIRED before any cargo build on a fresh clone:
                                          # the glue it writes is gitignored and the bridge
                                          # crate does not compile without it
cargo test --workspace                    # tom-core + tom-bridge (ffi tests call the extern
                                          # "C" fns directly from Rust — no dylib needed)
cargo test -p tom-core due                # one test by name filter
cargo build -p tom-bridge                 # debug dylib that the Dart and Swift tests dlopen
(cd app && flutter test && flutter analyze)
(cd app && flutter test test/due_list_test.dart)   # one Flutter test (cwd must be app/)
(cd swift && swift test)                  # TomKit — needs `cargo build -p tom-bridge` first;
                                          # NOT part of dev.sh (migration is mid-flight)
(cd swift && swift test --filter TestName)
```

Flutter flow tests open `../target/debug/libtom_bridge.dylib`, so `cargo build -p tom-bridge` must have run (at the workspace root) before `flutter test` / `swift test`.

macOS builds on this machine need Xcode active (Command Line Tools are otherwise the active developer dir and `xcodebuild` refuses): `sudo xcode-select -s /Applications/Xcode.app/Contents/Developer` plus license accepted, or prefix with `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`.

```sh
(cd app && flutter run -d macos)          # Runner's "Embed Rust bridge" phase runs the cargo
                                          # release build and embeds the dylib itself
./tool/release-macos.sh                   # build + icon regen + embed check + sign/verify
./tool/sign-macos.sh status               # signing state (two modes: ad-hoc check vs real ID)
./tool/notarize-macos.sh ; ./tool/distribute-macos.sh
```

Signing config: `tool/signing.env` (gitignored; `signing.example.env` is the template). Env beats file; `TOM_DRY_RUN=1` prints instead of running.

## Architecture

### rust/core (`tom-core`) — everything that matters, no FFI
- `domain.rs` types, `repository/` thin per-table SQLite access, `db.rs` + embedded `migrations/*.sql` (rusqlite_migration; keep rusqlite pinned to what rusqlite_migration links — one libsqlite3-sys copy).
- `service/mod.rs` is the whole user-facing surface: one `Service` = one `Arc<Mutex<Connection>>` + optional file path. `restore` is deliberately a *private* module so "validated before anything is written" can't be bypassed. Tests use `open_in_memory`; only file-backed databases get the pre-restore `backups/before-restore.json` snapshot.
- Settings live in a key/value table deliberately kept out of the JSON backup; the `last_checked_at` feed stamp (not `last_sync_at`) drives staleness.

### rust/bridge (`tom-bridge`) — two surfaces side by side until the Swift migration deletes the Dart one
- `api/` — flutter_rust_bridge for Flutter. Everything `#[frb(sync)]` by design (local SQLite transactions; blocking the platform thread costs microseconds). Wire types from tom-core must be `#[frb(mirror)]`-duplicated in `api/mirrors.rs` **field-for-field, same names/order/types** — generated static checks make drift a compile error, so when you change a mirrored type, update its dummy.
- `ffi/` — the new hand-written JSON-over-C ABI for Swift: exactly `tom_open`/`tom_call`/`tom_free_string`/`tom_close`, contract in `include/tom_bridge.h`. Rules: no panic crosses C (everything under `catch_unwind`), nothing crosses as a Rust type (handle is a `u64` address, strings are caller-freed CStrings), malformed input returns JSON error envelopes, never crashes.
- Wire conventions (dispatch.rs): request `{"method":"snake_case_name","params":{…}}` — `params` always present, `{}` if empty; response `{"ok":…}` / `{"err":"one sentence for the user"}`; optional *response* fields always serialize, as `null`; enums lowercase strings; dates `"YYYY-MM-DD"`, timestamps ISO-8601 UTC with fractional seconds only when nonzero.
- `rust/bridge/tests/fixtures/*.json` are golden wire fixtures: Rust `dispatch_test` regenerates them with `UPDATE_FIXTURES=1`, Swift tests decode the same bytes. Changing wire shapes = regenerate fixtures; both sides pin them.

### app/ (Flutter — the live app)
- `main.dart` loads the dylib bundle-relative from `Contents/Frameworks` (the frb default loader only applies unbundled).
- Feed HTTP lives on the Dart side (`feed_fetch.dart`) because bridge methods are sync — a blocking Rust call would run on the UI thread; parsing/persistence stay Rust (`sync_feed`). `FeedRefresher.start()` is called only from `main`, never from a widget — that is what keeps widget tests off the network.
- `commands.dart`: the `TomCommand` enum is the single declaration behind both the native macOS menu bar and the `CallbackShortcuts`; never write the pair twice. `TomCommandScope`/`TomCommandLayer` carry claims; screens claim in `initState` and release in `dispose`.
- Native save/open panels are plain `MethodChannel`s (`tom/save_panel`, `tom/open_panel`) implemented in `MainFlutterWindow.swift` — replies are tagged (`saved`/`cancelled`) because a bare nil is indistinguishable from an unimplemented channel.
- Date convention: `NaiveDate` ↔ `DateTime` travels as UTC-midnight microseconds — build with `DateTime.utc(y, m, d)`.

### swift/ (`TomKit`) — in-progress native rewrite, logic only, no views yet
Swift 6 strict concurrency, macOS 26 floor. `Bridge.swift` dlopens `libtom_bridge.dylib` (bundle Frameworks, then workspace `target/debug`); mirrors the JSON wire conventions exactly, verified against the shared fixtures.

### macOS runtime facts
Sandbox stays on: the app's database lives at `~/Library/Containers/com.platen.tom/Data/.tom/tom.db`; un-sandboxed runs (`cargo test`, `flutter test`) use in-memory DBs. User-selected file read-write entitlement is what the panels rely on; network client what URL feeds need. `tool/make_icon.swift` draws the app icon plates — release script regenerates before building.
