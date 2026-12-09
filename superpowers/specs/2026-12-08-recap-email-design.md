# Recap email: clean up the 1:1 notes and hand them to the partner

Date: 2026-12-08
Status: approved 2026-12-08 — builder check passed; three questions settled as
the author's calls below; the implementation plan is
`superpowers/plans/2026-12-08-recap-email.md`

## Intent

The four meeting note fields save raw and render as-is (spec 2026-12-08-meeting-
note-fields). Nothing leaves a meeting but through the two NSSavePanel exports.
Paul wants the other direction too: use the macOS 26 built-in on-device AI to
clean up the wording of **Roses**, **Thorns**, and **Help Needed**, review the
result in a preview, and send it by email to the meeting participants.

A meeting is 1:1, so "participants" is the one person on `personId`, and the
address is `Person.email` — optional, display-only today. There is no recipient
list to compose against; never infer one from `CalendarEvent.attendees` (those
are ICS attendees, lower-cased, not the meeting's people).

Research behind this design:

- **Codebase lane** — no email/share mechanism exists anywhere; the only second
  window is Settings; every other surface is `.sheet(item:)`; the viewer's Edit
  already does dismiss-then-present; `TestHooks`/injectable seams
  (`FeedFetcher`, `NotificationArming`) are the determinism precedent; macOS 26
  is the floor everywhere; zero `FoundationModels` references today.
- **API lane** — `SystemLanguageModel`/`LanguageModelSession` on 26.0+, Apple
  Silicon, Apple Intelligence enabled; no entitlement, works sandboxed; ~3B
  params, 2-bit, on-device; one response per session at a time; greedy sampling
  is deterministic; `MFMailComposeViewController` is Catalyst-only, so the
  sandbox-safe handoffs are `mailto:`, `NSSharingService`, and the pasteboard.
- **Oracle verdict** — build thin: the recap + email flow is the feature;
  wording polish is an optional step, never a prerequisite; copy and email work
  with zero model. Writing Tools already does in-place per-field rewriting, so
  TOM's value is assembling the right three fields, excluding the private
  notes, and handing a reviewed draft to the right person.
- **Hardware spike** (this machine, throwaway SPM harness, 2026-12-08) —
  availability `.available`; measured `contextSize: 8192` (the docs' 4,096 is
  the floor, not the ceiling); ~3.2 s per call (273 in / 149 out tokens);
  greedy output identical across fresh sessions. On a canned three-field note:
  grammar fixed, every fact, date, negation, and the "probably" uncertainty
  survived, no bullets merged, nothing invented. Two drifts, both
  prompt-fixable: blockers soften ("blocked" → "stalled", "need" → "is
  required") and first-person voice flattens in `@Generable` bullets ("want
  your take" → "Input is needed"). `@Generable` kept the three section
  boundaries exactly. Verdict: copyedit-only is the credible job; the editable
  preview earns its place, because drift is real and Paul fixes it before
  sending.

## Goals

- **Prepare Recap** on the saved-meeting viewer: an editable draft assembled
  from Roses/Thorns/Help Needed — TOM owns the headings and order, empty
  sections omit, the recipient and subject visible and prefilled.
- **Polish Wording** as an optional step on that draft, via the on-device
  Foundation Model — greedy, one fresh session per request, copyedit-only.
- **Email handoff** through `NSSharingService.composeEmail`: recipient
  prefilled from `Person.email`, subject prefilled, body the reviewed draft.
  Labeled **Open Email Draft**, never "Send".
- Fallbacks that never depend on the model: no email on the person, compose
  unavailable or fails → keep the draft and offer **Copy Recap**
  (`NSPasteboard`).
- Degradation per availability case, with byte-tested sentences.
- Zero new package dependencies; Swift-only — no Rust, schema, wire, or
  fixture changes; README updated in the same work.

## Non-goals

- No write-back to the saved note fields — the draft is in-memory; the meeting
  keeps its raw notes. (The cleanup serves the email, not the record.)
- **Other Notes** stays out of both the model input and the draft — it is
  Paul's private field.
- No per-field actions; no second window; no new menu commands or chords.
- No streaming, no PCC, no draft persistence, no background prewarm job.
- No recipient from calendar attendees; no address passed to the model.
- No guarantee on mail-client behavior beyond `composeEmail`'s contract —
  verified by hand on a signed sandboxed build, not assumed.

## Constraints (house rules this rides)

- One sheet at a time: the viewer's Edit dismisses before presenting; Prepare
  Recap follows the same handoff. Settings is the only window precedent.
- Wire conventions and golden fixtures untouched — the recap never persists.
- `startSchedule()` stays out of views; the recap adds no launched behavior.
- UI tests drive typed keys, default-action buttons, menu leaves; the polish
  determinism needs a `TOM_TEST_*` seam; CI invokes neither the real model nor
  Mail.
- Swift 6 strict concurrency: `respond` is `nonisolated(nonsending)`; the
  session lives behind an injectable seam called from the `@MainActor` model,
  never as nonisolated `@Observable` state.
- macOS 26 floor. (`Response.usage` is macOS 27+ — spike detail only, the
  feature needs none of it.)
- README is written at deliberate-detail register; match it.

## Approaches considered

### What the AI does

- **Prose summarization** — rejected: a 3B model interprets and compresses;
  the oracle and the spike both say copyediting is the trustworthy job. The
  feature keeps facts and structure; the model fixes wording.
- **Per-field rewrite** — Writing Tools already does rewrite-in-place in
  standard text views, and the note fields are `TextField`-like. Rejected as a
  duplicate; the recap flow is the difference.
- **Copyedit-only, structured `@Generable` (chosen)** — the model returns three
  bullet arrays (`Recap { roses, thorns, helpNeeded }`, `@Guide` per section);
  TOM re-renders its own headings around them. The spike shows boundaries
  survive exactly; the residual drift (softened blockers, flattened voice) is
  prompt work, and the editable preview catches the rest.

### The email handoff

- **`mailto:` via `NSWorkspace`** — rejected: URL length limits bite on a
  three-field body, and the compose window gets no control.
- **Generic `ShareLink`** — rejected: the user picks the app and the recipient
  is not pre-filled; less control than the one mechanism this flow needs.
- **`NSSharingService.composeEmail` (chosen)** — pre-fills recipient, subject,
  and body; no new entitlement; sandbox-safe. Label **Open Email Draft**: the
  draft opens in Mail, the human sends it.
- **Pasteboard `Copy Recap`** — the universal fallback, always available.

### The surface

- **Second window** — rejected: Settings is the app's only window; a recap
  window would be the first and the oracle's one-sheet reading says no.
- **Nested sheet over the viewer** — rejected: the viewer's Edit already
  dismisses first; nesting breaks the one-surface-at-a-time feel.
- **Dismiss-then-present `RecapSheet` (chosen)** — mirrors the Edit handoff
  exactly: the sheet slot stays single.
- **Action in the editor or a menu command** — rejected: the recap is about a
  *saved* meeting, and the viewer is where a past 1:1 is read. The button
  rides the viewer toolbar next to Edit/Done, like they do.

### Polish gating

- **Prerequisite for the email** — rejected: the email must work when the
  model is absent (`.deviceNotEligible` machines, Apple Intelligence off, CI).
- **Optional step (chosen)** — Prepare Recap assembles immediately; Polish
  Wording runs only when the model is available; a late result must never
  overwrite the user's edits.

## Design

### 1. Recap assembly — `swift/Sources/TomKit` (views-free)

- A `RecapDraft` builder: from `roses`/`thorns`/`helpNeeded` strings, produce
  the sections (empty ones omitted), the subject, and the plain-text email
  body. TOM owns the headings ("Roses", "Thorns", "Help Needed") and their
  order; bullets keep their order and wording. Plain text, not markdown — the
  email is the destination.
- The markdown → plain-text projection reuses `parseMarkdownBlocks` and walks
  the blocks: list markers (`-`, numbers) survive as written, a link keeps its
  text and URL (`text (url)`), quote marks drop, paragraph breaks keep a blank
  line, and inline `**`/`` ` `` markers strip. The same projection renders a
  polished result, so the raw and polished paths cannot drift. *Builder-check
  call, settled: a block-walking projection, not marker stripping.*
- The recipient lives beside the draft, never inside it: the model never sees
  the address.
- All three fields blank → **Prepare Recap** is disabled (the viewer knows
  this; it re-read the meeting).

### 2. The polisher seam — `swift/Sources/TomKit`

- `protocol MeetingNotesPolisher` — one async method, sections in, sections
  out, throwing: `(roses, thorns, helpNeeded)` in, cleaned strings out. The
  smallest mock that carries the contract; the seam's job is that tests never
  touch the model. *Builder-check call, settled: sections-in/out — a
  whole-draft seam drags the recipient and subject into every mock.*
- Polish always cleans the **original note fields**, never the edited body:
  the model's input is the three fields, and a successful polish re-renders
  the body from them. Manual body edits therefore survive until the next
  successful polish, and a removed section heading returns on it — the stale
  rule guards in-flight edits only. *Builder-check call, settled: no body
  parser.*
- `SystemNotesPolisher` — the real implementation: one fresh
  `LanguageModelSession` per request, instructions below,
  `GenerationOptions(samplingMode: .greedy)`, `respond(to:generating:
  Recap.self)`, arrays mapped back into the draft's sections. One response at
  a time is the sheet's gate, not the session's — sessions are per-call, so
  nothing is shared to gate on.
- The instructions (the spike's prompt plus both drift fixes):

  ```
  You copyedit notes from a 1:1 meeting for a recap email to the meeting's
  partner. Rewrite wording only: fix grammar and spelling, smooth terse
  fragments into clean, complete bullets. Preserve every fact, name, number,
  date, negation, and uncertainty. Keep the writer's first-person voice — the
  notes are the writer's asks and reflections ("I need…", "I'd like your
  take…"); do not turn an ask into a passive statement and do not soften a
  blocker ("blocked" stays "blocked"). Add no facts, owners, deadlines, or
  ideas of your own. Never merge two separate ideas into one bullet. Keep the
  three sections and the order of bullets within each section.
  ```

- The `@Generable` type carries `@Guide` descriptions naming each section
  ("Roses — what went well", etc.) so the boundary instruction has structure
  behind it.
- Availability is rechecked when the sheet opens **and** on each polish
  request (`.modelNotReady` flips at runtime; no public download trigger).
- `MockNotesPolisher` (fixed returns, thrown errors, a delayed return for the
  stale test) for `TomKitTests`; the real one only ever behind the protocol.

### 3. `RecapSheet` — `swift/Sources/TomKitUI`

- Presented from the viewer via dismiss-then-present, the Edit handoff's exact
  pattern. Target carries meeting `id + personName` like `MeetingEditTarget`,
  **plus `personEmail: String?`** — display data belongs in the target; the
  sheet re-reads nothing else it could. The meeting body comes from
  `getMeeting(id)` on appear, the viewer/editor's data discipline.
- Contents, top to bottom: **recipient** field (prefilled from the target,
  editable), **subject** field (prefilled — wording below), **body**
  `TextField(axis: .vertical)` carrying the `returnInsertsNewLine` modifier
  like the note fields, then the actions.
- Actions: **Polish Wording** (enabled only when the model is available and
  not responding), **Open Email Draft** (primary), **Copy Recap**, **Done**.
- Polish flow: request → busy state → on success, replace the body **only if
  the body is unchanged since the request** (an edit stamp; a late result over
  edited text would swallow the user's words — the oracle's rule). When the
  body was edited mid-request, keep the user's text and publish a report card:
  wording cleaned, edits kept. *Builder's call to settle: report-only vs an
  "apply cleaned wording" affordance; this author picks report-only — the
  preview is editable, a second tap is ceremony.*
- Failure paths: `.rateLimited`, refusal, malformed output → keep the draft,
  report "polish failed — your draft is untouched", no automatic retries.
- **Open Email Draft**: `composeEmail` with the subject, body, and recipient.
  No recipient, compose unavailable, or the call fails → keep the sheet,
  report the email could not open, and Copy Recap stays one tap away.
- **Copy Recap**: `NSPasteboard`, report "Copied".
- `TomIdentifiers`: `recapRecipient`, `recapSubject`, `recapBody`,
  `recapPolish`, `recapEmail`, `recapCopy` — screen-named like the viewer's
  keys so no walk report collides.

### 4. The viewer button — `MeetingView`

- Toolbar gains **Prepare Recap** between Edit and Done, enabled when at least
  one of roses/thorns/help is non-empty. It appears regardless of model
  availability — the recap works without AI; polish availability is the
  sheet's business.
- The debug focus walk gains the stop, reporting `recap-prepare`-style names
  per the walk protocol (the report names are the element identifiers).

### 5. Degradation sentences (byte-tested, `Support.swift` discipline)

- `.deviceNotEligible` — Polish Wording hidden entirely; no sentence needed
  (the button's absence is the explanation). *Builder's call to settle: hide
  vs disabled-with-sentence; this author picks hide.*
- `.appleIntelligenceNotEnabled` — "Turn on Apple Intelligence in System
  Settings to clean up the wording."
- `.modelNotReady` — "The model isn't ready yet — try again in a moment."
  (Retry allowed; the check re-runs on each tap.)
- The transient cases (`.appleIntelligenceNotEnabled`, `.modelNotReady`) keep
  Polish Wording tappable — the tap *is* the recheck, and the sentence above
  is the answer; only `.deviceNotEligible` removes the button.
  *Builder-check call, settled.*
- `.rateLimited` — "The model is busy — your draft is untouched; try again
  later."
- Refusal or malformed output — "Wording cleanup failed — your draft is
  untouched."
- Copy Recap and Open Email Draft never consult the model.

### 6. Tests

- `TomKitTests` (no model, no Mail): draft assembly — section order, empty
  omission, headings, subject wording, blank-all-disabled; the polisher
  protocol with the mock — apply, stale-result rejection (edited body keeps
  user text + report), thrown-error path; the degradation sentences.
- `TestHooks`: a `TOM_TEST_AI_RESPONSE` env hook feeding the mocked polisher
  deterministic text, `#if DEBUG`-only, gated like the existing hooks
  (enabled-set grows accordingly).
- XCUITest: seed a meeting with notes (the seed keys exist) → viewer →
  **Prepare Recap** → draft shows the sections, Other Notes absent →
  **Polish Wording** (hooked) → body replaced with the deterministic text →
  **Copy Recap** → pasteboard assertion. `Open Email Draft` opens Mail: the UI
  test asserts the tap does not crash the sheet and the report discipline; the
  handoff itself is unit-tested through the seam and verified by hand on a
  signed build.
- CI invokes neither the real model nor Mail — the hook and the mocks carry
  every assertion.

### 7. Docs

- **README** (load-bearing, same work): a recap subsection where the viewer is
  documented — what Prepare Recap assembles, that Polish Wording is optional
  and on-device (no network, no entitlement, ~3 s on this machine), the
  Open Email Draft label rationale, the fallbacks and degradation cases.
- `CLAUDE.md`: the TomKit file list gains the polisher + draft builder; the
  TomKitUI list gains `RecapSheet`.
- `.operator/index/index.md` gains the new files when the work lands.

## What's left to the builder

- Subject wording (proposal: `Recap: 1:1 with {person} — {YYYY-MM-DD}`) —
  byte-test whatever ships.
- `composeEmail` verification on the signed sandboxed build: which mail
  clients are present, long-body behavior, and the no-recipient case — hand
  checks, not assumptions.
- Sheet height/scroll behavior with a long body — follow the note fields'
  existing field-cap discipline.

Settled by the builder check (author's calls, marked in place): the
projection (§1), the seam's shape and the polish input (§2), tappable
transient degradation (§5). The author's earlier picks stand: report-only
stale behavior (§3), hidden `.deviceNotEligible` button (§5).

## Verification

- `(cd swift && swift test)` — assembly, polisher mock, degradation prose,
  hook gating.
- `cargo test --workspace` — untouched path, runs as the loop requires.
- `./tool/dev.sh` — the whole loop.
- XCUITest suite (~35 min, unlocked screen, manual): the recap flow with
  `TOM_TEST_AI_RESPONSE`. Handed to Paul with the exact command if the agent
  cannot run it.
- Signed release build, by hand: Open Email Draft into the machine's mail
  client with a real recipient; a long three-field body; a person with no
  email (Copy path).
- The spike harness itself is throwaway (tmp dir, no repo footprint); its
  findings ride in this document.

## Exposure revision (2026-12-09)

The sheet dies, and the feature moves to the surfaces that paint:
`superpowers/plans/2026-12-09-recap-exposure.md` re-homes it after final
review found the viewer's two-button toolbar group never painted its second
button — the macOS footer paints one button per slot, and Prepare Recap
existed in the accessibility tree without ever drawing.

- **The viewer owns the hand-off.** `MeetingView`'s body carries the email
  row at its bottom — **Open Email Draft** (direct compose:
  `makeRecapDraft` over the three stored fields, the person's email
  prefilled, blank-or-missing is no recipient and Mail is the editor) and
  **Copy Recap** — with the gate's reason and every answer rendered in-body
  near the row, because the modal hides the app's banners. The toolbar
  returns to Edit alone. The compose hand-off keeps its pattern:
  `canPerform` preflight, one-shot delegate completion, invalidated and
  released on disappear. The draft's snapshot-staleness rule dies with the
  sheet — the viewer is read-only, nothing can go stale mid-flight.
- **The editor owns the cleanup.** `MeetingEditView` draws **Polish
  Wording** always: unavailable, grayed, with its reason sentence beneath
  it (`.deviceNotEligible` and the toggle-off case share the Apple
  Intelligence sentence), and availability is rechecked whenever the sheet
  displays — the tap is no longer the recheck. The response writes cleaned
  words into the three fields; the stale rule carries over
  whole-for-whole (a field edited while the response is in flight keeps the
  user's words, and the card says so); nothing persists until Save;
  Cancel-on-disappear ties the request to the sheet's lifetime. The
  Edit | Preview toggle is the review surface.
- **What dies:** `RecapSheet`, `RecapTarget`, its `PersonDetailView` wiring
  and walk stops, the editable recipient/subject/body fields, the
  blocked-recipient guidance, and the sheet-only statics (`emailStaleReport`,
  `emailDraftIsCurrent`, `emailBodyLabel`). The living statics — the stale
  rule, the report sentences, the recipient trim — move to
  `RecapExposureRulesTests`, pinned byte-for-byte.

## HTML body revision (2026-12-09)

`superpowers/plans/2026-12-09-recap-html-email.md` changes only the body's
format: the email the mail program receives is pre-formatted — rendered
Markdown to HTML — because the formatting the writer typed was the point, and
the recap shipped with `NSItemProvider(object: draft.body as NSString)`, and
the draft's body was `recapBody`'s stripped plain projection — so Mail
received the writer's markdown already flattened to plain text, the
formatting gone.

- **The draft's body is HTML.** `recapHTML(roses:thorns:helpNeeded:)`
  (`RecapHTML.swift`) emits an HTML *fragment* — no `<head>`, no CSS beyond
  semantic tags — over the same `parseMarkdownBlocks` output the viewer
  renders with: TOM's field headings at one pinned level (`<h2>` everywhere —
  a writer's own `##` is an `<h2>` too, but a *different element*: TOM's
  field heading is emitted per recap section, the writer's heading block per
  parsed block, so the two stay structurally apart even at the same level,
  and the writer's headings keep the level they wrote), lists as
  `<ul>`/`<ol>` + `<li>`, quotes as
  `<blockquote>`, rules as `<hr>`, paragraphs as `<p>`, inline
  bold/italic/code/links as their tags; `&`/`<`/`>` escaped; outside-subset
  input degrades to escaped paragraph text — the projection's degradation
  rule. Block separation is structural: every block emits its own element,
  so no two adjacent blocks can merge (the finding-2 lesson, carried over).
- **One tokenizer, two projections.** The plain projection's inline walk —
  verbatim zones for link targets and code spans, depth-counted parens,
  flanked delimiter runs — is refactored into the single token walk
  (`tokenizeInline` + `pairDelimiters`); the plain projection emits the
  tokens' source under the base Copy contract, the HTML projection builds
  styled runs from the same tokens, so neither can drift from the other or
  from the parser. Exact-output tests pin both projections against the same
  inputs (the drift guard). The one deliberate asymmetry: the token walk
  recognizes both delimiter characters (`*` and `_`), the plain projection's
  rendering is star-only (star delimiters strip, underscore ones stay
  literal — the base Copy contract), and the HTML projection styles both
  (`<strong>`/`<em>`). One shared exemption from the flanking rules: an
  intraword `_` (between two word characters) is neither opener nor closer —
  CommonMark's rule, matching the viewer — so `snake_case` stays literal in
  both projections; an intraword `*` still styles (TOM's own contract). The
  reach-past pairing can pair an underscore span that CROSSES a star span
  (`**a _b** c_`); the crossing underscore pair is rejected — its underscores
  stay literal in both projections — so the kept pairs never cross and the
  styling stack pops in order; Copy's star stripping is untouched. One id
  allocator, shared across the whole parse and its link-label recursion,
  feeds every emphasis pair and every code span an identity — sibling labels
  never reuse ids and a label's code span is its own span — and the HTML
  matches open tags to wanted ones by that identity, never by tag name: a
  label's new `<em>` never inherits an ended outer span's open tag, nor a
  label's `<code>` an outer `<code>`'s.
- **Copy Recap stays plain.** The pasteboard keeps `.string` with
  `recapBody` — the ask named the email, not the copy.
- **The hand-off rides HTML.** `openEmail` registers the item as
  `NSItemProvider(item: draft.body as NSString, typeIdentifier:
  UTType.html.identifier)`, which vends `public.html` (witnessed); Mail's
  rendering stays the hand check. Subject, recipient, gate, report
  sentences, the stale rule, and the hand-off's lifetime rules are unchanged.