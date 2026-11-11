# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this is

TOM: a local-first 1:1 meeting recorder (people, cadences, meetings, action items, calendar feeds, FTS5 search). Rust core over SQLite; the live UI is the native SwiftUI macOS app (`app/macos/Runner` + `swift/Sources/TomKitUI` over the `swift/` TomKit logic core). The Flutter app (`app/`) is pending-removal: it ships nothing and builds nothing, and its Dart suite still runs as the frozen behavioral spec until Stage 2 deletes it.

**README.md is the load-bearing design document.** It records the *why* behind feed refresh scheduling, menus/keys, restore/undo semantics, signing, and the sandbox layout, in deliberate detail. Read the relevant section before changing an area it covers, and update it when behavior it documents changes — the commit style ("...and write it down") reflects that.

## Commands

All commands from the repo root unless noted. Toolchain pins: flutter_rust_bridge **2.13.0** everywhere (codegen binary on PATH, Rust dep, Dart package) — only while the pending-removal Flutter surface compiles; Stage 2 drops them. Rust is edition 2024 on stable.

```sh
./tool/dev.sh                             # the whole loop, in the one order that works:
                                          # codegen, cargo test, debug dylib, swift test,
                                          # flutter test+analyze, xcodebuild Debug build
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
(cd swift && swift test)                  # TomKit + its load-bearing suite; needs the debug
                                          # dylib built first; part of dev.sh now
(cd swift && swift test --filter TestName)
(cd app && flutter test && flutter analyze)        # the Dart spec suite — still runs, still
                                                   # must stay green; no Flutter app builds
(cd app && flutter test test/due_list_test.dart)   # one Flutter test (cwd must be app/)
```

Flutter flow tests and Swift tests open `../target/debug/libtom_bridge.dylib` (or the bundle path when one exists), so `cargo build -p tom-bridge` must have run (at the workspace root) before `flutter test` / `swift test`.

macOS builds on this machine need Xcode active (Command Line Tools are otherwise the active developer dir and `xcodebuild` refuses): `sudo xcode-select -s /Applications/Xcode.app/Contents/Developer` plus license accepted, or prefix with `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`.

```sh
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
  xcodebuild -project app/macos/Runner.xcodeproj -scheme Runner \
  -configuration Debug -derivedDataPath app/build/macos build
                                          # the native app; Runner's "Embed Rust bridge"
                                          # phase runs the cargo release build and embeds
                                          # the dylib itself — nothing Flutter is asked to
                                          # build anywhere in this project
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
  xcodebuild -project app/macos/Runner.xcodeproj -scheme Runner \
  -destination 'platform=macOS' test -only-testing:RunnerUITests
                                          # the XCUITest flow suite (app/macos/RunnerUITests):
                                          # ~35 min, screen must be unlocked, one run at a
                                          # time, and never while another xcodebuild/swift/
                                          # flutter run is alive
./tool/release-macos.sh                   # Release build + icon regen + embed check + hook-
                                          # absence proof + sign/verify
./tool/sign-macos.sh status               # signing state (two modes: ad-hoc check vs real ID)
./tool/notarize-macos.sh ; ./tool/distribute-macos.sh
```

Signing config: `tool/signing.env` (gitignored; `signing.example.env` is the template). Env beats file; `TOM_DRY_RUN=1` prints instead of running.

## Architecture

### rust/core (`tom-core`) — everything that matters, no FFI
- `domain.rs` types, `repository/` thin per-table SQLite access, `db.rs` + embedded `migrations/*.sql` (rusqlite_migration; keep rusqlite pinned to what rusqlite_migration links — one libsqlite3-sys copy).
- `service/mod.rs` is the whole user-facing surface: one `Service` = one `Arc<Mutex<Connection>>` + optional file path. `restore` is deliberately a *private* module so "validated before anything is written" can't be bypassed. Tests use `open_in_memory`; only file-backed databases get the pre-restore `backups/before-restore.json` snapshot.
- Settings live in a key/value table deliberately kept out of the JSON backup; the `last_checked_at` feed stamp (not `last_sync_at`) drives staleness.

### rust/bridge (`tom-bridge`) — two surfaces side by side until Stage 2 deletes the Dart one
- `api/` — flutter_rust_bridge for the pending-removal Flutter app. Everything `#[frb(sync)]` by design (local SQLite transactions; blocking the platform thread costs microseconds). Wire types from tom-core must be `#[frb(mirror)]`-duplicated in `api/mirrors.rs` **field-for-field, same names/order/types** — generated static checks make drift a compile error, so when you change a mirrored type, update its dummy.
- `ffi/` — the hand-written JSON-over-C ABI the native app speaks: exactly `tom_open`/`tom_call`/`tom_free_string`/`tom_close`, contract in `include/tom_bridge.h`. Rules: no panic crosses C (everything under `catch_unwind`), nothing crosses as a Rust type (handle is a `u64` address, strings are caller-freed CStrings), malformed input returns JSON error envelopes, never crashes.
- Wire conventions (dispatch.rs): request `{"method":"snake_case_name","params":{…}}` — `params` always present, `{}` if empty; response `{"ok":…}` / `{"err":"one sentence for the user"}`; optional *response* fields always serialize, as `null`; enums lowercase strings; dates `"YYYY-MM-DD"`, timestamps ISO-8601 UTC with fractional seconds only when nonzero.
- `rust/bridge/tests/fixtures/*.json` are golden wire fixtures: Rust `dispatch_test` regenerates them with `UPDATE_FIXTURES=1`, Swift tests decode the same bytes. Changing wire shapes = regenerate fixtures; both sides pin them.

### swift/ — TomKit (logic) + TomKitUI (views); the live app's body
Swift 6 strict concurrency, macOS 26 floor. `Bridge.swift` dlopens `libtom_bridge.dylib` (bundle Frameworks, then workspace `target/debug`); mirrors the JSON wire conventions exactly, verified against the shared fixtures.
- `Sources/TomKit` — views-free logic: `TomService` (wire-typed calls), `AppModel` (the one lifetime object: service + router + feed schedule + report stack; `startSchedule()` is called only from the shell's launch, never from a view — the rule that keeps launched behavior out of every view test), `FeedFetcher`/`FeedRefresher`/`FeedScheduler` (injectable clock), `CommandRouter` (the `TomCommand` enum — one declaration behind menu and chords; last-claim-wins, `invoke` deliberately ignores availability), `ReportQueue` (transient reports stack in publish order, stay until dismissed, the stack keeps its newest four), `Navigation` (`TomSection`), `Snippet`, `Support`, `TestHooks`/`TestSeed`/`TestFeedServer` (all `#if DEBUG`).
- `Sources/TomKitUI` — the SwiftUI views: `TomRootView` (split view, owns the save/open panels outright — plain `NSSavePanel`/`NSOpenPanel`, no channel), destination views, `ReportBanners`, `SnippetText`, `TomIdentifiers` (accessibility ids every UI test aims at).

### app/macos — Runner = TomApp.swift only
`TomApp.swift` opens the database at launch (production path; the debug `TestHooks` env seams redirect it for XCUITest launches), claims the shell's floor commands, starts the schedule last, and declares the menu bar from `TomCommand` — never rewritten. Window id `tom-main`, 720×560 content minimum. `RunnerUITests/` is the XCUITest flow suite (`TomAppSession.swift` is its harness): the suite launches the app with `TOM_TEST_*` env hooks (scratch DB, in-app canned feed server — the runner itself cannot bind a port), and drives it through typed keys, default-action buttons and menu leaves, because **no synthesized mouse event reaches window contents on this machine**. The hooks are `#if DEBUG`-only and `release-macos.sh` refuses any release bundle whose binaries name a `TOM_TEST_*` key.
Orphan note: `Runner/AppDelegate.swift`, `MainFlutterWindow.swift` and `Base.lproj/MainMenu.xib` sit on disk unreferenced by the pbxproj — Flutter fossils that die with Stage 2.

### app/ (Flutter — pending removal)
The live UI no longer lives here; nothing builds it into a bundle. Its Dart suite is still the behavioral spec for Stage 1 and must stay green; it must never be edited to match a ported bug. `FeedRefresher.start()`'s Dart-side rule, `commands.dart`, and the MethodChannel panels are the shape this stack replaces, not the shape in use.

### macOS runtime facts
Sandbox stays on: the app's database lives at `~/Library/Containers/com.platen.tom/Data/.tom/tom.db`; un-sandboxed runs (`cargo test`, `flutter test`, `swift test`) use in-memory DBs or hook-redirected temp dirs. User-selected file read-write entitlement is what the panels rely on; network client what URL feeds need (plus network server in the *debug* profile only, for the in-app test feed server). `tool/make_icon.swift` draws the app icon plates — release script regenerates before building.
