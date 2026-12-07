# TOM Native UI (Stage 1) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Replace the Flutter macOS UI with a native SwiftUI app (shell taken over from `app/macos/Runner.xcodeproj`, logic in the existing `swift/` TomKit package) so every screen and every flow test the Flutter app has ports over — while the Flutter suite keeps passing, untouched, until the user dogfoods the native app and Stage 2 deletes Flutter.

**Architecture:** The macOS app shell (bundle id, sandbox, entitlements, "Embed Rust bridge" cargo phase) stays exactly where it is; its Flutter guts come out and a SwiftUI `App` goes in. All testable logic lives in `swift/Sources/TomKit` (already built: Bridge, TomService, FeedRefresher, CommandRouter, Domain); screens live in a new `swift/Sources/TomKitUI` SPM target so `swift build` type-checks them without Xcode and the Runner keeps one thin file (`TomApp.swift`). Behavior is ported verbatim from `app/lib/` (the Dart UI is the spec, per the design doc); pixels are abandoned to Liquid Glass. XCUITest drives the real app against injected test hooks (`TOM_TEST_DB_DIR`, `TOM_TEST_FEED_BASE`, debug-only).

**Tech Stack:** Swift 6.2 / SwiftUI (macOS 26 floor), XCTest + XCUITest, SPM local package (`swift/`), rusqlite-backed Rust core reached over the JSON-over-C ABI, xcodebuild (needs `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer` on this machine), flutter_rust_bridge 2.13.0 legacy surface kept until Stage 2.

**Spec:** `docs/superpowers/specs/2026-11-10-swift-ui-migration-design.md` — read it with this plan; it carries the 11-item screen-by-screen parity list with verbatim sentences, the coverage map of all 13 Dart test files, and the behavior semantics frozen from README. Its parity list and coverage map are the checklist this plan implements; don't restate them here, read them there.

## Global Constraints

- macOS 26 floor, Swift 6 strict concurrency (`swift-tools-version: 6.2`), both already set in `swift/Package.swift` — every new file compiles clean under them.
- Bundle id `com.platen.tom`, app sandbox on, entitlements (`com.apple.security.app-sandbox`, `files.user-selected.read-write`, `network.client`) and the sandbox DB path `~/Library/Containers/com.platen.tom/Data/.tom/tom.db` preserved unchanged; production DB opening keeps reading `HOME` (the container dir inside the sandbox).
- One window, content min size 720×560; window title "TOM".
- Every user-facing sentence ports verbatim from the Dart file named in the spec's parity list — including the [live] audit finds ("Nothing was fetched", people-first search order, plural hit card, home-screen ⌘R wording).
- No test ever touches the real `~/.tom` and no test ever hits the real network. In TomKit that means temp directories and fake clocks; in XCUITest it means `TOM_TEST_DB_DIR` and a loopback server behind `TOM_TEST_FEED_BASE`.
- Wire shapes are pinned by `rust/bridge/tests/fixtures/*.json`; regenerate only via `UPDATE_FIXTURES=1 cargo test -p tom-bridge dispatch` and never as a side effect of a Swift change.
- The Flutter suite (`cd app && flutter test && flutter analyze`) must pass unchanged throughout Stage 1 — deleting Dart UI files is Stage 2, gated on the user. `cargo build -p tom-bridge` (workspace root) must have run before `flutter test` / `swift test`.
- Every Xcode command needs `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer` prefixed (Command Line Tools are otherwise active).
- Commits: lowercase one-line narrative in the repo's style, ending with `Co-Authored-By: Claude Code <noreply@anthropic.com>`; stage only the files a task listed — the working tree starts dirty with the user's migration WIP, so `git add -A` is forbidden for the whole plan.
- frb codegen (`flutter_rust_bridge_codegen generate`, 2.13.0) must have run on a fresh clone before any `cargo build` — the gitignored glue the bridge crate needs.

## Review Focus

Inputs and conditions the spec implies but no single task's happy path exercises; each line gets its test in the owning task:

1. **A backup file that is unreadable or malformed on arrival** — the user must see Rust's one-sentence refusal and have nothing written anywhere. Pinned by Task 17 (restore UI test with a garbage file; refusal text shown, counts unchanged).
2. **Feed HTTP that answers anything but 200** — a 500 must show its problem line on the Feeds screen, still count as a check, and not retry until due; a 304 must read "up to date". Pinned by Task 14 (loopback server returning 500 then 304 through `TOM_TEST_FEED_BASE`).
3. **Test hooks present in a production build** — a stray `TOM_TEST_DB_DIR` in the user's environment must not silently swap their database; release must not contain the hook at all. Pinned by Task 19 (release bundle Mach-O strings contain neither `TOM_TEST_DB_DIR` nor `TOM_TEST_FEED_BASE`) and Task 3 (hook precedence in debug only).
4. **The machine sleeping and waking with feeds overdue** — resume must trigger exactly one non-forced pass, and nothing when the interval is "never". Pinned by Task 5 (fake scheduler + fake clock; `resumeFromSleep`).
5. **Text-editing keys belonging to the focused field** — ⌘Z inside a notes field must undo typing, not the last restore; ⌘F on the search screen must refocus its own field rather than re-navigate. Pinned by Task 7 (Edit menu reaches the field; Undo greyed with no copy) and Task 13 (search-screen ⌘F claim).

## File Structure

- `app/macos/Runner.xcodeproj/project.pbxproj` + `xcshareddata/xcschemes/Runner.xcscheme` + `Runner/Configs/*.xcconfig` — Flutter removed, TomKit local package linked, `TomApp.swift` + `RunnerUITests` target added.
- `app/macos/Runner/TomApp.swift` — the only product file in the Runner: `@main App`, window scene, `.commands` bridge from `CommandRouter`.
- `app/macos/RunnerUITests/{TomAppSession.swift,RunnerUITests.swift,…FlowTests.swift}` — the XCUITest façade (Task 4) and every ported flow test.
- `swift/Sources/TomKit/TestHooks.swift`, `FeedScheduler.swift` (new); `Support.swift`, `FeedFetcher.swift`, `FeedRefresher.swift` (modified); `AppModel.swift`, `ReportQueue.swift` (new).
- `swift/Sources/TomKitUI/` (new target): `TomIdentifiers.swift`, `TomRootView.swift`, `DueView.swift`, `PeopleView.swift`, `PersonFormView.swift`, `PersonDetailView.swift`, `MeetingEditView.swift`, `RecordView.swift`, `SearchView.swift`, `FeedsView.swift`, `ReportBanners.swift`.
- `tool/release-macos.sh`, `tool/dev.sh`, `CLAUDE.md`, `README.md` — release pipeline and documentation at the end.
- `docs/superpowers/specs/…-design.md` — Task 4 writes its spike verdict into its Risks section.

---

### Task 1: Commit the migration WIP

The tree carries the user's uncommitted migration work (Rust serde/FFI surface, fixtures, the whole `swift/` package, CLAUDE.md, half-done pbxproj). Nothing can be verified in isolation until it is checkpointed. The pbxproj stays dirty — it belongs to Task 2.

**Files:**
- Commit as-is: `Cargo.toml`, `Cargo.lock`, `rust/core/`, `rust/bridge/` (incl. `include/`, `src/ffi/`, `tests/`), `swift/`, `CLAUDE.md`

**Interfaces:**
- Consumes: nothing.
- Produces: a clean-ish tree (only `app/macos/` still dirty); a verified baseline — cargo, swift and flutter suites all green before any Stage 1 code exists.

- [ ] **Step 1: Verify the WIP is green.** `flutter_rust_bridge_codegen generate`, then `cargo build -p tom-bridge`, `cargo test --workspace`, `(cd swift && swift test)`, `(cd app && flutter test && flutter analyze)`. Expected: all pass. If anything fails, stop and fix before committing — these commits claim a green baseline.
- [ ] **Step 2: Four commits, explicit paths, repo-style messages, attribution trailer.** Split: (a) `rust/core` + `Cargo.*` — serde derives and whatever the service/repository diffs add (read `git diff` and name what they actually do); (b) `rust/bridge/` — the JSON-over-C ABI plus header plus golden fixtures; (c) `swift/` — TomKit; (d) `CLAUDE.md` — "write down the repo map" style message.
- [ ] **Step 3: `git status --short`** — expected: only `app/macos/Runner.xcodeproj/project.pbxproj` modified.

### Task 2: De-Flutter the macOS shell

The WIP pbxproj deleted several sections but left dangling references (stale build-file `78A31820` still in Frameworks, `MainFlutterWindow.swift` still in Sources and groups, the `Flutter Assemble` aggregate target with its two shell-script phases and build-configuration list, `AppDelegate.swift`/`MainMenu.xib` file refs, the `Flutter/` group with the three xcconfig refs and `FlutterGeneratedPluginSwiftPackage`, the `XCLocalSwiftPackageReference` to `Flutter/ephemeral/Packages/…`, the half-placed `AA200000000000000000000002/3` build files whose `productRef` `78A3181F…` *is* the deleted Flutter package), plus non-pbxproj Flutter: the scheme's `macos_assemble.sh prepare` pre-action, `Debug.xcconfig`/`Release.xcconfig` first lines, and `Info.plist`'s `NSMainNibFile` pointing at the unregistered MainMenu.xib. Finish the surgery from the file's own templates: keep the `Runner` and `RunnerTests` targets, keep `Embed Rust bridge` (`AA100000000000000000000001`, already in the Runner's buildPhases — cargo release build + copy + ad-hoc codesign; untouched), keep AppInfo.xcconfig (`PRODUCT_BUNDLE_IDENTIFIER = com.platen.tom`, `PRODUCT_NAME = TOM`), keep both entitlements files.

**Files:**
- Modify: `app/macos/Runner.xcodeproj/project.pbxproj`, `app/macos/Runner.xcodeproj/xcshareddata/xcschemes/Runner.xcscheme`, `app/macos/Runner/Configs/Debug.xcconfig`, `app/macos/Runner/Configs/Release.xcconfig`, `app/macos/Runner/Info.plist`
- Create: `app/macos/Runner/TomApp.swift`

**Interfaces:**
- Consumes: `swift/Package.swift` (product `TomKit`).
- Produces: a Debug-buildable `.app` at `app/macos/build/Build/Products/Debug/TOM.app` (plain `xcodebuild -project app/macos/Runner.xcodeproj -scheme Runner -derivedDataPath app/macos/build -configuration Debug build`) whose binary links TomKit and embeds `Contents/Frameworks/libtom_bridge.dylib`; a window titled "TOM" with placeholder content; scene id `tom-main`.

- [ ] **Step 1: pbxproj surgery.** Remove every remaining Flutter object and reference (the list above; `grep -in flutter` on the file must return only nothing after). Replace the broken TomKit stubs with a coherent pair: one `XCLocalSwiftPackageReference` with `relativePath = ../../swift`, one `XCSwiftPackageProductDependency` (product `TomKit`) on the Runner's `packageProductDependencies`, and ONE `PBXBuildFile` for TomKit in Frameworks (keep id `AA200000000000000000000002`, point `productRef` at the new dependency, delete `AA200000000000000000000003`). Add `TomApp.swift`: `PBXFileReference` (keep id `AA300000000000000000000001`, path `TomApp.swift`), its build file `AA200000000000000000000001` already in the Sources phase — confirm it is, add the file ref to the Runner group.
- [ ] **Step 2: Scheme and xcconfigs.** Delete the scheme's whole `<PreActions>` block (the Flutter prepare script). Remove the `#include "../../Flutter/…"` first lines from Debug/Release.xcconfig (Warnings.xcconfig include stays). In `Info.plist`, set `NSMainNibFile` to an empty string (SwiftUI `@main` creates the app; the nib is gone).
- [ ] **Step 3: Write `TomApp.swift`** — `@main struct TomApp: App`, one `Window("TOM", id: "tom-main")` scene holding `Text("TOM")` placeholder, content `.frame(minWidth: 720, minHeight: 560)`, `.windowResizability(.contentMinSize)`, `.defaultSize(width: 960, height: 700)`, plus `CommandGroup(replacing: .newItem) {}` empty (Task 7 fills menus). Task 8 replaces the placeholder.
- [ ] **Step 4: Verify.** `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project app/macos/Runner.xcodeproj -scheme Runner -configuration Debug -derivedDataPath app/macos/build build` → succeeds; `otool -L` on the binary shows no FlutterMacOS; `ls` shows `TOM.app/Contents/Frameworks/libtom_bridge.dylib`; `(cd app && flutter test && flutter analyze)` still green (Dart tests need only the dylib).
- [ ] **Step 5: Commit** — the five shell files + `TomApp.swift`: "Pull Flutter out of the macOS shell and put a SwiftUI window in its place".

### Task 3: Test hooks and the file-backed restore snapshot

TomKit grows the two debug-only env seams every XCUITest depends on, plus the file-backed behavior only a file-backed database can prove (the before-restore snapshot). `openDefaultTom` gets a testable seam so no test needs to mutate `HOME`.

**Files:**
- Create: `swift/Sources/TomKit/TestHooks.swift`
- Modify: `swift/Sources/TomKit/Support.swift` (`openDefaultTom`), `swift/Sources/TomKit/FeedFetcher.swift` (origin rewrite)
- Test: `swift/Tests/TomKitTests/HooksTests.swift`

**Interfaces:**
- Consumes: `Bridge.load()`, `TomService.restoreJson(text:)`, `restoreBackupPath()` (existing).
- Produces: `public enum TestHooks` (`#if DEBUG` only): `static var dbDirectory: String?` (`TOM_TEST_DB_DIR`), `static var feedBase: String?` (`TOM_TEST_FEED_BASE`), `static var enabled: Bool { dbDirectory != nil || feedBase != nil }` — all computed from `ProcessInfo` on read. `public func openDefaultTom(bridge: Bridge, home: String?) throws -> TomService` — directory priority `TestHooks.dbDirectory` else `home/.tom`; `home: nil` with no hook → in-memory (existing nil-HOME rule); the no-argument `openDefaultTom(bridge:)` reads `HOME`/`USERPROFILE` and forwards. `func rewrite(_ url: URL, base: String?) -> URL` (internal, pure): nil base → unchanged; otherwise swaps scheme/host/port to the base's, keeps path+query. `FeedFetcher.fetch` applies it with `TestHooks.feedBase` after its existing scheme validation, before any request.

- [ ] **Step 1: Failing tests in `HooksTests.swift`.** Using `FileManager.default.temporaryDirectory` + UUID: (a) `openDefaultTom(bridge:home:)` with a fresh temp home creates `.tom/tom.db` there and the service opens (write a person, read it back); (b) with `TOM_TEST_DB_DIR` set (via `setenv`, restore in `defer`) the hook directory wins over `home` and is created if missing; (c) `rewrite` keeps path+query and swaps the origin, and `rewrite(url, base: nil) == url`; (d) file-backed restore: person, `exportJson`, `restoreJson` on that export → `RestoreReport.backupPath` = `<dir>/backups/before-restore.json`, the file exists, parses as JSON, and its `meta.counts` equal the pre-restore counts; a second `restoreJson` returns the first swap's counts; `restoreBackupPath()` names the file; (e) the same restore on the in-memory service reports `backupPath == nil` and `restoreBackupPath() == nil`.
- [ ] **Step 2: Run** `(cd swift && swift test --filter HooksTests)` → FAIL (symbols missing).
- [ ] **Step 3: Implement** `TestHooks.swift`, the `openDefaultTom` seam (keep its "deliberately untested against the real ~/.tom" doc comment, extend it: the hook exists precisely so tests can be file-backed without touching the real home), and `rewrite` + its call site.
- [ ] **Step 4: Verify** `swift test` all green, `cargo test --workspace` still green.
- [ ] **Step 5: Commit** — "Let tests point TOM's database and its feeds at a temp directory".

### Task 4: XCUITest viability spike and the session façade

README records `osascript` Apple-events refusing menu commands (-1719) and `screencapture` being denied in the sandbox — the spec gates all UI testing on proving XCUITest (a different mechanism: the accessibility APIs) can launch this sandboxed app, tap by identifier, drive the menu bar, and have the launch-environment hooks honored. The spike's verdict decides the backend under one façade; the façade's surface is what every later flow test uses, so it is part of the plan whether the spike passes or falls back.

**Files:**
- Create: `app/macos/RunnerUITests/TomAppSession.swift`, `app/macos/RunnerUITests/SpikeTests.swift`
- Modify: `app/macos/Runner.xcodeproj/project.pbxproj` (new `RunnerUITests` UI-testing target, patterned on the existing `RunnerTests` entries; `com.apple.product-type.bundle.ui-testing`, `TEST_TARGET_NAME = Runner`, hosted on the app), `xcshareddata/xcschemes/Runner.xcscheme` (Test action entries for it)

**Interfaces:**
- Consumes: Task 2's buildable `TOM.app` + scheme; Task 3's `TOM_TEST_DB_DIR`.
- Produces: `enum TomAppSession` (test target):
  `static func launch(dbDirectory: URL, feedBase: String? = nil) -> XCUIApplication` — sets `TOM_TEST_DB_DIR`, sets `TOM_TEST_FEED_BASE` when given, launches, waits for a window titled "TOM";
  `static func tap(_ app:, identifier:)`, `enter(_ app:, _ text:, identifier:)`, `text(_ app:, identifier:) -> String?`, `wait(_ app:, identifier:, timeout: TimeInterval = 10) throws`, `static func menu(_ app:, _ menuTitle:, _ itemTitle:) throws` (opens a top-level menu, clicks the item), `static func chord(_ app:, _ chord:) throws` (⌘ + the `TomCommand.chord` letter, `⇧` prefix honored) — all through `XCUIApplication` element queries with identifier locators; identifiers are written as literals in the UI tests (the same discipline as Dart's `find.byKey`), not imported.

- [ ] **Step 1: Add the UI test target to the pbxproj and scheme** (four new sections mirroring `RunnerTests`' five; a UI target needs its Sources phase, file ref, native target with testable-info + dependency on the app, and the scheme `<TestAction>` entry; `xcodebuild -list` then shows it).
- [ ] **Step 2: Write the spike as real (and permanent) tests in `SpikeTests.swift`.** One test per capability, each against the Task 2 shell: `testLaunchAndWindow` (window "TOM" appears); `testEnvironmentHookHonored` (fresh temp dir; after launch + terminate, `tom.db` exists inside it); `testMenuBarDriving` (`menu(app, "File", …)` — drive whatever File holds today, e.g. "Close" — asserting no throw; the point is enumeration and click, not the command); `testKeyboardTypingIntoField` — temporarily add a `TextField("name", text:)` with `.accessibilityIdentifier("spike-field")` in the placeholder view, then `enter` + `text` round-trip; `testIdentifierTap` (a button with `.accessibilityIdentifier("spike-button")` that flips `.accessibilityIdentifier("spike-label")`'s text).
- [ ] **Step 3: Run** `DEVELOPER_DIR=… xcodebuild -project app/macos/Runner.xcodeproj -scheme Runner -destination 'platform=macOS' test -only-testing:RunnerUITests` → all spike tests pass. If menu-driving is refused: implement the spec's fallback — `#if DEBUG` only, `AppModel` (or here, the shell) observes a `DistributedNotificationCenter` name `com.platen.tom.debug-command` with `{"command":"snake_case"}` and forwards to the router — move `menu`/`chord` behind it, and record both the refusal and the fallback in the spec's Risks section. Whatever the verdict, delete the two spike-only placeholder elements from the app afterwards but KEEP their two tests rewritten against the first real screen (Task 8's smoke does this) — or, if they must stay to keep the suite honest, mark them clearly as harness probes.
- [ ] **Step 4: Update the spec's Risks section** with one paragraph: verdict, which backend `TomAppSession` uses.
- [ ] **Step 5: Commit** — "Prove XCUITest can drive the sandboxed app, and give the flow tests one façade".

### Task 5: FeedRefresher clock and scheduler injection

`refreshPass`/`attempt` call `Date()` inline and `arm()` schedules plain `Timer`s, so no test can speak of tomorrow; wake-resume hangs off a private `@objc` observer so no test can nudge it. Inject both, keeping every existing behavior (busy-id guard, stamp-every-attempt, problem ordering) exactly as the current tests pin them.

**Files:**
- Create: `swift/Sources/TomKit/FeedScheduler.swift`
- Modify: `swift/Sources/TomKit/FeedRefresher.swift`
- Test: `swift/Tests/TomKitTests/FeedRefresherTests.swift` (extend)

**Interfaces:**
- Consumes: `FeedRefreshPolicy` (existing, unchanged).
- Produces: `public protocol FeedScheduleCancellation: Sendable { func cancel() }`; `public protocol FeedScheduling: Sendable { func schedule(interval: TimeInterval, repeats: Bool, action: @escaping @Sendable () -> Void) -> any FeedScheduleCancellation; func cancelAll() }`; `public struct SystemFeedScheduler: FeedScheduling` (main-runloop `Timer`s, once-vs-repeats, weakly held, `cancelAll` invalidates them all, `action` hops to `@MainActor`). `FeedRefresher.init` gains `scheduler: any FeedScheduling = SystemFeedScheduler()` and `now: @escaping @Sendable () -> Date = Date.init`; the two timer properties become two cancellations (startup once = `policy.startupDelay`, period repeats = interval, only when `policy.scheduled`); `setPolicy` cancels the pair and re-arms when already started; `dispose` calls `scheduler.cancelAll()`; every `Date()` inside `refreshPass`/`attempt` (the `dueAmong` call and `markFeedChecked`) becomes `now()`; `didWake` observer now calls `public func resumeFromSleep()` (public to tests, not more — internal): guards `policy.scheduled`, runs one non-forced `refreshPass()`.

- [ ] **Step 1: Failing tests** (fake scheduler recording `(interval, repeats)` and manual `fire`; fake `now` closure): (a) `start()` schedules once at `startupDelay` and (with stored minutes) repeats at the interval; never-policy schedules nothing; (b) `setPolicy` re-arms and the old actions no longer fire; (c) `resumeFromSleep()` fires exactly one pass that fetches only feeds whose `lastCheckedAt` is overdue, and does nothing under never; (d) one fake-clock test: pass stamps `markFeedChecked` with the injected instant, and a second pass at the same fake instant finds nothing due.
- [ ] **Step 2: Run** `swift test --filter FeedRefresherTests` → new tests FAIL, old ones pass.
- [ ] **Step 3: Implement** as the Interfaces block says.
- [ ] **Step 4: Verify** `swift test` fully green — the pre-existing refresher tests must pass unedited; plus one real-clock smoke: `SystemFeedScheduler` startup action with 0.05s interval fires once (expectation fulfilled).
- [ ] **Step 5: Commit** — "Give the feed schedule an injected clock, so tomorrow is a test".

### Task 6: AppModel and the report queue

The pieces the screens stand on, in TomKit where they can be unit-tested: one lifetime object owning bridge/service/router/refresher, the stacked transient reports (the spec's "Queue them, like today" decision), and the schedule start that the hooks defang.

**Files:**
- Create: `swift/Sources/TomKit/AppModel.swift`, `swift/Sources/TomKit/ReportQueue.swift`, `swift/Sources/TomKit/Navigation.swift`
- Test: `swift/Tests/TomKitTests/AppModelTests.swift`

**Interfaces:**
- Consumes: `Bridge`, `TomService`, `CommandRouter`, `FeedRefresher(service:fetcher:policy:scheduler:now:)` (Task 5), `TestHooks`.
- Produces:
  `public struct Report: Identifiable, Equatable, Sendable { public let id: UUID; public let text: String; public init(text: String) }`;
  `@Observable @MainActor public final class ReportQueue { public private(set) var visible: [Report] /* oldest first, stacked */; public func publish(_ report: Report); public func dismiss(id: UUID) }` — publishing while earlier ones are visible appends (never replaces); dismissing the middle drops only it.
  `public enum TomSection: String, CaseIterable, Identifiable, Sendable { case due, people, feeds, search }`;
  `@Observable @MainActor public final class AppModel { public let bridge: Bridge; public let service: TomService; public let router: CommandRouter; public let refresher: FeedRefresher; public let reports: ReportQueue; public var selection: TomSection?; public init(bridge: Bridge, service: TomService, scheduler: any FeedScheduling = SystemFeedScheduler(), fetcher: any FeedFetching = FeedFetcher(), now: @escaping @Sendable () -> Date = Date.init)` (builds router + refresher, sets `.undoRestore` availability from `restoreBackupPath()` at init); `public func startSchedule()` — reads `try? service.feedRefreshMinutes()`, `refresher.setPolicy(.init(storedMinutes:))`, `refresher.start()`; returns without starting when `TestHooks.enabled && TestHooks.feedBase == nil`; `public func publish(_ text: String)` → reports; `public func refreshUndoAvailability()` → `router.setAvailable(.undoRestore, (try? service.restoreBackupPath()) != nil)`.

- [ ] **Step 1: Failing tests** (in-memory service via `TestSupport.makeInMemoryService()`): (a) undo availability: fresh DB → `router.available(.undoRestore) == false`; after `restoreJson` → `refreshUndoAvailability()` flips it true; (b) queue order: publish three, `visible.map(\.text)` in publish order; dismiss the middle leaves the other two in order; (c) hook-mode skip: with `TOM_TEST_DB_DIR` set and no feed base, a `FakeScheduler` (from Task 5's tests — promote it to `TestSupport` if needed) records zero schedules after `startSchedule()`.
- [ ] **Step 2: Run** `swift test --filter AppModelTests` → FAIL.
- [ ] **Step 3: Implement** the three files as the Interfaces block says (observe macro import lives in the files, not here).
- [ ] **Step 4: Verify** `swift test` green.
- [ ] **Step 5: Commit** — "Give the app one lifetime object and reports that queue like they used to".

### Task 7: The menu bar, from the one declaration

Port the menu layout the README settled ("Settle what the nib's menu bar becomes") onto SwiftUI `.commands` fed by `TomCommand` — File gets New Person… / Export Backup… / Restore from Backup… / Undo Last Restore; View gets Search… / Calendar Feeds… / Refresh Feeds Now (confirm titles, order and tooltips against `app/lib/commands.dart` before wiring). Edit menu: SwiftUI's built-in text editing commands (no forwarding intent — this is the whole point of native); Undo Last Restore deliberately keyless and greyed when unavailable. App-level claims answer every command from the shell (deeper claims from screens override — last claim wins is already the router's rule).

**Files:**
- Modify: `app/macos/Runner/TomApp.swift`
- Test: `app/macos/RunnerUITests/MenuBarTests.swift`

**Interfaces:**
- Consumes: `TomCommand` (label/tooltip/chord), `CommandRouter.claim/invoke/setAvailable`, `AppModel` (Task 6; instantiate in `TomApp`: `Bridge.load()` + `openDefaultTom(bridge:)` + `AppModel(...)` + `startSchedule()`, all `#if`-free — hooks only change behavior under DEBUG).
- Produces: menu items whose accessibility titles equal `TomCommand.label` under menus "File"/"View"; every claimed command routes to `router.invoke(command)` in a `.task`-free plain action closure (SwiftUI actions may start the async handler: `Task { await router.invoke(command) }`).

- [ ] **Step 1: Failing UI test** `MenuBarTests.testMenuTitlesAndOrder`: enumerate File and View menus against a temp DB; assert the seven titles in order, each item's ⌘ glyph as declared (Search ⌘F, Calendar Feeds ⌘⇧F), and "Undo Last Restore" disabled on a fresh database with no undo copy.
- [ ] **Step 2: Run** the UI test → FAIL (menus missing).
- [ ] **Step 3: Implement** `TomCommands: Commands` in `TomApp.swift`: two `CommandGroup(after:)` placements with seven `Button`s reading the enum (label/tooltip), `.disabled(!router.available(.undoRestore))` on undo only; keep the empty-`.newItem` replacement for a clean File menu. Wire: root claims `addPerson/exportBackup/restoreBackup/undoRestore/refreshFeeds/search/calendarFeeds` → `router.invoke`; invoke handlers for file commands post to AppModel placeholders (`reports.publish("not wired yet")`) until Tasks 13/15/16/17 own them — each later task replaces its handler's body, nothing else.
- [ ] **Step 4: Verify** UI test passes; `xcodebuild build` clean; run the existing spike tests once more (harness untouched).
- [ ] **Step 5: Commit** — "Let the SwiftUI menu bar speak with the one command declaration's voice".

### Task 8: The split view and where each screen lives

`TomKitUI` (new SPM target, depends on TomKit) and the root shell: `NavigationSplitView` with the three sidebar rows Due / People / Feeds and a Search row below a divider (match `app/lib/main.dart`'s rail), selection in `AppModel.selection`, deep links by command, Liquid Glass baseline (`.glassButtonStyle` / `GlassEffectContainer` where the SDK offers it; sidebar list with `.navigationSplitViewColumnWidth(min: 180)`; the window's content min-size moves from the placeholder into `TomRootView`'s frame). The Runner's placeholder becomes `TomRootView(model:)` (the Runner's build settings need the package's second product; RunnerTests/TomKit unchanged).

**Files:**
- Create: `swift/Package.swift` (modify: add `TomKitUI` target + app can import it), `swift/Sources/TomKitUI/TomIdentifiers.swift`, `swift/Sources/TomKitUI/TomRootView.swift`, stub views `DueView/PeopleView/FeedsView/SearchView` (each: identifier'd heading only, real content in Tasks 9–14)
- Modify: `app/macos/Runner/TomApp.swift` (product dependency `TomKitUI`, placeholder content replaced)
- Test: `app/macos/RunnerUITests/ShellTests.swift`

**Interfaces:**
- Consumes: `AppModel`, `TomSection` (Task 6).
- Produces: `enum TomIdentifiers` (TomKitUI, internal, string constants) — the ONE place the accessibility identifiers live in product code; every identifier equals its Dart key verbatim (`due-${personId}`, `person-save`, `feeds`, `query`, …); the full Dart-key list from the earlier audit gets transcribed here now, constants first-used by their owning task. `TomRootView: View` (public init `init(model: AppModel)`); sidebar rows carry identifiers `section-due`, `section-people`, `section-feeds`, `section-search`.

- [ ] **Step 1: Failing UI test** `ShellTests.testSidebarAndSelection`: three rows visible with their labels ("Due" "People" "Feeds") plus search; tapping People swaps the detail placeholder identifier (`people` heading appears); ⌘⇧F selects Feeds (root claim deep link).
- [ ] **Step 2: Run → FAIL.**
- [ ] **Step 3: Implement** the target, identifiers file, root view, stubs, Runner import.
- [ ] **Step 4: Verify** UI test passes; `swift build` + `swift test` green (target compiles under Swift 6); `flutter test` still green.
- [ ] **Step 5: Commit** — "Put the split view where the rail used to be".

### Tasks 9–18: the screens, one ported flow each

Every task below: read the named Dart file, port its prose verbatim and its keys as identifiers (from `TomIdentifiers`); write the UI test port first (failing), then the view; verify the ported test passes AND `swift test` + `flutter test` stay green; commit with a narrative line naming what moved. Test file names below are the ports' destinations in the spec's coverage map. View logic that can live outside SwiftUI bodies goes into TomKit with a unit test; panels (save/open) are called directly from views (`NSSavePanel`/`NSOpenPanel` — entitlement already in place) and UI-tested by driving the real panel (⌘⇧G to a temp path).

- **Task 9 — Due list** (`DueView`). Dart: `home_screen.dart`, `due_list_test.dart` (port), `widget_test.dart` launch smoke (port). Due report via `service.dueReport(today: utcToday())`, row per `DueEntry` keyed `due-${personId}`; verbatim due/empty sentences from the Dart file; tapping a row selects that person in People (adds `selection` + a people-side `selectedPersonId` to AppModel — put it there, tests pin it); home-screen ⌘R wording variant goes in its handler now.
- **Task 10 — People list and person form** (`PeopleView`, `PersonFormView`). Dart: `person_flow_test.dart` (add/edit/arrows) plus `widget_test.dart`'s person-add case. List with `add-item` button, archived disclosure section (`archived-${p.id}`, `toggle-archived`, `archive-person`/`unarchive-person` menu confirm as a confirmation sheet holding `confirm-archive`); form keys `person-name/person-email/person-team/person-save`, cadence `Picker` (labels from `cadenceLabel`), anchor DatePicker when cadence ≠ none; `PersonDraft` built whole (the form is one form — update carries the anchor through, TomService's doc comment).
- **Task 11 — Person detail and meeting edit** (`PersonDetailView`, `MeetingEditView`). Dart: remaining `person_flow_test` + `edit_flow_test.dart` (port). Meetings list (`meeting-${m.id}`, `listMeetings` paged 20), open/done item lists (`item-$i`, `edit-item-${item.id}`, `reopen-${item.id}`), complete/carry/pin buttons; item text edit writes `editItemText`; meeting edit sheet reuses `MeetingEditView` from Task 12 (write it there if order forces; the sheet's keys are shared either way).
- **Task 12 — Record screen** (`RecordView`). Dart: `recording_flow_test.dart` (port). Keys `record-meeting`, `summary`, `duration`, `channel`, `notes`, `save`, `add-item` (an item row appended on Enter — blank rows skipped by core, spec note); on save: `createMeeting` with `newActionItems`, then due list visibly clears that person (assert via Task 9's rows).
- **Task 13 — Search** (`SearchView`). Dart: `search_flow_test.dart` + `commands_test`'s ⌘F-focus line (both ported). Key `query`; results render people first, then meetings, then items, with the [live] plural card wording, snippets from `snippet` (show the `<mark>`-delimited hit text with the markers stripped and the hit bolded — Dart did the same visually); clicking a person/meeting hit navigates to it. The screen claims `.search` → its `@FocusState` field refocuses, never re-navigates (the claim-stack behavior no other screen gets pinned by).
- **Task 14 — Feeds screen and interval** (`FeedsView`). Dart: `feeds_flow_test.dart` + `feed_fetch_test` UI line (both ported). Keys `feeds`, `feed-${f.id}`, `feed-label/feed-kind/feed-source/feed-ics`, `sync`, `refresh-${f.id}`, `refresh-all`, `feed-interval`; add-feed form with kind picker; interval picker storing via `setFeedRefreshMinutes` (minutes list + "never" = nil) and `AppModel.startSchedule` re-invoked on change (policy swap is live without relaunch — assert); the loopback test server lives in this test file: `NWListener` on 127.0.0.1, canned ICS/500/304 responses, launched via `launch(feedBase:)`. Pins Review Focus 2 (500 line text "feed … responded with HTTP 500" — via TomKit prose reaching the banner; 304 reads "…: up to date").
- **Task 15 — Feed problems and deep link** (FeedsView card + `ReportBanners`). Dart: `feed_refresh_test`'s UI lines (ported). `feed-problem` card when `refresher.problems` nonempty, plural card [live] wording, per-feed first-seen order (replace-in-place already TomKit-pinned), clicking a problem selects that feed's row; `refresh-all` from the toolbar; queued stacked banners under `ReportQueue` in order (assert the [live] "Nothing was fetched" after a forced pass with nothing due).
- **Task 16 — Export** (toolbar/menu handler in `TomRootView`). Dart: `export_backup.dart` prose + `export_test.dart` (port; UI drives the real save panel). `service.exportJson()` → panel suggested name `tom-backup-<stamp>.json` (stamp via a local-time formatter; test asserts the written file parses and its counts equal `currentCounts`); success report published to `ReportQueue` with the Dart sentence.
- **Task 17 — Restore and undo** (same handler seam). Dart: `restore_backup.dart` + `restore_test.dart` (port). Real open panel → read file → `checkRestoreJson` (refusal surface = the `TomError.message` verbatim, Review Focus 1: garbage file shows it, no dialog) → confirmation dialog showing file counts vs current (`countsSummary`, `backupStamp`) with `restore-dialog`/`restore-confirm` keys → two-call rule (closing the dialog cancels with nothing written) → `restoreJson` → report sentence + `refreshUndoAvailability()`; "Undo Last Restore" now enabled; invoking it restores the backup file's content once and becomes unavailable after (one-deep, pinned here at UI level, TomKit-level pinned Task 3).
- **Task 18 — The commands suite, live** (`commands_test` remainder ported). Every chord reaches the same handler as its menu item from every screen (drive each screen, press ⌘N/⌘E/⌘O/⌘F/⌘⇧F/⌘R, assert the resulting screen/report matches the menu click's result); per-screen ⌘R wording (home says X, feeds says Y — read both from the Dart file); second pass while busy refused ("…: already fetching that one" reaches a banner, not a crash); ⌘Z inside the notes field undoes typing, never a restore (Review Focus 5).

### Task 19: Release tooling without Flutter

**Files:** Modify: `tool/release-macos.sh` (check `tool/notarize-macos.sh`, `distribute-macos.sh`, `sign-macos.sh` for Flutter references while in the area; fix any)
**Interfaces:** Consumes Task 2's scheme; produces a Release `.app` at `app/build/macos/Build/Products/Release/TOM.app` (so the existing dylib-found + sign loop needs no rewrite).
- [ ] **Step 1:** Replace `(cd app && flutter build macos --release)` with `DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}" xcodebuild -project app/macos/Runner.xcodeproj -scheme Runner -configuration Release -derivedDataPath app/build/macos build` (icon regen stays first).
- [ ] **Step 2:** Append a hook-absence proof (Review Focus 3): `find "$bundle/Contents/MacOS" "$bundle/Contents/Frameworks" -type f -exec file {} \;` Mach-O files, then `strings … | grep -c 'TOM_TEST_(DB_DIR|FEED_BASE)'` — total must be 0; fail the script otherwise.
- [ ] **Step 3:** Run `./tool/release-macos.sh` → signed-or-checked `.app` verified; `./tool/notarize-macos.sh` in `TOM_DRY_RUN=1` prints sane commands; open the app once manually (launch succeeds, DB lands in the real container — the user's own data, untouched by every test so far).
- [ ] **Step 4: Commit** — "Release TOM without Flutter, and prove the test hooks stayed home".

### Task 20: Write it down, then the acceptance run

**Files:** Modify: `README.md` (macOS app is now native SwiftUI over TomKit: app/ is pending-removal, the shell flip, hooks, XCUITest, release pipeline; every section the spec said to re-verify), `CLAUDE.md` (commands: xcodebuild build/test, `(cd swift && swift test)` now load-bearing, dev.sh updated; architecture: TomKitUI, Runner = TomApp only), `tool/dev.sh` (append `(cd swift && swift test)` after cargo, and the xcodebuild Debug build last), spec coverage-map checkboxes ticked.
- [ ] **Step 1:** Update the four files (README sections the behavior audit touched; sandbox facts unchanged by design).
- [ ] **Step 2:** Full acceptance run, in order: `cargo test --workspace`; `(cd swift && swift test)`; `(cd app && flutter test && flutter analyze)`; the full `xcodebuild test -only-testing:RunnerUITests` suite (every ported flow test green, no flake over two consecutive runs — a flaky one gets fixed before proceeding, spec's risk note); `./tool/dev.sh` end-to-end; `./tool/release-macos.sh`.
- [ ] **Step 3: Commit** — "Write down the native app as the one that runs".
- [ ] **Step 4:** Hand the user the release-built `.app`: the gate the spec sets — they dogfood against their real container database and say go before any Stage 2 deletion. Stage 2 is not in this plan.

---

## Self-review record

Spec coverage: shell flip (T2), hooks (T3), XCUITest gate + fallback (T4), clock/scheduler (T5), reports queue (T6), menus (T7), split/deep links (T8), coverage map 13 files → T1 (bridge_smoke/feed_fetch already in TomKitTests, verified green there), T9 (due_list, widget), T10 (person_flow half, widget), T11 (edit_flow), T12 (recording_flow), T13 (search_flow), T14 (feeds_flow), T15 (feed_refresh), T16 (export), T17 (restore), T18 (commands live lines); release (T19); docs & acceptance (T20). All eleven parity items sit in T9–T17's owning tasks. Left-to-builder items from the spec (claim idiom, autosave mechanism, panel driving, server impl) are decisions made per task above. Step scan and type consistency checked against TomKit/CommandRouter/FeedRefresher signatures read this session. Proportion: bodies replaced by signatures and assertion sketches throughout.
