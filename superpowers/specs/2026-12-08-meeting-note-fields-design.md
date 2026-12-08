# Meeting note fields: Roses, Thorns, Help Needed, Other Notes

Date: 2026-12-08
Status: approved and built — b9498f8 (docs), 155a5e7 (core), bd8eddc (TomKit), f5f6fce (UI); the dev loop green on the settled tree, and the 56-test XCUITest suite passed the same day.

## Intent

The 1:1 record screen carries one markdown field today — `meetings.notes_md`,
labeled "Markdown notes" under "What did you talk about?", stored raw, rendered
nowhere. Paul wants the classic 1:1 reflection structure:

- **Roses** (wins, things going well)
- **Thorns** (challenges, frustrations, blockers)
- **Help Needed** (support requested)
- **Other Notes** — the pre-existing field, renamed, same column's data

All four support markdown. When a past 1:1 is viewed, the markdown renders.
An upgrading user's database migrates in-app (the existing
`rusqlite_migration` path — no new machinery).

Decisions Paul already made:

1. **Viewer + editor preview.** A meeting row opens a new read-only viewer
   sheet that renders the markdown; a pencil/Edit button opens the existing
   editor; the editor itself gains an Edit/Preview toggle for the notes area.
2. **Rename the column.** `notes_md` → `other_notes_md` in the migration, so
   the schema self-documents. Search (FTS), xlsx export, wire, and restore all
   carry the new fields.

## Goals

- Four markdown note fields per meeting: record, edit, view, search, export,
  restore — one honest path end to end.
- Existing meetings keep their notes (the rename is the whole data migration;
  the three new columns default to empty).
- Old backups (v1, `notes_md` only) still restore.
- Old-app snapshots (`before-restore.json` written pre-upgrade) still undo.
- Zero new Swift package dependencies (the package has none today).
- README updated in the same work (it is load-bearing).

## Non-goals

- No per-item or per-person note fields — meetings only.
- No rich-text editing (no toolbar, no formatting buttons); markdown source in
  a text field, rendered on view.
- No new menu commands or chords.
- No change to backup *versioning* semantics (see Compatibility).
- No markdown tables, task lists, images, or HTML — a bounded subset (below).
- Old-app-reading-new-backup (downgrade) is not guaranteed; see Compatibility.

## Constraints (house rules this rides)

- Wire conventions: `params` always present; enums lowercase; snake_case wire
  keys via the bridge's `convertToSnakeCase`/`convertFromSnakeCase` (Swift
  `Domain.swift` has no custom CodingKeys — renames are automatic there).
- Golden fixtures pinned by both suites: changing the wire shape means
  `UPDATE_FIXTURES=1` regeneration and both sides decode the same bytes.
- No panic crosses C; `Service` owns the connection; restore stays private.
- UI tests drive typed keys, default-action buttons, menu leaves — no
  synthesized mouse reaches window contents.
- `startSchedule()` stays out of views; the viewer and toggle add no launched
  behavior.
- Swift 6 strict concurrency, macOS 26 floor; views-free logic stays testable
  in `TomKitTests`.
- README is written at deliberate-detail register; match it.

## Approaches considered

### Where rendered markdown appears

- **Read-only viewer only** — row opens a rendered sheet; editing stays in the
  editor. Clean split, but Paul chose to also keep a preview in the editor.
- **Editor preview toggle only** — one surface. Rejected: viewing a past 1:1
  should not require entering edit mode.
- **Viewer + editor preview (chosen, Paul's call)** — row tap opens the
  viewer; the editor keeps an Edit/Preview toggle over the notes area. Most
  complete; the cost is one new screen plus the toggle, both bounded.

### The markdown renderer

- **Native `AttributedString(markdown:)` alone** — probed on this machine
  (2026-12-08): it parses and strips markers, keeps inline formatting (bold,
  italic, code, link, strikethrough as `inlinePresentationIntent` runs), but
  **loses block structure** — no bullets, no heading levels, flat runs.
  Insufficient alone for "markdown should be rendered".
- **apple/swift-markdown** — full CommonMark, robust, Apple-maintained. The
  package has zero dependencies today; this would be the first. More parser
  than the subset needs.
- **Hand-rolled block parser + Foundation inline parsing (chosen)** — the
  subset below is small and predictable (1:1 notes, not documents). Split the
  text into blocks line-wise in `TomKit` (views-free, testable), render each
  block's inline content with `AttributedString(markdown:)`, and add the block
  chrome by hand (bullet glyphs, numbers, heading font scale, quote styling).
  Zero dependencies, matches the house's hand-rolled style (hand-written FFI
  ABI, hand-written wire). Escape hatch: if the subset ever proves too small,
  swap the parser for swift-markdown behind the same block enum — the render
  side does not change.

### Schema shape

- **Keep `notes_md`, add three columns** — smallest diff. Rejected: Paul
  chose the rename so the schema says what the field is.
- **Rename + add (chosen, Paul's call)** — `ALTER TABLE ... RENAME COLUMN`
  (SQLite ≥ 3.25, comfortably inside the bundled libsqlite3) plus three
  `ADD COLUMN ... NOT NULL DEFAULT ''`. Existing data rides untouched.

## Design

### 1. Schema and migration — `0008_meeting_note_fields.sql`

One migration, in this order (the FTS rebuild must read the renamed columns):

```sql
ALTER TABLE meetings RENAME COLUMN notes_md TO other_notes_md;
ALTER TABLE meetings ADD COLUMN roses_md TEXT NOT NULL DEFAULT '';
ALTER TABLE meetings ADD COLUMN thorns_md TEXT NOT NULL DEFAULT '';
ALTER TABLE meetings ADD COLUMN help_needed_md TEXT NOT NULL DEFAULT '';

DROP TRIGGER meetings_fts_ai;
DROP TRIGGER meetings_fts_ad;
DROP TRIGGER meetings_fts_au;
DROP TABLE meetings_fts;

CREATE VIRTUAL TABLE meetings_fts USING fts5(
  summary, other_notes_md, roses_md, thorns_md, help_needed_md,
  content='meetings', content_rowid='id',
  tokenize = "unicode61 remove_diacritics 2", prefix = '2 3'
);
INSERT INTO meetings_fts(meetings_fts) VALUES('rebuild');

-- three triggers recreated over the new column list; the UPDATE trigger
-- fires on UPDATE OF summary, other_notes_md, roses_md, thorns_md,
-- help_needed_md
```

Idempotency: rusqlite_migration runs each migration once, version-tracked —
no guard needed, same as 0002–0007. Rollback path: none carried (the repo
carries none); the destructive step is the FTS drop/rebuild, and its data is
derivable from the content table via `rebuild`.

Search consequence, accepted: `snippet(%FTS%, -1, …)` picks the column with
the most matches, so a meeting snippet may now come from roses/thorns/help.
`SearchView`/`SnippetText` make no column assumption (verified) — nothing to
change there.

### 2. Core — `rust/core`

- `domain.rs`: `Meeting` gains `roses_md`, `thorns_md`, `help_needed_md`;
  `notes_md` → `other_notes_md`. Field order: after `summary`, the four note
  fields together.
- `repository/meetings.rs`: `COLS`, row mapper, `MeetingDraft` (its
  `#[serde(default)]` set grows the same way), insert and update SQL.
- `repository/mod.rs` (~line 157), `dispatch_test.rs` (~line 1027), the
  xlsx tests, and the `restore.rs` fixture path: every empty-meeting default
  gains the three new fields. *(Builder-check correction: `occurrences.rs`
  constructs `Person`, not `Meeting` — it was named in error and carries no
  meeting defaults.)*
- `service/mod.rs`: the meeting wire object (`"notes_md": …` at ~603) carries
  the four fields; its unit-test meetings update with it.
- `service/xlsx.rs`: `HEADERS` becomes
  `["Date", "Time", "Summary", "Duration (min)", "Channel", "Roses", "Thorns", "Help Needed", "Other Notes"]`
  — the four note columns grouped where Notes stood, "Notes" renamed to match
  the field. The xlsx suite's header/column-pinning tests update with it
  *(builder-check correction: 7 tests in the suite, 3 pin headers/columns —
  not "five"; the rest are mechanical)*.
- `service/restore.rs` — the compatibility heart:
  - `MeetingRow`: `other_notes_md` with `#[serde(default, alias = "notes_md")]`
    (accepts old backups' key), `roses_md`/`thorns_md`/`help_needed_md` with
    `#[serde(default)]`. `deny_unknown_fields` stays.
  - Export writes the new keys; `check_restore_json`/`current_counts` need no
    change (row counts only).

### 3. Compatibility

- **Old backup → new app**: `alias` + `defaults` accept v1 files byte-for-byte;
  `BACKUP_VERSION` stays 1 (the format is additive, not a new format).
- **New backup → old app**: rejected (old `deny_unknown_fields` + required
  keys). Accepted: single-machine local-first app, downgrade is not a
  supported path; the version field does not pretend otherwise.
- **Undo**: `before-restore.json` is overwritten at each restore; a
  pre-upgrade snapshot still present after an upgrade restores through the
  same alias/default path.
- **Old rows → new columns**: `DEFAULT ''` fills them; nothing back-fills.

### 4. Wire and fixtures

- Meeting JSON: `other_notes_md`, `roses_md`, `thorns_md`, `help_needed_md`
  replace `notes_md`. `MeetingDraft` likewise (its defaults keep
  `create_meeting` params optional like today's `notes_md`).
- Regenerate with `UPDATE_FIXTURES=1`: `meeting.json`, `search_results.json`
  (embeds a meeting), and any restore fixture embedding meeting rows. Both
  suites pin the same bytes.
- `FixtureTests.testMeeting` asserts the renamed field; `testSearchResults`
  pins the meeting equality — update both assertions.
- **Fixture-drift check (builder-check Q3):** `testSearchResults` pins
  `results.meetings[0].meeting` equal to the standalone `meeting.json`.
  Confirm `UPDATE_FIXTURES=1` rewrites both from the one dispatch path, not
  two independent renders that drift; if they diverge, re-pin the equality.
  Likely fine — one confirmation during regeneration.
- Proptests construct no `Meeting`/`MeetingDraft` (verified) — untouched.

### 5. Swift logic — `swift/Sources/TomKit`

- `Domain.swift`: `Meeting` and `MeetingDraft` mirror the core (snake_case is
  automatic via the bridge's key strategy; no CodingKeys to touch).
- `AppModel`: `recordMeeting`/`saveMeeting` take the notes as one value, not
  three more bare parameters — a small `MeetingNotes` struct
  (`roses`, `thorns`, `helpNeeded`, `otherNotes`, all `String`). The record
  sheet already grows a 7-parameter call; the struct keeps the signature
  readable and gives the tests one value to assert. *Builder's call to settle:
  struct vs four parameters — the struct is this author's pick; consistency
  with the existing bare-parameter style is the argument against.*
- `TestSeed.swift`: `MeetingSeed` gains optional `roses`/`thorns`/`help`
  keys (default `""`); the existing `notes` key keeps mapping to the
  other-notes field so every current seed keeps compiling and passing.
  `TestSeedTests` gains the new-field assertions.
- New `Markdown.swift` (views-free, `TomKitTests`-pinnable):
  - `enum MarkdownBlock` — `heading(level: Int, inline: String)`,
    `unorderedItem(inline: String)`, `orderedItem(number: Int, inline: String)`,
    `quote(inline: String)`, `paragraph(inline: String)`, `rule`.
  - `parseMarkdownBlocks(_ text: String) -> [MarkdownBlock]` — line-wise,
    CommonMark-adjacent, bounded subset (below). Blank lines separate blocks;
    consecutive list markers group; everything else is a paragraph.
  - The subset: ATX headings `#`–`######`; unordered lists `-`/`*`/`+`;
    ordered lists `1.`; blockquotes `>`; thematic breaks `---`; paragraphs.
    Inline: `**bold**`, `*italic*`, `` `code` ``, `[link](url)`,
    `~~strike~~` — delegated to `AttributedString(markdown:)` per inline
    segment. No fenced code blocks, no nested lists, no tables, no HTML, no
    images. Malformed input degrades to paragraph text, never panics or drops
    content.
  - Render side (`TomKitUI`): `MarkdownText` view walks the blocks — heading
    → scaled font, list item → its bullet/number glyph + hanging indent,
    quote → indented secondary text, rule → divider, inline runs via
    `Text(AttributedString)`.

### 6. UI — `swift/Sources/TomKitUI`

- `TomIdentifiers`: add `meetingRoses = "roses"`, `meetingThorns = "thorns"`,
  `meetingHelpNeeded = "help-needed"`; keep `meetingNotes = "notes"` for the
  Other Notes field (the string is the UI tests' contract — renaming it churns
  every test for no behavior). Add the viewer's two buttons' keys, named by
  screen so no walk report collides with the editor's `save`/`cancel` (the
  `eventEditEntry` precedent — the same string for two stops lets `focus` stop
  at the wrong one): `meetingViewEdit = "meeting-view-edit"` and
  `meetingViewDone = "meeting-view-done"`.
- `RecordView`: the single "What did you talk about?" section becomes four
  sections titled verbatim **Roses (wins, things going well)**, **Thorns
  (challenges, frustrations, blockers)**, **Help Needed (support requested)**,
  **Other Notes** — each a **multi-line** `TextField` (`axis: .vertical`,
  `lineLimit(22...)` as the record screen's notes have always been), markdown
  prompt removed (the title says it). All four are multi-line, per Paul. Focus-walk `Stop` enum, `walkStops`, `stopIdentifier`, `activate`
  gain the three new stops in body order, between `.channel` and `.notes`
  (roses, thorns, help) — the walk list is rebuilt per evaluation already.
  `save()` passes `MeetingNotes`; blank fields ride raw as notes have always
  done (no new guards — summary stays the only required field).
- `MeetingEditView`: the same four **multi-line** `TextField`s (`axis:
  .vertical`, field cap `4...10` as the editor's notes have always been). Above them, an **Edit | Preview**
  segmented control (`@State`, sheet-local): Edit shows the four text fields;
  Preview renders all four via `MarkdownText`, empty ones hidden. The walk's
  static `walkStops` gains the toggle stop plus the three field stops; the
  toggle reports as "preview-toggle". `load()` fills the four fields;
  `save()` passes `MeetingNotes`.
- New `MeetingView` (the viewer), a `FormSheet`-hosted read-only sheet titled
  "1:1 with {name}" like both editors:
  - **Data discipline (builder-check answer):** it re-reads on appear exactly
    like `MeetingEditView` — `.task`/`onAppear` calls `getMeeting(id)`, fills
    typed state, and carries the same publish + failure-line discipline. The
    sheet is presented with `id + personName` (the existing
    `meetingEditTarget`-style item), never with a pre-fetched meeting. One
    reader, one shape, same as both editors.
  - Header: the summary as a heading, then the subtitle line reusing the
    `meetingSubtitle` wording (`ymdHm · 30 min · channel`).
  - The four sections in the same order and titles; each renders its markdown
    via `MarkdownText`; **empty sections hide**; if all four are empty, one
    quiet line: "No notes recorded."
  - Toolbar: **Edit** (primary — key `meeting-view-edit`; opens
    `MeetingEditView` for the same id) and **Done** (key `meeting-view-done`;
    cancel). No delete — deletion stays in the editor.
  - Edit from the viewer: dismiss the viewer, then present the editor (one
    sheet at a time, the app's existing feel). *Builder's call to settle:
    dismiss-then-present vs presenting over the viewer; dismiss-then-present
    is this author's pick for the one-surface-at-a-time rule.*
  - Debug walk: stops `[edit, done]` reporting `meeting-view-edit` /
    `meeting-view-done`, parked on Edit, same claim protocol — the report
    names are the element identifiers, per the walk protocol.
- `PersonDetailView.meetingRow`: row body tap / Return / focus-stop now opens
  the **viewer**; the pencil button and the context menu's "Edit meeting" keep
  opening the **editor** directly. `openMeeting` gains the target split
  (`meetingViewTarget` state + the existing `meetingEditTarget`).

### 7. UI tests — `app/macos/RunnerUITests`

- `RecordingFlowTests`: types into `roses`/`thorns`/`help-needed`/`notes`
  (the existing "notes" typing stays valid — same identifier).
- `EditFlowTests`: the two row opens become row → viewer → **Edit** → editor
  for the edit path; the delete path likewise routes through the viewer's
  Edit or keeps the pencil route — whichever the test already uses, updated
  to the new flow.
- New viewer flow test (fits `EditFlowTests` or its own file): seed a meeting
  with markdown in two fields (via `TestSeed`'s new keys), open the row,
  assert rendered words visible, empty-section words absent, "No notes
  recorded." absent; tap Edit → editor shows the four fields with the source
  markdown; toggle Preview in the editor → rendered words visible.
- `SearchFlowTests`, `MeetingsExportTests`, `RestoreFlowTests`: seed-only
  uses keep working (the `notes` seed key is unchanged); the export test's
  header expectation updates if it checks content (recon says it does not —
  "the content itself is the core's business").

### 8. Docs

- **README** (load-bearing, same work): the record-screen prose (~lines
  68–75) gains the four fields and the viewer; the xlsx export paragraph
  (~lines 343–367) updates the header row and notes-cell wording; the menus &
  keys or layout section notes the viewer as where a past 1:1 is read.
- `CLAUDE.md`: the TomKitUI view list sentence gains `MeetingView` and
  `MarkdownText`/`Markdown.swift` if it enumerates them (it enumerates
  TomKit's logic files — add `Markdown.swift` there).
- The repo index (`.operator/index/index.md`) gains the new files when the
  work lands.

## What's left to the builder

- `MeetingNotes` struct vs four bare parameters on `recordMeeting`/`saveMeeting`
  (this author picks the struct; settle for consistency if argued).
- Viewer Edit: dismiss-then-present vs present-over (this author picks
  dismiss-then-present).
- Exact xlsx header casing beyond the four words ("Help Needed" vs
  "Help needed") — match the sheet's existing casing when writing.
- `MarkdownBlock` parsing edge rules (list marker followed by indented
  continuation, `#` with no space, `---` vs setext headings) — the subset
  degrades to paragraph text; pick the smallest rule set that never drops or
  reorders content.
- Whether the editor's Preview toggle hides the four fields entirely or
  replaces them in place (in-place replacement keeps the sheet height
  stable — this author prefers it).

## Verification

- `cargo test --workspace` — core + bridge, fixtures regenerated and pinned.
- `(cd swift && swift test)` — wire round-trips, `Markdown` parser suite,
  `TestSeed`, `FixtureTests`, `AppModelTests` (new `MeetingNotes` shape).
- `./tool/dev.sh` — the whole loop.
- XCUITest suite (~35 min, unlocked screen, manual): updated recording/edit
  flows + the new viewer flow. Handed to Paul with the exact command if the
  agent cannot run it.