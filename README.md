# TOM

A local-first 1:1 meeting recorder: people, cadences, meetings, action
items, calendar feeds, full-text search. SQLite in, Flutter out.

## Layout

- `rust/core/` — `tom-core`: domain types, SQLite repository (+FTS5 search),
  service layer. Plain `cargo test`, no FFI concerns.
- `rust/bridge/` — `tom-bridge`: flutter_rust_bridge surface. `Tom` is an
  opaque handle around `tom_core::Service`; every method is sync (local
  SQLite transactions). Crossed types are *mirrored* in
  `rust/bridge/src/api/mirrors.rs` — when you change a wire type there,
  update its dummy there too; generated static checks turn drift into a
  compile error.
- `app/` — Flutter app: due list, people, add-person, per-person screen
  (open items with complete/carry/pin, recent meetings), a record-a-1:1
  screen that logs the meeting plus its new action items, and full-text
  search with highlighted snippets.

## Dates

Date-only values (`NaiveDate` ↔ `DateTime`) travel as UTC-midnight
microseconds. Build them in Dart with `DateTime.utc(y, m, d)`; received ones
equal `DateTime.utc(...)` exactly.

## Dev loop

All commands from the repo root. Toolchain pins: flutter_rust_bridge
**2.13.0** everywhere (codegen binary, Rust runtime dep, Dart package).

```sh
cargo test --workspace                        # core logic, no Flutter needed
flutter_rust_bridge_codegen generate          # see note below
cargo build -p tom-bridge                     # debug dylib the tests dlopen
(cd app && flutter test && flutter analyze)
```

The generated glue (`rust/bridge/src/frb_generated.rs`,
`app/lib/src/rust/`) is gitignored. On a fresh clone run
`flutter_rust_bridge_codegen generate` **before** `cargo build` — the bridge
crate does not compile without it.

## Running the macOS app

`flutter run -d macos` builds a bundle, but nothing copies the Rust dylib
into it yet, so the default loader must find it on disk. Codegen hardcodes
`../rust/bridge/target/release/` (relative to `app/`), ignoring that this
workspace emits to `target/` — so either build release and symlink once:

```sh
cargo build -p tom-bridge --release
mkdir -p rust/bridge/target \
  && ln -sfn ../../../target/release rust/bridge/target/release
(cd app && flutter run -d macos)
```

or point the loader explicitly at any built directory:

```sh
(cd app && FRB_DART_LOAD_EXTERNAL_LIBRARY_NATIVE_LIB_DIR=$PWD/../target/debug \
  flutter run -d macos)
```

Follow-up (production path): add an Xcode *Run Script* phase to
`app/macos/Runner.xcodeproj` that runs `cargo build -p tom-bridge --release`
and copies `libtom_bridge.dylib` into the bundle's Frameworks, so packaged
apps are self-contained.
