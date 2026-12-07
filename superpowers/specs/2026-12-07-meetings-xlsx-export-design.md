# Export the 1:1s to Excel, one sheet per person

## Intent

The saved 1:1s and their notes are readable only inside the app today. The
existing "Export Backup" door (⌘E) writes the whole database as one JSON
document — a machine format for restore, not something a human opens. This
adds a second export: the 1:1s as an Excel workbook, one sheet per person,
one row per 1:1, notes included.

## Decided

- **Workbook shape**: one sheet per person who has at least one saved 1:1,
  sheets alphabetical by person name, archived people included (the backup's
  "everything saved" rule). A person with no meetings gets no sheet. The
  sheet name is the person's name sanitized for Excel's rules (no
  `[]:*?/\`, 31-character cap, duplicates suffixed).
- **Rows**: one row per 1:1, oldest first. Columns: Date, Time, Summary,
  Duration (min), Channel, Notes. Dates and times in the local zone, not the
  stored UTC — a human reads the sheet. Notes is the meeting's own notes
  field, verbatim (markdown allowed in a cell). Bold header row, nothing
  fancier.
- **Kept out on purpose**: action-item notes and the person-level notes
  field. They belong to items and people, not to the 1:1.
- **Built in the Rust core**: this machine's Swift has no xlsx writer, and
  all content logic lives in `tom-core`. New `rust_xlsxwriter` dependency; a
  service method returns the workbook bytes; the bridge base64-encodes them
  (the wire stays JSON-with-strings-only) through one new method,
  `export_meetings_xlsx`, taking one param: the caller's IANA timezone
  identifier (the core stores UTC and has no local zone of its own; the app
  sends `TimeZone.current.identifier`).
- **The door**: a new toolbar button "Export 1:1s…" beside Export Backup,
  plus a File menu item, ⌘⇧E (⌘E stays the JSON backup) — one `TomCommand`
  declaration per the house rule. The save-panel flow mirrors
  `runExportBackup`; suggested name `tom-one-on-ones-<file stamp>.xlsx` —
  the same local file stamp the backup name carries, so a same-day
  re-export cannot propose a name an earlier one already used.
- **The empty case**: no 1:1s saved at all — the button reports
  "No 1:1s to export yet" and opens no panel.

## Non-goals

No CSV, no items or people in the workbook, no summary sheet, no styling
beyond the bold header row, no choosing a subset of people, no import back.

## What is left to the builder

The exact sheet-name sanitization and de-duplication, the no-meetings error
shape, the test seams (core grouping/escaping, the bridge round-trip, one UI
flow test beside the backup's), and keeping the README's export paragraph in
step.
