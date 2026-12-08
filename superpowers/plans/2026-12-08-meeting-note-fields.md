# Meeting Note Fields Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [x]`) syntax for tracking.

**Goal:** Four multi-line markdown note fields per meeting — Roses, Thorns, Help Needed, Other Notes — recorded, edited (with preview), viewed rendered, searched, exported, and restored, with the database migrated in-app on upgrade.

**Architecture:** One SQLite migration (rename `notes_md` → `other_notes_md`, add three columns, rebuild `meetings_fts`) rides the existing rusqlite_migration path; the wire carries the four fields under snake_case keys pinned by regenerated golden fixtures; a hand-rolled block parser in TomKit + Foundation `AttributedString(markdown:)` renders markdown with zero new dependencies; a new read-only viewer sheet renders past 1:1s while the record and edit screens gain the four fields.

**Tech Stack:** Rust (tom-core, tom-bridge, rusqlite_migration, sqlite FTS5), Swift 6 (TomKit, TomKitUI, SPM, zero external deps), SwiftUI (macOS 26), XCUITest.

**Spec:** `superpowers/specs/2026-12-08-meeting-note-fields-design.md` — the plan argues from the spec; executors read both.

## Global Constraints

- Wire: `params` always present; response `{"ok":…}`/`{"err":…}`; snake_case keys via the bridge's `convertToSnakeCase`/`convertFromSnakeCase` (Swift `Domain.swift` has no custom CodingKeys — renames map automatically).
- Golden fixtures pinned by both suites: wire-shape change ⇒ `UPDATE_FIXTURES=1` regeneration; both sides decode the same bytes.
- Zero new Swift package dependencies; zero new Rust dependencies.
- All four fields are **multi-line** `TextField`s (`axis: .vertical`): RecordView `lineLimit(22...)`, MeetingEditView `4...10` (per Paul, 2026-12-08).
- Section titles verbatim: **Roses (wins, things going well)**, **Thorns (challenges, frustrations, blockers)**, **Help Needed (support requested)**, **Other Notes**.
- No panic crosses C; `Service` owns the connection; restore stays private.
- UI tests drive typed keys, default-action buttons, menu leaves — no synthesized mouse.
- `BACKUP_VERSION` stays 1; old v1 backups restore via serde `alias`/`default`.
- README is load-bearing: updates in the same work as the behavior it documents; match its deliberate-detail register.
- Commits: `area: lowercase sentence`, committed to main as each task completes ("…and write it down" — the why rides in the message).

## Review Focus

The five failure modes most likely to bite a user, each pinned to its owning task:

1. **Old backup restores** — a v1 backup with `notes_md` only, no new keys, restores through the new app with the three new fields empty. Pinned in Task 1 (hand-written old-shape restore test).
2. **Markdown outside the subset degrades, never drops** — a table, fenced code block, or stray `#` in notes renders as paragraph text; content survives, nothing panics. Pinned in Task 2 (MarkdownTests edge cases).
3. **Empty sections hide; all-empty says so** — a meeting with no notes opens the viewer showing "No notes recorded.", not four empty headings. Pinned in Task 4 (viewer flow test).
4. **Undo survives an upgrade** — a `before-restore.json` written by the old app (old shape) still undoes after the upgrade. Pinned in Task 2 (UndoRestoreTests old-shape snapshot).
5. **Upgraded meetings stay searchable** — a meeting whose notes came through the rename is still found by FTS search. Pinned in Task 1 (search-after-migration round trip).

## Wave Structure

- **Task 1** (Rust) ∥ **Task 3** (docs) — disjoint write scopes, run together.
- **Task 2** (Swift logic) — needs Task 1's regenerated fixtures + debug dylib.
- **Task 4** (UI) — needs Task 2's API (parser, `MeetingNotes`, Domain fields, TestSeed keys).
- **Task 5** (reconcile + full loop) — orchestrator runs after every writer lands.

---

### Task 1: Rust core + bridge — the fields end to end in core

**Files:**
- Create: `rust/core/src/migrations/0008_meeting_note_fields.sql`
- Modify: `rust/core/src/domain.rs` (Meeting fields), `rust/core/src/repository/meetings.rs` (COLS, row mapper, MeetingDraft, insert, update), `rust/core/src/repository/mod.rs` (~line 157 empty-meeting defaults), `rust/core/src/service/mod.rs` (meeting wire ~line 603 + its unit-test meetings), `rust/core/src/service/restore.rs` (MeetingRow alias/defaults, export keys), `rust/core/src/service/xlsx.rs` (HEADERS + row writes), `rust/bridge/tests/dispatch_test.rs` (~line 1027 defaults), `rust/bridge/tests/fixtures/meeting.json`, `rust/bridge/tests/fixtures/search_results.json` (+ any restore fixture embedding meeting rows)

**Interfaces:**
- Consumes: nothing (first wave).
- Produces: wire keys `other_notes_md`, `roses_md`, `thorns_md`, `help_needed_md` on the meeting object and `meeting_draft` (replacing `notes_md`), pinned by regenerated fixtures; xlsx `HEADERS = ["Date", "Time", "Summary", "Duration (min)", "Channel", "Roses", "Thorns", "Help Needed", "Other Notes"]`.

- [x] **Step 1: Migration** — write `0008_meeting_note_fields.sql` exactly per spec §1 (rename first, then three `ADD COLUMN … NOT NULL DEFAULT ''`, then drop FTS triggers/table, recreate `meetings_fts` over the new column list, `rebuild`, recreate the three triggers; the UPDATE trigger fires on `UPDATE OF summary, other_notes_md, roses_md, thorns_md, help_needed_md`).
- [x] **Step 2: Core types** — rename/add the four fields in `domain.rs`, `repository/meetings.rs` (COLS, mapper, `MeetingDraft` `#[serde(default)]` set, insert, update SQL), `repository/mod.rs`, `service/occurrences.rs` only if it constructs a Meeting (spec says it constructs a Person — verify).
- [x] **Step 3: Wire** — the meeting wire object in `service/mod.rs` carries the four fields; update its unit-test meetings.
- [x] **Step 4: Restore compatibility** — `MeetingRow`: `other_notes_md` with `#[serde(default, alias = "notes_md")]`, the three new fields with `#[serde(default)]`; `deny_unknown_fields` stays; export writes the new keys. Add a test: a hand-written v1-shaped JSON (old key `notes_md`, no new keys) passes `check_restore_json` and restores with empty new fields.
- [x] **Step 5: xlsx** — new HEADERS, the four note columns written where Notes stood, "Notes" → "Other Notes"; update the 3 tests pinning headers/columns (7-test suite).
- [x] **Step 6: Search round trip** — test that a meeting with notes survives the rename path and is found by search (covers Review Focus 5; the FTS rebuild is exercised by opening a migrated DB).
- [x] **Step 7: Regenerate fixtures** — `UPDATE_FIXTURES=1 cargo test -p tom-bridge`; confirm `meeting.json` and `search_results.json` rewrite from one dispatch path (spec §4 drift check); commit the regenerated bytes.
- [x] **Step 8: Verify** — `cargo test --workspace` green.
- [x] **Step 9: Commit** — `core: meeting notes become roses, thorns, help needed, other notes` (body: the rename, the FTS rebuild, old backups ride the alias).

### Task 2: Swift logic — the fields reach TomKit

**Files:**
- Modify: `swift/Sources/TomKit/Domain.swift`, `swift/Sources/TomKit/AppModel.swift`, `swift/Sources/TomKit/TestSeed.swift`
- Create: `swift/Sources/TomKit/Markdown.swift`, `swift/Tests/TomKitTests/MarkdownTests.swift`
- Modify: `swift/Tests/TomKitTests/FixtureTests.swift`, `AppModelTests.swift`, `TestSeedTests.swift`, `UndoRestoreTests.swift`

**Interfaces:**
- Consumes: Task 1's regenerated fixtures and `cargo build -p tom-bridge` dylib.
- Produces (Task 4 codes against these exactly):

```swift
// Domain.swift — snake_case mapping is automatic; no CodingKeys
// Meeting / MeetingDraft: notesMd → otherNotesMd, plus rosesMd, thornsMd, helpNeededMd
// MeetingDraft defaults stay "" like today's notesMd

// AppModel.swift
struct MeetingNotes { var roses: String; var thorns: String; var helpNeeded: String; var otherNotes: String }
// recordMeeting(...) / saveMeeting(...): `notes: String` becomes `notes: MeetingNotes`;
// every other parameter unchanged

// TestSeed.swift — MeetingSeed gains optional "roses"/"thorns"/"help" keys (default "");
// the existing "notes" key keeps mapping to otherNotesMd so current seeds keep passing

// Markdown.swift
enum MarkdownBlock {
    case heading(level: Int, inline: String)
    case unorderedItem(inline: String)
    case orderedItem(number: Int, inline: String)
    case quote(inline: String)
    case paragraph(inline: String)
    case rule
}
func parseMarkdownBlocks(_ text: String) -> [MarkdownBlock]
```

- [x] **Step 1: Domain + AppModel** — rename/add fields; add `MeetingNotes`; switch `recordMeeting`/`saveMeeting`; build the four-field draft/meeting.
- [x] **Step 2: TestSeed** — new optional keys; `TestSeedTests` asserts the mapping (existing `notes` wording pinned at :224 keeps passing).
- [x] **Step 3: Markdown parser (TDD)** — write `MarkdownTests` first (parse headings `#`–`######`, `-`/`*`/`+` lists, `1.` lists, `>` quotes, `---` rules, paragraphs, blank-line separation, consecutive list grouping; malformed input degrades to paragraph text, never drops or reorders content), then implement `Markdown.swift` per spec §5 until green.
- [x] **Step 4: Fixture + undo tests** — `FixtureTests.testMeeting` asserts `otherNotesMd`; `testSearchResults` meeting equality re-pinned; `UndoRestoreTests` gains an old-shape snapshot (old `notes_md` key) undo case (Review Focus 4).
- [x] **Step 5: Verify** — `cargo build -p tom-bridge && (cd swift && swift test)` green.
- [x] **Step 6: Commit** — `swift: the note fields reach TomKit — MeetingNotes and a markdown block parser` (body: why hand-rolled, why zero deps).

### Task 3: Docs — README and CLAUDE.md (parallel with Task 1)

**Files:**
- Modify: `README.md` (record-screen prose ~lines 68–75; xlsx export paragraph ~lines 343–367; a sentence noting the viewer as where a past 1:1 is read), `CLAUDE.md` (TomKit logic-file list gains `Markdown.swift`; TomKitUI view list gains `MeetingView` if it enumerates views)

**Interfaces:**
- Consumes: the spec (all wording pinned there — headers, section titles, "No notes recorded.", viewer behavior).
- Produces: nothing downstream.

- [x] **Step 1: README** — update the record-screen prose to the four fields + viewer; update the export paragraph to the new header row and note-column wording; match the deliberate-detail register.
- [x] **Step 2: CLAUDE.md** — add `Markdown.swift` to the TomKit enumeration and the new views where the file enumerates them.
- [x] **Step 3: Verify** — read both diffs against spec §6–8 wording; no behavior claims the spec does not pin.
- [x] **Step 4: Commit** — `docs: the four note fields, the viewer, and the export's new columns` (can ride with any lane's commit or stand alone).

### Task 4: UI — the four fields, the viewer, the preview

**Files:**
- Modify: `swift/Sources/TomKitUI/TomIdentifiers.swift`, `RecordView.swift`, `MeetingEditView.swift`, `PersonDetailView.swift`
- Create: `swift/Sources/TomKitUI/MarkdownText.swift`, `swift/Sources/TomKitUI/MeetingView.swift`
- Modify: `app/macos/RunnerUITests/RecordingFlowTests.swift`, `EditFlowTests.swift` (+ new viewer flow test, own file or inside EditFlowTests)

**Interfaces:**
- Consumes: Task 2's `MarkdownBlock`/`parseMarkdownBlocks`, `MeetingNotes`, Domain fields, TestSeed keys.
- Produces:

```swift
// TomIdentifiers.swift
static let meetingRoses = "roses"
static let meetingThorns = "thorns"
static let meetingHelpNeeded = "help-needed"
static let meetingViewEdit = "meeting-view-edit"
static let meetingViewDone = "meeting-view-done"
// meetingNotes = "notes" unchanged (the UI tests' contract)

// MarkdownText.swift — renders [MarkdownBlock] via parseMarkdownBlocks:
// heading → scaled font, list → glyph + hanging indent, quote → indented secondary,
// rule → divider, inline runs via Text(AttributedString)
// MeetingView.swift — viewer sheet, presented with id + personName (meetingEditTarget-style
// item); re-reads on appear like MeetingEditView; FormSheet "1:1 with {name}"; header
// reuses meetingSubtitle wording; sections in order Roses/Thorns/Help Needed/Other Notes,
// empty ones hidden, all-empty → "No notes recorded."; toolbar Edit (primary) + Done;
// Edit dismisses the viewer then presents MeetingEditView; walk stops [edit, done]
// reporting meeting-view-edit / meeting-view-done, parked on Edit
```

- [x] **Step 1: Identifiers + MarkdownText** — the five new constants; the render view per the interface above.
- [x] **Step 2: RecordView** — four multi-line sections (titles verbatim, `axis: .vertical`, `lineLimit(22...)`, prompts removed); focus-walk stops gain roses/thorns/help between `.channel` and `.notes`; `save()` passes `MeetingNotes`; blank fields ride raw (summary stays the only required field).
- [x] **Step 3: MeetingEditView** — four multi-line fields (`4...10`); Edit|Preview segmented control above them (`@State`, in-place replacement keeps sheet height stable); Preview renders all four via `MarkdownText`, empty hidden; walk's static `walkStops` gains the toggle + three field stops; `load()`/`save()` carry `MeetingNotes`.
- [x] **Step 4: MeetingView + PersonDetailView** — the viewer per the interface; row body tap/Return/focus-stop opens the viewer; pencil and context menu "Edit meeting" keep opening the editor; `openMeeting` splits into `meetingViewTarget` + existing `meetingEditTarget`.
- [x] **Step 5: UI tests** — `RecordingFlowTests` types into the new identifiers (existing "notes" typing stays valid); `EditFlowTests`' two row opens route row → viewer → Edit → editor; new viewer flow test: seed markdown in two fields via TestSeed, open the row, assert rendered words visible, empty-section words absent, "No notes recorded." absent; Edit → four fields with source markdown; toggle Preview → rendered words visible (covers Review Focus 3).
- [x] **Step 6: Verify** — `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project app/macos/Runner.xcodeproj -scheme Runner -configuration Debug -derivedDataPath app/build/macos build` green (build only — the ~35-min UI suite is manual).
- [x] **Step 7: Commit** — `ui: the four note fields, the viewer, and the editor's preview` (body: why the row now opens the viewer, why the pencil stays on the editor).

### Task 5: Reconcile + full loop (orchestrator)

- [x] **Step 1:** Inspect every lane's diff against its task's Interfaces block — missing scope or extra changes.
- [x] **Step 2:** `./tool/dev.sh` green (cargo test → dylib → swift test → Debug xcodebuild).
- [x] **Step 3:** README claims match shipped behavior (Review Focus 1–5 evidence).
- [x] **Step 4:** Run or hand over the XCUITest suite: `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project app/macos/Runner.xcodeproj -scheme Runner -destination 'platform=macOS' test -only-testing:RunnerUITests` (~35 min, unlocked screen, no overlapping runs, no stray TOM instance).
- [x] **Step 5:** Brain update — `.operator/index/index.md` gains the new files (Markdown.swift, MarkdownText.swift, MeetingView.swift, migration 0008, MarkdownTests).