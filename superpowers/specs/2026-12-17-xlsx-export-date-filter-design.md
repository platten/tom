# Date-filtered Excel export

## Intent

The Excel export (⌘⇧E / toolbar "Export 1:1s") writes every saved 1:1 —
the backup's "everything saved" rule, carried over from the first cut
(`2026-12-07-meetings-xlsx-export-design.md`). Sometimes the workbook is
for a window: the quarter under review, the month since the last report.
This adds an *optional* date range to that door: the user may restrict the
export to a span of dates, and the workbook carries only the 1:1s whose
local date falls inside it. Dates are validated — nothing malformed and
nothing in the future gets through.

## Decided

- **The range is optional; blank means everything.** The switch off is
  today's behavior, one toggle away. The wire grows two optional params,
  `from` and `to` (`"YYYY-MM-DD"`, the house date codec — serde's
  `Option` reads null or missing; `#[serde(default)]` covers the missing
  case), and the response shape does not change: the workbook bytes still
  cross base64-encoded in a plain string.
- **The door gains a sheet.** The button and the menu leaf no longer open
  the save panel directly; they present a small sheet — the house pattern
  the person form and the restore confirmation already ride
  (`exportSheetPresented` on `AppModel`, the one flag both doors and the
  sheet agree on). The sheet holds a switch "Restrict to a date range",
  off by default, and — when on — two date-only `DatePicker`s, From and
  To, plus Cancel and Export (the sheet's `defaultAction`, the same
  channel the other sheets declare). Export runs the existing bytes →
  panel → write → banner flow with the chosen range. The sheet's state is
  fresh every time it opens: the switch off, the range at its defaults.
- **The pickers' defaults when the switch goes on**: From = 30 days ago,
  To = today — a sensible "recent" span the user adjusts, rather than an
  empty pair or a today-only surprise. (Builder's call, stated here so it
  is on record.)
- **Future dates cannot be entered, and cannot arrive.** Both pickers are
  capped at `...Date()` — today is the last selectable day; a meeting
  *today* is not the future, so today itself stays allowed on both ends.
  The core enforces it anyway, as the trust boundary: it computes today in
  the zone the caller already sends (no new wire fact — the app sends
  `TimeZone.current.identifier`, so the core's "today" is the machine's
  "today") and refuses with "Dates cannot be in the future".
- **From after To is refused**, by the sheet (an in-body reason line, the
  `MeetingView` gate pattern — Export disabled while the reason stands)
  and by the core ("The start date is after the end date"). The gate and
  the refusal share the sentence.
- **The filter compares against the date the sheet prints.** A meeting's
  local date — `occurred_at` in the caller's zone — must fall inside
  `[from, to]`, inclusive both ends. Filtering on the stored UTC instant
  would put a 23:30Z meeting on the next local day's sheet while its row
  sat outside a range named in local days; the sheet must be
  self-consistent. The columns, sheet order, and oldest-first rows are
  unchanged — the range only decides *which meetings* reach the builder,
  and a person with no meeting inside the range gets no sheet (the
  existing "no meetings, no sheet" rule, applied to the filtered set).
- **The empty window says its own sentence.** A database with no 1:1s at
  all still refuses "No 1:1s to export yet" before any panel opens; a
  range that matches nothing refuses "No 1:1s in the selected date range"
  — a different fact, said differently. Parameter refusals (order,
  future) run before the data reads: a bad range is bad whatever the
  database holds.
- **Built in the core, like the workbook itself.** The filter and the
  refusals live in `Service::export_meetings_xlsx` (signature grows
  `from: Option<NaiveDate>`, `to: Option<NaiveDate>`); `xlsx.rs` keeps
  building from whatever rows it is handed. The wire method is unchanged
  in name; the dispatch arm parses the two new optional params.
- **The UI suite witnesses the wiring, the core pins the rules.** No
  synthesized mouse reaches window contents on this machine and a
  `DatePicker` has no editable leaf (the `CalendarFlowTests` ruling), so
  the sheet is driven through the debug focus walk like every other
  sheet: stops for the switch, the two pickers, Cancel and Export; plus
  two walk-only value stops (the `add-today` precedent — no visible
  control carries them) that set a recent-week range and an ancient-empty
  range through the view's own state code. The flow tests witness: the
  default export still writes its workbook through the sheet; the
  ancient-empty range refuses with its sentence and opens no panel; the
  recent-week range exports (the runner-side honest check stays the zip
  magic — row-level pinning is the core's business). The existing three
  export flow tests update for the sheet beat, and
  `MeetingsExportTests.swift` — written 2026-12-07 and never wired into
  the pbxproj, so never compiled — gets wired with them.
- **Docs ride with it**: the DESIGN.md Excel-export section gains the
  range paragraph, and the README's export sentence says the range is
  there and optional.

## Non-goals

No time components in the range (days, not instants), no filtering of the
JSON backup, no subset-of-people choosing (still out, per the first cut),
no remembering the last range between exports, no future-date UI test
(the pickers make the state unreachable; the core's refusal is pinned by
core and wire tests), and no wiring of the other unwritten UI test files
(`ItemsFlowTests`, `RecurringFlowTests` — a separate defect, noted, not
fixed here).

## What is left to the builder

The exact walk-stop identifiers and the sheet's identifier set, how the
optional params ride `TomService.params`, the pbxproj edits for
`MeetingsExportTests.swift`, the test seams' exact sentences, and keeping
the picker-cap behavior honest across a midnight the sheet stays open
past (the core re-checks at export; the picker's cap is evaluated per
body).