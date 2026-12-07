# Excel 1:1 Export Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A second export door — toolbar button + File menu item (⌘⇧E) — that writes the saved 1:1s to an Excel workbook: one sheet per person, one row per 1:1 with its notes.

**Architecture:** The workbook is built in `tom-core` (Swift has no xlsx writer; all content logic lives in the core) via the new `rust_xlsxwriter` dependency. The bytes cross the C ABI as one base64 string in a new `export_meetings_xlsx` wire method, keeping the wire JSON-with-strings-only. The app writes the file through the same `NSSavePanel` flow as the JSON backup.

**Tech Stack:** Rust (tom-core, tom-bridge), Swift 6 strict concurrency (TomKit/TomKitUI), `rust_xlsxwriter` (core), `base64` (bridge), `calamine` (core dev-dependency, test read-back only).

**Spec:** `superpowers/specs/2026-12-07-meetings-xlsx-export-design.md`

## Global Constraints

- Wire: request `{"method":"export_meetings_xlsx","params":{"timezone":"<IANA id>"}}`; success `{"ok":"<base64 STANDARD of the .xlsx bytes>"}`; failure `{"err":"one sentence for the user"}`. No golden fixture changes — a plain string response carries no pinned shape.
- No panic crosses C; error sentences are the user-visible text.
- UI surface: one toolbar button, one File menu item, one banner sentence each. No settings, no CSV, no styling beyond a bold header row.
- Dates/times in the workbook are the *local* zone named by the `timezone` param (the app sends `TimeZone.current.identifier`), formatted `YYYY-MM-DD` and `HH:MM` (24-hour).
- House style: Rust edition 2024; commits `area: lowercase sentence` straight to main as each task completes; README updates ride in the same work as the behavior they document.
- Verification loop after every task (order matters): `cargo test --workspace`, `cargo build -p tom-bridge`, `(cd swift && swift test)` — or `./tool/dev.sh` for the whole loop including the Debug `xcodebuild`.
- The XCUITest flow suite is **manual** (~35 min, unlocked screen, never concurrent with another xcodebuild/swift run). It is handed to the user at the end, not run by the loop.

## Review Focus

Failure classes the spec implies but whose code a single test could miss:

1. A person name that trips Excel's sheet-name rules (`[]:*?/\`, >31 chars) → the workbook still builds, under a sanitized name. (Task 1)
2. Two people whose names collide after sanitizing (`Ada` and `ada`) → both keep their sheet, the second suffixed. (Task 1)
3. A meeting stored near midnight in a far timezone (23:30 UTC read at +14) → the row lands on the *next* local day, not the stored one. (Task 1)
4. Notes containing newlines, commas and quotes → one whole cell, read back byte-identical. (Task 1)
5. No 1:1s saved at all → the sentence "No 1:1s to export yet" appears and no panel opens. (Task 1 core half, Task 5 panel half)

---

### Task 1: The core workbook builder

**Files:**
- Modify: `Cargo.toml` (workspace deps: add `rust_xlsxwriter`)
- Modify: `rust/core/Cargo.toml` (dep `rust_xlsxwriter`; dev-dep `calamine`)
- Modify: `rust/core/src/error.rs` (one new variant)
- Create: `rust/core/src/service/xlsx.rs` (private module, with its tests inline — the `restore.rs` pattern)
- Modify: `rust/core/src/service/mod.rs` (`mod xlsx;` + the public method)
- Test: inline in `rust/core/src/service/xlsx.rs`

**Interfaces:**
- Consumes: `people::list(&conn, true)`, `meetings::list_all(&conn)`, `domain::{Meeting, Person}`, `chrono_tz::Tz` (already a core dependency, parsed in `service/ics.rs` the same way).
- Produces: `Service::export_meetings_xlsx(&self, timezone: &str) -> Result<Vec<u8>>` — the whole workbook as bytes. Errors: `"No 1:1s to export yet"` (no meetings in the table), `"Unknown timezone: <id>"`, the new `TomError::Xlsx` arm (Display: `"The Excel workbook could not be written"`).

The `rust_xlsxwriter` API was verified against docs.rs on 2026-12-07: `Workbook::new()`, `workbook.add_worksheet() -> &mut Worksheet` (sequential), `worksheet.set_name("…")?`, `worksheet.write(row, col, value)?`, `worksheet.write_blank(row, col, None::<&str>, &format)?`, `worksheet.write_with_format(row, col, value, &format)?`, `Format::new().set_bold()`, `workbook.save_to_buffer()? -> Vec<u8>`. If a signature differs at build time, the docs.rs page is the authority; note the drift in the commit message.

- [ ] **Step 1: Add the dependencies**

`cargo add rust_xlsxwriter --workspace`, then in `rust/core/Cargo.toml` `[dev-dependencies]` add `calamine` (latest; it is test-only read-back). Reformat the workspace `[workspace.dependencies]` entry to the file's existing style (version + comment where the sibling entries carry one).

- [ ] **Step 2: Write the failing tests in `rust/core/src/service/xlsx.rs`**

Read-back goes through `calamine` (`Xlsx::new(BufReader::new(&buf))`, iterate sheets, read cells as strings). Build databases with the module's existing `open_in_memory` + `Service` seeding helpers the same way `restore.rs`'s tests seed. Tests:

- `workbook_carries_one_sheet_per_person_with_meetings` — people Ada (2 meetings), Bob (1), Carol (none); sheets are exactly `["Ada","Bob"]` in that order; Ada's sheet has the bold-header row `Date | Time | Summary | Duration (min) | Channel | Notes` (assert values, not the bold flag) then her meetings oldest-first; a `duration_min: None` meeting leaves its Duration cell empty; a `channel: None` meeting leaves Channel empty.
- `sheet_names_sanitize_and_dedup` — people `"Ada/Love?"` (sheet `"Ada Love"`), `"A"` + `"a"` (sheets `"A"`, `"A 2"`), and one 40-character name (sheet truncated to 31). Empty after stripping (`"[]"`) yields `"Untitled"`.
- `local_date_crosses_midnight` — one meeting at `2026-06-30T23:30:00Z`, `timezone "Pacific/Kiritimati"` (+14) → Date cell `2026-07-01`, Time cell `13:30`.
- `notes_with_newlines_commas_and_quotes_land_whole` — notes exactly `Line 1, with "quotes"\nline 2` → one cell reading back byte-identical.
- `empty_database_refuses_with_the_users_sentence` — `err` message is exactly `"No 1:1s to export yet"`.
- `unknown_timezone_is_refused` — `timezone "Not/AZone"` → `err` message starts `"Unknown timezone:"`.

- [ ] **Step 3: Run them and watch them fail**

Run: `cargo test -p tom-core xlsx`
Expected: compile failure (no `xlsx` module yet) or the assertions failing.

- [ ] **Step 4: Implement**

- `error.rs`: add the `Xlsx(#[source] rust_xlsxwriter::XlsxError)` variant (or `#[from]`, matching the file's existing arm style) with Display `"The Excel workbook could not be written"`.
- `xlsx.rs`:
  - `sanitize_sheet_name(name: &str) -> String` — replace each of `[]:*?/\` with a space, trim, truncate to 31 chars, fall back to `"Untitled"` when empty.
  - `build_workbook(people: &[Person], meetings: &[Meeting], tz: &chrono_tz::Tz) -> Result<Vec<u8>>` — keep people who have ≥1 meeting, sort them case-insensitively by name (the due queue's lowercase-cmp rule); de-duplicate sanitized names case-insensitively, suffixing `" 2"`, `" 3"`, … and re-truncating to 31; per sheet: bold header row, then that person's meetings by `occurred_at` ascending (ties by `id`), each row `m.occurred_at.with_timezone(tz)` formatted `%Y-%m-%d` / `%H:%M`, then summary, `duration_min` (blank when `None`), `channel` (blank when `None`), `notes_md`.
  - `Service::export_meetings_xlsx` in `mod.rs`: parse the timezone like `ics.rs` does (one failure sentence `"Unknown timezone: {id}"`), load `people::list(&conn, true)` + `meetings::list_all(&conn)`, refuse with `"No 1:1s to export yet"` when there are no meetings, else `build_workbook(...).save_to_buffer()`.
- [ ] **Step 5: Run the tests and the workspace**

Run: `cargo test --workspace`
Expected: PASS (new tests + all existing).

- [ ] **Step 6: Commit**

```bash
git add Cargo.toml rust/core/Cargo.toml rust/core/src/error.rs rust/core/src/service/xlsx.rs rust/core/src/service/mod.rs
git commit -m "core: export the saved 1:1s as a per-person Excel workbook

One sheet per person who has at least one meeting (alphabetical, archived
included), rows oldest first, local dates and times named by the caller's
timezone — a 23:30Z row read at +14 belongs to the next day. Sheet names
are sanitized for Excel's rules and de-duplicated; no-meetings and unknown
timezone both refuse with one user sentence before a byte is written."
```

---

### Task 2: The wire method

**Files:**
- Modify: `Cargo.toml` (workspace dep `base64`)
- Modify: `rust/bridge/Cargo.toml` (dep `base64`)
- Modify: `rust/bridge/src/ffi/dispatch.rs` (one `Request` variant, one match arm)
- Test: `rust/bridge/tests/dispatch_test.rs`

**Interfaces:**
- Consumes: `Service::export_meetings_xlsx(&str) -> Result<Vec<u8>>` (Task 1).
- Produces: wire method `export_meetings_xlsx`, single param `timezone: String`; the `ok` payload is the workbook bytes base64-encoded STANDARD (the wire stays JSON-with-strings-only — the app decodes).

- [ ] **Step 1: Write the failing tests in `rust/bridge/tests/dispatch_test.rs`**

Seed an in-memory service with one person and one meeting (the file's existing seeding helpers). Tests:

- `export_meetings_xlsx_returns_base64_workbook_bytes` — dispatch `{"method":"export_meetings_xlsx","params":{"timezone":"UTC"}}` → `ok: true`; the `ok` value base64-decodes and starts with the zip magic `PK\x03\x04`.
- `export_meetings_xlsx_refuses_an_unknown_timezone` — `timezone "Not/AZone"` → `err` envelope whose message starts `"Unknown timezone:"`.
- `export_meetings_xlsx_requires_its_timezone_param` — `params: {}` → `err` envelope (malformed request).

- [ ] **Step 2: Run them and watch them fail**

Run: `cargo test -p tom-bridge`
Expected: the three new tests fail (unknown method).

- [ ] **Step 3: Implement in `dispatch.rs`**

- `Request`: in the Backup section, directly after `ExportJson {}`:
  ```rust
  ExportMeetingsXlsx { timezone: String },
  ```
- `call`:
  ```rust
  ExportMeetingsXlsx { timezone } => wire(
      base64::engine::general_purpose::STANDARD.encode(service.export_meetings_xlsx(&timezone)?),
  ),
  ```
  (Add `base64 = { workspace = true }` to the bridge's `[dependencies]` and the workspace entry.)

- [ ] **Step 4: Run the workspace**

Run: `cargo test --workspace`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add Cargo.toml rust/bridge/Cargo.toml rust/bridge/src/ffi/dispatch.rs rust/bridge/tests/dispatch_test.rs
git commit -m "bridge: add the export_meetings_xlsx wire method

The workbook bytes ride as one base64 string so the wire stays
JSON-with-strings-only, the same one-sentence error contract as every
other method."
```

---

### Task 3: The Swift service call and the command declaration

**Files:**
- Modify: `swift/Sources/TomKit/TomService.swift`
- Modify: `swift/Sources/TomKit/CommandRouter.swift`
- Modify: `swift/Sources/TomKit/Support.swift`
- Modify: `swift/Sources/TomKitUI/TomIdentifiers.swift`
- Test: `swift/Tests/TomKitTests/BridgeAndServiceTests.swift`

**Interfaces:**
- Consumes: the wire method from Task 2 (needs the debug dylib rebuilt: `cargo build -p tom-bridge` before `swift test`).
- Produces:
  - `TomService.exportMeetingsXlsx(timezone: String) throws -> Data` — calls `export_meetings_xlsx` with `params(("timezone", timezone))`, base64-decodes the `ok` string into `Data`; a decode failure (contractually unreachable) throws the service's existing wire-failure error type with the sentence `"The export could not be read"`.
  - `TomCommand.exportMeetings` — label `"Export 1:1s…"`, tooltip `"Write the 1:1s and their notes to an Excel workbook, one sheet per person"`, key `"E"`, shift.
  - `Support.meetingsExportSuggestedName(at date: Date = Date(), timeZone: TimeZone = .current) -> String` — `"tom-one-on-ones-\(fileStamp(date, timeZone: timeZone)).xlsx"`, beside `exportSuggestedName` with the same local-stamp rationale.
  - `TomIdentifiers.exportMeetings = "export-meetings"`.

- [ ] **Step 1: Write the failing test in `BridgeAndServiceTests.swift`**

- `exportMeetingsXlsxReturnsWorkbookBytes` — seed through the test service helpers if the file seeds, otherwise call against a live bridge database as the file's other round-trips do: the returned `Data` is non-empty and starts with `0x50, 0x4B` (`PK`).

- [ ] **Step 2: Run it and watch it fail**

Run: `cargo build -p tom-bridge && (cd swift && swift test --filter BridgeAndServiceTests)`
Expected: FAIL (no such method).

- [ ] **Step 3: Implement**

- `TomService.swift`: the method, in the "Backup and restore" section beside `exportJson`.
- `CommandRouter.swift`: the new case (declare it after `exportBackup` — `TomCommand` is `CaseIterable`, and the menus read the cases in order); its `label`/`tooltip`/`key` arms; extend `shift` to `self == .calendarFeeds || self == .exportMeetings`; update the `reservedMacChords` comment's claimed-letters list to include the new chord (⌘⇧E does not collide with the reserved set — the disjointness test must stay green).
- `Support.swift`: the suggested-name function.
- `TomIdentifiers.swift`: the identifier beside `export`.

- [ ] **Step 4: Run the Swift suite**

Run: `(cd swift && swift test)`
Expected: PASS (including `CommandRouterTests`' chord disjointness).

- [ ] **Step 5: Commit**

```bash
git add swift/Sources/TomKit/TomService.swift swift/Sources/TomKit/CommandRouter.swift swift/Sources/TomKit/Support.swift swift/Sources/TomKitUI/TomIdentifiers.swift swift/Tests/TomKitTests/BridgeAndServiceTests.swift
git commit -m "swift: declare the Export 1:1s command and its wire call

⌘E stays the JSON backup; ⌘⇧E is the new door, one TomCommand
declaration feeding button, menu and chord alike."
```

---

### Task 4: The door — toolbar button, floor claim, menu item

**Files:**
- Modify: `swift/Sources/TomKitUI/TomRootView.swift` (second toolbar item + `runExportMeetingsXlsx`)
- Modify: `app/macos/Runner/TomApp.swift` (the floor claim + the File menu button)

**Interfaces:**
- Consumes: `TomService.exportMeetingsXlsx(timezone:)`, `TomCommand.exportMeetings`, `TomIdentifiers.exportMeetings`, `meetingsExportSuggestedName()`, `TestHooks.panelDirectory` (DEBUG, same seam as the backup panel).
- Produces: `TomRootView.runExportMeetingsXlsx(model: AppModel)` (public static, the shape of `runExportBackup`) — the function both doors run.

- [ ] **Step 1: Implement in `TomRootView.swift`**

- Toolbar: a second `ToolbarItem(placement: .automatic)` directly after the Export Backup one — `Button { Self.runExportMeetingsXlsx(model: model) } label: { Label("Export 1:1s", systemImage: "tablecells") }`, `.help(TomCommand.exportMeetings.tooltip)`, `.accessibilityIdentifier(TomIdentifiers.exportMeetings)`. Update the toolbar's comment: the shell now holds the two export doors, each belonging to the whole database.
- `runExportMeetingsXlsx(model:)` — a line-for-line mirror of `runExportBackup` with three differences: it calls `model.service.exportMeetingsXlsx(timezone: TimeZone.current.identifier)`; the panel proposes `meetingsExportSuggestedName()`; it writes `Data` (`try data.write(to: url, options: .atomic)`). Cancel says `"Export cancelled"`, success `"Exported to \(url.path)"`, every throw `publishProblem` — the backup's sentences, the same flow.

- [ ] **Step 2: Wire the shell in `TomApp.swift`**

- Floor claim: `.exportMeetings: { TomRootView.runExportMeetingsXlsx(model: model) }` beside `.exportBackup`.
- `TomCommands` File group: `commandButton(.exportMeetings)` directly after `commandButton(.exportBackup)`; update the group's comment (the record, then the two export doors, then the backup pair and its undo).

- [ ] **Step 3: Build the app**

Run: `./tool/dev.sh` (the whole loop, ending in the Debug xcodebuild build)
Expected: PASS — this is the compile check for the shell change; there is no unit test that can press a toolbar button.

- [ ] **Step 4: Commit**

```bash
git add swift/Sources/TomKitUI/TomRootView.swift app/macos/Runner/TomApp.swift
git commit -m "app: add the Export 1:1s toolbar door and its menu item

One function behind button, menu leaf and ⌘⇧E, the backup door's exact
flow: the panel proposes the stamped name, the chosen path wins, and the
banner names it."
```

---

### Task 5: The flow tests and the write-down

**Files:**
- Create: `app/macos/RunnerUITests/MeetingsExportTests.swift`
- Modify: `README.md` (the export paragraph and the Menus & keys list)

**Interfaces:**
- Consumes: everything Tasks 1–4 produce; the XCUITest channels proven in `ExportFlowTests` (menu leaf for the command, the panel's focused name field as its gate, ⌘⇧G + typed path + Return for the save, Escape for cancel — the panel's Save/Cancel buttons never bridge into the app's query tree, its keys always reach it). The seed supports a meeting's `"notes"` key (`TestSeed`).

- [ ] **Step 1: Write `MeetingsExportTests.swift`**

Mirror `ExportFlowTests`' structure (same `focusedField` helper, same scratch/launch pattern, `"never": true` in every seed so no feed pass stirs).

- `testExportWritesAWorkbookAndNamesThePath` — seed two people: Alice with two meetings (the older one's notes `Decided to split, the work\nNext: draft`, an item on it) and Bob with one. Drive `File → "Export 1:1s…"`; assert the panel's suggested name has prefix `tom-one-on-ones-`; ⌘⇧G to `<scratch>/chosen.xlsx`, Return, Return; wait for the file; assert its first two bytes are `0x50 0x4B`; assert a banner containing `Exported to` and `chosen.xlsx`.
- `testChordOpensThePanelTheMenuLeafOpens` — press the ⌘⇧E chord (`TomAppSession.chord(app, "⇧e")`); assert the focused name field appears with the `tom-one-on-ones-` prefix; Escape; assert `Export cancelled`.
- `testEmptyDatabaseRefusesWithoutAPanel` — seed with no meetings (`"never": true` only); drive the menu leaf; assert a banner reading exactly `No 1:1s to export yet` and that no focused text field ever appears within 10 seconds (no panel).

- [ ] **Step 2: Update `README.md`**

- The export paragraph (the one opening "The shell also exports the whole database…"): add the second door — what the workbook holds (one sheet per person who has a meeting, alphabetical, archived included; the six columns; local dates and times; the meeting's own notes verbatim), where it leaves from (the toolbar button beside Export Backup, the File item, ⌘⇧E), the suggested name, and the empty case's sentence.
- Menus & keys: add ⌘⇧E to the command list wherever ⌘E is written.

- [ ] **Step 3: Run what can run**

Run: `./tool/dev.sh`
Expected: PASS (the new XCUITest file compiles in the Debug build; it does not run).

- [ ] **Step 4: Hand the UI suite to the user** (do not run it here)

```
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
  xcodebuild -project app/macos/Runner.xcodeproj -scheme Runner \
  -destination 'platform=macOS' test -only-testing:RunnerUITests
```

- [ ] **Step 5: Commit**

```bash
git add app/macos/RunnerUITests/MeetingsExportTests.swift README.md
git commit -m "tests: cover the Excel export flow and write it down

The proven panel channels carry the new door: menu leaf for the save
beat, the ⌘⇧E chord for the panel gate, and the empty database refuses
with its sentence and no panel."
```

---

## Final gate

- `./tool/dev.sh` green (cargo test → debug dylib → swift test → Debug build).
- The XCUITest command above handed to the user with the report: not run by the agent, ~35 min, unlocked screen.
- No golden fixture regeneration was needed (string response, no new pinned shape).
