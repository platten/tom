# TOM native UI migration — design

Date: 2026-11-10. Status: for approval.
Supersedes nothing; the README remains the behavior spec for everything TOM *does*.
This document governs how TOM gets *shown* and how the Flutter stack dies.

## Intent and why

TOM is one Rust core speaking a JSON-over-C wire to a UI. Today two UI stacks
coexist: the live Flutter macOS app (`app/`) with its frb bridge surface, and
TomKit (`swift/`), the tested Swift logic core that dlopens the same dylib over
the hand-written `ffi/` surface. Every feature change pays for itself twice —
two bridges, two command declarations, two test suites — until the Dart half is
deleted. The user's decision: **finish migrating the UI to Swift first, then
remove the Flutter code.** This document covers both stages, with a hard gate
between them.

The look is a fresh start, not a port of pixels (theirs): the Flutter look is
abandoned; the native app is styled in Liquid Glass following Apple's best
practices for macOS 26, and is meant to look beautiful. What carries over
untouched is behavior — every promise TOM makes to the user, as pinned by the
Dart flow tests and the README.

## Goals

1. A native SwiftUI macOS app covering everything the Flutter app does: due
   queue, people (add/edit/archive/restore), meeting record and edit, action
   item lifecycle (complete/carry/pin/reopen/edit text), calendar feeds (paste
   ICS, URL feeds, refresh, interval choice), full-text search with highlighted
   snippets, export/restore/undo-backup flows, the seven-command menu bar and
   its keyboard semantics.
2. Idiomatically Liquid Glass: `NavigationSplitView`, native materials and
   toolbars, system typography, dark mode, real menus and panels — no Material
   artifacts wearing a hat.
3. Every Flutter flow test ported (theirs): everything the Dart suite pins by
   driving screens gets a UI-driving Swift equivalent, plus the timer-driven
   feed-schedule half finished at the TomKit level.
4. The release pipeline (`tool/release-macos.sh` → sign → notarize → distribute)
   produces a shippable, signed `.app` built by `xcodebuild`, with no Flutter in
   the loop.
5. Existing user data survives the switch: same bundle id, same sandbox
   container, same database.
6. Then (Stage 2): the Flutter code is deleted — Dart app, frb surface,
   codegen, tooling references — and the README/CLAUDE.md are rewritten to
   tell the truth about the remaining shape.

## Non-goals

- Any behavior, semantics, or wording redesign: due math, scheduling policy,
  restore/undo order of operations, feed stamps, prose sentences — all frozen
  by the README and the Dart tests. If a port is forced to choose, the Dart
  test's assertion wins over SwiftUI tidiness.
- iOS or Linux/Windows: TOM is a macOS app; the Flutter `app/ios/` runner dies
  with Stage 2 with no Swift replacement.
- Removing frb during Stage 1: the Dart surface stays alive and green until the
  Stage 2 deletion (the widget tests are the behavioral spec being ported
  against).
- A redesign of `tom-core`, the `ffi/` wire, or the golden fixtures.

## Anti-goals

- Shipping native while any behavior of the live Flutter app — tested or not —
  has quietly regressed.
- Tests that touch the user's real database (`~/Library/Containers/com.platen.tom/…`)
  or fetch over the real network — the same rule that kept the widget tests off
  the network.
- An "almost done" native app that opens a window but can't export, restore, or
  undo. Stage 1 ends whole or not at all.

## Current state (facts as of writing)

- Flutter UI ≈ 2,900 lines (10 UI files + `commands.dart`); ~2,500 lines of
  tests, of which the flow tests are the acceptance spec.
- TomKit has Bridge, TomService, Domain, FeedFetcher/FeedRefresher,
  CommandRouter, Support — all tested; deliberately views-free. Its tests
  already cover the Dart suite's logic half (details in the coverage map).
- Uncommitted in-progress edits: the whole `ffi/` surface + golden fixtures +
  `swift/`, core additions, and `app/macos/Runner.xcodeproj` edits that remove
  some Flutter build phases and reference `TomApp.swift` + a TomKit link —
  `TomApp.swift` does not exist yet on disk. The working tree cannot build in
  this state: the shared `Runner.xcscheme` still carries a Flutter prepare
  pre-action, the Runner target still compiles `AppDelegate`/
  `MainFlutterWindow`/`GeneratedPluginRegistrant` and runs the Flutter embed
  phase, the `Flutter Assemble` target reference dangles, and the new
  `TomApp.swift`/TomKit entries sit in no build phase.
- `README.md` is load-bearing (menus/keys, restore/undo semantics, scheduling,
  sandbox layout); this repo's culture is "and write it down".

## Decisions

### Theirs (stated by the user)

- Finish the UI migration before deleting Flutter.
- Liquid Glass per best practices; beautiful is a requirement; the Flutter look
  is discarded. Behavior ported, pixels not.
- Every Flutter flow test gets ported.
- The live app is the scope, not a list: the native app replaces whatever the
  Flutter app does, pinned or not (theirs). The coverage map is the test floor,
  not the build ceiling; planning includes a behavior audit against the live
  app whose findings port with their wording and get listed so nothing vanishes
  unseen (the reviewer's pass already caught: search's People result section,
  the plural "{n} feeds did not refresh · {labels}" card, the home-screen ⌘R
  busy variant "Already fetching — open the feeds screen to see which", and
  "Nothing was fetched — see the card on this screen").
- Transient reports keep the queue (theirs): brief messages stack and appear in
  order, so back-to-back operations both report — the queue semantics the Dart
  tests were written around port as-is, assertions included.

### Mine (chosen here; correctable)

- **Shell.** The Xcode project stays at `app/macos/Runner.xcodeproj` and becomes
  the native app: entry `TomApp.swift` (SwiftUI `App`), Flutter's
  `MainFlutterWindow`/`AppDelegate`/`MainMenu.xib` path removed, TomKit linked
  as a local package dependency on `swift/`. The half-done pbxproj edits get
  finished, not redone — and finished means full de-Flutter of the project
  *file* too: the shared scheme's Flutter prepare pre-action, the xcconfig
  includes, and Flutter's remaining sources and phases. Step 1 of the plan is
  project-file surgery from a tree that cannot currently build; the working
  tree is taken as the intended baseline (mine). `app/macos` keeps its path
  even after Stage 2 — renaming is later cosmetics, not churn now.
- **Identity.** Bundle id stays `com.platen.tom`; sandbox stays on; both
  entitlement files keep their three entitlements; database stays at
  `Data/.tom/tom.db` in the container. One window, 720×560 content minimum,
  frame restored across launches (autosave survives — mechanism left to the
  builder).
- **Embedding.** The Runner's *Embed Rust bridge* run-script phase stays exactly
  as is (release cargo build → `Contents/Frameworks/libtom_bridge.dylib` →
  ad-hoc sign); TomKit's `Bridge` already dlopens bundle-then-workspace paths.
- **Navigation.** `NavigationSplitView`. Sidebar: **Due** (the home queue, plus
  the feed-problem card and the Undo-the-restore card), **People** (all, with
  Archived collapsed at the bottom), **Feeds**, **Search**. The detail column
  carries person screens, the meeting editor, and the record flow on a
  navigation path. Commands deep-link into destinations; the claim semantics
  keep their promise — ⌘F while Search is already frontmost puts the caret in
  its field instead of stacking a second one.
- **Menus.** One declaration continues: `CommandRouter`'s enum feeds SwiftUI
  `.commands`. File: New Person ⌘N, Export Backup… ⌘E, Restore from Backup…
  ⌘O, Undo Last Restore (no key, greyed when nothing to undo); View: Search…
  ⌘F, Calendar Feeds… ⌘⇧F, Refresh Feeds Now ⌘R. TOM/Window menus are the
  system's; no Help menu. The Edit menu becomes the real responder chain's —
  Undo/Redo/Cut/Copy/Paste/Select All and AppKit's tail (Writing Tools,
  Dictation, Emoji & Symbols) work natively behind SwiftUI text fields, so the
  Flutter intent-forwarding bridge disappears; README's "Menus & keys" gets
  rewritten to say so. Only Undo-restore greys; transient refusals (fetch in
  flight, no URL feed) stay speak-when-reached sentences — spoken through a
  report queue that stacks and delivers in order, the snackbar semantics of
  today (theirs, above) — and `invoke` still
  ignores availability, for the same reason documented in both languages.
  Divergence, deliberate: the Dart bar re-serialized on every claim change;
  SwiftUI items are static and resolve at invoke against the claim stack — the
  rebuild-on-claim Dart assertion ports as "the right handler answers", not
  "the menu redrew".
- **Test isolation.** The app binary grows a debug-only test hook: launch
  environment (e.g. `TOM_TEST_DB_DIR`, `TOM_TEST_FEED_BASE`) redirects the
  database to a per-test temp directory and points feed fetching at a local
  test server the XCUITest suite hosts (localhost; the network-client
  entitlement already allows it). Debug-configuration code only — a release
  bundle ignores the hook. Save/open panels are driven through their real
  sheets (XCUITest can talk to `NSSavePanel`/`NSOpenPanel` dialogs).
- **Clock injection.** `FeedRefresher` gains an injectable scheduler/clock
  (TomKit change, small) so the timer half the Swift port explicitly skipped —
  startup pass after the delay, tick cadence, live `setPolicy` re-arming,
  "never" cancelling everything, resume-from-sleep fetching an untouched feed —
  ports as fast deterministic TomKit tests. Resume is an injectable trigger
  (production: workspace wake notification; tests fire it directly). UI tests
  never wait on wall-clock schedules; they force passes through buttons/menus.
- **Release tooling.** `tool/release-macos.sh` trades `flutter build macos` for
  an `xcodebuild` invocation of the Runner scheme (Release); icon regeneration,
  the embed check (`libtom_bridge.dylib` present), and the hand-off to
  `sign-macos.sh` stay. sign/notarize/distribute keep their logic; only bundle
  path enumeration changes. Xcode-active-developer-dir reality (README's note)
  applies to every native build path.
- **Docs.** README's Layout, Menus & keys, Dev loop and Running-the-macOS-app
  sections get rewritten when Stage 1 completes (native app, xcodebuild loop);
  the deletion of the Dart sections itself belongs to Stage 2. CLAUDE.md
  follows the same order.

## Screen-by-screen parity (what "covers everything" means)

Scope is the live app (theirs): each promise below is pinned by a named Dart
test, or by the app itself where no test ever pinned it — those are marked
[live]. The XCUITest port must pin every one again on the native side; wording
is ported verbatim. The planning-time behavior audit extends this list the same
way.

1. **Due queue (home).** Counted header; severity line ("13d overdue", "1d
   overdue") for a person past their cadence; "Last met …"; "weekly · N open
   items"; a booked calendar event *beats* the overdue nag (shows as a
   scheduled entry with the event's date); "Nobody is due. 🎉" when clear.
   [widget_test, due_list_test, recording_flow_test]
2. **Undo-restore card.** Shown whenever `backups/before-restore.json` exists,
   re-read on every refresh, naming the path; tapping confirms *in undo's
   words*; the undo is an ordinary restore — writes its own before-restore copy
   and stays undoable itself; a hand-deleted copy is said to be gone ("nothing
   to undo") and the card disappears; refusing leaves everything alone; an
   in-memory database never offers it. [restore_test]
3. **Feed-problem card.** Persistent (not a transient snackbar) card on home
   naming the failed feed — plural wording "{n} feeds did not refresh ·
   {labels}" when several fail [live]; deep-links to Feeds; clears after a
   healing pass; a pass where every fetch failed adds "Nothing was fetched —
   see the card on this screen" to the home report [live]. [feed_refresh_test]
4. **Person screen.** Open items with complete/carry/pin/edit-text (edit
   pre-filled, rename saves); done items move to "Recently done" (the other
   keeps its open button); reopen returns it and "Nothing completed yet."
   returns; recent meetings open an editor (update summary in a pre-filled
   form; delete after confirmation leaves its action items behind); next
   matched event surfaces "Next up: 1:1 Alice"; archive behind a confirm →
   vanishes from People into collapsed "Archived (n)"; restore brings them
   back. [edit_flow_test, person_flow_test, search_flow_test (drill-in)]
5. **Person form (add and edit).** One form both ways; edit arrives pre-filled;
   rename + cadence + notes save in place while email/team ride through; the
   draft carries the cadence anchor because `update_person` overwrites it;
   "Added Bob" confirmation and Bob appears in People. [person_flow_test,
   widget_test]
6. **Record screen.** Log a meeting with its new action items; blank item lines
   dropped; both items open on the person screen; home drops the person from
   the due queue afterwards. [recording_flow_test]
7. **Search.** Sectioned hits — **people first** (name + snippet, tapping opens
   that person) [live], then meetings and items — with the `<mark>` highlights
   rendered (not shown raw) in snippets and titles; tapping a meeting drills to
   that person; `No matches for "zzz-miss".`; the field stays mounted between
   queries; ⌘F re-focuses it rather than stacking. [search_flow_test,
   commands_test]
8. **Feeds screen.** Rows say "URL · <source>"; pasted ICS syncs and appears
   in upcoming; re-pasting the same UID updates events *in place* (one event,
   not two); per-feed refresh fetches unconditionally first (no stored etag),
   imports by UID, stores the etag, then sends `If-None-Match` and reports
   "Work: up to date" on 304; Refresh all reports one combined line and keeps
   going past a failing feed; a failed fetch reports the HTTP status, still
   stamps `last_checked_at`, and keeps stored events; interval picker: default
   answers 60, chosen value writes the store *and* the live policy, "Never"
   stores null and unschedules ticks while buttons still work, a stored value
   outside the offered choices (90) is displayed, not dropped, menu stays
   usable. [feeds_flow_test, feed_fetch_test]
9. **Export.** Native save panel with `suggestedName` and the full pretty
   JSON; success names the chosen path; cancel says "Export cancelled" and
   writes nothing; the document carries version/people/meetings/action_items/
   feeds/events (including archived and done rows). [export_test]
10. **Restore.** Open panel restricted to `.json`; the file is validated
    *before* any dialog (version-2, non-JSON refused with no dialog, DB
    untouched); confirmation shows current counts beside the file's counts
    before writing; confirming replaces every row ("Restored 1 person · 1
    meeting · 1 item"), one transaction, search indexes rebuilt inside it;
    refusing or dismissing writes nothing; order is parse → snapshot → apply,
    snapshot to `.tmp` then rename, so a failed restore costs no copy and an
    unwritable copy stops the restore. [restore_test]
11. **Commands & keys.** The seven chords (⌘N/⌘E/⌘O/—/⌘F/⌘⇧F/⌘R), File/View
    placement exactly once each, no reserved-chord collision (⌘X/C/V/A/Z stay
    with the text field), last-claim-wins, release hands back, unclaimed is
    silent; ⌘N opens the person form from anywhere; ⌘R speaks "no schedule",
    names a missing URL feed in non-alarming words, fetches from wherever you
    are, and refuses a second pass — with the wording per screen it is reached
    from: "Already fetching — the spinners say which" on Feeds, "Already
    fetching — open the feeds screen to see which" on home [live]; a completed
    restore makes "Undo Last Restore" live and its click restores the destroyed
    state. [commands_test; claim core already covered by CommandRouterTests]

## Test strategy and coverage map

Two layers; UI tests only where behavior is only reachable through a screen.

- **TomKit (SPM)** — finish the logic gaps: the timer/scheduler half of
  feed_refresh (with the injected clock), plus the file-backed snapshot
  semantics (before-restore file written, `.tmp` cleaned, path reported, one
  copy deep).
- **XCUITests (new UI-test target in `app/macos`)** — one class per Dart flow
  file below, running against the test-hook isolation (temp DB, local feed
  server).

Every row below landed in Stage 1 — the ✓ is that record; the acceptance run
(Task 20) is what earns it, two consecutive full-suite passes with no flake.

| Dart file | Where its promises land |
| --- | --- |
| ✓ `bridge_smoke_test.dart` | already ported — `BridgeAndServiceTests` (nothing to do) |
| ✓ `commands_test.dart` | `CommandRouterTests` (claims, done) + new XCUITest class for menu layout, chords against live screens, grey-out, the four ⌘R sentences, undo-restore liveness |
| ✓ `due_list_test.dart` | XCUITest: overdue severity; booked-beats-overdue precedence |
| ✓ `edit_flow_test.dart` | XCUITest: item rename, reopen, meeting edit, meeting delete keeps items |
| ✓ `export_test.dart` | XCUITest: save-panel save/cancel sentences; document contents |
| ✓ `feed_fetch_test.dart` | `FeedFetcherTests` (HTTP done) + XCUITest: refresh buttons, "up to date"/combined lines, failure keeps events and stamps the attempt |
| ✓ `feed_refresh_test.dart` | `FeedRefresherTests` (passes done) + new TomKit clock tests (startup delay, ticks, live setPolicy, never, resume trigger) + XCUITest: problem card lifecycle and deep link |
| ✓ `feeds_flow_test.dart` | XCUITest: paste ICS, UID re-sync in place, "Next up" on person, interval picker incl. out-of-range display |
| ✓ `person_flow_test.dart` | XCUITest: pre-filled edit, in-place save, anchor carried (assert via re-opened due math), archive round trip via collapsed section |
| ✓ `recording_flow_test.dart` | XCUITest: record loop end-to-end incl. "Nobody is due. 🎉" |
| ✓ `restore_test.dart` | XCUITest: validation-before-dialog, counts side-by-side, replace sentence, undo card lifecycle incl. hand-deleted copy |
| ✓ `search_flow_test.dart` | XCUITest: sectioned highlighted hits, drill-in, no-match sentence, field stays mounted |
| ✓ `widget_test.dart` | XCUITest: home smoke (header, severity, last-met, cadence line, add person) |

**Feasibility spike first, before any UI-test port is written.** The README
records that driving another application's menus was refused on this machine
(Apple Events -1719, and `screencapture` denied). XCUITest rides a different
mechanism, but the plan opens with a throwaway spike: launch the native app
under XCUITest, assert a window, tap one control, open one menu item. If the
wall is real, the fallback (already proven in the Flutter era) is asserting
menu/claim state through a debug serialization hook instead of the accessibility
tree, and the coverage map's menu-layout rows note that fallback. The spike
decides this before thousands of lines depend on it.

## Stage 2 — deleting Flutter (gated)

**Gate:** Stage 1 accepted — full acceptance below green, and the user has lived
on the native app for a while. Only then, as its own commit:

- Delete `app/lib`, `app/test`, `app/pubspec.*`, `app/analysis_options.yaml`,
  `app/.metadata`, `app/README.md`, `app/ios`, `app/macos/Flutter`,
  `MainFlutterWindow.swift`, `AppDelegate.swift`, `MainMenu.xib`, and the
  method-channel code in `MainFlutterWindow.swift` (panels become native calls
  by then).
- Delete `rust/bridge/src/api`, `frb_generated.rs`, the frb dependency and pin
  (2.13.0), and the codegen step; `ffi/` + fixtures remain the only bridge
  surface.
- Dev loop becomes: `cargo test --workspace` → `cargo build -p tom-bridge` →
  `swift test` → UI tests. `tool/dev.sh` rewritten accordingly.
- `.gitignore` Flutter entries dropped; `swift/.build` (and Xcode build dirs)
  added if not already ignored.
- README sections rewritten (Layout, Dev loop, Menus & keys, Running the macOS
  app) with the Dart sentences removed; CLAUDE.md rewritten to one UI stack.
- The commit style of this repo ("…and write it down") applies: the deletion
  and the writing are one commit.

## Constraints

- Swift 6 strict concurrency (TomKit's existing discipline); macOS 26 floor.
- Xcode must be the active developer dir (or `DEVELOPER_DIR=` prefix) and the
  license accepted — every native build and test path inherits this.
- During Stage 1 the dev loop still runs Flutter too: frb codegen before cargo
  (gitignored glue), the debug dylib serves both `flutter test` and `swift
  test` — the same `target/debug/libtom_bridge.dylib` feeds both stacks until
  Stage 2.
- Wire shapes unchanged; both sides keep pinning `rust/bridge/tests/fixtures`.
- Dates keep travelling as UTC-midnight microseconds across the wire; TomKit's
  `CalendarDay`/`TomTimestamp` codecs already pin them.
- rusqlite/libsqlite3-sys pinning untouched.

## Risks

1. **XCUITest viability on this machine** (the -1719 history) — spiked, verdict
   **viable, with one machine-specific firing rule**. Launch with honored
   environment hooks, window and element observation, typing into the focused
   field, screenshot capture, and menu-bar command firing all proved reliable.
   Two findings shape the harness: enabling automation mode is authentication-
   gated (one human approval at the screen; it has persisted across 20+ test
   cycles), and **no synthesized mouse event reaches window contents on this
   machine** — element and coordinate tap/click/press, element-targeted
   `typeKey`, and raw CGEvents all synthesized cleanly, with the element
   hittable, TOM frontmost, and its window centered on the only display
   (screenshot-proved), and fired nothing — while typed text and menu-bar leaf
   clicks arrived every time. So `TomAppSession.tap` fires the window's default
   action: every form's primary button declares `.keyboardShortcut(.defaultAction)`
   and a Return typed at the focused field reaches it; commands beyond the
   primary button fire through menu-bar clicks. The precondition is each
   screen's focus contract — its form focuses a field — so a broken contract
   fails the test honestly. Row selection and Tab traversal remain unproven
   channels; the flow tasks that need them prove or replace them. The
   DistributedNotificationCenter fallback stays unbuilt. Cost if this verdict
   is wrong: a consent lapse makes re-approval a human runbook step; a missed
   `.defaultAction` makes a button unfirable from tests.
2. **Sandbox + test hooks**: whether XCUITest can hand a sandboxed app launch
   environment it will honor — part of the same spike; fallback is a test-only
   launch argument read in debug builds, or test builds running unsandboxed (in
   that case the DB default is already `~/.tom`, redirected by the hook).
3. **Claim wiring under SwiftUI**: menu items resolve at invoke against the
   claim stack, and screens must claim on appear / release on disappear in the
   pushed-path world; the semantics CommandRouter already guarantees need their
   SwiftUI glue tested (that's the ported commands XCUITest class).
4. **UI-test flake** from animation/timing: UI tests force behavior through
   controls and menus, never wait on schedules (the clock injection exists to
   keep scheduling tests out of the UI layer).

## Left to the builder

Swift file/scene organization inside the Runner target; the exact claim-claiming
idiom (onAppear/onDisappear vs focus); the frame-autosave mechanism; the local
feed test server's implementation; XCUITest target setup details; how the
problem-card deep link selects the Feeds destination; naming of XCUITest
classes/files; anything the spike resolves.

## Acceptance (Stage 1 complete = gate to Stage 2 opens)

1. `cargo test --workspace` green; `swift test` green (incl. new clock/scheduler
   and snapshot tests).
2. XCUITest suite green, covering every row of the coverage map and every
   behavior the live-app audit listed.
3. The Flutter suite still passes unchanged throughout Stage 1 (it is the spec;
   it is not edited to match new bugs).
4. `./tool/release-macos.sh` → signed/verified `.app` with no Flutter inside;
   `notarize/distribute` scripts still complete their dry-run paths.
5. The user runs it day-to-day on their real container database (data intact,
   feeds refreshing on their chosen interval) and says go.
