# The look pass — five small unifications

Date: 2026-12-07. Status: approved in conversation ("implement the
recommendations").

## Intent

The look-better recommendations raised with the glass host rule, all five,
each a small unification rather than a redesign:

1. **One card recipe.** Every card now uses the grouped queues' recipe —
   `.background.secondary` fill plus the hairline stroke: `NoticeCard`
   (all tones), the person-detail info card, the restore confirmation's
   counts table. Solid, one look, everywhere.
2. **A primary on item rows.** Complete is the one labeled, bordered
   button on the item rows (person detail and the Items screen); Carry,
   Pin and Edit stay icons. Identifiers, focus stops, keys unchanged.
3. **Avatar tints.** `personTint` brightness 0.55 → 0.65 so the white
   initial keeps its contrast on the wheel's worst-case hues.
4. **Row titles one step up.** Row titles (due row names, item texts,
   meeting summaries) take `.medium` weight; subtitles stay callout
   secondary. People's `List` rows are untouched — the system list style
   owns their hierarchy.
5. **Empty states deliberate.** One `EmptyState` (dimmed symbol above the
   sentence) for the five nothing-to-see moments: Due, Items, and the
   person detail's three sections. The tested sentences are verbatim; the
   symbol is decoration, hidden from accessibility, house rule.

## Non-goals

No layout, order, copy, or behavior change; no glass involvement (the host
rule stands); People's list rows keep the system's own typography.
