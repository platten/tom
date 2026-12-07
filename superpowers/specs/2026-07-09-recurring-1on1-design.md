# Recurring 1:1s as a fixed, schedulable series

Date: 2026-07-09
Status: approved for planning (approach A)

## Intent and why

TOM today has a recurring 1:1 in name only: a person's **cadence** (weekly /
biweekly / monthly) plus an optional anchor date drives a *rolling* "who is
due" nag (next due = later of last meeting and anchor, plus the interval).
It has no time of day, draws nothing on the calendar, and its anchor has no
UI control at all.

The user wants recurring 1:1s to be **scheduled**, like a calendar app's
recurring event:

- create one as a new recurring 1:1 (person form) and from the calendar
  (day click → add sheet),
- **cancel** a 1:1 on a given day (skip one occurrence),
- **reschedule one** occurrence, or **reschedule the whole series**.

The user's decisions, in order:

1. **One recurring 1:1 per person.** The series *is* the person's cadence —
   no separate series object, no second source of truth.
2. **Ad-hoc 1:1s** stay single events, scheduled individually (the existing
   add-sheet door).
3. **It should be consistent.** One model, one chip pipeline, one due
   semantic; recurring and ad-hoc 1:1s share the calendar's look and doors.

## Goals

- A person's cadence becomes a **fixed series**: start day (anchor) +
  cadence + time of day. Occurrences are computed, never stored.
- Occurrences appear on the calendar (month grid), in `events_between`,
  `upcoming_events`, and `next_event_for_person` — composed by the core into
  the existing event reads, flagged, with a stable synthetic id.
- Cancel a given day → the occurrence is not drawn and is never due.
- Reschedule one → the old day is skipped and an ordinary ad-hoc local
  1:1 event is created on the chosen day (it then has the ad-hoc doors:
  edit, cancel).
- Reschedule series → change cadence / start day / time; future occurrences
  recompute, nothing stored is rewritten.
- The due queue reads the same fixed series: an occurrence is due on its
  day; a recorded 1:1 settles it; a missed day stays overdue until settled;
  skipped days are never due.
- Ad-hoc (locally created) events gain a cancel door (today no event can be
  deleted at all).
- **It rings when a 1:1 is due to start:** a popup with an audible alert
  at the exact start instant of every event on the calendar — series
  occurrences, ad-hoc local 1:1s, and feed-synced ones alike (user's
  decision: *all*).

## Non-goals

- No end date for a series (open-ended forever).
- No pre-heads ("15 minutes before"): the alert fires at the start instant
  only — "when it is time".
- No alerts while the app is closed: local notifications need the live
  process; there is no launch daemon (platform limit, stated in the README).
- No second series per person.
- No un-skip / cancel-of-cancel (a skip is one-way).
- No recurrence on ad-hoc or feed events.
- No ICS export of series, no all-day events, no per-event duration on
  series (end stays `null`, as for hand-scheduled 1:1s today).
- No timezone portability: series times are machine-local wall clock, as is
  the existing local-time composition in the sheets.
- No "cancel next" door on the person detail: cancelling happens on the day
  itself, in the calendar.

## Anti-goals (deliberate rejections)

- **Do not** store occurrences as event rows (open-ended series = unbounded
  rows; rescheduling a series becomes a rewrite job).
- **Do not** give a moved occurrence series identity (no exceptions table).
- **Do not** keep a legacy "rolling" due mode for old people — one model,
  or two that drift.

## Constraints

- Rust core owns all logic; the bridge is a thin JSON-over-C surface
  (`tom_open`/`tom_call`/…); no panic crosses C; errors are one-sentence
  strings.
- Wire conventions: request `{"method":"snake_case_name","params":{…}}`,
  `params` always present; enums as lowercase strings; dates `YYYY-MM-DD`;
  timestamps ISO-8601 UTC.
- `rust/bridge/tests/fixtures/*.json` are golden wire fixtures pinned by
  both sides — wire shape changes require regenerating them
  (`UPDATE_FIXTURES=1`).
- Migrations are numbered SQL files in `rust/core/src/migrations/`
  (next: `0006`), applied by `rusqlite_migration`.
- JSON backup/restore (`export_json`/`restore_json`) is the data's whole
  history: anything user-visible must survive an export/restore round trip.
- The UI is test-driven by the XCUITest flow suite through the debug focus
  walk (no synthesized mouse on this machine): every new control that a
  test must reach is a walk stop with a `TomIdentifiers` id.
- Swift 6 strict concurrency; macOS 26 floor; `AppModel` is the one
  lifetime object; views never start schedules.
- `README.md` is the load-bearing design doc: sections covering cadence,
  the due queue, and the calendar must be updated when this lands.
- Verification order: `cargo test --workspace`, `cargo build -p tom-bridge`,
  `swift test`, xcodebuild (see `tool/dev.sh`).

## Approaches considered

**A — Skips + ad-hoc events (chosen).** The series is the person's own
fields (cadence + anchor + new series time). A new per-person set of skipped
dates. Cancel = add a skip. Reschedule-one = skip + new ad-hoc local event.
Reschedule-series = change the person's fields. The core composes
occurrences into the existing event reads.
*Trade:* cheapest and consistent with the existing one-chip-pipeline
calendar; a moved occurrence becomes an ordinary ad-hoc 1:1 (loses series
identity — accepted, per decision 2/3); no "move it back to the series"
door.

**B — Exception rows.** A table of per-occurrence exceptions (skipped /
moved-to date). A moved occurrence keeps its series identity.
*Rejected:* more tables, more wire, and an identity no one asked for; a
future "move back" door can be added then without breaking A's shape.

**C — Materialized occurrences.** Generate real local event rows for the
series when it is created.
*Rejected:* unbounded rows for an open-ended series; "reschedule series"
becomes a delete-and-regenerate job; fights the "computed, never stored"
invariant the rest of the codebase keeps for cadence.

## The design

### 1. Domain and schema

`people` table (migration `0006`):

```sql
ALTER TABLE people ADD COLUMN series_time TEXT;  -- "HH:MM", machine-local wall clock
-- Make the series explicit for existing data: a legacy cadence person's
-- series starts where it always effectively started (their creation day).
UPDATE people SET cadence_anchor = date(created_at)
 WHERE cadence != 'none' AND cadence_anchor IS NULL;
CREATE TABLE person_skipped_dates (
  person_id INTEGER NOT NULL REFERENCES people(id) ON DELETE CASCADE,
  date TEXT NOT NULL,
  PRIMARY KEY (person_id, date)
);
```

- `Person` (domain + wire) gains `series_time: Option<String>`
  (`"HH:MM"` or `null`).
- `PersonDraft` gains `series_time: Option<String>` with `#[serde(default)]`,
  so a wire request may omit it (C ABI contract).
- `CalendarEvent` (domain + wire) gains one field:
  `kind: "feed" | "local" | "recurring"`.
  Real rows: `"local"` for the built-in `tom-local` feed, `"feed"` for
  synced feeds. Composed occurrences: `"recurring"`. (One field replaces a
  `recurring` bool plus a local/feed origin flag; the popover's doors are
  a function of `kind`.)

Semantics:

- A series exists exactly when `cadence != none`.
- **Effective start day** = `cadence_anchor ?? creation day`. That one
  date is what the core generates from, what the person detail line shows,
  and what the form prefills — the three never disagree, and an untouched
  form save writes back the same date rather than re-anchoring the series.
  The `?? creation day` fallback only matters for v1 backups restored into
  a new build; migration 0006 has already normalized live rows.
- `series_time` of `null` reads as `"09:00"` (legacy and old-backup path;
  the UI always writes a value going forward).
- Changing cadence to `none` clears `cadence_anchor` and `series_time`
  (the series stops; nothing else is touched).

### 2. Occurrence generation (core, pure)

For a person with a series, occurrences from `k = 0` upward:

- weekly: `start + 7k` days
- biweekly: `start + 14k` days
- monthly: `start` advanced by `k` calendar months, clamping the day to the
  month's length (Jan 31 → Feb 28 → Mar 31)

Each occurrence date is composed with `series_time` in the machine's local
time zone to a UTC instant (same wall-clock rule the add sheet uses; the
core and the UI run on the same machine). Occurrences whose date is in
`person_skipped_dates` are not generated. Archived people and
`cadence == none` generate nothing.

A windowed read generates only the occurrences inside the window (the
calendar's window is a month; the upcoming read is a few weeks — the loop is
tiny either way).

### 3. Composed reads

`events_between`, `upcoming_events`, and `next_event_for_person` merge
occurrences into their results, sorted by effective time alongside real
events (an occurrence and a real event can share a day; order by time,
then by kind is fine — builder detail).

An occurrence row on the wire:

- `id`: stable synthetic negative integer, a pure function of
  `(person_id, date)` — e.g. `-(((person_id as u64) << 32) | (day_ordinal + 2^31))`
  as `i64`. Real event ids are positive; stable across restarts so the UI
  can key chips on it.
- `feed_id`: `0` sentinel (no feed row; the UI never reads `feed_id`).
- `uid`: `"rec-<person_id>-<YYYY-MM-DD>"`.
- `person_id`: the person; `summary`: `"1:1 with <name>"`;
  `attendees`: `[]`; `end_at`: `null`; `kind`: `"recurring"`.

Guards:

- `edit_event` on a synthetic id → one-sentence refusal (it is not a row).
- `delete_event` on a synthetic id → one-sentence refusal pointing at
  "cancel the day" (the skip door).

### 4. New and changed service doors

| Door | Params | Behavior |
|---|---|---|
| `set_person_series` (new) | `person_id`, `cadence`, `start_date`, `time` | Writes cadence + anchor + series time. `cadence: "none"` clears anchor and time. Unknown person → `NotFound`. |
| `skip_occurrence` (new) | `person_id`, `date` | Insert into `person_skipped_dates` (idempotent). |
| `move_occurrence` (new) | `person_id`, `from_date`, `to_date` | One transaction: verify `from_date` is a current, non-skipped occurrence of this person's series (else a `Validation` sentence), skip it, and create the ad-hoc local event `"1:1 with <name>"` on `to_date` at the series time. |
| `delete_event` (new) | `event_id` | Deletes a `kind == "local"` event row. Refuses `feed` events with a sentence (a re-sync would bring them back; cancel in the source calendar). Refuses synthetic ids as above. |
| `create_person` / `update_person` (changed) | draft now carries `series_time` | Written through; `update_person` no longer special-cases the anchor — the form's fields own cadence, anchor, and time. `AppModel.submitPerson` drops its anchor-overwrite rule. |
| `create_event` / `edit_event` / `events_between` (unchanged surface) | — | `edit_event` additionally refuses synthetic ids (above). |

`due_report` (changed semantics, same shape — `DueEntry` keeps
`last_met`/`due_on`):

- For each active, non-`none` person: occurrences as in §2.
- An occurrence date `d` is **settled** iff a meeting exists with
  `occurred_at`'s date (UTC date, the existing convention) in
  `[d, next_occurrence_after_d)`. A meeting on or after the slot, before
  the next slot, counts — a late meeting forgives the slot it covers, and
  a missed slot is forgiven by any meeting before the next one.
- `due_on` = the **most recent** occurrence on or before `today` that is
  unsettled; no such slot → no entry (a future occurrence is not due until
  its own day — `due_on == today` is the "due today" case). A miss
  therefore nags from the day after until the next slot's day, when the new
  slot becomes the most recent — or earlier, when a meeting settles it.
  Never longer than one interval, and never about history: slots older than
  the latest one leave the queue by construction. Upgrade consequence: an
  existing person nags at most the current interval's slot, then clears —
  no one is nagged about a miss from before this feature existed.
- `last_met` stays "latest meeting date" for display.
- The old rolling `next_due_date` is retired (function removed, tests
  rewritten to the occurrence rules). Skipped occurrences are never due.

### 5. Backup and restore

- `export_json`: person rows gain `"series_time"`; new top-level
  `"skipped_dates": [{"person_id": …, "date": …}]` (top-level array, the
  same shape as the other tables).
- `restore_json`: `skipped_dates` rows are validated (person must exist in
  the file; date well-formed) and written in the restore transaction.
- **No `BACKUP_VERSION` bump.** Both new keys are optional with defaults:
  a v1 file restores cleanly into a new build (null time reads as 09:00,
  no skips), and a v2 export restores into an old build only if old serde
  ignores unknown keys — the builder must check `restore`'s deserialization
  and state the answer in the plan; if it rejects unknown keys, the
  version stays 1 and old builds simply refuse the newer file with their
  existing version sentence (acceptable: restoring *forward* is the
  supported direction).

### 6. UI

**Person form** (`PersonFormView` — the "new one" path):

- When cadence ≠ none, two more controls appear: **Starts** (date picker,
  prefilled with the effective start day — stored anchor, falling back to
  the creation day, exactly what the detail line shows) and **Time**
  (hour-and-minute picker, prefilled with the stored time or 09:00).
  Cadence none → both hidden; saving clears the fields (the core clears the
  columns). An untouched save is a no-op on the series: it writes back the
  same date it showed, so a legacy person's weekday never shifts from an
  innocent edit.
- The cadence picker stays non-walkable (Ruling C); the two new pickers are
  walk stops, present only while visible (the walk list becomes dynamic, as
  CalendarView's is).
- The edit path reads anchor + time from the stored person on appear.

**Person detail** (`PersonDetailView`):

- Info card line becomes the series line: cadence, start day, time
  (e.g. `Weekly · starts 2026-07-09 · 09:00`); the "Next up" line is
  unchanged in code — composed occurrences flow through
  `next_event_for_person` automatically.
- No new doors here (edit is the existing form door; cancel happens on the
  day in the calendar).

**Calendar add sheet** (`AddEventSheet` — the "in the calendar" path):

- New **Repeats** picker: `Never / Weekly / Biweekly / Monthly`, prefilled
  with the chosen person's current cadence (Never when none).
- Save with `Never` → `create_event`, exactly as today (an ad-hoc 1:1).
- Save with a cadence → `set_person_series(person, cadence, start = chosen
  day, time = chosen start time)`. No ad-hoc event is created; the chosen
  day is the series' first occurrence and draws as a series chip.
- Replacing an existing series is allowed and is the update; the prefill
  shows what will change.

**Chip popover** (`CalendarView.detailsContent`) — doors by `kind`:

- `recurring`: line `Repeats weekly/biweekly/monthly`;
  **Cancel this day** → `skip_occurrence`; **Move…** → new move sheet
  (one date picker, prefilled to the day after; save →
  `move_occurrence(person, from, to)`); **Edit series…** → new series sheet
  (cadence + start + time, prefilled; save → `set_person_series`).
- `local`: existing **Edit…** plus **Cancel 1:1** → `delete_event`.
- `feed`: existing **Edit…** only (no cancel — a re-sync would bring the
  event back; the service would refuse it with a sentence, and the door is
  kept out of construction rather than shown and disabled).

The two new sheets follow the house sheet grammar: `FormSheet` body,
Cancel/Save in the toolbar slots, Escape/Return, one prefill rule each,
walk stops with `TomIdentifiers` ids, "call the service, re-read the
presenter, close", throw → published sentence, sheet stays open.

**Walk and ids:** `CalendarView`'s per-chip stops grow to cover the
kind-specific doors (details, then that kind's door stops in popover order).
`TomIdentifiers` gains ids for: repeats picker, cancel-day, move door +
its date/save, series-edit door + its cadence/start/time/save, and
cancel-1:1 on the local chip.

**No value-mutating walk stops.** The new date/time pickers are walk stops
with focus-only activate — the existing house pattern — and no stop ever
changes a picker's value: Ruling C (a picker has no drivable channel) is
not extended. The flows below are written so none of them needs a value
change; seeded prefills carry the values. A flow that could not be written
that way is a design error, not a test-infrastructure problem.

### 7. 1:1-time alerts

A system notification — banner plus the default sound — at the exact start
instant of every event on the calendar: composed series occurrences, local
ad-hoc 1:1s, and feed-synced events alike. One mechanism, one read, one
diff:

- **Seam.** A `NotificationArming` protocol in TomKit — the
  `FeedScheduling` seam's sibling: `arm(identifier, fireDate, title, body)`,
  `cancel(identifier)`, `pendingIdentifiers()`. Production wraps
  `UNUserNotificationCenter` (authorization requested once at launch with
  alert + sound; a denial degrades to silence, the app never nags about it);
  tests get a recording fake. `UNNotificationSound.default` is the audible
  part; the banner is the popup.
- **Arming rule.** The desired set is exactly `eventsBetween(now,
  now + 7 days)` — the composed read already merges occurrences and real
  events, so the one window read *is* the desired set. Each entry:
  identifier `tom.<uid>` (occurrences reuse their `rec-<person>-<date>` uid;
  real events use their row id), fire date the start instant, title the
  summary, body the local start time. Entries at or before `now` are
  dropped — a late popup is not an alert.
- **Diff.** Every arming pass replaces the namespace wholesale: cancel the
  `tom.`-prefixed identifiers not in the desired set, arm the rest. The set
  is small (a week of 1:1s), so a full replace is simpler than tracking
  deltas and is idempotent by construction.
- **When it runs.** At launch (after `startSchedule`), and on the
  notifier's own 60-second tick, armed through the same `FeedScheduling`
  seam (an injectable scheduler keeps the tick out of every test). Sixty
  seconds is far shorter than any 1:1's lead time, so every mutation door —
  series change, skip, move, event create/edit/delete, feed sync — is
  covered without touching any view or service call site.
- **Notification tap.** Default behavior: the app comes forward. No custom
  handling.
- **Tests.** The desired-set rule against the recording fake with an
  injected `now`: a mixed window (occurrence + local + feed) arms one
  identifier each; an entry at `now` arms nothing; a skip drops the day's
  identifier on the next pass; a series change moves it to the new date's
  identifier; a deleted local event's identifier is cancelled. No XCUITest
  assertion on the banner itself — it is system-owned and flaky to
  witness; the launch path's authorization request is covered by the suite
  running at all.

### 8. Tests

- **Rust core:** occurrence generation (weekly, biweekly, monthly clamping
  incl. Jan-31, skip exclusion, null-time → 09:00, null anchor → creation
  day, archived/none excluded, window edges); `move_occurrence`
  atomicity (skip + event in one transaction) and its refusal of a
  non-occurrence `from_date`; `delete_event` for local / feed / synthetic
  ids; `set_person_series` incl. none-clears; `edit_event` refusal on
  synthetic ids; `due_report` under the settled-slot rule (met on the day,
  met late, a miss nags until the next slot's day, slots older than the
  latest leave the queue, skipped day, monthly path, upgrade: a legacy
  person nags at most one interval then clears); export/restore round trip carrying `series_time` + skips; a v1
  file lacking both keys restores cleanly.
- **Bridge:** fixtures regenerated (`UPDATE_FIXTURES=1`); both `dispatch`
  tests and the Swift fixture-decode tests pin the new wire shapes
  (`series_time`, `kind`, new methods).
- **Swift:** `Domain` decode/encode of the new fields; sheet prefill rules
  (repeats prefill from the person's cadence; move sheet prefill; series
  sheet prefill) as pure rules in `CalendarSheetRulesTests` style;
  `AppModel.submitPerson` now passes anchor + time through.
- **XCUITest flows** (walk-driven; focus-only stops, so no flow may need
  to change a picker value — see the walk ruling above): add with Repeats
  → series chip on the start day and on the next occurrence (the Repeats
  prefill carries the seeded person's existing cadence — the picker is
  never changed); cancel the day → chip gone, due queue skips it; move →
  chip on the day after (the move sheet's prefill) as an ad-hoc chip, old
  day empty; edit series → the sheet opens prefilled with the stored
  series, and a save-untouched leaves every chip where it was (the "a
  series change moves occurrences" proof lives in the core/service tests,
  not the UI); add ad-hoc → cancel removes it; person form: starts + time
  save (cadence picker untouched, seeded) and the detail line shows the
  series.

### 9. README updates

The cadence section (now a fixed series: start day + time, occurrences
computed, skips, the settled-slot due rule), the calendar section
(occurrences composed into the event reads, the three `kind`s and their
doors, `delete_event`'s local-only rule), the new 1:1-time alerts section
(scope: every event on the calendar; fires at the start instant; app must
be running; permission requested at launch), and the wire/backup notes.

## Left to the builder

- The exact synthetic-id formula (any stable injective
  `(person_id, date) → negative i64` will do) and its tests.
- Order tie-breaks when an occurrence and a real event share an instant.
- The one-sentence refusals (wording in the house voice).
- Whether `upcoming_events`' default window already covers the next
  occurrence comfortably; widen only if the due line would lag.
- XCUITest step orderings and which existing flows gain asserts vs. get new
  tests.
