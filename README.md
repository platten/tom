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
  queue for seconds — and past a feed that fails, rather than aborting there and
  leaving the rest stale. Fetching is scheduled, not only button-driven
  (`lib/feed_refresh.dart`): a pass runs shortly after launch, then once per
  chosen interval, and again on resume from sleep, so a machine that slept
  through the interval does not wait another whole interval for it.
  `FeedRefresher.start()` is called from `main` and never from a widget — that
  is what keeps every widget test off the network, since a timer started inside
  a fake-async zone would fetch for real.
  Each feed carries two stamps: `last_sync_at`, written only when content
  actually imported, and `last_checked_at`, written after every attempt — a 200,
  a 304 and a 500 alike. Staleness reads the *check* stamp, which is the only
  way a server that has answered 304 for a month stops being refetched on every
  pass (migration `0002_feed_check.sql` backfills it from the sync stamp, so
  upgrading does not fetch every feed at once; the backup format does not carry
  it, so a restored feed re-fetches). Failures are in memory only and surface as
  a persistent card on home naming the feed — not a snack bar somebody already
  missed — and clear themselves when a later attempt succeeds. How often that
  happens is chosen on the feeds screen: one app-wide interval — 15 minutes to a
  day, or never — rather than a per-feed one, since a feed checked more often
  than the others is not a thing a 1:1 calendar needs. It lives in a `settings`
  key/value table (migration `0003_settings.sql`) kept deliberately out of the
  JSON backup, so restoring someone else's data leaves this machine's choice
  alone, and switching it to never stops the ticks without disabling the fetch
  buttons. One person form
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
  surprise file. That document is also what `restore_json` reads back
  (`service/restore.rs`); because a restore *replaces* every row — a row the
  file does not mention is a row the user had deleted — it is two service
  calls with the user between them: `check_restore_json` previews the file's
  counts without writing a byte, `current_counts` reports what is live now,
  and the dialog in `ui/restore_backup.dart` puts the two side by side before
  the write, which is one transaction, search indexes rebuilt inside it. Rows
  land back at their original ids, so exporting a restored database gives the
  same document bar its stamp. A file of another version, one that leaves a
  table out, duplicates an id or refers to a row it does not contain is
  refused before the dialog appears rather than half-restored. The picker is a
  second tagged channel (`tom/open_panel`, an `NSOpenPanel` restricted to
  `.json`); unlike the save panel it has no temp-directory fallback, since
  with no panel there is no file to read. A restore also no longer needs the
  user to have remembered to export: before it replaces anything it writes the
  current database to `backups/before-restore.json` beside it
  (`Service::snapshot`, through the same `export_json`) — to a `.tmp` name first,
  renamed into place, so that file either is the whole copy or is not there at
  all, since a truncated one wearing that name would read as a backup and restore
  as an error *after* the real data was gone. The order is parse, snapshot, apply:
  a file that cannot restore costs no copy, and a copy that cannot be written
  stops the restore rather than letting it run unprotected. An in-memory database
  has no folder to write into and reports no copy. Home shows an "Undo the last
  restore" card whenever that file exists (`restore_backup_path`, one `stat`,
  re-read on every refresh), and tapping it restores the copy through the same
  two-call confirmation — so the undo is an ordinary restore, writes its own copy
  of what *it* replaced, and stays undoable itself. One copy deep, and the next
  restore replaces it; the export the user made themselves is the copy that will
  not be replaced, which is what the confirmation tells them.

## Menus & keys

macOS wants a menu bar, and a menu bar is where a user looks for the keys they do
not know yet — so every command reachable from the keyboard is a menu item too,
and both halves read one declaration: the `TomCommand` enum in
`lib/commands.dart` carries the label, the tooltip and the chord, and is
serialized into the native `PlatformMenuBar` (`Menu.setMenus` over
`SystemChannels.menu`) *and* handed to the `CallbackShortcuts` bindings that
answer the same keys wherever there is no native menu — other platforms, and
every widget test. Writing them out twice is how a menu ends up lying about the
keys it answers.

| Key      | Command               | Menu |
| -------- | --------------------- | ---- |
| `⌘N`     | New Person…           | File |
| `⌘E`     | Export Backup…        | File |
| `⌘O`     | Restore from Backup…  | File |
| —        | Undo Last Restore     | File |
| `⌘F`     | Search…               | View |
| `⌘⇧F`    | Calendar Feeds…       | View |
| `⌘R`     | Refresh Feeds Now     | View |

Undo Last Restore has no key on purpose: ⌘Z belongs to the text being edited, and
replacing the whole database is not what a person means by it, so it is offered
greyed out when there is nothing to undo rather than bound to a letter nobody
would guess. The five menus are TOM, File, Edit, View and Window — the first and
last of those are the system's own (About, Services, Hide, Quit; Minimize, Zoom,
Bring All to Front, asked for by type, since that is the only way to get the real
Services menu and a ⌘Q that works), and there is no Help menu: a Help menu is a
search field over the app's help book, and there is no help book. The Window menu
carries no list of open windows, because there is one window and it restores its
own frame across launches.

The Edit menu is the one place TOM's menu reaches into Flutter rather than out to
App Kit: it is Undo, Redo, Cut, Copy, Paste and Select All pointed at Flutter's
own text intents, because App Kit matches a menu item's key equivalent *before*
the key reaches the Flutter view, so the moment those items exist they are the
ones answering ⌘X, ⌘C, ⌘V, ⌘A and ⌘Z — drawn without a handler they would take
those keys away from the field being edited. Nothing else is offered (Find,
Spelling, Substitutions, Speech): those act on responder selectors, and behind a
Flutter view there is no responder implementing them — and they are not on screen
to be inert anyway, because the whole nib menu bar is replaced. What does appear
under the six is a tail App Kit adds to that menu itself — Writing Tools, AutoFill,
Start Dictation… and Emoji & Symbols, the same set a stock Edit menu shows, and
ones that reach the field through the text input context rather than through the
responder chain, so they work here. See `_editMenu` in `lib/commands.dart`.

Who answers is separate from what the commands are, because a menu bar is not a
widget tree: it is one flat description handed over whenever it changes, so a
screen cannot own its items the way it owns its buttons. `TomCommandScope` is that
description's source — one per run, made in `main`, never disposed, since a scope
nobody holds would leave every item in the bar dead. `TomCommandLayer` sits above
`MaterialApp`, provides it below, and rebuilds the description on every change.
Screens *claim* the commands they can answer better than the screen underneath
(`ui/search_screen.dart`, `ui/feeds_screen.dart`); claims stack, the last one
answers, and `dispose` hands the command back. That is what makes ⌘F one command
with one effect however often it is pressed — on the search screen it moves the
caret into its own field instead of pushing a second search screen on top of the
first — and the same for ⌘⇧F and ⌘R once the feeds screen is open. Screens read
the scope with `TomCommandLayer.maybeOf`, which reads the inherited widget
*without* registering a dependency: claiming happens in `initState`, where
registering one is an assertion, and there is nothing to be notified of anyway.

Only Undo Last Restore is ever greyed out. The other reasons a command cannot run
— a fetch pass already in flight, no URL feed stored — are true for a moment and
false the next, so those say so when they are reached (a snack bar naming the
reason) instead of greying an item that would have been worth pressing a second
later; `TomCommandScope.invoke` therefore ignores availability on purpose, since a
key cannot be greyed and a key that silently does nothing reads as a broken key.

What the bar actually holds was checked against the release bundle rather than
assumed, because a widget test never mounts one (`defaultTargetPlatform` is not
macOS under `flutter test`). `NSMainNibFile = MainMenu` does load a stock bar at
launch — app menu, Edit, View, Window and an empty Help, the template having no
File menu of its own — and the engine then puts its own bar over it: attaching a
debugger to the running app finds five top-level items, TOM, File, Edit, View and
Window — the same count with different contents, the nib's Help gone and File
arrived — and each submenu holds exactly what `tomMenus` declares, separators
included. The application menu comes back as About TOM, Services, Hide TOM ⌘H,
Hide Others, Show All and Quit TOM ⌘Q, and the Window menu holds its three items
and a separator and nothing more: the application's windows-menu ivar is nil, so
App Kit's own window list is never attached to a menu the engine built. Nothing
from the nib survives to be inert, so `Base.lproj/MainMenu.xib` stays untouched —
and it has to stay anyway, since besides that menu it carries the
`MainFlutterWindow` object wired to the app delegate's outlet.

A debugger is how this was seen because the two easier routes are closed on this
machine: `screencapture` is refused, and the accessibility API answers `-1719` for
anything driving another application's menus. One thing looks worse in a dump than
it is: the Edit menu reports two "Start Dictation…" and three "Emoji & Symbols"
rows, and the extras are hidden alternates, which is why the menu draws the
standard single pair.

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

Nothing to symlink and no env vars; the cargo step is incremental. Xcode signs
the app and the embedded dylib ad-hoc (`CODE_SIGN_IDENTITY = -`), which is all
a local run needs; what a *shipped* bundle looks like is decided afterwards by
`tool/sign-macos.sh`, so the Xcode project never has to change when signing
becomes real.

`./tool/release-macos.sh` wraps that build and checks the result: it
regenerates the icon first (`tool/make_icon.swift` draws the PNG plates
straight into `AppIcon.appiconset`), asserts every built `.app` embeds
`libtom_bridge.dylib`, and hands each bundle to `tool/sign-macos.sh` — so a
release build always leaves in shippable shape rather than in whatever Xcode's
ad-hoc signature left it. `MainFlutterWindow` keeps a 720×560 content minimum
and restores the window's size and position across launches (frame autosave).

Both entitlement files keep `com.apple.security.app-sandbox` on, so the app's
`HOME` is its container and the database lives at
`~/Library/Containers/com.platen.tom/Data/.tom/tom.db` (verified against a
release run). Un-sandboxed runs (`cargo test`, `flutter test`) stay on
in-memory databases; `openDefaultTom` from a plain shell would use
`~/.tom/tom.db`. The same files grant
`com.apple.security.files.user-selected.read-write`, which is what lets the
export save panel write wherever the user chose and the restore open panel
read the file picked there — the sandbox allows exactly those URLs, no more —
and `com.apple.security.network.client`, without which a URL calendar feed
could not be fetched over HTTP.

## Signing & notarization

`tool/sign-macos.sh` decides what a finished bundle looks like, and it has two
modes because this machine has no Apple Developer account yet. **Without an
identity** it re-signs nothing — an ad-hoc signature cannot carry the hardened
runtime, because the library validation that comes with it would reject the
ad-hoc dylib the same bundle seals — and instead proves every Mach-O in the
bundle has a signature owner (`Contents/MacOS` by the bundle's seal,
frameworks and top-level dylibs by their own), verifies it, and reports who
signed what plus Gatekeeper's verdict. **With one** it re-signs every nested
binary innermost first, switches the hardened runtime on, takes a secure
timestamp and applies `Release.entitlements` to the bundle — the shape
notarization inspects for — then asserts the configured `TOM_TEAM_ID` came out
the other side.

Configuration is `tool/signing.env` (gitignored; `tool/signing.example.env` is
the template, meant to sit half-filled until an account exists). A variable set
on the command line beats the file, and `TOM_DRY_RUN=1` prints every signing
and network command instead of running it — how the identity path was exercised
here, there being nothing to sign with.

```sh
./tool/sign-macos.sh status    # what is configured, what is still missing
./tool/release-macos.sh        # build, sign or check, verify
./tool/notarize-macos.sh       # submit, wait for Apple, staple the ticket
./tool/distribute-macos.sh     # all of it, then dist/tom-<version>.zip
```

Once a Developer ID Application certificate is in the keychain and `xcrun
notarytool store-credentials` has saved a profile, filling those two keys in
`tool/signing.env` is the entire upgrade: the same commands start signing,
notarizing and stapling. Stapling is what lets a first launch pass Gatekeeper
with no network. Until then `distribute-macos.sh` labels its zip an ad-hoc,
local-only artifact — `spctl --assess` answers `rejected` for such a bundle,
which is the honest verdict — rather than handing over something that will fail
on someone else's Mac. What is *not* verified here is the identity and
notarization exchange itself; that needs the account. Everything around it is:
target enumeration and innermost-first ordering, the uncovered-Mach-O check
(fails the build rather than shipping a binary nothing signed), packaging via
`ditto` — which keeps framework symlinks and signature metadata that Info-Zip
would flatten — and a zip that round-trips back into a bundle passing
`codesign --verify --strict`.

One-time Xcode setup on this machine: Xcode is installed but Command Line
Tools are the active developer directory, and the license is unsigned —

```sh
sudo xcode-select -s /Applications/Xcode.app/Contents/Developer
sudo xcodebuild -license accept && sudo xcodebuild -runFirstLaunch
```

(or, without touching the system, prefix build commands with
`DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer` — but `xcodebuild`
still refuses to build until the license is accepted).
