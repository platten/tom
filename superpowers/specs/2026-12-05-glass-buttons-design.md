# Glass buttons — design

Date: 2026-12-05. Status: for approval.

## Intent

The user wants the app's buttons to be Liquid Glass. The control layer
(sidebar, toolbar, sheet toolbars, report banners) already carries glass —
from the system, or from the banners' own `GlassEffectContainer`. The
buttons that do *not* read as glass are the content-layer ones: they are
deliberately `.borderless` today, flat icon/label buttons inside screens.
This change makes those buttons glass.

## Approaches

1. **Control layer only** — polish the existing glass surfaces. Ruled out:
   that layer is already glass; it would not change what the user sees.
2. **Content-layer buttons → glass** — *picked* (the user's words: "I want
   the buttons to be liquid glass").
3. **Full immersion** — glass on cards, chips, avatars, headers. Ruled out:
   not requested, and "glass on every view" is a named Liquid Glass
   anti-pattern.

## The rule

Every visible content-layer button gets `.buttonStyle(.glass)`. No
`.glassProminent` in the content layer: every primary (`defaultAction`) and
destructive button lives in a sheet toolbar or context menu, where the
system draws it on its own glass.

Sites (all in `swift/Sources/TomKitUI`):

| File | Buttons |
| --- | --- |
| `PeopleView` | "Add person", the archivebox row button, the archived chevron toggle, "Restore" |
| `PersonDetailView` | item-row Complete, Carry over, Pin/Unpin, Edit text; the meeting pencil; Reopen |
| `FeedsView` | "Add Feed", "Fetch all URL feeds", the per-feed refresh button |
| `RecordView` | the item-row `minus.circle.fill` remove button, "Add another item" |
| `CalendarView` | "Edit…" in the event-details popover |

`.buttonStyle(.glass)`, `.glassProminent` and `.glass` + `.tint(.red)` were
type-checked against the macOS 26 SDK before this was written (floor is
macOS 26, so all three are available; only the first is used).

## Excluded (calls)

- The `Color.clear` `.plain` buttons behind the Due/People/Person rows:
  invisible focus/keyboard carriers, not visible buttons.
- The report-banner `xmark`: it sits on glass; glass cannot sample glass.
- Toolbar items (the Export button) and sheet toolbar buttons (every
  Cancel/Save/Delete/Archive/Replace): system-drawn on the system's glass.
- Context-menu buttons: system-drawn.
- The `CardButtonStyle` cards (feed-problem card, undo card): cards, not
  buttons; the user asked for buttons.

## Non-goals

No card or content-surface change (they stay solid — that split is a
separate decision). No text, accessibility identifier, focus-order, or key
handling changes: a style modifier does not move any node the flow tests
or the keyboard contract touch. Behavior frozen per the README.

## Docs

`TomStyle.swift`'s header comment states the layer rule ("The control layer
… is where Liquid Glass lives; these content shapes stay solid"). The
button clause of that sentence gets updated in the same change.

## Verification

`./tool/dev.sh` green (cargo tests, swift tests, xcodebuild build). The
XCUITest flow suite is the next gate: styles cannot change the text values
it reads or the Return/focus channel it drives, so no test edit is
expected — a run is still owed before the change is called done.
