# TOM — Design

User-facing overview: [README.md](README.md).

TOM is a local-first 1:1 meeting recorder — people, cadences, meetings,
action items, calendar feeds, full-text search — a Rust core over Nitrite,
driven by a native SwiftUI macOS app. This file is the design record: the
*why* behind the architecture and behavior. README.md is the user-facing
face.

## Layout

- `rust/core/` — `tom-core`: domain types, Nitrite document repositories and local search,
  service layer. Plain `cargo test`, no FFI concerns.
- `rust/bridge/` — `tom-bridge`, one surface: `ffi/` is the
  hand-written JSON-over-C ABI the native app speaks (`tom_open`/`tom_call`/
  `tom_free_string`/`tom_close`, contract in `include/tom_bridge.h`, golden
  fixtures under `tests/fixtures` pinned by both the Rust dispatch tests and
  the Swift ones — changing a wire shape means regenerating them with
  `UPDATE_FIXTURES=1`, and both sides read the same bytes). Wire conventions
  (dispatch.rs): request `{"method":"snake_case_name","params":{…}}` with
  `params` always present (`{}` if empty), response `{"ok":…}` /
  `{"err":"one sentence for the user"}`, enums lowercase strings, dates
  `"YYYY-MM-DD"`, timestamps ISO-8601 UTC.
- `swift/` — `TomKit` (logic, views-free) and `TomKitUI` (the views), Swift
  6 strict concurrency on a macOS 26 floor. `Bridge.swift` dlopens
  `libtom_bridge.dylib` from the bundle's `Contents/Frameworks` first and the
  workspace's `target/debug` second, so a built app is self-contained and a
  development run picks up the freshly built dylib. The wire codecs are
  `CalendarDay` and `TomTimestamp` (`Domain.swift`, `Bridge.swift`).
  `AppModel` is the one lifetime object the shell holds: service, router,
  feed schedule, 1:1-time notifier and report stack — created once at launch, and its
  `startSchedule()` is called from that launch and from the feed-interval choice's re-arm — never from a view, a rule
  kept for the reason it always had (a timer started
  inside a view would fetch for real; view tests stay off the network and off
  launched behavior). `Navigation.swift` holds `TomSection` — the
  destinations: Due, Items, Calendar, People (the sidebar's rows) and the
  search results (no row; the toolbar's search field selects them) — and
  `SettingsTab`, the Settings window's two tabs: General and Feeds.
- `app/macos/` — the Xcode project. `Runner/TomApp.swift` is the whole shell:
  it opens the database through the production path (`openDefaultTom`), hands
  it to the one `AppModel`, claims the shell's floor commands (the router's
  last-claim-wins rule lets a screen answer instead while it is up — see
  Menus & keys), and starts the schedule after everything else. The window is
  a single SwiftUI `Window` scene (id `tom-main`) whose frame persists across
  launches, content minimum 720×560, default size 1024×768 (the month grid's
  room; the minimum still bounds every other screen). The *Embed Rust
  bridge* Run Script phase stays: cargo release build → dylib into
  `Contents/Frameworks` → ad-hoc sign. `RunnerUITests/` is the XCUITest flow
  suite described under Dev loop.
- `app/` — the shell's home: `macos/` (the Xcode project just described) and
  `build/`, the disposable derived-data directory dev.sh and the release
  scripts hand to xcodebuild. Nothing else lives here.
- `docs/` — the GitHub Pages site (`https://platten.github.io/tom/`): one
  hand-written HTML page plus a small CSS file, a small JS file (theme
  toggle, live download link, copy buttons), and two real app screenshots
  (`screenshot.png` light, `screenshot-dark.png` dark — the Due view; the
  theme toggle swaps them with the palette). No build step, no dependencies;
  `node --test docs/main.test.js` checks the site's logic. Served by GitHub
  Pages from `main` / `docs`.
- `superpowers/` — the plans (`plans/`) and design specs (`specs/`), kept
  outside `docs/` because that folder is published by GitHub Pages.

## The screens

The screens: a due queue (counted header, "13d overdue" severity lines,
"Last met …", "weekly · N open items" — a slot is due on its day, a
recorded 1:1 settles it, a missed day stays overdue until it is settled,
a skipped day is never due, and the row's calm "scheduled" answer is a
stored event — a booked feed or hand-made 1:1 — never the person's own
series occurrence, which is the schedule, not a booking against it), the
feed-problem card and the undo-the-restore
card at its top; People as a list (all, Archived collapsed at the bottom)
beside the selected person's screen (open items with
complete/carry/pin/edit-text, recently-done with reopen, recent meetings
— a row opening a read-only viewer that renders the meeting's notes as
markdown, empty sections hidden and no nonblank fields answering one quiet
line, "No notes recorded.", the pencil and the editor still opening the
meeting editor, whose note fields are live markdown editors,
and deletion staying in the editor — the person's next matched calendar
event), the record-a-1:1 screen (the meeting plus the current schema’s
multi-line Markdown fields and its new action items, blank item lines
dropped; the summary stays the only required field; and the note fields are
native markdown editors — `TomKitUI/MarkdownNoteEditor.swift` over
`MarkdownLivePresentation.swift`: raw Markdown typed in, styled in place
with inactive delimiters visually hidden while the caret’s line shows its
source), and the meeting/item editors;
full-text search from the window toolbar's search field, on every screen, with
`<mark>` highlights rendered (not shown raw), people section first — typing
into the field shows the results in the detail, a destination with no
sidebar row of its own; and a calendar-feeds screen that lists the feeds and what is upcoming,
with an Add Feed sheet (`TomKitUI/AddFeedView.swift`, the tab's Add Feed
button) that syncs pasted ICS text (re-syncs update events in place by UID) —
the feeds screen lives in the Settings window's Feeds tab, not in the shell's
rail: it is a window-sized list, and the shell's sidebar keeps the screens a
person works through. One person form
(`TomKitUI/PersonFormView.swift`) serves both add and edit — the edit draft
carries the series through (the effective start day and the stored hour,
each prefilled from what the detail line shows), because `update_person`
overwrites both columns. People can be archived (with confirmation) from their screen; the
Due queue keeps a collapsed Archived section to reopen someone from.

## Note schemas and storage

`schema.json` lives beside the `nitrite` directory. The first launch writes it
there, holding the built-in schema, so there is always a file to edit; a file
that is already there is never rewritten — an edited schema stays the user's,
and an unusable one stays unusable for the warning to name. The core reads it
on demand through `get_schema`, and each new record form takes one snapshot in
schema order. A missing file selects the defaults silently; an invalid or
unreadable file selects the same defaults with a warning. The file is bounded
too — 64 KiB, 64 fields, keys to 64 characters, labels to 256 — and an
overflow takes the same warning-plus-default path. Fields are defined
only in JSON, never added or removed by a meeting editor.

Each meeting stores its own ordered `fields` array (`key`, `label`, `email`,
`value`). The viewer and editor use that array rather than the live schema;
editing changes values, not the snapshot’s metadata. JSON backups preserve
this shape and still accept legacy four-column meetings, assigning them the
built-in snapshot. Obsidian renders nonblank fields in their saved order.

Nitrite uses Fjall for the on-disk store. Opening it looks for a legacy
`tom.db` alongside it, reads a temporary copy, and preserves the source file —
the copy lives in a private 0700 scratch directory, removed on every path.
The import is bounded: the legacy database and WAL together cap at 32 MiB
before the copy, and each collection at 250k rows, and it proceeds only into
a store that holds no user documents of its own — a database that already has
live data refuses rather than collide imported ids with it — and a refused
import never blocks startup: the reason rides in `meta`
(`legacy_import_refused`) and a later open retries. The import records its marker in the same transaction as
the imported data; restore does not clear the marker. A missing legacy file
writes no marker.

## The recap email

The recap email flows out of the saved-meeting viewer — and out of the
meeting editor. The viewer's body carries the email row at its bottom,
never its toolbar: the macOS footer paints one button per slot, and the
two-button group that used to carry Edit and Prepare Recap dropped the
second button — it existed in the accessibility tree and never painted.
**Open Email Draft** (the row's primary) assembles nonblank fields marked
`email: true` in the saved meeting through `makeRecapDraft`. Private fields
are excluded from the recap and the wording model's input. The draft prefills
the person's own `email` (a blank or missing address is no recipient: the draft opens compose with an empty To and Mail is the
editor; never inferred from `CalendarEvent.attendees`, those are ICS
attendees, lower-cased, not the meeting's people), and hands the draft to
`NSSharingService.composeEmail` under the pinned subject
`Recap: 1:1 with {person} — {YYYY-MM-DD}`. **Copy Recap** is the pasteboard
beside it. If no eligible field has content, there is no draft and the
row explains why. With the built-in schema, Other Notes alone makes no recap.
The body is rendered markdown — HTML, not the writer's markers and not the
stripped plain projection — because the email is the destination and the
formatting the writer typed is the point: the draft rides to the mail
client as an HTML fragment (`UTType.html`) through
`NSItemProvider(item:typeIdentifier:)`, and `recapHTML`
(`RecapHTML.swift`) emits the fragment over the same `parseMarkdownBlocks`
output the viewer renders with — field headings at one pinned level
(`<h2>`), the writer's own heading blocks at the level they wrote (a
writer's `##` is an `<h2>` too, but a different element: TOM's field heading
is emitted per recap section, the writer's heading block per parsed block, so
the two stay structurally apart even at the same level), lists as
`<ul>`/`<ol>`, quotes, rules, paragraphs, bold/italic/code/links, `&`/`<`/`>`
escaped, everything outside the subset degrading to escaped paragraph text.
One tokenizer feeds both projections — `tokenizeInline` + `pairDelimiters`
in `RecapDraft.swift` are the single token walk: the plain projection emits
the tokens' source, the HTML projection builds styled runs from the same
tokens — so the raw and polished paths cannot drift, and **Copy Recap**
stays plain: the pasteboard keeps `recapBody`'s stripped text — the ask that
moved the email to HTML named the email, not the copy. The plain
projection's output is the source under the base Copy contract: paired star
delimiters and code backticks strip, everything else stays verbatim. The one
deliberate asymmetry: the token walk recognizes both delimiter characters
(`*` and `_`) and the HTML projection styles both, but the plain projection
strips star delimiters and keeps underscore ones literal — the base Copy
bytes are the contract. One shared exemption from the flanking rules: a `_`
between two word characters is neither opener nor closer (CommonMark's
intraword rule, matching the viewer), so `snake_case` stays literal in both
projections; an intraword `*` still styles — TOM's own contract. The
reach-past pairing can also pair an underscore span that CROSSES a star span
(`**a _b** c_`); the crossing underscore pair is rejected — its underscores
stay literal in both projections — so the kept pairs never cross, the styling
stack pops in order, and Copy's star stripping is untouched by the filter.
One id allocator, shared across the whole parse and its link-label
recursion, feeds every emphasis pair and every code span an identity — so
sibling labels never reuse ids and a label's code span is its own span —
and the HTML orders its tags by that identity and matches open tags to
wanted ones by it, never by tag name: a label's new `<em>` never inherits
an ended outer span's open tag, nor a label's `<code>` an outer `<code>`'s.
Empty
sections omit their heading in both. The row's answers render in-body, beside
it — the app's report banners ride over the window beneath this modal sheet,
and the very sentence that tells the reader what to do next would be hidden
by the sheet it belongs to.

**Open Email Draft** is labeled that way because that is what it is:
`NSSharingService.composeEmail` pre-fills the recipient and subject and
hands the draft to the mail app — the human sends it, and TOM never claims
the send. A missing sharing service or a failed preflight takes the report
path — "The email draft could not be opened — Copy Recap is one tap away."
— with the viewer kept. The hand-off's lifetime is the viewer's: the first
callback claims it and releases both captures, and leaving the viewer
invalidates it, so a late answer — or a missing one — publishes nothing
over the screen beneath. **Copy Recap** is the universal fallback: the
pasteboard and nothing else, so the model and the mail client are never
consulted and the stored fields are exactly what gets copied, confirmed by
"Copied."

The recap's CC line is the user's own address, entered once in the Settings
window's General tab and read fresh at compose time — blank or missing means
no CC, and an unreadable store takes the CC down with it rather than the
hand-off. `NSSharingService` carries no CC of its own (measured 2026-12-11:
its public surface exposes only `recipients`; `ccRecipients` lives in private
frameworks), so the address rides the hand-off and the share callback fills
the open draft's Cc field through System Events — the compose window is in
the accessibility tree by the time the delegate fires, the fill takes
Mail's frontmost window under its own Subject field as the guard — the
subject names a window but does not identify one, and the frontmost window
is the platform's only identity signal — and the field takes the address as a
real recipient. Outlook, the other client this was tried against, gets no
synthesis at all: its compose exposes no accessibility children and its
dictionary cannot see an open compose, and the earlier chain of synthesized
click, typing and Return was deleted after review — global input events aimed
at whatever took the focus are not a fill TOM will fire. The one door left is
the accessibility API itself: one script finds the window by its subject,
requires the title to match exactly one window, and sets the Cc field's value
under that identity guard in the same execution; a field that is not exactly
addressable leaves the Cc empty and posts nothing globally — in practice the
Outlook fill is a no-op until its compose exposes the field. The client is
chosen by the mailto default, never by a guess — an unresolved or unknown
client gets no channel at all — its titles read through System Events rather
than CGWindowList (whose names are screen-recording-gated), and the lookups
run off the main actor so a slow automation never freezes the viewer. The
release sandbox carries the automation entitlement for that one script; a
refused automation or a missing window answers nothing, because the draft is
open either way and a missing CC is not a failure the viewer reports. Web mail
is a third door, and it asks first: with a browser as the mailto default the
sharing item is dropped, and because the draft then rides a URL, an alert
names the trade — the recap's content in a Gmail address — and only an
explicit yes navigates; cancel navigates nothing. The draft opens through
Gmail's web compose URL — To, Cc and Subject as parameters, the body as plain
text, the trade Copy Recap already makes — and the browser's own semantics
open it in a new tab, a new window when it has none, measured beside a
signed-in Gmail tab and with no Gmail tab at all.

## Polish Wording

**Polish Wording** is an optional step, never a prerequisite, and entirely
on-device: `SystemLanguageModel`/`LanguageModelSession` behind the
`MeetingNotesPolisher` seam (`NotesPolisher.swift`) — no network, no
entitlement, sandbox-safe, measured at ~3 s per call on this machine. One
request gets one fresh session with greedy sampling (a copyedit has one
right answer; temperature would only re-roll wording the writer already
chose), a copyedit-only instruction set — the hardware spike's prompt plus
both drift fixes, keep the writer's first-person voice and do not soften a
blocker — and structured output so the boundary instruction has structure behind it.
The spike's two drifts (softened blockers, flattened first-person voice)
are what the instructions fight, and the fields themselves are what
catches the rest: Polish Wording lives in the editor and polishes the
current wording of eligible fields. If that wording changes while a response
is in flight, the writer’s edits win. Touching the summary or a private
field doesn’t invalidate the cleanup. Nothing persists until Save, and
Cancel is the undo. The cleanup must not silently erase a populated field: a
response that drops its content leaves the draft untouched.

**Polish Wording** sits above the notes, so it is
visible when the editor opens. It is always drawn, and a grayed button
carries its reason beneath it — "Turn on Apple Intelligence in System
Settings to clean up the wording." for the device-ineligible case and the
toggle-off case alike,
"The model isn't ready yet — try again in a moment." for a model still
downloading — and availability is rechecked whenever the edit sheet
displays, so a model that becomes ready re-enables the button on the next
display; the tap is no longer the recheck. A failed polish says "The model
is busy — your draft is untouched; try again later." (rate limit) or
"Wording cleanup failed — your draft is untouched." — no automatic retries
either way. The recap never persists: the draft lives only in the hand-off,
and the cleaned words live in the editor's fields until Save.

The seam keeps the recap's flow test off the model and off Mail:
`TOM_TEST_AI_RESPONSE` (`#if DEBUG`) decodes the recap JSON and feeds the
shell's mock polisher, so `RecapFlowTests` drives Copy Recap's pasteboard
bytes, the editor's hooked polish → Save → viewer, and the closed door
deterministically. The UI suite runs on its own — deliberately not inside
`dev.sh` — so neither the real model nor Mail is ever met on the automated
path; the hand-off itself is a hand check on a signed build, not an
assumption.

## The items list

The Items screen (`TomKitUI/ItemsView.swift`) is the rail's row between Due
and Calendar: every open action item from every person, in the core's own
priority order (pinned first, then carry count, then oldest — `list_open_items`
reads exactly that, so the screen owns no ordering of its own), each row
named after its person (archived people included, since an archived person
can still hold open items) and carrying the person card's own four buttons —
complete and carry over are the two resolutions, pin and edit-text ride
along rather than grow a second vocabulary. An item also carries one
free-form note (the `comment` column, blank-allowed: a cleared field stores
back to "no note"), shown as the row's third line and written through the
edit-item sheet's second field; the note rides the item's wire shape and the
JSON backup with it. Deleting a meeting clears its items' `source_meeting_id`
in the same transaction — the item keeps its text and loses its link — and a
store already holding dangling links is healed at open, so the app's own
backups are never restore-rejected over a link to a deleted meeting.

## The calendar

The Calendar screen (`TomKitUI/CalendarView.swift`) is the rail's third destination, after Due and Items:
the month as a Sunday-first grid of whole week-cells drawn by `MonthGrid`
(`TomKit/MonthGrid.swift`, pure and unit-tested — leap years are Foundation's
job, asked the right question rather than hand-computed), rows padding to a
floor of five and growing to six when a month spans six Sunday weeks,
adjacent-month numbers kept in secondary grey rather than dropped, today ringed
in the accent. One read drives the screen: the grid's half-open window
`[rangeStart, rangeEnd)` goes verbatim to `events_between`, which answers
the stored rows beside the composed occurrences of every standing series —
the event's `kind` (feed, local, recurring) is derived at read time, a
column nowhere — and the screen re-reads when a feed pass settles: the
Feeds tab's rule for the same fact. It also watches the store generation,
like every other screen, so a restore landing under the open grid
refreshes it rather than leaving the pre-restore month painted.
Each event draws as a chip wearing its person's `personTint` — the one colour
rule shared with the monogram, so due queue, people list and chips cannot drift
— and an event whose person is gone or archived stays on the grid as a neutral
grey chip reading its summary's initial rather than vanishing. One popover at a
time, and shifting months closes it: details pinned to a day no longer drawn
is a lie. The clicks are the screen's contract: a chip opens its details
(summary, person, local time range; an unassigned event's popover also
carries an Assign-person popup whose pick is an immediate edit), and the
doors the details carry depend on the event's kind. The recurring kind's
doors are Cancel this day (the skip table's one row — the day stops
generating and is never due), Move… (a one-picker sheet prefilled to the
day after, whose save skips the day and stands a hand-scheduled 1:1 in on
the picked one) and Edit series… (the same cadence/start/time form the
person form shows, because editing the series is editing the person's
three values), under a `Repeats weekly`-shaped line. The local kind's are
Edit… and Cancel 1:1 — the wire's only delete door, and local only: a feed
event's cancel would be undone by the next re-sync, so the feed kind's are
Edit… alone, the door kept out by construction rather than greyed. A day
cell opens the create sheet prefilled for that day at 09:00 with the first
person already chosen; its Repeats picker (Never / Weekly / Biweekly /
Monthly, prefilled with the person's cadence) decides what Save writes —
Never creates the event, anything else writes the person's series with the
picked day as its start and creates no event at all, because a series is
not an event: the day's chip is the series' first occurrence. The sheets (`TomKitUI/CalendarSheets.swift`) enforce the
core's rule by construction — neither save can run without a person, and an
empty database says so out loud — and an event with no declared end shows its
edit sheet's end one hour on, because this wire can leave an end alone but
never clear it: saving such an event gives it the end on screen, said rather
than hidden. The UI suite reaches the sheets through the debug walk
(`add-today`, and the chip's doors in popover order — `event-edit-<id>`,
`cancel-day-<id>`, `move-<id>`, `edit-series-<id>`, `cancel-event-<id>`,
each per its kind) and drives nothing through the date or time pickers —
an NSDatePicker is a read-only accessibility mirror to synthesized input on
this machine — so the sheets' time contract is pinned by identity instead:
an untouched save preserves the stored times exactly (`CalendarFlowTests`).

## People as three columns

People reads as three columns — sidebar, the people list, the selected
person — with nothing pushed and no back arrow: the list stays on screen and
choosing someone else is the way out. `AppModel.selectedPersonId` is the one
source of truth for who is shown; the list's selection binds it, and a due
row or a search hit sets it through `showPerson`, so a deep link and a click
are the same move. Record, Edit and Archive for the selected person are
window toolbar items, where a macOS window keeps the commands for what it is
showing, and each open item, meeting and done row repeats its buttons in a
context menu. The two panes sit inside the shell's ordinary two-column split
rather than as a third `NavigationSplitView` column, so the sidebar and every
other screen are untouched by People's shape. The debug focus walk belongs
to the detail while someone is selected and to the list otherwise; the UI
suite's "Go to People" leaf clears the selection, which is how a test leaves
a person now that there is no back arrow to press.

## Feeds and their schedule

URL feeds are fetched by `TomKit/FeedFetcher.swift` (an injectable HTTP
client; the production one is URLSession): fetching must be async so it never
blocks the UI, while parsing and persistence stay in Rust's `sync_feed`; a
stored etag makes re-fetches conditional (`If-None-Match` → `304` reported as
"up to date"), and "refresh all" runs the feeds sequentially and reports one
line, since a report per feed would queue for seconds — and past a feed that
fails, rather than aborting there and leaving the rest stale. Fetching is
scheduled, not only button-driven (`FeedRefresher.swift` over the injected
clock in `FeedScheduler.swift`): a pass runs shortly after launch, then once
per chosen interval, and again on resume from sleep, so a machine that slept
through the interval does not wait another whole interval for it.
Each feed carries two stamps: `last_sync_at`, written only when content
actually imported, and `last_checked_at`, written after every attempt — a 200,
a 304 and a 500 alike. Staleness reads the *check* stamp, which is the only
way a server that has answered 304 for a month stops being refetched on every
pass (the migration that added it backfilled it from the sync stamp, so
upgrading does not fetch every feed at once; the backup format does not carry
it, so a restored feed re-fetches). Failures are in memory only and surface as
a persistent card on home naming the feed ("{n} feeds did not refresh ·
{labels}" when several fail) — not a transient banner somebody already
missed — and clear themselves when a later attempt succeeds; a pass where
every fetch failed adds "Nothing was fetched — see the card on this screen"
to the home report. Tapping the card opens the Settings window at the Feeds
tab — the one screen where a feed can be fetched by hand — without fetching
anything itself. How often that happens is chosen in the Settings window's General tab
(⌘,, `TomKitUI/SettingsView.swift`), because it is a preference of the app
rather than a property of any screen: one app-wide interval — 15 minutes to a day, or never — rather than a per-feed
one, since a feed checked more often than the others is not a thing a 1:1
calendar needs. The same tab is where the user's own email address is
entered — the recap's CC line, recorded in the recap email section above —
and both settings ride the same key/value table, kept deliberately out of
the JSON backup, so restoring
someone else's data leaves this machine's choices alone, and switching the
interval to never stops the ticks without disabling the fetch buttons. The
address field commits on Return, on focus loss, and when its window goes —
write-on-commit rather than per keystroke, because every store write is a
Fjall commit, and a character-at-a-time address used to be a
character-at-a-time run of durable commits; the field still never shows an
address the store did not accept, because the commit reads the store's
answer back into it.

The debug focus walk is window-scoped: a claim is honored only for the
window the view lives in, so a screen in the main window can never shadow
the walk the Settings window is driving. Navigation back to a main window
section (or the feeds tab) moves the scope; closing the Settings window
hands it back to the main window.

Fetches are bounded before they are trusted: the HTTP client caps the decoded
body at 10 MiB and cancels a response that crosses it (`CappedFeedClient` is
the production client, not URLSession's shared one), the ICS parser refuses an
oversized feed through the ordinary error path (10 MiB, 200k lines, 20k
events, 100 attendees per event), and a sync commits only inside the storage
quotas — 10k events per feed, 50k in total — the quota governing the events a
sync would *add*: an overflow refuses the whole sync rather than evicting
stored events, the check runs before any mutation so a refused sync leaves the
store exactly as it was, and updates alone never consume quota — an over-quota
store still re-syncs its own events. The preflight matches the *normalized*
source — the same trim the upsert stores — so a whitespace-only difference is
the same feed, not growth. The refresh pass writes by feed id
(`sync_feed_into`): a feed deleted mid-fetch is refused, never recreated by a
by-source upsert.

A restore also lands URL feeds **paused** — a file the user has not chosen on
this machine is not fetched on the app's initiative. The paused set is keyed by
source and read through `list_paused_feeds`; the automatic passes (launch,
interval, resume from sleep) skip paused feeds before fetching, re-reading the
feed's identity and the paused set per feed — a restore that reuses a queued id
for a different source cannot slip its replacement into an automatic fetch, and
a pause installed mid-pass stops that feed's fetch and write in the same pass —
while every manual fetch is ungated — a successful manual sync *is* the
approval and lifts the pause. A paused feed answering only 304s stays paused: asking is not
approving. File feeds are never paused.

## Recurring 1:1s

A recurring 1:1 is a property of the person, not a row: at most one series
per person — a cadence, a start day and a time — and its occurrences are
computed, never stored. A stored occurrence would be a second source of
truth that could drift from the person it was generated from; the same
three values, run again, say the same thing. The start day is the person's
anchor column — the migration that added it backfilled it to the
creation day for everyone, because a pre-anchor person's series already
meant to start when the person did — and the time column is defaulted at
read time instead: a null `series_time` — or one no reader could ever have
written, a hand-mangled shape — reads as 09:00, so a person who
never sets an hour rings at nine without a backfill touching their row.
Occurrence generation walks forward from the start only — there is nothing
before the series' first day, and a series has no end: weekly adds seven
days, biweekly fourteen, monthly the same day of the next month clamped to
its length (a 31st meets on the 28th of February, not the 31st of nothing).
Each occurrence is the series' hour on its day, composed in the machine's
local zone — a 09:00 1:1 is 09:00 on the user's clock, whatever the UTC
offset says — and the composition is what `Service::composed` answers into
the ordinary event reads, so the due queue, the calendar grid and
next-meeting see occurrences with no special cases — and a series time that
does not exist on a given day, a DST gap, composes at the day's
post-transition offset rather than failing the read. Their ids
are stable negatives — rows count up from 1, these count down — a pure
function of the person and the day, which is what lets a notification
armed for a date survive a refresh; `edit_event` refuses one with a
sentence rather than pretend to write a row that does not exist.

What *is* stored per day is a skip: `skipped_dates`, one row per
(person, date) pair, is what "cancel this day" writes, and a skipped day
never generates an occurrence, is never due, and stands again when its row
is deleted — the series' history, not an edit of the series. The
occurrence's doors are the wire's four series methods: `set_person_series`
(the three values; the edit-series sheet's save), `skip_occurrence`
(cancel the day), `move_occurrence` (the skip plus a hand-scheduled
stand-in event on the picked day) and `delete_event` (a local row only —
the cancel-1:1 door). The due queue reads the same fixed series: a slot is
due on its day, and it is *settled* the moment a meeting exists whose date
falls in the slot's window — the slot's day up to, not including, the next
occurrence — so a late meeting forgives the slot it covers, a missed slot
nags from the day after until the next slot's day (never longer than one
interval), and a skipped day is nobody's slot at all. The old rolling
`next_due_date` is retired for that: an upgrade nags an existing person at
most the current interval's slot, then clears — no one is nagged about a
miss from before the series existed.

## Events, overrides, and re-sync

A 1:1 scheduled by hand is an ordinary event row, not a second kind of thing:
the first `create_event` gets-or-creates a built-in local feed (label "TOM",
source `tom-local`) and its events carry `tom-`-prefixed uids beside the
synced ones, so the calendar grid and next-meeting see them with no special
cases. A hand-made event shares the same re-sync story as a synced one, because
a person's correction never lives inside the values a fetch owns: `edit_event`
writes provided times to the override columns `start_override_at` /
`end_override_at` and a hand-assigned
person to the sibling column `person_override_id`, and every read sees each override COALESCEd over
its own base column — `person_override_id` over `person_id`, the column
attendee matching recomputes on every fetch — so base columns stay untouched
and a re-sync rewrites only its own matched numbers and times while edits
stand. The wire has no way to clear an override — `null` means "leave as is" —
so a corrected field stays corrected and an end can be replaced but never
removed. The JSON backup exports the COALESCEd effective rows, so a
backup/restore round trip folds edits into base values: after restoring, the
edit survives and its provenance — which number was the feed's and which the
person's, which attendee match put a person on an event and which hand
assignment kept it there — does not, an accepted trade recorded where it can
be found.

## Reports and style

Transient reports go through a queue (`TomKit/ReportQueue.swift`): sentences
stack and appear in order, so back-to-back operations both report, but a bar
never expires on its own clock — these live until the user dismisses them
(every banner carries its own xmark) — dismissal belongs to the user, and a
queue that expires nothing by clock cannot hand a UI test a timing race — so
instead the stack is bounded: it keeps its newest four and the oldest falls
off when a newer one arrives, wall-proof taken clock-free. The banners float
over whichever screen is up, so they belong to the control layer and are the
one place TOM draws Liquid Glass of its own (sidebar, toolbar and sheets get
theirs from the system): capsules in one shared `GlassEffectContainer`,
problems tinted red and led by a warning symbol so the difference is never
colour alone. Content — rows, cards, notices — stays solid, from one shared
vocabulary in `TomKitUI/TomStyle.swift`: notice cards, status labels
(symbol plus words, red for overdue and orange for due today, never colour
alone), section headings, the sheet bodies, and the person monogram whose
hue is the stored `color_seed`, so a person wears the same colour on the due
queue and in the people list (the queue's wire entry carries no seed; the
screen borrows it from the people read it already makes). Motion — banners
sliding in, people entering and leaving the queue and the list — is gated
on the Reduce Motion setting, and turns off with it. Light and dark were
both checked by screenshot; Increase Contrast and Reduce Transparency were
not, and rely on the system materials adapting.

## Navigation titles

Each screen's navigation title is the main window's title ("Due", a
person's name), so nothing that needs to find the main window may look for
it by title: the UI harness and the debug Take Key Window leaf find it by
its scene id, `tom-main`. The Settings window has no navigation title of its
own — its sidebar carries its tabs and its title follows the selected one.

## Sheets and confirmations

Every editing sheet is a grouped form under its title (`FormSheet`), Cancel
and Save in the sheet's standard action slots so Escape and Return behave as
on any macOS sheet. The meeting forms' own refusals — a missing summary, a
non-numeric duration — are drawn inside the sheet, as a red warning label
with the queue's own problem treatment: the sheet is modal and the report
banners ride over the window *beneath* it, so a refusal spoken only through
the queue would be invisible exactly when the reader must see it. The model
stores the last refusal (`AppModel.lastFormRejection`), each sheet reads it
after a refused save, and editing either guarded field clears it — the
sentence never outlives the attempt that earned it. The three confirmations —
archive a person, delete a meeting, replace the database — are alert-shaped
(`ConfirmSheet`), and their destructive button sits in the *destructive* slot,
never the confirmation one: on macOS the confirmation slot makes its button
the window's default, and a bare Return once archived a person that way.
`PersonFlowTests` types that Return at the open archive sheet and requires
nothing to happen.

## Export, backup, and restore

The shell also exports the whole database as one pretty-printed JSON document
(`Service::export_json` — archived people and done items included), person
rows carrying the series' `series_time` and the skip table riding a
top-level `skipped_dates` array in the other tables' shape; the backup
version stays 1, because both keys are optional with defaults — a v1 file
restores cleanly into a new build (a null time reads as 09:00, no skips) —
and restoring forward is the supported direction. The meeting note fields
ride the same rule: the migration that added the fields renamed
`notes_md` to `other_notes_md` and added `roses_md`, `thorns_md` and
`help_needed_md`, empty for old meetings rather than back-filled — and old
v1 backups, which carry `notes_md` and none of the new keys, restore
through the same alias-and-default path. The export leaves through a
real `NSSavePanel` it runs itself with a `suggestedName` (`TomRootView.runExportBackup`);
success names the chosen path and cancel says "Export cancelled" and writes
nothing. (The shell owns its panels outright, so no reply can be mistaken.)
That document is also what `restore_json` reads back
(`service/restore.rs`); because a restore *replaces* every row — a row the
file does not mention is a row the user had deleted — it is two service
calls with the user between them: `check_restore_json` previews the file's
counts without writing a byte, `current_counts` reports what is live now, and
the confirmation (`TomKitUI/RestoreConfirmView.swift`) puts the two side by
side before the write, which is one transaction, search indexes rebuilt
inside it. Rows land back at their original ids, so exporting a restored
database gives the same document bar its stamp. A file of another version,
one that leaves a table out, duplicates an id or refers to a row it does not
contain is refused before the dialog appears rather than half-restored, and
the whole door is bounded: the file caps at 32 MiB before parsing and rows at
250k per table and a meeting's note fields at 64; ids must be positive and
below the allocation ceiling, checked on the single and the batch paths
alike; cadence anchors must fall in 1970–9999; carry counters may hold the
1,000,000 terminal the carry door writes, and no more. A hostile file is refused whole, never materialized first. The
picker is a real `NSOpenPanel` restricted to `.json`, and the chosen file must
be a regular file inside the byte cap before validation runs, so a directory
or a flood never reaches the main thread. A restore also no
longer needs the user to have remembered to export: before it replaces
anything it writes the current database to `backups/before-restore.json`
beside it (`Service::snapshot`, through the same `export_json`) — to a `.tmp`
name first, renamed into place, so that file either is the whole copy or is
not there at all, since a truncated one wearing that name would read as a
backup and restore as an error *after* the real data was gone. The order is
parse, snapshot, apply: a file that cannot restore costs no copy, and a copy
that cannot be written stops the restore rather than letting it run
unprotected — and the snapshot capture and the apply run under one held store
lock, so the copy the undo offers cannot miss a write that landed between the
two. An in-memory database has no folder to write into and reports no copy. Home shows an "Undo the last restore" card whenever that file exists
(`restore_backup_path`, one `stat`, re-read on every refresh), and tapping it
restores the copy through the same two-call confirmation — so the undo is an
ordinary restore, writes its own copy of what *it* replaced, and stays
undoable itself. One copy deep, and the next restore replaces it; the export
the user made themselves is the copy that will not be replaced, which is what
the confirmation tells them. One boundary is deliberate: the snapshot is
written without a cap, but the undo goes through the same bounded door — a
store whose export outgrew the 32 MiB cap cannot undo through the card, and
the refusal says so while leaving the database and the snapshot untouched. A restore also lands every URL feed in the file
paused (the feeds section): the pause rides the settings collection, outside
the backup, so a restored database cannot activate destinations this machine
has not approved.

## The Excel export

The shell's second export door writes the saved 1:1s as an Excel workbook
(`Service::export_meetings_xlsx`, built in the Rust core — this platform's UI
layer has no xlsx writer — with the `rust_xlsxwriter` crate, the bytes crossing
the wire base64-encoded in a plain string so the ABI stays JSON-with-text-only):
one sheet per person who has at least one saved 1:1, sheets alphabetical by the
sanitized sheet name, archived people included (the backup's "everything saved"
rule), a person with no meetings gets no sheet. Each sheet is a bold header row —
Date, Time, Summary, Duration (min), Channel, then the union of current
schema fields and keys seen in saved meetings. Each person’s meetings follow
oldest first, one row each. Notes are verbatim, Markdown and newlines
included; a field missing from that meeting has a blank cell. Dates and times
are the *local* ones:
the core stores UTC and has no local zone of its own, so the method takes the
caller's IANA timezone identifier (the app sends
`TimeZone.current.identifier`), which is what lets a 23:30Z meeting read at +14
belong to the next day. Sheet names are the person's names sanitized for
Excel's rules — no `[]:*?/\`, 31 characters, duplicates suffixed — because a
workbook that refuses to build over one person's name is an export that
quietly drops a person. It leaves through the same flow the backup does, one
function behind the toolbar button beside Export Backup and the File menu's
`⌘⇧E` (⌘E stays the JSON backup): the panel proposes
`tom-one-on-ones-<file stamp>.xlsx`, the chosen path wins, and the banner names
it. A database with no 1:1s at all refuses with "No 1:1s to export yet" before
any panel opens.

The door opens a sheet first, and the range on it is optional: the switch
off is everything, as before. Switched on, it opens From at thirty days back
and To at today — fresh every open — and the pickers cap at today, so a
future day is unreachable through the picker; the core re-checks anyway,
because a future day is refused whatever reaches it, and a reversed range is
refused before any data is read. The filter compares the *local* day the
sheet prints, inclusive both ends — the same day a near-midnight meeting
reads as on the sheet, not the stored instant — and a one-sided range is open
at the missing end. A person with no meeting inside the range gets no sheet,
and a window that matches nothing says "No 1:1s in the selected date range" —
a different fact from the empty database's sentence, said where the user can
still see the range they chose.

## The Obsidian export

The third export destination is a folder the user picks in Settings
(`obsidian_folder`, a key in the settings collection — the same machine-choice
discipline as the recap's CC: trimmed, blank-is-nothing is the chosen-blank
NULL row, and outside the JSON backup, because a restore lands a database and
a folder choice belongs to the machine). The Obsidian-plugin alternative was
considered and rejected before the Nitrite migration: a plugin would have had
to read TOM's SQLite from inside Obsidian's plugin sandbox — SQL through WASM, the database's lock and WAL
fragile under a second reader, installed per vault — to reproduce what markdown
files do natively. Files appear in Obsidian with no plugin at all, and ride
whatever sync the vault already runs (Obsidian Sync, iCloud, Dropbox); TOM's
job ends at the last byte written.

Each 1:1 is one file under `<folder>/One on Ones/<Person>/<YYYY-MM-DD>.md` — the
person's name sanitized for paths (the two characters macOS paths cannot carry
cleanly replaced with dashes, a blank, `.` or `..` falling back to `Unknown`),
and every name that reaches the vault is checked after resolution: the
resolved path must stay under the vault root and must not itself be a symlink,
so every vault operation — the collision walk's candidate reads, the writes,
and the old-note deletes alike — resolves and verifies first, and neither a
symlinked person directory nor a symlinked candidate file can lead TOM outside
the folder the user chose. The guarantee is check-then-operate rather than
descriptor-based: an actor who could rewrite a vault component between the
check and the use could still slip a swap past it — but that actor can already
edit TOM's own notes directly, and the conflict check reports the divergence,
so the residual is documented here rather than plumbed around. The date is the meeting's `occurred_at` in
the machine's current local calendar day, the same source `MonthGrid` draws
from. Two meetings on one person and one day cannot
share a file: a file already claimed by another meeting (its frontmatter's
`tom_meeting_id`) pushes this one to `…-2.md`, `…-3.md`, and a file already
claimed by *this* meeting is this meeting's file, wherever the walk lands.

The file's contract is the reason edits survive. A file TOM creates starts
with YAML frontmatter — title, person, date, `tags: ["1:1", "person/<slug>"]`,
and the meeting's id — written once at creation, because Obsidian only reads
frontmatter at position 0 and a later rewrite must not clobber tags the user
has added; notes created before the tag shape keep their old frontmatter
until recreated, and the body tag below reaches them through any rewrite.
Below it, TOM's generated block lives between `<!-- tom:start -->` and
`<!-- tom:end -->` markers: the heading — whose date is a bare ISO wikilink
(`[[2026-03-14]]`, which resolves to the vault's daily note when it uses
Obsidian's default format and forms the graph's date hub either way) — then
the `#person/<slug>` tag line (the graph's person hub and the `tag:#person/…`
search's entry), the summary line, the duration and channel line when either
stands, then the note sections with blank ones omitted (the recap's
rule). A rewrite replaces only what is between the markers, so anything
written in Obsidian outside them survives every Tom edit — and the markers
themselves are exact delimiter *lines*, matched whole rather than as
substrings, with reserved delimiters escaped inside rendered content (a
zero-width space within the comment), so note text cannot forge a block
boundary. A file is Tom's to rewrite only when it carries exactly one marker
block *and* its claim names this meeting; marker material that is ambiguous,
doubled, or claimed by nothing is left alone, because a claim-less pair is
what forgery looks like. A file TOM did not create — one with no markers at
all, already at the meeting's natural path — is still *adopted*: the block is
appended, no frontmatter is forced onto it, and its claim rides inside the
block as a `<!-- tom:meeting N -->` comment, since the frontmatter cannot. A
file that cannot be read at all is left exactly where it is.

The never-delete rule has one exception, the moved file: editing a meeting's
date writes the new day's file, and the old file goes only after that write
succeeded, only while its bytes still equal TOM's rendering of the meeting's
previous state, and never when the two paths are the same file — a time-only
edit within one day keeps the note in place. A refused destination (ambiguous marker material, or a
conflict) leaves the old note intact, a file the user has touched since stays,
and deleting the meeting itself never touches the vault at all. The same discipline guards the write: before replacing a note,
TOM re-reads it, and if the bytes changed since the read that produced the
merged output — compared as exact bytes, so a re-save under different Unicode
normalization counts as changed — the note is skipped and the conflict reported
through the problem seam; a note that cannot be read at the re-read is left
alone and reported the same way. TOM never overwrites an edit it did not see. The export is one-way and deliberately so: action items live in
TOM's Items screen and are out of scope, and nothing reads back from the
vault.

The settings section presents the feature as a single switch — off by
default, where "off" is the absence of a folder and nothing is written —
and the choice is written through the same door the interval and the
address ride: the settings store first, the row moves on the yes. Turning
the switch on opens the folder door, and choosing a folder immediately
bulk-imports every saved 1:1 (`ObsidianSync.syncAll`, idempotent: re-running
rewrites the marked blocks and touches nothing else), with **Sync now**
beside it for after; turning the switch off writes the chosen-blank row and
takes the bookmark with it, leaving the files already written to the user.
The release build is sandboxed, so the folder's
security-scoped bookmark rides `UserDefaults` (`obsidianFolderBookmark`) while
the path string rides the settings collection: the bookmark is an OS capability
grant, not user data, and is made while the open panel's grant is live. A
chosen folder that is no longer a folder is a published problem, not a
directory TOM quietly recreates somewhere. Switching folders stores the two
together — the new bookmark is created first and a failure aborts the switch,
so the stored path and the stored grant can never disagree.

## Menus & keys

macOS wants a menu bar, and a menu bar is where a user looks for the keys they do
not know yet — so every command reachable from the keyboard is a menu item too,
and there is one declaration and no second writing of it: the `TomCommand`
enum in `swift/Sources/TomKit/CommandRouter.swift` carries the label, the
tooltip and the chord; the SwiftUI `.commands` builder in `TomApp.swift` reads
that enum, and chords come along with the buttons that declare them, so a
changed label or key is a changed menu with nothing to keep in step. (Writing
a menu out twice is how a menu ends up lying about the keys it answers; here
there is no second writing at all.)

| Key      | Command               | Menu |
| -------- | --------------------- | ---- |
| `⌘N`     | New Person…           | File |
| —        | Schedule new 1:1      | File |
| `⌘E`     | Export Backup…        | File |
| `⌘⇧E`    | Export 1:1s…          | File |
| `⌘O`     | Restore from Backup…  | File |
| —        | Undo Last Restore     | File |
| `⌘F`     | Search…               | View |
| `⌘⇧F`    | Calendar Feeds…       | View |
| `⌘R`     | Refresh Feeds Now     | View |

Undo Last Restore has no key on purpose: ⌘Z belongs to the text being edited, and
replacing the whole database is not what a person means by it, so it is offered
greyed out when there is nothing to undo rather than bound to a letter nobody
would guess. The five menus are TOM, File, Edit, View and Window — the first
and last of those are the system's own, and there is no Help menu: a Help menu
is a search field over the app's help book, and there is no help book. File
holds SwiftUI's own Close — "New Window" is replaced with nothing, because one
window is the app — and the six commands above; View holds its three.
The TOM menu's Settings… (⌘,) is SwiftUI's own too, present because the app
declares a `Settings` scene; it is not a `TomCommand`, since nothing on any
screen answers it differently.

The Edit menu is where the native app gains most from the switch: it is the
real responder chain's — Undo, Redo, Cut, Copy, Paste and Select All answered
by App Kit behind SwiftUI's own text fields, with App Kit's tail (Writing
Tools, Start Dictation… and Emoji & Symbols) working for the same reason —
those keys stay with the text field because that is simply how App Kit
behaves.

Who answers is separate from what the commands are, because a menu bar is not a
view tree. `CommandRouter` holds a claim stack: the shell claims all nine at
launch — the floor under every screen, never released, because an application
has one for its whole life — and screens claim the commands they can answer
better than the screen underneath, last claim wins, a screen's `dispose`
equivalent hands the command back. That is what makes ⌘F one command with one
effect however often it is pressed — from anywhere it shows the results and
puts the caret in the toolbar's search field, and on the results it only
moves the caret, never a second results screen pushed on the first (the
toolbar field, unlike a detail's own fields, takes a focus write after a
programmatic navigation, so ⌘F reaches it from every screen) — and the same for ⌘R once the Feeds tab is open, while ⌘⇧F there
opens the Add Feed sheet, or puts the caret back on its label when the sheet
is already up. The
destination commands deep-link by selecting their destination — the same move a
sidebar row click makes for the shell's rows — because the selection is the
model's, not a route pushed on top of it; the feeds destination is the
Settings window's Feeds tab, so ⌘⇧F opens that window at the tab instead of
selecting a row — and the open-window door rides the shell's status-item
label, mounted for the app's whole life, so it answers even while the main
window is closed and TOM lives in the menu bar. SwiftUI items are static and resolve *at invoke* against the claim
stack — so what gets asserted is "the right handler answers", not "the menu
redrew".

Only Undo Last Restore is ever greyed out. The other reasons a command cannot run
— a fetch pass already in flight, no URL feed stored — are true for a moment and
false the next, so those say so when they are reached (a report banner naming the
reason) instead of greying an item that would have been worth pressing a second
later; `CommandRouter.invoke` therefore ignores availability on purpose, since a
key cannot be greyed and a key that silently does nothing reads as a broken key.

What the bar actually holds is pinned by the XCUITest suite rather than
assumed: the `MenuBarTests` class reads the live menu bar through the
accessibility API from inside the test session and fires its leaves — the
route the migration's feasibility spike proved works for the app's own bar,
even though driving *another* application's menus is refused on this machine
(`-1719`, and `screencapture` denied) and a widget-style test never mounts a
bar at all. The bar is built by SwiftUI from `TomApp`'s scene and `.commands`
alone: no nib loads at launch (`NSMainNibFile` is empty).

## 1:1-time alerts

When a 1:1 is due to start, the app announces it: a system notification —
banner plus the default sound — at the exact start instant of every event
on the calendar, composed series occurrences, local ad-hoc 1:1s and
feed-synced events alike. The mechanism is one read, one diff, a
sixty-second tick: every pass takes the events in the next seven days and
leaves exactly one pending notification per event that has not started —
an occurrence armed under `tom.<its uid>`, a stored row under
`tom.evt-<id>` — then cancels whatever it had armed that the new read no
longer wants. The whole `tom.` namespace is replaced per pass, so a
skipped day, a moved series and a deleted 1:1 each lose their notification
without a separate code path, and a moved 1:1 rings at its new time — a
live one is re-armed in place, the arming replacing by identifier, so
exactly one request per event survives. The reconciliation lands on the notifier's next pass, not at the edit: until then the request armed under the old time can still ring, one stale banner at worst. The arming's pending set is its
own ledger rather than a query of the notification center, because the
center's ask is completion-based; the
system keeps its armed requests past the process's death, so the ledger is
seeded from the system's pending set before the first diff (see Menu-bar
residency). The process must have run for a 1:1 to ring — and with
residency it almost always lives: the window may be closed and the tick
keeps arming behind it, and armed requests ring even after a full Quit.
The tick's sixty seconds is the alert's resolution — and the
banner-and-sound permission is asked once at launch; a denial degrades to
silence, because an app that re-asks for permission it does not have
spends attention it cannot spend.

## Menu-bar residency

The process outlives the window. Closing the window — or pressing ⌘Q —
leaves TOM running: the status item, the Dock icon, the feed schedule, and
the 1:1 notifier all keep living behind no window at all. That is what
makes the alerts honest — a 1:1 rings at its start instant whether or not
anyone has the app in front of them.

The status item — a `MenuBarExtra`, the app's anchor while no window is
open — carries its mark first: the Duet colon as a monochrome template
(`tool/make_menubar_icon.swift` draws it, the same colon the Dock icon
wears), tinted by the system like any template item — light in dark mode,
dark in light — and labelled "TOM" to the accessibility API. It carries
four items: **Open TOM** (reopen the window, or focus it
when it is up), **Schedule new 1:1** (the same `schedule1on1` command the
File menu reads — the calendar comes up with today's add sheet), **Start at
Login** (a toggle over `SMAppService.mainApp` — sandbox-safe, no login-item
plist key, and the checkmark reads the system's truth rather than a
promise: a failed flip logs and re-reads on the next open), and **Quit
TOM** — the one terminator, plainly named.

Two Quits, then, and the difference is deliberate. ⌘Q — and the app menu's
Quit item, which keeps its label and its key — is re-bound at launch to the
residency's action: close the open windows and keep the process; with no
window open, ⌘Q terminates, because the app is already quit to the menu bar
and ⌘Q then means get out. The status menu's Quit TOM ends the process, and
so does the system's own termination — logout, restart and shutdown, which keep reaching `terminate:` and are honored as they always were. Force quit is the exception: it bypasses `terminate:` and ends the process outright — which the re-bind cannot intercept, and need not.
The seam is an `NSApplicationDelegateAdaptor`: macOS 26 offers no
app-terminator `CommandGroupPlacement`, so the delegate re-binds the app
menu's Quit item (found by its ⌘Q, never by its label, which follows the
bundle's name) and closes windows by scene identifier (`tom-main`,
`com_apple_SwiftUI_Settings`) — never by title, which follows the screen. A
miniaturized window counts as open: it is an open window wearing a Dock
button.

The notifier's ledger seeds from the system's pending set before the first
diff of a new life (`seedLedger`): the system keeps and delivers armed
requests past termination, so a relaunch's first diff judges whatever the
previous life armed — a ghost, an event deleted while quit, is cancelled,
and a live one is re-armed in place, the arming replacing by identifier so
exactly one request per event survives and a moved 1:1 rings at its new
time. This is also what lets a notification ring after a full Quit: the
request outlived the process that armed it.

The Dock icon stays — no `LSUIElement`: TOM is a windowed app that happens
to live in the menu bar, and hiding the Dock presence would trade an
honest anchor for a cleaner one. SwiftUI reopens the window scene on the
Dock's reopen event by itself — no `applicationShouldHandleReopen` fallback
is needed, witnessed on a running build. The residency's own contract is
pinned by the suite rather than assumed: ⌘Q closes the window and keeps
the process, a second ⌘Q terminates, Quit TOM ends the app, and the status
item's Schedule leaf navigates and presents the sheet — all witnessed
through the accessibility API (`MenuBarTests`).

## Dates

Date-only values travel the wire as `"YYYY-MM-DD"` and timestamps as
ISO-8601 UTC; the golden fixtures pin the shapes and TomKit's `CalendarDay`
and `TomTimestamp` codecs are their Swift home.

## Dev loop

All commands from the repo root. Rust is edition 2024 on stable.
`./tool/dev.sh` is the whole loop scripted, in the one order that
works.

```sh
cargo test --workspace                    # core logic, no UI needed
cargo build -p tom-bridge                 # debug dylib the Swift suite dlopens
(cd swift && swift test)                  # the native logic suite — load-bearing
DEVELOPER_DIR=… xcodebuild -project app/macos/Runner.xcodeproj -scheme Runner \
  -configuration Debug -derivedDataPath app/build/macos build
```

`fuzz/` holds the libFuzzer harnesses for the untrusted-input boundaries:
the ICS feed parser and the FFI wire, one target each
(`fuzz/fuzz_targets/`). They build on nightly only and are deliberately
outside the workspace, so the stable loop never touches them. The stable
loop carries the same properties as committed proptest suites
(`rust/core/tests/proptest_ics.rs`, `rust/bridge/tests/proptest_dispatch.rs`)
instead, and when the fuzzer finds a crash its shrunk input lands there as
a regression test. To run the fuzzer locally:

```sh
rustup toolchain install nightly                    # once
cargo install cargo-fuzz                            # once
cargo +nightly fuzz run parse_ics                   # until a crash or Ctrl-C
cargo +nightly fuzz run tom_call -- -max_total_time=60
```

A fresh clone needs nothing before the first `cargo build`: the committed
sources are the whole bridge — no codegen step, no generated glue. When it is
the *machine* that is new rather than the clone, `./tool/setup-macos.sh`
audits every prerequisite the commands here and under *Signing &
notarization* assume — full Xcode with its license accepted, a macOS 26-SDK
toolchain, Rust at edition 2024's floor, the keychain's signing material —
and prints a readiness verdict per entry point. It installs only what needs
no password (rustup when cargo is missing); the sudo steps, the App Store
Xcode and the Developer ID it prints as exact commands without running them,
and `./tool/sign-macos.sh status` stays the authority on the identity path.
`--check` audits without installing; `--verify` finishes the audit by running
`./tool/dev.sh`.

The XCUITest flow suite is deliberately *not* in `dev.sh`: it launches the
built app for roughly thirty-five minutes, needs the screen unlocked
(`ioreg -l -w0 | grep -o 'CGSSessionScreenIsLocked"=[A-Za-z]*'` must answer
nothing), and must never overlap another xcodebuild/swift run (shared
DerivedData, single-instance app). It also wants no stray TOM instance left
alive from manual work: the suite's harness arbitrates the frontmost app by
bundle id, and a leftover debug launch shares `com.platen.tom`, so while the
stray is frontmost the menu-leaf clicks the focus walk and activation ride
on reach its menus instead of the launched test's app. One 2026-12-07 run
witnessed exactly that: a leftover instance from a manual launch made one
delete-confirm beat land in the wrong process and failed a flow test that a
clean re-run of the single test then passed. Kill any TOM instance
(`pkill -f 'TOM.app/Contents/MacOS/TOM'`) before the run:

```sh
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
  xcodebuild -project app/macos/Runner.xcodeproj -scheme Runner \
  -destination 'platform=macOS' test -only-testing:RunnerUITests
```

Every UI test launches TOM through debug-only environment seams (`TestHooks`,
`#if DEBUG` around the whole enum): `TOM_TEST_DB_DIR` redirects the database
to a scratch directory (and is what a seed needs — `TOM_TEST_SEED` alone is
*refused* rather than written into the user's real database),
`TOM_TEST_FEED_BASE` rewrites every feed URL's origin to loopback,
`TOM_TEST_FEED_SPEC` starts an in-app canned feed server (the app hosts it
because the XCUITest runner is sandboxed without `network.server` and cannot
bind a port at all), `TOM_TEST_SECTION` opens a named rail section on the
first frame, `TOM_TEST_CALENDAR_MONTH` opens the Calendar on a named
month, `TOM_TEST_AI_RESPONSE` feeds the recap flow's mocked model answer
(part of `enabled`'s set, like the database and feed seams: a launch that
named the model's answer is a test launch too), and `TOM_TEST_PANEL_DIR`/
`TOM_TEST_PANEL_FILE` steer the save/open
panels (the panel service otherwise remembers the last *committed* directory
per bundle id across launches). No test ever touches the user's container or
the real network — the scratch space is `/private/tmp/tom-ui-tests`, and the
seams are the only doors into it. The
release script proves the seams stayed home: every Mach-O under the bundle's
`Contents/MacOS` and `Contents/Frameworks` must name none of the nine keys,
and a bundle that names one is refused *before* it is signed.

## Running the macOS app

The Runner target has an *Embed Rust bridge* Run Script phase
(`app/macos/Runner.xcodeproj`): it runs the bridge crate's release build,
copies `libtom_bridge.dylib` into the bundle's `Contents/Frameworks`, and
ad-hoc signs it. TomKit's `Bridge` opens exactly that bundle-relative path
first (derived from `Platform.resolvedExecutable`), falling back to the
workspace's `target/debug` only when unbundled — so the bundle is
self-contained:

```sh
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
  xcodebuild -project app/macos/Runner.xcodeproj -scheme Runner \
  -destination 'platform=macOS' -derivedDataPath app/build/macos build
                                          # Debug .app under
                                          # app/build/macos/Build/Products/Debug/TOM.app
```

Nothing to symlink and no env vars; the cargo step is incremental. Xcode signs
the app and the embedded dylib ad-hoc (`CODE_SIGN_IDENTITY = -`), which is all
a local run needs; what a *shipped* bundle looks like is decided afterwards by
`tool/sign-macos.sh`, so the Xcode project never has to change when signing
becomes real.

`./tool/release-macos.sh` wraps the Release build and checks the result: it
regenerates the icons first (`tool/make_icon.swift` and
`tool/make_menubar_icon.swift` draw the PNG plates straight into
`AppIcon.appiconset` and `MenuBarMark.imageset`), asserts every built `.app` embeds
`libtom_bridge.dylib`, proves no Mach-O in it names a `TOM_TEST_*` hook key
(see Dev loop — all seven, scanned through `file -b --mime-type` because
plain `file` answers a universal binary with three lines and two of them are
not paths), and only then hands each bundle to `tool/sign-macos.sh` — so a
release build always leaves in shippable shape rather than in whatever Xcode's
ad-hoc signature left it. The window keeps a 720×560 content minimum and
restores its size and position across launches (a stable `Window` scene id).

The *release* profile keeps `com.apple.security.app-sandbox` on, so the
shipped app's `HOME` is its container and the database lives at
`~/Library/Containers/com.platen.tom/Data/.tom/nitrite`. The *debug*
profile is unsandboxed: the flow tests' scratch
space — `/private/tmp/tom-ui-tests`, holding the scratch databases, the feed
tests' seen files, and the exports — must be writable by the app *and*
readable back by the test runner, and the ad-hoc identity the loop signs
with can get no shared-directory door honoured (temporary-exception
entitlements refuse an unsigned identity; app groups refuse to build
ad-hoc at all). A debug launch without the test hooks opens
`~/.tom/nitrite`, as `openDefaultTom` from a plain shell would, and un-
sandboxed runs (`cargo test`, `swift test`) stay on in-memory databases or
hook-redirected temp dirs. The release profile grants
`com.apple.security.files.user-selected.read-write` — what lets the export
save panel write wherever the user chose and the restore open panel read the
file picked there, the sandbox allowing exactly those URLs and no more — and
`com.apple.security.network.client`, without which a URL calendar feed could
not be fetched over HTTP. The in-app canned test feed server (`network.server`
needs no key at all in an unsandboxed build) is `#if DEBUG` code: the
shipping app cannot hear a port.

## Signing & notarization

`tool/sign-macos.sh` decides what a finished bundle looks like, and it has two
modes because this machine has no Apple Developer account yet. **Without an
identity** it re-signs nothing — an ad-hoc signature cannot carry the hardened
runtime, because the library validation that comes with it would reject the
ad-hoc dylib the same bundle seals — and instead proves every Mach-O in the
bundle has a signature owner (`Contents/MacOS` by the bundle's seal,
frameworks and top-level dylibs by their own), verifies it, and reports who
signed what plus Gatekeeper's verdict. **With one** it re-signs every nested
binary innermost first, switches the hardened runtime on, takes a secure
timestamp and applies `Release.entitlements` to the bundle — the shape
notarization inspects for — then asserts the configured `TOM_TEAM_ID` came out
the other side.

Configuration is `tool/signing.env` (gitignored; `tool/signing.example.env` is
the template, meant to sit half-filled until an account exists). The file is
read as data — whitelisted `KEY=VALUE` assignments, one quote layer stripped,
anything else warned and ignored — never sourced, so it cannot execute code;
it is trusted the way any config on disk is trusted. A variable set
on the command line beats the file, and `TOM_DRY_RUN=1` prints every signing
and network command instead of running it — each argument rendered through
`printf '%q'`, so a pasted log line is faithful — how the identity path was
exercised here, there being nothing to sign with. A dry run of
`distribute-macos.sh` says exactly that — nothing was built, signed,
notarized or packaged — and never labels a non-artifact ready to ship.

```sh
./tool/sign-macos.sh status    # what is configured, what is still missing
./tool/release-macos.sh        # build, sign or check, verify
./tool/notarize-macos.sh       # submit the bundle, wait for Apple, staple the ticket
./tool/make-dmg.sh             # wrap the bundle in a DMG, sign and notarize it
./tool/distribute-macos.sh     # all of it, then dist/tom-<version>.dmg
```

Once a Developer ID Application certificate is in the keychain and `xcrun
notarytool store-credentials` has saved a profile, filling those two keys in
`tool/signing.env` is the entire upgrade: the same commands start signing,
notarizing and stapling. Stapling is what lets a first launch pass Gatekeeper
with no network. Until then `distribute-macos.sh` labels its DMG an ad-hoc,
local-only artifact — `spctl --assess` answers `rejected` for such a bundle,
which is the honest verdict — rather than handing over something that will fail
on someone else's Mac. What is *not* verified here is the identity and
notarization exchange itself; that needs the account. Everything around it is:
target enumeration and innermost-first ordering, the uncovered-Mach-O check
(fails the build rather than shipping a binary nothing signed), packaging —
the bundle is staged into the DMG with `ditto`, which carries its signature
and metadata through untouched, packed with `hdiutil`, then signed,
notarized and stapled as the DMG it is: a ticket binds to the exact bytes
Apple received, so the bundle's own ticket does not cover the outer image the
recipient downloads — and a DMG that round-trips back into a bundle passing
`codesign --verify --strict`.

One-time Xcode setup on this machine: Xcode is installed but Command Line
Tools are the active developer directory, and the license is unsigned —

```sh
sudo xcode-select -s /Applications/Xcode.app/Contents/Developer
sudo xcodebuild -license accept && sudo xcodebuild -runFirstLaunch
```

(or, without touching the system, prefix build commands with
`DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer` — but `xcodebuild`
still refuses to build until the license is accepted). That paragraph is this
machine's history; `./tool/setup-macos.sh` is the live version of the same
question on any machine — which of those steps a Mac still owes, which
toolchains it has, and what each entry point can therefore do today. It
installs nothing by default: the rustup install is an explicit
`--install-rustup` opt-in, fetched to a file, sha256-checked against a pin,
and executed only on a match.

## Continuous integration

Two GitHub Actions workflows, both on the macOS 26 arm64 runner the app's
declared floor and SDK require, and both deliberately small — they wrap the
same scripts the local loop uses rather than re-implementing it:

- `.github/workflows/ci.yml` (**CI**) — on every pull request and push to
  `main`, runs `./tool/dev.sh`: `cargo test --workspace`, the debug
  `libtom_bridge.dylib`, `(cd swift && swift test)`, and the Debug
  `xcodebuild` of the native app. That is the same loop documented above
  for local runs — one entry point, one behavior, no CI-specific
  approximation of it. No secrets and no Apple credentials: nothing the loop
  needs beyond the repo, the runner image and the toolchain. Every action ref
  is pinned to a full commit SHA (the version tag as a trailing comment), and
  the fuzz job installs cargo-fuzz pinned and `--locked`. What it does not
  run is the RunnerUITests suite (it launches the built app for about an hour
  and needs the screen unlocked — the same position `dev.sh` already takes),
  so it stays local and manual. The same workflow also runs a second job,
  **fuzz**: a ~60-second time-limited libFuzzer pass over the ICS parser
  and the FFI wire on the nightly toolchain (see *Dev loop*), so a
  regression the committed proptest cases would miss still fails the PR.
- `.github/workflows/release.yml` (**Release**) — on a `v*` tag, builds the
  Release bundle and publishes it as a GitHub Release with the DMG attached.
  It runs the repo's normal pipeline rather than redoing the release by hand:
  icon regen, the Release build (Embed Rust bridge), the dylib embed check,
  the `TOM_TEST_*` hook-absence proof — every file in the bundle, matched by
  prefix, failing closed on any enumeration or scan error, and the same check
  runs before `--no-build` signs a reused bundle — real signing (hardened runtime + secure timestamp,
  innermost-first), notarization and stapling via the notarytool keychain
  profile, and packaging into `dist/tom-<version>.dmg` — the DMG is itself
  signed, notarized and stapled, since the ticket it carries binds to the
  outer artifact the recipient downloads — then publishes the DMG without
  ever deleting the live artifact first: the DMG is staged beside its name
  under a dot-prefixed `.staging.dmg` name (same filesystem — the extension
  is what lets `stapler` recognize the file's type; a bare `.new` name read
  as a generic Document and was refused, exit 66) and moved into place only
  after signing,
  notarization and stapling all pass, and the release upload stages a
  distinctly named asset, verifies it landed, and only then replaces the
  real-name asset — with the documented residual that `gh` has no atomic
  replace and its `--clobber` deletes before uploading, so a retry window
  exists that the verification gates and the next run heals. The version comes from
  the bundle's `Info.plist`, so the DMG is named for the version in the
  project, not for whatever tag was pushed.
   The release job's last sibling, **update-tap**, then sends the Homebrew tap
   (`platten/homebrew-cask`) a `repository_dispatch` carrying the tag. The
   tap is public, so the dispatch needs no auth, and it carries no secrets:
   the release job's `GITHUB_TOKEN` is scoped to this repository and could
   never push there, so the tap's own workflow
   (`.github/workflows/update-cask.yml`) does the work with its own token —
   it reads the just-published release, takes the exact DMG asset name and
   the DMG's real sha256, regenerates its single file `Casks/tom.rb` and
   pushes. The cask's `url` interpolates `#{version}` rather than spelling
   the version: a literal URL reads as unversioned to `brew audit` and would
   lose its checksum. The tap update never gates the release — it runs after
   it and a failure leaves the DMG published with the cask simply stale until
   the next tag. Install through it:

   ```sh
   brew trust platten/cask        # once; Homebrew 7 gates third-party taps
   brew install --cask platten/cask/tom
   ```

The release workflow is deliberately unwilling to look like a signed release
when it is not one: if the credentials are not configured, the job fails early
with the exact missing pieces instead of uploading an ad-hoc DMG labeled
"ready to ship". The credentials it wants:

- **secrets**
  - `MACOS_CERT_P12` — base64 of the Developer ID Application `.p12` (certificate + private key). The only secret in the workflow.
  - `MACOS_CERT_PASSWORD` — the `.p12` password.
  - `MACOS_NOTARY_KEY` — the full PEM of an App Store Connect API key (`.p8`).
- **variables** (Settings → Secrets and variables → Actions → Variables)
  - `TOM_SIGN_IDENTITY` — the full identity name, e.g. `Developer ID Application: Paul Pietkiewicz (XXXX)`
  - `TOM_TEAM_ID` — the team id the signing step asserts
  - `TOM_NOTARY_PROFILE` — e.g. `tom-notary` (keychain profile registered on the runner)
  - `TOM_NOTARY_KEY_ID` / `TOM_NOTARY_ISSUER` — API key id and issuer from App Store Connect

No `signing.env` in the repo, no private key anywhere except the one secret,
and no release-specific tooling: the workflow decodes the `.p12` into a
throwaway keychain inside the ephemeral runner under `umask 077`, imports the
identity and registers the notarytool profile in the one step whose trap owns
both secret files' lives — deleted on success *and* failure — verifies it is
present, and only then builds. The `.p12` password rides `security import`'s
`-P`, the option's own man page calling its use insecure: there is no stdin or
file channel, and the residual is documented at the step — an ephemeral
single-tenant runner, one call, the secret never logged. The workflow's
permissions are narrowed to the publishing job (`contents: write` only there;
every checkout runs with `persist-credentials: false`). Nothing but
`dist/tom-<version>.dmg` and the release itself is
left behind. Manual runs are tag pushes, not buttons — after a failed release,
re-pushing the tag (or deleting and re-creating the release) is the path.
