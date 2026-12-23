# Date-Filtered Excel Export Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The Excel export door grows an optional date range: a sheet with a range switch and two date pickers, a core that filters the saved 1:1s by local day inside `[from, to]`, and refusals for malformed, future, or reversed ranges.

**Architecture:** The filter and every refusal live in `tom-core` (`Service::export_meetings_xlsx` gains `from`/`to`); the wire method keeps its name and gains two optional `"YYYY-MM-DD"` params (serde `Option` + `#[serde(default)]`, the house optional-param rule); the button and menu leaf present a sheet (the `AppModel` flag pattern) whose Export runs the existing bytes → panel → write → banner flow. The UI suite drives the sheet through the debug focus walk — no synthesized mouse reaches window contents and a `DatePicker` has no editable leaf — with two walk-only value stops standing in for "the range was set" (the `add-today` precedent).

**Tech Stack:** Rust (tom-core, tom-bridge), Swift 6 strict concurrency (TomKit/TomKitUI), XCUITest (manual suite), `rust_xlsxwriter`/`calamine` unchanged.

**Spec:** `superpowers/specs/2026-12-17-xlsx-export-date-filter-design.md`

## Global Constraints

- Wire conventions hold: request `{"method":"export_meetings_xlsx","params":{…}}`, `params` always present; response `{"ok":…}`/`{"err":"one sentence"}`; dates `"YYYY-MM-DD"`; no golden fixture exists for this method (the base64 payload carries no pinned shape) — none is added.
- Refusal sentences are verbatim user text: `"Dates cannot be in the future"`, `"The start date is after the end date"`, `"No 1:1s in the selected date range"`. Existing: `"No 1:1s to export yet"`, `"Unknown timezone: <id>"`. All ride the existing `TomError::Export(String)` arm — no new error variant.
- No panic crosses C; malformed wire input returns the `err` envelope (a bad date string is a malformed request, the `DueReport` precedent).
- No new dependencies anywhere.
- UI test channels only: typed keys, default-action buttons, menu leaves, chords, and the debug focus walk (`TomAppSession.focus`/`activate`). No synthesized mouse.
- Commits: `area: lowercase sentence`, the *why* rides in the message; docs ride with the behavior they document.
- `./tool/dev.sh` order: `cargo test`, debug dylib, `swift test`, Debug `xcodebuild`. `swift test` needs `cargo build -p tom-bridge` first.

## Review Focus

The five input classes the spec implies whose failure a person would feel first; each is pinned in the task named.

1. A meeting landing exactly on `from` or exactly on `to` — inside, not outside (Task 1: both-ends-inclusive test).
2. A near-midnight meeting whose local day is the next day — the range compares the day the sheet prints, not the stored UTC instant (Task 1: Kiritimati test).
3. Today itself as From and/or To — allowed; a meeting today is not the future (Task 1: today-allowed test).
4. An old caller sending only `timezone` — everything, exactly as before (Task 2: the three existing wire tests pass unchanged).
5. A date string that is not a date — the malformed-request envelope, never a crash (Task 2: malformed test).

---

### Task 1: Core — the range, the refusals, the filter

**Files:**
- Modify: `rust/core/src/service/mod.rs` (`export_meetings_xlsx`, ~line 838)
- Test: inline in `rust/core/src/service/xlsx.rs` (the module's own `mod tests`)

**Interfaces:**
- Consumes: nothing new — `TomError::Export(String)`, `chrono::{NaiveDate, Utc, Tz}` all already in scope or imported.
- Produces: `Service::export_meetings_xlsx(&self, timezone: &str, from: Option<NaiveDate>, to: Option<NaiveDate>) -> Result<Vec<u8>>` — Tasks 2–3 call it with these exact types.

**Refusal order (pinned):** timezone parse → reversed range (both ends present, `from > to`) → future (either present end `>` today, today = `Utc::now().with_timezone(&tz).date_naive()`; equal is allowed) → `"No 1:1s to export yet"` (empty table, before any filtering) → filter → `"No 1:1s in the selected date range"` (a range was given, nothing matched). Parameter refusals run before the data reads: a bad range is bad whatever the database holds.

**Filter semantics (pinned):** a meeting is inside when its **local** date — `occurred_at.with_timezone(&tz).date_naive()` — satisfies `d >= from && d <= to`, inclusive both ends. One-sided ranges are open at the missing end (`from` only → `d >= from`; `to` only → `d <= to`), implemented by defaulting the missing ends to `NaiveDate::MIN`/`NaiveDate::MAX`. The filtered rows are what `build_workbook` receives — columns, sheet order, oldest-first rows, and the no-meetings-no-sheet rule all keep working on the filtered set, unchanged.

- [ ] **Step 1: Update the existing call sites and write the failing tests**

Every existing `svc.export_meetings_xlsx("UTC")` / `("Pacific/Kiritimati")` call in `xlsx.rs`'s tests gains `, None, None`. Then add, using the file's existing `person`/`meeting`/`rows`/`sheet_names` helpers (dates via `parse_dt`, UTC zone unless named):

```rust
#[test] fn range_keeps_meetings_whose_local_date_falls_inside()
// Ada: 2026-11-10T10:30Z and 2026-11-24T10:30Z. Range ("2026-11-12","2026-11-30"):
// only the 11-24 row. Range ("2026-11-10","2026-11-24"): both rows — the ends
// are inclusive, the boundary days are the meeting's own days.

#[test] fn range_compares_local_days_not_stored_utc()
// One meeting 2026-06-30T23:30:00Z, tz Pacific/Kiritimati (the sheet prints
// 2026-07-01). Range ("2026-07-01","2026-07-01"): the row is in. Range
// ("2026-06-30","2026-06-30"): "No 1:1s in the selected date range".

#[test] fn start_after_end_is_refused()
// ("2026-06-02","2026-06-01") → err, message == "The start date is after the end date".

#[test] fn future_dates_are_refused()
// from "2035-01-01" → "Dates cannot be in the future"; to "2035-01-01" → same.
// Today is allowed: from = to = Utc::now().with_timezone(tz).date_naive() with tz
// "UTC" → Ok. (A midnight crossing between test and core can only make the
// core's today newer, which keeps today allowed — the test cannot flake.)

#[test] fn one_sided_range_is_open_at_the_missing_end()
// Ada: 2026-11-10 and 2026-11-24. from Some("2026-11-10"), to None → both rows.
// from None, to Some("2026-11-10") → the 11-10 row only.

#[test] fn empty_window_says_its_own_sentence()
// Meetings exist; range ("2020-01-01","2020-12-31") →
// "No 1:1s in the selected date range". Empty database + a range →
// "No 1:1s to export yet" — the empty table's sentence wins.

#[test] fn person_with_no_meeting_in_range_gets_no_sheet()
// Ada's only meeting is outside the range, Bob's inside → sheet_names == ["Bob"].
```

- [ ] **Step 2: Run to verify the new tests fail**

Run: `cargo test -p tom-core xlsx`
Expected: compile failure (wrong number of arguments) — the signature does not exist yet.

- [ ] **Step 3: Implement in `service/mod.rs`**

Change the signature to `(&self, timezone: &str, from: Option<NaiveDate>, to: Option<NaiveDate>)`. After the timezone parse, in the pinned order: reversed-range refusal; future refusal (`Utc::now().with_timezone(&tz).date_naive()`); the existing empty-table refusal; then the filter — normalize the range to `(lo, hi)` with `NaiveDate::MIN`/`NaiveDate::MAX` defaults, keep meetings whose `occurred_at.with_timezone(&tz).date_naive()` falls inside, and if a range was given (either end `Some`) and nothing matched, refuse with the empty-window sentence. Pass the filtered rows to `xlsx::build_workbook` (schema union and everything else keep working on what they are handed). Document the one-sided-open rule and the local-day comparison in the method's doc comment, in the file's register.

- [ ] **Step 4: Run to verify**

Run: `cargo test -p tom-core`
Expected: PASS — the whole core suite, the existing xlsx tests included (they now pin "no range = everything" by passing `None, None`).

- [ ] **Step 5: Commit**

```bash
git add rust/core/src/service/mod.rs rust/core/src/service/xlsx.rs
git commit -m "core: the Excel export takes an optional date range, compared against the local day the sheet prints — a reversed or future range is refused before any data is read, and a range that matches nothing says its own sentence"
```

---

### Task 2: Wire — two optional params on the method

**Files:**
- Modify: `rust/bridge/src/ffi/dispatch.rs` (the `ExportMeetingsXlsx` variant ~line 310, the arm ~line 545)
- Test: `rust/bridge/tests/dispatch_test.rs` (the export block ~line 1244)

**Interfaces:**
- Consumes: `Service::export_meetings_xlsx(&str, Option<NaiveDate>, Option<NaiveDate>)` (Task 1).
- Produces: wire method `export_meetings_xlsx`, params `timezone` (required), `from`/`to` (optional `"YYYY-MM-DD"`, `#[serde(default)]`, null or missing both read as absent); the `ok` payload is unchanged.

- [ ] **Step 1: Write the failing tests**

In the export block, beside the existing three (which must pass **unchanged** — Review Focus 4):

```rust
#[test] fn export_meetings_xlsx_accepts_a_date_range()
// exported_meetings_service() (its meeting is 2026-11-10T10:30Z):
// params timezone UTC + from "2026-11-01" + to "2026-11-30" → ok, base64-decodes,
// starts with b"PK". The same meeting with from "2026-01-01" to "2026-01-31" →
// err "No 1:1s in the selected date range".

#[test] fn export_meetings_xlsx_refuses_a_future_range()
// from "2035-01-01" → err starts_with "Dates cannot be in the future".

#[test] fn export_meetings_xlsx_refuses_start_after_end()
// from "2026-06-02" to "2026-06-01" → err == "The start date is after the end date".

#[test] fn export_meetings_xlsx_refuses_a_malformed_date()
// from "not-a-date" → err (the malformed-request envelope, starts_with "malformed request").
```

- [ ] **Step 2: Run to verify the new tests fail**

Run: `cargo test -p tom-bridge export`
Expected: the four new tests FAIL (params ignored or refused differently); the three existing ones PASS.

- [ ] **Step 3: Implement in `dispatch.rs`**

The variant gains `#[serde(default)] from: Option<NaiveDate>` and `#[serde(default)] to: Option<NaiveDate>` (`NaiveDate` is already imported; the variant's doc comment grows one line naming the range). The arm passes them through: `service.export_meetings_xlsx(&timezone, from, to)`.

- [ ] **Step 4: Run to verify**

Run: `cargo test -p tom-bridge`
Expected: PASS — the whole bridge suite; the three existing export tests untouched and green is the backward-compatibility proof.

- [ ] **Step 5: Commit**

```bash
git add rust/bridge/src/ffi/dispatch.rs rust/bridge/tests/dispatch_test.rs
git commit -m "bridge: export_meetings_xlsx takes the optional from/to date params — missing or null reads as absent, so an old caller's request is still the whole database"
```

---

### Task 3: Swift service + the shell's sheet flag

**Files:**
- Modify: `swift/Sources/TomKit/TomService.swift` (`exportMeetingsXlsx`, ~line 468)
- Modify: `swift/Sources/TomKit/AppModel.swift` (beside `personFormPresented`, ~line 81)
- Test: `swift/Tests/TomKitTests/BridgeAndServiceTests.swift` (beside `testExportMeetingsXlsxReturnsTheWorkbookBytes`, ~line 417)

**Interfaces:**
- Consumes: the wire method with `from`/`to` (Task 2); `CalendarDay` (the `"YYYY-MM-DD"` codec, `Domain.swift`); `AnyEncodable` wraps a `CalendarDay?` — a wrapped nil encodes null, which serde reads as absent (the Bridge.swift comment pins this).
- Produces: `TomService.exportMeetingsXlsx(timezone: String, from: CalendarDay? = nil, to: CalendarDay? = nil) throws -> Data` — the defaults keep every existing caller source-compatible; `AppModel.exportSheetPresented: Bool` (default `false`) — Task 4's sheet presents on it.

- [ ] **Step 1: Write the failing tests**

In `BridgeAndServiceTests`, beside the existing export test (same seeding style it uses — meetings on known UTC days):

```swift
// A range that matches nothing throws the core's sentence:
//   XCTAssertThrowsError(try service.exportMeetingsXlsx(timezone: "UTC",
//       from: day(2020,1,1), to: day(2020,12,31))) — message
//   "No 1:1s in the selected date range".
// A future range throws "Dates cannot be in the future" (from = tomorrow-ish,
//   a year ahead — no midnight race).
// A range covering the seeded meeting returns Data starting with the zip magic
//   0x50 0x4B; the no-range call still returns bytes (the defaults ride).
```

- [ ] **Step 2: Run to verify the new tests fail**

Run: `cargo build -p tom-bridge && cd swift && swift test --filter ExportMeetings`
Expected: compile failure — the new parameters do not exist.

- [ ] **Step 3: Implement**

`TomService.exportMeetingsXlsx` grows `from: CalendarDay? = nil, to: CalendarDay? = nil` and sends `params(("timezone", timezone), ("from", from), ("to", to))`; its doc comment gains one line on the optional range. `AppModel` gains `public var exportSheetPresented = false` beside `personFormPresented`, with the same comment register (the one flag both doors and the sheet agree on).

- [ ] **Step 4: Run to verify**

Run: `cd swift && swift test`
Expected: PASS — the whole native suite; the existing export test unchanged and green.

- [ ] **Step 5: Commit**

```bash
git add swift/Sources/TomKit/TomService.swift swift/Sources/TomKit/AppModel.swift swift/Tests/TomKitTests/BridgeAndServiceTests.swift
git commit -m "TomKit: the export call carries the optional date range, and the model grows the flag the export sheet presents on"
```

---

### Task 4: The sheet, the doors, the gate

**Files:**
- Create: `swift/Sources/TomKitUI/ExportMeetingsSheet.swift`
- Modify: `swift/Sources/TomKitUI/TomRootView.swift` (`runExportMeetingsXlsx`, ~line 212; the `.sheet` stack, ~line 141)
- Modify: `swift/Sources/TomKitUI/TomIdentifiers.swift` (the export keys, ~line 209)
- Test: `swift/Tests/TomKitTests/ExportSheetGateTests.swift` (new — the pinned statics pattern)

**Interfaces:**
- Consumes: `TomService.exportMeetingsXlsx(timezone:from:to:)`, `AppModel.exportSheetPresented` (Task 3); `CalendarDay(localDate: Date)` (the picker-day → wire-day bridge, `CalendarSheets` line 213); `FocusWalkModifier`/`focusReport` (the sheet-claims-the-window pattern, `RestoreConfirmView`).
- Produces: `ExportMeetingsSheet(model: AppModel)`; `TomRootView.runExportMeetingsXlsx(model:)` (now the door — sets the flag) and `TomRootView.runExportMeetingsXlsx(model:from:to:)` (the flow — bytes, panel, write, banner); identifiers `exportRange` = `"export-range"`, `exportFrom` = `"export-from"`, `exportTo` = `"export-to"`, `exportGo` = `"export-go"`, walk-only `rangeRecentWeek` = `"range-recent-week"`, `rangeAncient` = `"range-ancient"`; the gate static `ExportMeetingsSheet.rangeGate(from: Date, to: Date) -> String?`.

**The sheet's shape (pinned):** title "Export 1:1s"; a `Toggle("Restrict to a date range")`, off by default — turning it on always initializes From = 30 days ago and To = today (fresh every open; the switch off is today's behavior); when on, two date-only `DatePicker`s capped `in: ...Date()` (today is the last selectable day — future unreachable through the picker); an in-body reason line (the `validationError` id, the record/edit sheet's pattern) while the gate stands, and Export disabled; toolbar Cancel (`.cancelAction`, Escape) and Export (`.defaultAction`, the `exportGo` id). Export dismisses first, then runs the flow (the restore sheet's order). Cancel dismisses silently — nothing was attempted, unlike the save panel's cancel where a file choice was already faced. The walk: stops `[.range, .from, .to, .recentWeek, .ancient, .cancel, .go]` in that order; `.range` activation toggles the switch through the same code its button runs; `.from`/`.to` write `@FocusState` exactly as the calendar sheets' picker stops do; `.recentWeek`/`.ancient` are walk-only value stops (the `add-today` precedent — no visible control carries them) that turn the range on at a recent week (7 days ago…today) and an ancient empty window (400…390 days ago) through the view's own state code; `.cancel` dismisses; `.go` exports. Scope `.main`; the focus-report leaf gates on walk ownership exactly like `RestoreConfirmView`'.

- [ ] **Step 1: Write the failing gate test**

`ExportSheetGateTests.swift` (TomKitTests imports TomKitUI, the `TomRootViewTests` pattern): `rangeGate` returns nil for equal days, for From before To, and across a same-day difference of hours (pickers hold times within the day); returns `"The start date is after the end date"` — verbatim, the core's own sentence — for From after To. Build the test days as local midnights via `Calendar.current`.

- [ ] **Step 2: Run to verify it fails**

Run: `cargo build -p tom-bridge && cd swift && swift test --filter ExportSheetGate`
Expected: compile failure — `ExportMeetingsSheet` does not exist.

- [ ] **Step 3: Implement the sheet, the identifiers, the doors**

Create `ExportMeetingsSheet.swift` per the pinned shape (the `#if DEBUG` walk state and stops inside debug gates, as every walking view does). Add the six identifiers to `TomIdentifiers` with the file's comment register (the walk-only pair named as such, the `addToday` precedent). In `TomRootView`: the toolbar button and the existing static both become the door (`model.exportSheetPresented = true`); the flow moves to the `from:`/`to:` overload, which passes the dates (nil when the switch is off) to `exportMeetingsXlsx`; add `.sheet(isPresented: $model.exportSheetPresented) { ExportMeetingsSheet(model: model) }` to the shell's sheet stack beside the person form. `TomApp.swift`'s floor claim and the toolbar button need no edit — both already call the door. The command's tooltip stays: the command still writes the workbook; the range is an optional refinement (CommandRouterTests unchanged).

- [ ] **Step 4: Run to verify**

Run: `cd swift && swift test && cd .. && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project app/macos/Runner.xcodeproj -scheme Runner -configuration Debug -derivedDataPath app/build/macos build`
Expected: PASS — the suite (gate test green) and the app builds.

- [ ] **Step 5: Commit**

```bash
git add swift/Sources/TomKitUI/ExportMeetingsSheet.swift swift/Sources/TomKitUI/TomRootView.swift swift/Sources/TomKitUI/TomIdentifiers.swift swift/Tests/TomKitTests/ExportSheetGateTests.swift
git commit -m "TomKitUI: the export door opens a sheet whose optional range never reaches a future day — the pickers cap at today, a reversed range stands as an in-body reason with Export shut, and the walk drives the sheet the way every other sheet is driven"
```

---

### Task 5: The UI suite — wire the unwired file, ride the sheet beat

**Files:**
- Modify: `app/macos/Runner.xcodeproj/project.pbxproj` (wire `MeetingsExportTests.swift` — written 2026-12-07, never compiled: a `PBXFileReference` + `PBXBuildFile` pair with the next unused `AA80…`/`AA81…` numbers, the RunnerUITests group's children list ~line 185–199, and the RunnerUITests Sources phase ~line 389–403, mirroring the `RecapFlowTests` entries exactly)
- Modify: `app/macos/RunnerUITests/MeetingsExportTests.swift` (the three existing tests gain the sheet beat; two new tests)

**Interfaces:**
- Consumes: the sheet and its walk stops (Task 4); `TomAppSession.menu`/`focus`/`activate`/`chord`; the existing `meetingsSeed()` (Alice 9 and 2 days ago, Bob 4 days ago — the recent week covers the 2- and 4-day meetings, the ancient window covers none).
- Produces: the export flow suite compiled into RunnerUITests for the first time.

- [ ] **Step 1: Update the three existing tests for the sheet beat**

The menu leaf and the chord now open the sheet, not the panel. Each test: after the menu/chord, `TomAppSession.focus(app, identifier: "export-go")` then `activate(app)` — the sheet's Export, whose callback is the button's own code — and the existing beats (focused name field, ⌘⇧G path, Return Return, zip magic, banner) follow unchanged. The cancel test's Escape-on-panel beat becomes: `focus(app, identifier: "cancel")`, `activate(app)`, then assert the sheet is gone (no focused field, no `export-range` element) — the chord test keeps its name and its point: the chord opens what the menu opens.

- [ ] **Step 2: Add the two range tests**

```swift
// testAncientRangeRefusesWithoutAPanel: seed → menu → focus "range-ancient" →
// activate → focus "export-go" → activate → banner containing
// "No 1:1s in the selected date range"; no save panel ever stands (the
// focused-field check the empty-database test already uses).
// testRecentWeekRangeExportsTheWorkbook: seed → menu → focus "range-recent-week"
// → activate → focus "export-go" → activate → the panel beats (⌘⇧G, typed path,
// Returns) → file exists, PK magic, banner names the chosen path. Row-level
// pinning is the core's business; the runner-side honest check stays the zip.
```

- [ ] **Step 3: Wire the file into the pbxproj and build-for-testing**

Make the pbxproj edits, then:

Run: `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project app/macos/Runner.xcodeproj -scheme Runner -destination 'platform=macOS' build-for-testing`
Expected: BUILD SUCCEEDED — the file compiles into RunnerUITests for the first time. (The full suite runs after Task 6's docs land — it is ~1 hour, needs the screen unlocked, and must never overlap another xcodebuild/swift run.)

- [ ] **Step 4: Commit**

```bash
git add app/macos/Runner.xcodeproj/project.pbxproj app/macos/RunnerUITests/MeetingsExportTests.swift
git commit -m "tests: the export flow suite rides the sheet beat, and MeetingsExportTests — written for the first cut and never wired into the project, so never compiled — joins RunnerUITests with the two range witnesses beside it"
```

---

### Task 6: Write it down, then the whole loop

**Files:**
- Modify: `DESIGN.md` (the Excel export section, ~line 632)
- Modify: `README.md` (the export paragraph, ~line 166)

- [ ] **Step 1: Update DESIGN.md**

One paragraph in the section's register: the door opens a sheet first; the range is optional (the switch off is everything, as before); the pickers cap at today and the core re-checks anyway — a future day is refused whatever reached it, a reversed range refused before any data is read; the filter compares the local day the sheet prints, inclusive both ends, one-sided open at the missing end; a person with no meeting inside the range gets no sheet; the empty window says "No 1:1s in the selected date range", a different fact from the empty database's sentence.

- [ ] **Step 2: Update README.md**

One sentence in the export paragraph: the export can be restricted to a date range, and the range is optional — everything, as before, unless a span is chosen.

- [ ] **Step 3: Run the whole loop**

Run: `./tool/dev.sh`
Expected: every stage green — cargo test, debug dylib, swift test, Debug xcodebuild.

- [ ] **Step 4: Commit the docs**

```bash
git add DESIGN.md README.md
git commit -m "docs: the Excel export's date range — the sheet, the optional span, the local-day comparison, and the two refusals, written down where the export is described"
```

- [ ] **Step 5: The XCUITest suite (the user's named gate)**

Screen unlocked, no other xcodebuild/swift run alive, no stray TOM instance:

Run: `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project app/macos/Runner.xcodeproj -scheme Runner -destination 'platform=macOS' test -only-testing:RunnerUITests`
Expected: the suite passes — the wired `MeetingsExportTests` included. Report the test count and wall time; a locked screen or a busy runner means the suite is handed to the user with this exact command and reported unrun, never implied green.

---