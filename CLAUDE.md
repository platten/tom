# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this is

TOM: a local-first 1:1 meeting recorder (people, cadences, meetings, action items, calendar feeds, full-text search). Rust core over Nitrite; the UI is the native SwiftUI macOS app (`app/macos/Runner` + `swift/Sources/TomKitUI` over the `swift/` TomKit logic core).

Plans and design specs live in `superpowers/{plans,specs}` at the repo root —
not in `docs/`, which is the GitHub Pages site and must hold only the page.

**DESIGN.md is the load-bearing design document; README.md is the user-facing face.** It records the *why* behind feed refresh scheduling, menus/keys, restore/undo semantics, signing, and the sandbox layout, in deliberate detail. Read the relevant section before changing an area it covers, and update it when behavior it documents changes — the commit style ("...and write it down") reflects that.

## Commands

All commands from the repo root unless noted. Rust is edition 2024 on stable.

```sh
./tool/setup-macos.sh                     # when the machine — not the clone — is new:
                                          # audits Xcode/license/toolchains/signing state,
                                          # rustup only on --install-rustup (checksum-pinned
                                          # installer), prints
                                          # (never runs) the sudo and Developer-ID steps;
                                          # --check audits only, --verify ends with dev.sh
./tool/dev.sh                             # the whole loop, in the one order that works:
                                          # cargo test, debug dylib, swift test,
                                          # xcodebuild Debug build
```

Pieces, in that order:

```sh
cargo test --workspace                    # tom-core + tom-bridge (ffi tests call the extern
                                          # "C" fns directly from Rust — no dylib needed)
cargo test -p tom-core due                # one test by name filter
cargo build -p tom-bridge                 # debug dylib that the Swift tests dlopen
(cd swift && swift test)                  # TomKit + its load-bearing suite; needs the debug
                                          # dylib built first; part of dev.sh now
(cd swift && swift test --filter TestName)
```

Swift tests open `../target/debug/libtom_bridge.dylib` (or the bundle path when one exists), so `cargo build -p tom-bridge` must have run (at the workspace root) before `swift test`.

macOS builds on this machine need Xcode active (Command Line Tools are otherwise the active developer dir and `xcodebuild` refuses): `sudo xcode-select -s /Applications/Xcode.app/Contents/Developer` plus license accepted, or prefix with `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`.

```sh
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
  xcodebuild -project app/macos/Runner.xcodeproj -scheme Runner \
  -configuration Debug -derivedDataPath app/build/macos build
                                          # the native app; Runner's "Embed Rust bridge"
                                          # phase runs the cargo release build and embeds
                                          # the dylib itself
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
  xcodebuild -project app/macos/Runner.xcodeproj -scheme Runner \
  -destination 'platform=macOS' test -only-testing:RunnerUITests
                                          # the XCUITest flow suite (app/macos/RunnerUITests):
                                          # ~1 hour, screen must be unlocked, one run at a
                                          # time, and never while another xcodebuild/swift
                                          # run is alive
./tool/release-macos.sh                   # Release build + icon regen + embed check + hook-
                                          # absence proof + sign/verify
./tool/sign-macos.sh status               # signing state (two modes: ad-hoc check vs real ID)
./tool/notarize-macos.sh ; ./tool/distribute-macos.sh
```

Signing config: `tool/signing.env` (gitignored; `signing.example.env` is the template) — parsed as data (whitelisted `KEY=VALUE` lines), never sourced. Env beats file; `TOM_DRY_RUN=1` prints instead of running, `%q`-faithful.

CI & releases live in `.github/workflows/` (macos-26, one runner for both): `ci.yml` runs `./tool/dev.sh` on every PR and push to main — no secrets, nothing beyond the image and the repo, every action ref pinned to a full commit SHA; the UI suite stays local/manual. `release.yml` on a `v*` tag runs `tool/distribute-macos.sh` (release build, hook-absence proof — whole bundle, prefix-matched, fail-closed, and the same check runs before `--no-build` signs a reused bundle — real signing + notarization + stapling, DMG) and publishes the DMG to a GitHub Release — it fails early with the exact missing pieces rather than shipping an ad-hoc artifact as "ready to ship" (see DESIGN.md, "Continuous integration"). No `signing.env` in CI — env vars beat the (absent) file.

## Architecture

### rust/core (`tom-core`) — everything that matters, no FFI
- `domain.rs` holds wire-facing types; `db.rs` opens the Nitrite document store (in-memory or Fjall on disk); `repository/` maps collections and implements local search. `repository/import.rs` is the only SQLite reader: it imports a temporary copy of a neighboring `tom.db` once, with a transactional marker — bounded (32 MiB db+WAL, 250k rows per collection), proceeding only into a store with no user documents of its own (a live-data store refuses rather than collide imported ids), a refusal never blocks startup (the reason rides in `meta` as `legacy_import_refused`, retried on a later open), and the copy lives in a private 0700 scratch directory removed on every path.
- `service/mod.rs` is the whole user-facing surface: one `Service` = one `Arc<Mutex<Store>>` plus an optional store path. `restore` is deliberately a *private* module so "validated before anything is written" can't be bypassed. Tests use `open_in_memory`; only file-backed databases get the pre-restore `backups/before-restore.json` snapshot.
- `schema.rs` reads `schema.json` beside the store on demand, and the first file-backed open writes the built-in schema there (`ensure_default_file`) so there is always a file to edit — an existing file, edited or unusable, is never rewritten. `get_schema` returns ordered fields and an optional warning. New meetings snapshot `key`, `label`, `email`, and `value`; edit only values, never resnapshot a saved meeting. Recap and wording cleanup select eligible fields from that meeting, not the live schema.
- Settings live in a key/value collection deliberately kept out of the JSON backup; the `last_checked_at` feed stamp (not `last_sync_at`) drives staleness.

### rust/bridge (`tom-bridge`) — one surface: `ffi/`
- `ffi/` — the hand-written JSON-over-C ABI the native app speaks: exactly `tom_open`/`tom_call`/`tom_free_string`/`tom_close`, contract in `include/tom_bridge.h`. Rules: no panic crosses C (everything under `catch_unwind`), nothing crosses as a Rust type (handle is a `u64` address, strings are caller-freed CStrings), malformed input returns JSON error envelopes, never crashes.
- Wire conventions (dispatch.rs): request `{"method":"snake_case_name","params":{…}}` — `params` always present, `{}` if empty; response `{"ok":…}` / `{"err":"one sentence for the user"}`; optional *response* fields normally serialize as `null` (`get_schema` omits an absent `warning`); enums lowercase strings; dates `"YYYY-MM-DD"`, timestamps ISO-8601 UTC with fractional seconds only when nonzero. Caps: requests cap at 256 MiB pre-parse (the 32 MiB decoded backup cap escaped at worst 6x, plus envelope margin — the per-payload decoded caps are the real guards); `within_days` ∈ [0, 366]; `events_between` spans ≤ 366 days. Hardening-pass additions: `list_paused_feeds` (`{"ok":[sources]}` — restore lands URL feeds paused; only a manual sync lifts the pause) and `sync_feed_into` (`{feed_id, ics_text, etag}` → ImportReport; refuses a gone feed instead of recreating it).
- `rust/bridge/tests/fixtures/*.json` are golden wire fixtures: Rust `dispatch_test` regenerates them with `UPDATE_FIXTURES=1`, Swift tests decode the same bytes. Changing wire shapes = regenerate fixtures; both sides pin them.

### swift/ — TomKit (logic) + TomKitUI (views); the live app's body
Swift 6 strict concurrency, macOS 26 floor. `Bridge.swift` dlopens `libtom_bridge.dylib` (bundle Frameworks, then workspace `target/debug`); mirrors the JSON wire conventions exactly, verified against the shared fixtures.
- `Sources/TomKit` — views-free logic: `TomService` (wire-typed calls), `ObsidianSync.swift` (the Obsidian export: `ObsidianSyncing` protocol + `ObsidianSync` — one markdown note per 1:1 under `One on Ones/<Person>/<date>.md` in the Settings-chosen folder, frontmatter over a `<!-- tom:start/end -->` marker block, vault writing outside the markers surviving every Tom edit — ownership to rewrite demands exactly one exact-delimiter-line marker block whose claim names the meeting (ambiguous or claim-less marker material is left alone; reserved delimiters are escaped inside rendered content), every vault operation resolves and verifies before it touches (under the root, no symlink followed — candidate reads, writes, and deletes alike; a concurrent vault-component swap is a documented residual in DESIGN.md), a note whose bytes changed on disk since the read that produced the merge is skipped and reported as a conflict, and a moved meeting's old note is deleted only after the new destination write succeeded; the `recordMeeting`/`saveMeeting` doors sync through the injected seam, and the export runs only while a folder is chosen — off by default), `AppModel` (the one lifetime object: service + router + feed schedule + report stack; `startSchedule()` is called from the shell's launch and from the feed-interval choice's re-arm, never from a view — the rule that keeps launched behavior out of every view test), `FeedFetcher`/`FeedRefresher`/`FeedScheduler` (injectable clock; `CappedFeedClient` caps a decoded body at 10 MiB and cancels past it; automatic passes skip restore-paused feeds read through `list_paused_feeds`, re-reading the feed's identity and the paused set per feed (an id-reused replacement stays unfetched; a mid-pass pause stops that feed in the same pass) — a manual sync is the approval that lifts the pause; the refresh write door is `sync_feed_into`, by feed id), `CommandRouter` (the `TomCommand` enum — one declaration behind menu and chords; last-claim-wins, `invoke` deliberately ignores availability), `ReportQueue` (transient reports stack in publish order, stay until dismissed, the stack keeps its newest four), `MonthGrid` (the calendar's pure month model — Sunday-first week-cells built from Foundation's `Calendar`, never hand arithmetic; hands its half-open window to `eventsBetween` verbatim), `Navigation` (`TomSection` — Due/Calendar/People rows plus the row-less search results; `SettingsTab` — the Settings window's two tabs), `Markdown.swift` (the markdown block parser: `MarkdownBlock` + `parseMarkdownBlocks`, views-free), `RecapDraft.swift` (the recap email's assembly: `RecapSections`, `recapBody`/`makeRecapDraft` — saved headings over eligible fields via the block parser, empty sections omitted, no draft when no eligible notes are present; the one inline token walk both projections consume — the plain projection emits the tokens' source, the HTML builds styled runs from them), `RecapHTML.swift` (the email body's HTML projection: `recapHTML` — the same block parser output emitted as an HTML fragment, field headings pinned to `<h2>`, the writer's own headings at their level, nothing merged), `NotesPolisher.swift` (the recap's polisher seam: `MeetingNotesPolisher` protocol + `SystemNotesPolisher` — one fresh greedy `LanguageModelSession` per request, copyedit-only — and the `#if DEBUG` mock, plus the byte-tested degradation sentences), `LaunchAtLogin.swift` (the start-at-login seam: `LaunchAtLogin` protocol + `SystemLaunchAtLogin` over `SMAppService.mainApp` — sandbox-safe, no login-item plist key; injected into `AppModel` at init so the suite pins the contract), `Snippet`, `Support`, `TestHooks`/`TestSeed`/`TestFeedServer` (all `#if DEBUG`).
- `Sources/TomKitUI` — the SwiftUI views: `TomRootView` (split view plus the toolbar search field, owns the save/open panels outright — plain `NSSavePanel`/`NSOpenPanel`, no channel), destination views (People is a list pane beside the selected person's detail, keyed by `AppModel.selectedPersonId`; Calendar draws the month grid with person-tinted event chips in `CalendarView` and presents its add/edit sheets from `CalendarSheets`; the `Settings` scene hosts `SettingsView` — sidebar-style General/Feeds tabs, the General tab holding the feed-check interval, the user's email address (the recap's CC line — committed on Return, focus loss, or window close, not per keystroke; read fresh at compose time), and the Obsidian export switch (off by default — choosing a folder imports every saved 1:1, with Sync now while on) and the Feeds tab hosting `FeedsView`, which adds `AddFeedView`), `ReportBanners` (the only custom Liquid Glass), `TomStyle` (shared cards, status labels, sheet bodies, avatar), `MarkdownText` (renders the markdown blocks), `MarkdownNoteEditor` + `MarkdownLivePresentation` (the native note editor: an AppKit text view styling raw Markdown in place — a pure presentation plan over the source with concealment verified against a delimiter grammar, reveal following the caret, drag/IME deferral, per-field undo, raw copy/paste), `MeetingView` (the read-only meeting viewer — its body's bottom carries the email row: Open Email Draft and Copy Recap, with the in-body gate reason and feedback; the hand-off fills the draft's Cc field with the Settings address once the draft is open — Mail's through System Events under its own Subject guard, Outlook's by one accessibility script setting the Cc value under a subject-identity guard — no synthesized global input, effectively a no-op until Outlook's compose exposes the field — the client chosen by the mailto default, a browser default asking first and then opening Gmail's web compose URL with a plain-text body — `ComposeHandoff`), `MeetingEditView.swift` (the meeting editor: the meeting’s saved note fields as live markdown editors, plus the always-drawn Polish Wording cleanup that writes cleaned words only into the eligible fields — Save is the only write-back), `SnippetText`, `TomIdentifiers` (accessibility ids every UI test aims at). The debug focus walk is window-scoped: claims carry a `main`/`settings` tag and only the claim for the window the harness is driving is honored — the window follows the surface (navigation, `openFeedsSettings`, window close); a walk in one window never shadows the other.

### app/macos — Runner = TomApp.swift only
`TomApp.swift` opens the database at launch (production path; the debug `TestHooks` env seams redirect it for XCUITest launches), claims the shell's floor commands, starts the schedule last, and declares the menu bar from `TomCommand` — never rewritten. Window id `tom-main`, 720×560 content minimum. The same file carries the `MenuBarExtra` status item (its mark the Duet colon as a monochrome template — `tool/make_menubar_icon.swift` draws it into `MenuBarMark.imageset`, `TomStatusMark` flags it template at runtime because the catalog's intent reads back automatic; `TomStatusMenu`: Open TOM, Schedule new 1:1, Start at Login, Quit TOM) and the quit re-bind (`TomAppDelegate` — re-binds the app menu's Quit item at launch: ⌘Q closes the window and keeps the process; no window open, ⌘Q terminates; the status menu's Quit TOM is the one terminator; logout, restart and force quit terminate as always): TOM lives in the menu bar, and the process outlives the window. `RunnerUITests/` is the XCUITest flow suite (`TomAppSession.swift` is its harness): the suite launches the app with `TOM_TEST_*` env hooks (scratch DB, in-app canned feed server — the runner itself cannot bind a port — and the recap's mocked model answer, `TOM_TEST_AI_RESPONSE`), and drives it through typed keys, default-action buttons and menu leaves, because **no synthesized mouse event reaches window contents on this machine**. The hooks are `#if DEBUG`-only and `release-macos.sh` refuses any release bundle whose binaries name a `TOM_TEST_*` key.

### macOS runtime facts
Sandbox stays on in the *release* profile: the shipped app's database lives at `~/Library/Containers/com.platen.tom/Data/.tom/nitrite`. The *debug* profile runs unsandboxed so the UI tests' scratch space (`/private/tmp/tom-ui-tests`) is shareable between the app and the test runner — the ad-hoc loop signature can get no shared-directory entitlement honoured (see DESIGN.md, "Running the macOS app"); un-sandboxed runs (`cargo test`, `swift test`) use in-memory DBs or hook-redirected temp dirs. User-selected file read-write entitlement is what the panels rely on; network client what URL feeds need (release profile only — the debug build is unsandboxed, and the in-app test feed server is `#if DEBUG` code). `tool/make_icon.swift` draws the app icon plates and `tool/make_menubar_icon.swift` the menu-bar mark — release script regenerates both before building.
