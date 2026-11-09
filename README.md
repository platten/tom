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
  (open items with complete/carry/pin/edit-text, recently-done items with
  reopen, recent meetings that open an editor to update or delete them, and
  the person's next matched calendar event), a record-a-1:1 screen that logs
  the meeting plus its new action items, full-text search with highlighted
  snippets, and a calendar-feeds screen that syncs pasted ICS text (re-syncs
  update events in place by UID) and lists what is upcoming. URL feeds are
  also fetched from inside the app (`lib/feed_fetch.dart`, `package:http`) —
  fetching lives on the Dart side because every bridge method is synchronous,
  so a blocking request in Rust would run on the UI thread, while parsing and
  persistence stay in `sync_feed`; a stored etag makes re-fetches conditional
  (`If-None-Match` → `304` reported as "up to date"), and "fetch all" runs the
  feeds sequentially and reports one line, since a snack bar per feed would
  queue for seconds. One person form
  (`ui/person_form.dart`) serves both add and edit — the edit draft carries
  the cadence anchor through, because `update_person` overwrites that column.
  People can be archived (with confirmation) from their screen; home keeps a
  collapsed Archived section to reopen someone from. The app bar also exports
  the whole database as one pretty-printed JSON document
  (`Service::export_json` — archived people and done items included), handed
  to a native save panel through a plain `MethodChannel('tom/save_panel')`
  implemented in `MainFlutterWindow.swift` (no plugin dependency); with no
  runner implementing that channel — `flutter test`, other platforms — the
  file lands in the temp directory instead. Replies are tagged
  (`saved`/`cancelled`) because a bare `nil` is indistinguishable from an
  unimplemented channel, and "user cancelled" must not fall through to a
  surprise file.

## Dates

Date-only values (`NaiveDate` ↔ `DateTime`) travel as UTC-midnight
microseconds. Build them in Dart with `DateTime.utc(y, m, d)`; received ones
equal `DateTime.utc(...)` exactly.

## Dev loop

All commands from the repo root. Toolchain pins: flutter_rust_bridge
**2.13.0** everywhere (codegen binary, Rust runtime dep, Dart package).
`./tool/dev.sh` is this whole loop scripted, in the one order that works.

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

The Runner target has an *Embed Rust bridge* Run Script phase (last phase in
`app/macos/Runner.xcodeproj`): it runs the bridge crate's release build,
copies `libtom_bridge.dylib` into the bundle's `Contents/Frameworks`, and
ad-hoc signs it. `main.dart` opens exactly that bundle-relative path (derived
from `Platform.resolvedExecutable`); the default flutter_rust_bridge loader
only applies when running without a bundle — so the bundle is self-contained:

```sh
(cd app && flutter run -d macos)          # cargo runs inside the Xcode build
(cd app && flutter build macos --release) # .app under build/macos/.../Release/
```

Nothing to symlink and no env vars; the cargo step is incremental. The app
and the embedded dylib are signed ad-hoc (`CODE_SIGN_IDENTITY = -`), which is
fine for local runs; notarized distribution would need a real signing
identity.

`./tool/release-macos.sh` wraps that build and checks the result: it
regenerates the icon first (`tool/make_icon.swift` draws the PNG plates
straight into `AppIcon.appiconset`), then asserts every built `.app` embeds
`libtom_bridge.dylib` and passes `codesign --verify`. `MainFlutterWindow`
keeps a 720×560 content minimum and restores the window's size and position
across launches (frame autosave).

Both entitlement files keep `com.apple.security.app-sandbox` on, so the app's
`HOME` is its container and the database lives at
`~/Library/Containers/com.platen.tom/Data/.tom/tom.db` (verified against a
release run). Un-sandboxed runs (`cargo test`, `flutter test`) stay on
in-memory databases; `openDefaultTom` from a plain shell would use
`~/.tom/tom.db`. The same files grant
`com.apple.security.files.user-selected.read-write`, which is what lets the
export save panel write wherever the user chose — the sandbox allows exactly
that URL, no more — and `com.apple.security.network.client`, without which a
URL calendar feed could not be fetched over HTTP.

One-time Xcode setup on this machine: Xcode is installed but Command Line
Tools are the active developer directory, and the license is unsigned —

```sh
sudo xcode-select -s /Applications/Xcode.app/Contents/Developer
sudo xcodebuild -license accept && sudo xcodebuild -runFirstLaunch
```

(or, without touching the system, prefix build commands with
`DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer` — but `xcodebuild`
still refuses to build until the license is accepted).
