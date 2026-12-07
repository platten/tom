# The Items tab and the item note

## Intent

Open action items are visible today only per person (the person-detail card).
There is no place to see — or clear — everything still owed across all the
1:1s. This adds the "Items" screen: every open item from every person,
resolvable in place, plus one free-form note an item can carry.

## Decided

- The screen is a **sidebar row** ("Items", placed after Due — rail order:
  Due, Items, Calendar, People), a new `TomSection` case. The alternatives
  were a filter inside the Due screen (Due is the *people* queue with its own
  severity and booked logic; item rows would muddy both) and a Settings tab
  like Feeds (Settings holds window-sized reference lists, not an action
  queue).
- **Flat list, the core's existing order**: pinned first, then carry count,
  then oldest — `list_open_items` already reads exactly that, so no core
  change for the list itself.
- A row shows the item's text, a subtitle `person · new|carried ×N · pinned`
  (the person card's own word, prefixed with the person's name), and the
  note as a third line when there is one. People are resolved by name through
  `listPeople(includeArchived: true)` — an archived person can still hold
  open items.
- **Row actions: Complete, Carry over, Pin, Edit** — the person card's four
  buttons, same identifiers, same keyboard contract (the buttons are the
  focus stops; Return fires the focused one). Complete drops the row; Carry
  over keeps it (the fresh clone re-sorts to the front of its carry count).
- **The note**: one free-form field per item, not a thread. A `comment TEXT`
  column (migration 0007), blank-allowed — blank after trim stores `NULL`,
  so "cleared" and "never had one" are the same state. New wire field on
  `action_item` (`null` or string) and one new method `set_item_comment`
  beside `edit_item_text`. The edit-item sheet grows the note field; the
  note rides the JSON export/restore like the rest of the item.
- The person-detail card is **unchanged** (it keeps its three-button word;
  its edit sheet gains the note field by construction, since the sheet is
  shared).

## Non-goals

No item due dates, no comment threads, no carry-chain or carry-status change
(a carried original still flips to the hidden `carried` status, not `done`),
no drag-reorder, no new commands or chords.

## What is left to the builder

Row layout details, the sheet's note-field mechanics, the new flow-test
seeds, and keeping the tested prose (shell test's pinned rail, the README's
screens paragraph) in step.
