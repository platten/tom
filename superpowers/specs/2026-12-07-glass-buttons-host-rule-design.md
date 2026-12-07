# Glass buttons — the host rule (revert)

Date: 2026-12-07. Status: approved in conversation ("implement it").

## Intent

The 2026-12-05 change made every content-layer button `.glass`. Glass
buttons sampling solid content read wrong. The rule now is that **a button
follows its host**: glass on glass, flat on solid.

## Decided

- Popover is the one floating (glass) content surface on macOS 26 — its
  doors (`CalendarView`'s six) keep `.glass`.
- Every other content button — the solid window panes (People list and
  detail, Items, Feeds in the Settings window) and the sheets (Record) —
  goes back to `.borderless`, its exact pre-2026-12-05 state. Nineteen
  sites across `PeopleView` (4), `PersonDetailView` (6), `ItemsView` (4),
  `FeedsView` (3), `RecordView` (2).
- Style swap only: no node, identifier, focus, or key change, so nothing the
  flow suite reads or drives moves. `TomStyle`'s header states the host rule.

## Non-goals

The look-better recommendations raised alongside this (one card recipe, a
labeled primary on item rows, avatar tints, row-title weight, empty-state
symbols) are separate decisions, none made.
