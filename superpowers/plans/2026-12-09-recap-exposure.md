# Recap Exposure Plan — the email door in the viewer, the AI cleanup in the editor

> **For agentic workers:** one implementation task through the build lane (implementer → reviewer gate → validator), then rebuild and hand to Paul's eyes.

**Goal:** The recap feature becomes visible where a person looks for it. The 1:1 viewer carries the email door in its body — **Open Email Draft** (direct compose from the stored fields) with **Copy Recap** beside it. The edit screen carries the AI cleanup — a **Polish Wording** button, always drawn, grayed with its reason when the model isn't available. The recap draft sheet dies.

**Why:** Paul could not see the feature. The viewer's toolbar group (`ToolbarItemGroup(.confirmationAction)` holding Edit + Prepare Recap) is the app's only two-button group; the macOS footer paints one button per slot and drops the second. The button existed in the accessibility tree but never painted. The re-scope moves each control to a surface that paints and matches where a person expects it: email at the bottom of the meeting, cleanup inside the editor where the words are.

**Spec:** `superpowers/specs/2026-12-08-recap-email-design.md`, amended by this plan's exposure revision. The original plan (`2026-12-08-recap-email.md`) built the machinery; this plan re-homes it.

## Global Constraints

- Swift-only: no Rust, schema, wire, or fixture changes. The recap still never persists; the editor's Save is the only write-back, and it writes the three fields — not a draft.
- macOS 26 floor; zero new package dependencies.
- The recap draft sheet dies: `RecapSheet.swift`, `RecapTarget`, its overlay wiring in `PersonDetailView`, its walk stops, and its rules tests all go. The preview job moves to the editor's fields and the Edit|Preview toggle.
- **Other Notes** stays out: neither the model input nor the email body. The recipient never reaches the model.
- Headings verbatim, TOM-owned: **Roses**, **Thorns**, **Help Needed**. Subject pinned: `"Recap: 1:1 with {person} — {YYYY-MM-DD}"` via `ymd()`.
- The email button is labeled **Open Email Draft**, never "Send". The fallback is **Copy Recap**.
- User-visible sentences stay byte-tested (the `Support.swift` discipline). The five pinned sentences survive; the sheet-only statics (blocked-recipient guidance, in-sheet placement) die with the sheet.
- Tests invoke neither the real model nor Mail: `TOM_TEST_AI_RESPONSE` (`#if DEBUG`) feeds the mock; the release script's hook-absence proof is unchanged.
- UI tests drive typed keys, default-action buttons, menu leaves — no synthesized mouse; walk reports are element identifiers.
- README is load-bearing: the recap subsection's exposure paragraph lands in the same work, at its deliberate-detail register. The spec gains a short exposure-revision section; `CLAUDE.md`'s file lists follow.
- Commits: `area: lowercase sentence`, on main as the work completes ("…and write it down" — the why rides in the message).

## Decisions (settled by Paul unless noted)

1. **The sheet dies.** Paul: "yes the draft sheet dies." The editor owns cleanup and review; the viewer owns the hand-off.
2. **The email row is direct.** Open Email Draft assembles the recap from the three stored fields (`makeRecapDraft`), prefills the person's email, and calls `NSSharingService.composeEmail` — no editable draft, no intermediate sheet. Copy Recap is the pasteboard fallback, painted beside it.
3. **Recipient with no email.** The old sheet blocked a blank recipient with in-sheet guidance. With the sheet dead there is no recipient field to edit: the draft opens compose with an empty To and Mail is the editor. One state fewer; the failure report ("The email draft could not be opened — Copy Recap is one tap away.") is unchanged. *(Alternative considered: keep blocked activation with an in-body caption — rejected as a state the new topology does not need.)*
4. **The AI button is always drawn**, per Paul: grayed for every unavailable case, with the reason sentence as the caption under it (`.deviceNotEligible` → the Apple Intelligence sentence; the toggle-off case → its sentence; `.modelNotReady` → "The model isn't ready yet — try again in a moment."). Availability is re-checked whenever the edit sheet is displayed, so a model that becomes ready re-enables the button on the next display. The old "tap is the recheck" rule for `.modelNotReady` dies with the tap.
5. **Stale rule and lifetime carry over.** Polish input is the three fields at request time; if the writer edits a field while the response is in flight, the response does not overwrite the newer words and the report card says so. The request dies with the sheet (the `f66c696` pattern), and the compose hand-off does too (one-shot completion, invalidate on disappear).

## The Task

### Exposure: the viewer's email row, the editor's cleanup, the sheet's death

**Files:**
- Modify: `swift/Sources/TomKitUI/MeetingView.swift` (toolbar group loses Prepare Recap; in-body bottom action row gains Open Email Draft + Copy Recap; the email row's gate and feedback render in-body, near the row — not behind the modal's banners)
- Modify: `swift/Sources/TomKitUI/MeetingEditView.swift` (the Polish Wording button: always drawn, gated + captioned; polish writes cleaned words into the three fields; stale rule; cancel-on-disappear)
- Delete: `swift/Sources/TomKitUI/RecapSheet.swift`
- Modify: `swift/Sources/TomKitUI/PersonDetailView.swift` (recapTarget/pendingRecap/overlay wiring out; the viewer's presentation path carries what the email row needs — person name, email, the three fields)
- Modify: `swift/Sources/TomKitUI/TomIdentifiers.swift` (the email row and the cleanup button get identifiers the flow test aims at; the dead sheet's stops go)
- Modify: `app/macos/RunnerUITests/RecapFlowTests.swift` (the flow rewires, below)
- Test: `swift/Tests/TomKitTests/` — `RecapSheetRulesTests.swift` is deleted; its still-living statics (the stale rule, the report sentences) move to a rules test for the new owners, pinned byte-for-byte. `RecapDraftTests`, `NotesPolisherTests`, `HooksTests` untouched.
- Docs: `README.md` (the recap subsection's exposure paragraph), `superpowers/specs/2026-12-08-recap-email-design.md` (a short exposure-revision section recording the new topology and the sheet's death), `CLAUDE.md` (file lists: RecapSheet.swift out; MeetingView's email row; MeetingEditView's cleanup).

**The viewer's email row:**
- Painted in the meeting viewer's body, at the bottom — the FeedsView in-body action row pattern, never a toolbar group.
- **Open Email Draft** (primary): `makeRecapDraft` over the three stored fields → prefill the person's email (empty if none — decision 3) → `composeEmail` with the pinned subject. `canPerform` preflight; the delegate's one-shot completion; invalidate + release on disappear. Failure takes the report sentence in-body.
- **Copy Recap**: the recap body to `NSPasteboard`, with its report sentence.
- Gate: all three fields trim-blank → the row is disabled (no draft exists), with the in-body reason. Other Notes alone gets no row — the closed-door case.
- The toolbar group returns to Edit alone; Done stays.

**The editor's cleanup:**
- A **Polish Wording** button in `MeetingEditView`, always drawn. Unavailable → grayed, caption = the reason sentence (decision 4). Available → polishes the three fields' *current* state (the recipient never reaches the model; Other Notes never does).
- The response writes cleaned words into the three editor fields. Nothing persists until Save; Cancel is the undo.
- Stale rule: a field edited while the response is in flight keeps the user's words, and the report card says so. Cancel-on-disappear ties the request to the sheet's lifetime.
- The Edit|Preview toggle is the review surface for the cleaned words — the preview job the sheet used to own.

**The flow test rewires:**
- Seed → open the viewer → **Copy Recap** → pasteboard byte-equality against `recapBody` over the seeded fields.
- Seed → open the editor → **Polish Wording** (hooked via `TOM_TEST_AI_RESPONSE`) → the three fields carry the cleaned words → Save → the viewer shows them.
- The closed-door case: a meeting with only Other Notes gets no email row (or a disabled one with the caption — whichever vends to the AX tree on this SDK; `.disabled` toolbar buttons did not, in-body buttons are to be witnessed).
- The walk stops follow the paint order; the window-scoped focus-walk rule is unchanged.

**Verification:**
- `(cd swift && swift test)` full suite; the new rules tests pin every surviving static.
- `RecapFlowTests` (the rewired flow) — and the whole XCUITest suite stays Paul's manual ~35-minute check.
- `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project app/macos/Runner.xcodeproj -scheme Runner -configuration Debug -derivedDataPath app/build/macos build` — the app target, since TomKitUI changed.
- Rebuild, relaunch, Paul's eyes on the viewer and the editor.

## Non-Goals

- No wire, schema, or fixture change; no polisher protocol change; no new menu commands or chords.
- The two parked cleanup-wave findings stay parked (whitespace-only bullet arrays in `NotesPolisher`; mixed-boundary blank lines and the unmatched-backtick fence case in `RecapDraft`) — separate wave, Paul's call.
- The pre-existing pbxproj gap (ItemsFlowTests/RecurringFlowTests/MeetingsExportTests unregistered) stays out.
- The signed-build composeEmail hand check stays a hand check (Paul, after `./tool/release-macos.sh`).