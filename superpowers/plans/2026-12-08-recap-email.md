# Recap Email Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A "Prepare Recap" door on the saved-meeting viewer assembles Roses/Thorns/Help Needed into an editable plain-text draft, optionally polishable by the on-device Foundation Model, and hands it to the partner's mail client via `NSSharingService.composeEmail` — with the pasteboard as the universal fallback.

**Architecture:** Recap assembly and the plain-text projection live views-free in TomKit over the existing markdown block parser; the polisher is an injectable protocol (`MeetingNotesPolisher`) with a real `SystemLanguageModel` implementation (one fresh greedy session per request, `@Generable` structured output) and a debug mock; `RecapSheet` is presented dismiss-then-present from the viewer exactly like the Edit handoff, and the whole flow degrades per availability case with byte-tested sentences.

**Tech Stack:** Swift 6 strict concurrency (TomKit, TomKitUI, SPM, zero new deps), FoundationModels (`SystemLanguageModel`, `LanguageModelSession`, `@Generable`), AppKit (`NSSharingService`, `NSPasteboard`), SwiftUI (macOS 26), XCUITest.

**Spec:** `superpowers/specs/2026-12-08-recap-email-design.md` — the plan argues from the spec; executors read both.

## Global Constraints

- Swift-only: no Rust, schema, wire, or fixture changes. The recap never persists — no write-back to the note fields.
- macOS 26 floor; zero new package dependencies (Swift or Rust).
- One sheet at a time: `RecapSheet` is presented dismiss-then-present from the viewer, the Edit handoff's exact pattern. No second window; no new menu commands or chords.
- **Other Notes** is excluded from both the model input and the draft. The recipient address never reaches the model, and is never inferred from `CalendarEvent.attendees`.
- Headings verbatim, TOM-owned: **Roses**, **Thorns**, **Help Needed**. Subject pinned: `"Recap: 1:1 with {person} — {YYYY-MM-DD}"` via `ymd()`.
- The email button is labeled **Open Email Draft**, never "Send".
- User-visible sentences are byte-tested (the `Support.swift` discipline).
- Tests invoke neither the real model nor Mail: the `TOM_TEST_AI_RESPONSE` hook (`#if DEBUG`) feeds the mock; `startSchedule()`-style rules keep launched behavior out of views.
- The debug dylib must exist before the first `swift test`: `cargo build -p tom-bridge` at the workspace root.
- UI tests drive typed keys, default-action buttons, menu leaves — no synthesized mouse; walk reports are element identifiers.
- README is load-bearing: the recap subsection lands in the same work, at its deliberate-detail register.
- Commits: `area: lowercase sentence`, committed to main as each task completes ("…and write it down" — the why rides in the message).

## Review Focus

The failure modes most likely to bite a person using this feature, each pinned to its owning task:

1. **Markdown outside the subset inside a note field** — a table row, fence, or stray `#` in the notes must project to plain email text as text: nothing drops, nothing panics. Pinned in Task 1 (projection degradation test).
2. **Blank means trimmed-blank** — a whitespace-only field section omits its heading; all three blank disables the door and yields no draft; a meeting carrying only Other Notes gets no recap. Pinned in Tasks 1 and 5.
3. **A polish response over an edited body** — the user's words survive and a report card says so; polish always cleans the original fields, never the body. Pinned in Task 4 (stale-rule static) with the delayed mock available.
4. **A person with no email** — Open Email Draft takes the report path and Copy Recap stays one tap away; the draft is never lost. Pinned in Task 4 (recipient rule) and Task 6 (copy path).
5. **Availability flipping at runtime** — `.modelNotReady` and the toggle-off case keep the button tappable, and the tap *is* the recheck; only `.deviceNotEligible` hides it. Pinned in Tasks 2 (sentences) and 4 (gating).
6. **Private notes reaching the email** — Other Notes' words appear in neither the model input nor the draft body. Pinned in Task 4 (structural: the inputs are the three fields) and Task 6 (flow assertion).

## Wave Structure

Serial — every task codes against the previous one's interfaces:

- **Task 1** (draft + projection) → **Task 2** (polisher seam) → **Task 3** (model seam + hook) → **Task 4** (`RecapSheet`) → **Task 5** (viewer door + detail wiring) → **Task 6** (XCUITest flow) → **Task 7** (docs + the whole loop).

---

### Task 1: RecapDraft assembly + the plain-text projection (TomKit)

**Files:**
- Create: `swift/Sources/TomKit/RecapDraft.swift`
- Test: `swift/Tests/TomKitTests/RecapDraftTests.swift`

**Interfaces:**
- Consumes: `parseMarkdownBlocks(_:) -> [MarkdownBlock]` and `MarkdownBlock` (`swift/Sources/TomKit/Markdown.swift`), `ymd(_:)` (`Support.swift`).
- Produces (Tasks 2–6 code against these exactly):

```swift
// RecapDraft.swift
public struct RecapSections: Codable, Equatable, Sendable {
    public var roses: String
    public var thorns: String
    public var helpNeeded: String
    public init(roses: String, thorns: String, helpNeeded: String)
}

public struct RecapDraft: Equatable, Sendable {
    public var subject: String
    public var body: String
}

/// The email body for the three fields: TOM's headings over the projected
/// fields, empty sections omitted, sections separated by a blank line.
public func recapBody(roses: String, thorns: String, helpNeeded: String) -> String

/// The draft (subject + body), or nil when all three fields are blank
/// (trimmed-empty counts as blank).
public func makeRecapDraft(
    roses: String, thorns: String, helpNeeded: String,
    personName: String, occurredAt: Date
) -> RecapDraft?
```

- [ ] **Step 0: The dylib** — `cargo build -p tom-bridge` at the workspace root (every `swift test` after this dlopens it).
- [ ] **Step 1: Write the failing tests** — `RecapDraftTests.swift`, XCTest, a `local(year:month:day:)` date helper like `CalendarSheetRulesTests`'. The pinned cases:

```swift
// The body's exact shape — headings TOM owns, blank-line separation:
func testTheDraftOrdersHeadingsAsTomOwnsThem() {
    let draft = makeRecapDraft(roses: "- a", thorns: "- b", helpNeeded: "- c",
                               personName: "Ada",
                               occurredAt: local(year: 2026, month: 12, day: 8))
    XCTAssertEqual(draft?.body, "Roses\n- a\n\nThorns\n- b\n\nHelp Needed\n- c")
}

func testTheSubjectIsThePinnedSentence() {
    // subject == "Recap: 1:1 with Ada — 2026-12-08"
}

func testAnEmptySectionOmitsItsHeading() {
    // thorns "" → no "Thorns" heading; roses + help still joined by one blank line.
}

func testAllThreeBlankMakesNoDraft() {
    // ("", "  \n", "\t") → nil. Trimmed-blank counts as blank.
}

// The projection (through recapBody, the fields' raw markdown in):
// "[win](https://x)" → "win (https://x)"; "[](https://x)" → "https://x";
// "> quoted" → "quoted"; "1. first" → "1. first"; "- bullet" → "- bullet";
// "---" → "---"; "**bold**" → "bold"; "`code`" → "code";
// a table row "| a | b |" survives verbatim as paragraph text.
```

- [ ] **Step 2: Run to verify failure** — `(cd swift && swift test --filter RecapDraftTests)` — FAIL, the types do not exist.
- [ ] **Step 3: Implement `RecapDraft.swift`** — `recapBody`: trim each field; omit trimmed-empty sections; emit `"<Heading>\n<projected field>"` per section joined by `"\n\n"`; headings `"Roses"`, `"Thorns"`, `"Help Needed"`. The projection (file-private) walks `parseMarkdownBlocks`: `unorderedItem` → `"- \(inline)"`, `orderedItem` → `"\(number). \(inline)"`, `quote`/`heading`/`paragraph` → the inline raw, `rule` → `"---"`; blocks joined by `"\n"`. Inline projection (file-private): `[text](url)` → `"text (url)"` (empty text → the url alone; empty url → the text alone), then strip `**…**`, `*…*`, and `` `…` `` markers. `makeRecapDraft` = the subject via `ymd(occurredAt)` + `recapBody`, nil when all three trim empty. `RecapSections` gets `Codable` (Task 3's hook decodes it) and the explicit public init.
- [ ] **Step 4: Run to verify green** — `(cd swift && swift test --filter RecapDraftTests)`.
- [ ] **Step 5: Commit** — `recap: assemble the draft — TOM's headings over a plain-text projection of the three fields` (body: why plain text, why the projection reuses the block parser, why Other Notes is structurally out).

### Task 2: The polisher seam (TomKit)

**Files:**
- Create: `swift/Sources/TomKit/NotesPolisher.swift`
- Test: `swift/Tests/TomKitTests/NotesPolisherTests.swift`

**Interfaces:**
- Consumes: `RecapSections` (Task 1).
- Produces (Tasks 3–4 code against these exactly):

```swift
// NotesPolisher.swift
public enum NotesPolishAvailability: Equatable, Sendable {
    case available
    case deviceNotEligible
    case appleIntelligenceNotEnabled
    case modelNotReady
}

public enum NotesPolishError: Error, Equatable {
    case rateLimited
    case failed
}

public protocol MeetingNotesPolisher: Sendable {
    /// Read fresh each time — `.modelNotReady` flips at runtime.
    var availability: NotesPolishAvailability { get }
    func polish(_ sections: RecapSections) async throws -> RecapSections
}

public struct SystemNotesPolisher: MeetingNotesPolisher {
    public init() // inert: no session until polish
}

#if DEBUG
public struct MockNotesPolisher: MeetingNotesPolisher {
    public var availability: NotesPolishAvailability
    public init(
        availability: NotesPolishAvailability = .available,
        response: RecapSections = RecapSections(roses: "", thorns: "", helpNeeded: ""),
        error: NotesPolishError? = nil,
        delay: Duration? = nil
    )
}
#endif

/// nil means "no sentence needed" — `.deviceNotEligible` hides the button
/// instead of explaining itself.
public func notesPolishUnavailableSentence(_ availability: NotesPolishAvailability) -> String?

public func notesPolishFailureSentence(_ error: NotesPolishError) -> String
```

- [ ] **Step 1: Write the failing tests** — `NotesPolisherTests.swift` (XCTest, `async` where marked):

```swift
func testTheMockReturnsItsFixedResponse() async throws {
    let mock = MockNotesPolisher(response: RecapSections(roses: "clean", thorns: "", helpNeeded: ""))
    let out = try await mock.polish(RecapSections(roses: "raw", thorns: "raw", helpNeeded: "raw"))
    XCTAssertEqual(out, RecapSections(roses: "clean", thorns: "", helpNeeded: ""))
}

func testTheMockThrowsItsError() async { /* .rateLimited and .failed both surface */ }

func testTheDelayedMockDelays() async throws {
    let mock = MockNotesPolisher(response: RecapSections(roses: "x", thorns: "", helpNeeded: ""),
                                 delay: .milliseconds(60))
    let start = Date()
    _ = try await mock.polish(RecapSections(roses: "", thorns: "", helpNeeded: ""))
    XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(start), 0.05)
}

func testTheSystemPolisherConstructsInertlyAndAnswersAnAvailabilityCase() {
    // SystemNotesPolisher() must not trap; availability is one of the four.
}

func testTheSentencesAreThePinnedBytes() {
    XCTAssertEqual(notesPolishUnavailableSentence(.appleIntelligenceNotEnabled),
                   "Turn on Apple Intelligence in System Settings to clean up the wording.")
    XCTAssertEqual(notesPolishUnavailableSentence(.modelNotReady),
                   "The model isn't ready yet — try again in a moment.")
    XCTAssertNil(notesPolishUnavailableSentence(.deviceNotEligible))
    XCTAssertNil(notesPolishUnavailableSentence(.available))
    XCTAssertEqual(notesPolishFailureSentence(.rateLimited),
                   "The model is busy — your draft is untouched; try again later.")
    XCTAssertEqual(notesPolishFailureSentence(.failed),
                   "Wording cleanup failed — your draft is untouched.")
}
```

- [ ] **Step 2: Run to verify failure** — `(cd swift && swift test --filter NotesPolisherTests)` — FAIL, the types do not exist.
- [ ] **Step 3: Implement `NotesPolisher.swift`** — the protocol, enums, and sentences per the signatures (the five sentences verbatim as above). `SystemNotesPolisher`:
  - `availability`: `SystemLanguageModel(.default).availability` mapped case-for-case, read fresh each access.
  - `polish`: recheck availability first — not `.available` throws `.failed`. Otherwise one fresh `LanguageModelSession(instructions:)` per request, the instructions block verbatim from spec §2 (the spike prompt plus both drift fixes: keep the writer's first-person voice; do not soften a blocker), prompt = the three sections labeled:

    ```
    Roses:
    <roses>

    Thorns:
    <thorns>

    Help Needed:
    <helpNeeded>
    ```

    `respond(to:generating: Recap.self)` with `GenerationOptions(samplingMode: .greedy)`; file-private `@Generable struct Recap { var roses: [String]; var thorns: [String]; var helpNeeded: [String] }` with `@Guide` descriptions naming each section ("Roses — what went well", etc.); each returned array joined with `"\n- "` into its `RecapSections` string (empty array → `""`). The session's rate-limit error maps to `.rateLimited`, every other throw to `.failed` (verify the error case's name against FoundationModels at implementation). Construction arms nothing.
  - `MockNotesPolisher`: sleeps the optional delay, throws the optional error, else returns the fixed response.
- [ ] **Step 4: Run to verify green** — `(cd swift && swift test --filter NotesPolisherTests)`.
- [ ] **Step 5: Commit** — `recap: the polisher seam — one fresh greedy session per request, copyedit-only` (body: why a fresh session, why greedy, why the mock exists, the spike's drift fixes).

### Task 3: The model seam — AppModel, the hook, the shell wiring

**Files:**
- Modify: `swift/Sources/TomKit/AppModel.swift` (init ~line 185: new parameter + `public let notesPolisher`), `swift/Sources/TomKit/TestHooks.swift` (new hook + `enabled`), `app/macos/Runner/TomApp.swift:70` (wiring)
- Modify (tests): `swift/Tests/TomKitTests/HooksTests.swift`, `swift/Tests/TomKitTests/AppModelTests.swift`

**Interfaces:**
- Consumes: `MeetingNotesPolisher`, `SystemNotesPolisher`, `MockNotesPolisher`, `RecapSections` (Tasks 1–2); `withEnv` + `skipUnlessBridgeBuilt` (`TestSupport.swift`).
- Produces (Tasks 4, 6 code against these exactly):
  - `AppModel.notesPolisher: any MeetingNotesPolisher` (public, set at init; default `SystemNotesPolisher()`).
  - `TestHooks.aiResponse: RecapSections?` — decodes `TOM_TEST_AI_RESPONSE` as the recap JSON (`{"roses":…,"thorns":…,"helpNeeded":…}`); malformed → NSLog-and-nil, the seed's rule. Part of `enabled` (the spec: the enabled set grows).

- [ ] **Step 1: Write the failing tests** — `HooksTests`:

```swift
func testAiResponseHookDecodesAndCountsAsAEnabledLaunch() throws {
    try withEnv("TOM_TEST_AI_RESPONSE", #"{"roses":"a","thorns":"","helpNeeded":""}"#) {
        XCTAssertEqual(TestHooks.aiResponse, RecapSections(roses: "a", thorns: "", helpNeeded: ""))
        XCTAssertTrue(TestHooks.enabled)
    }
    try withEnv("TOM_TEST_AI_RESPONSE", "not json") {
        XCTAssertNil(TestHooks.aiResponse) // NSLog-and-continue, never a crash
    }
}
```

  `AppModelTests`: a model constructed with a `MockNotesPolisher` exposes exactly that mock (`XCTAssertTrue(model.notesPolisher is MockNotesPolisher)`), following the file's existing construction; the default construction exposes a `SystemNotesPolisher`.
- [ ] **Step 2: Run to verify failure** — `(cd swift && swift test --filter "HooksTests|AppModelTests")` — FAIL (no `notesPolisher`, no `aiResponse`).
- [ ] **Step 3: Implement** — `AppModel.init` gains `notesPolisher: any MeetingNotesPolisher = SystemNotesPolisher()` and stores `public let notesPolisher`; `TestHooks.aiResponse` per the interface (guarded like the other hooks, `#if DEBUG`); `enabled` grows the disjunct. `TomApp.swift:70`:

```swift
#if DEBUG
let notesPolisher: any MeetingNotesPolisher =
    TestHooks.aiResponse.map { MockNotesPolisher(response: $0) } ?? SystemNotesPolisher()
#else
let notesPolisher: any MeetingNotesPolisher = SystemNotesPolisher()
#endif
let model = AppModel(bridge: bridge, service: service, notesPolisher: notesPolisher)
```

- [ ] **Step 4: Run to verify green** — `(cd swift && swift test --filter "HooksTests|AppModelTests")`, then the full `(cd swift && swift test)`.
- [ ] **Step 5: Commit** — `recap: the model seam — AppModel owns the polisher, the test hook feeds the mock` (body: why construction arms nothing, why CI never meets the real model).

### Task 4: `RecapSheet` (TomKitUI)

**Files:**
- Create: `swift/Sources/TomKitUI/RecapSheet.swift`
- Modify: `swift/Sources/TomKitUI/TomIdentifiers.swift` (the recap keys below)
- Test: `swift/Tests/TomKitTests/RecapSheetRulesTests.swift`

**Interfaces:**
- Consumes: `RecapSections`, `makeRecapDraft`, `recapBody`, `MeetingNotesPolisher` + the sentence functions (Tasks 1–2), `model.notesPolisher`/`model.publish` (Task 3), `FormSheet` + `SectionHeader` (`TomStyle`), `returnInsertsNewLine(text:selection:)`, `TextSelection.whole`, the focus-walk protocol (`focusWalk(model:scope:stops:walked:token:)` + the hidden report slot, `MeetingView.swift:116-128,155-159`'s exact pattern).
- Produces (Task 5 codes against these exactly):

```swift
// RecapSheet.swift
@MainActor
struct RecapTarget: Identifiable {
    let id: Int64
    let personName: String
    let personEmail: String?
}

@MainActor
struct RecapSheet: View {
    init(target: RecapTarget, model: AppModel)
}

// On the sheet, as statics (the CalendarSheetRules precedent — pinned by
// RecapSheetRulesTests via @testable import TomKitUI):
static let staleReport = "Wording cleaned — your edits were kept."
static let emailFailedReport = "The email draft could not be opened — Copy Recap is one tap away."
static let emailOpenedReport = "The recap draft opened in your mail app."
static let copiedReport = "Copied"
static func polishReplacesBody(bodyAtRequest: String?, bodyNow: String) -> Bool // ==
static func emailRecipient(_ raw: String) -> String? // trimmed; nil when blank

// TomIdentifiers additions (screen-named, the meetingView* convention):
static let recapRecipient = "recap-recipient"
static let recapSubject = "recap-subject"
static let recapBody = "recap-body"
static let recapPolish = "recap-polish"
static let recapEmail = "recap-email"
static let recapCopy = "recap-copy"
static let recapDone = "recap-done"
```

- [ ] **Step 1: Write the failing tests** — `RecapSheetRulesTests.swift` (`@testable import TomKit` + `TomKitUI`):

```swift
func testAPolishReplacesOnlyAnUneditedBody() {
    XCTAssertTrue(RecapSheet.polishReplacesBody(bodyAtRequest: "same", bodyNow: "same"))
    XCTAssertFalse(RecapSheet.polishReplacesBody(bodyAtRequest: "same", bodyNow: "edited"))
    XCTAssertFalse(RecapSheet.polishReplacesBody(bodyAtRequest: nil, bodyNow: "edited"))
}

func testARecipientsEmailTrimmedToNothingIsNoRecipient() {
    XCTAssertEqual(RecapSheet.emailRecipient("  ada@example.com "), "ada@example.com")
    XCTAssertNil(RecapSheet.emailRecipient("   "))
    XCTAssertNil(RecapSheet.emailRecipient(""))
}

func testTheSheetSentencesAreThePinnedBytes() { /* the four statics verbatim */ }
```

- [ ] **Step 2: Run to verify failure** — `(cd swift && swift test --filter RecapSheetRulesTests)` — FAIL.
- [ ] **Step 3: Implement `RecapSheet.swift`** —
  - Presented over `FormSheet(title: "Recap — 1:1 with \(target.personName)")`. On appear: `getMeeting(id:)` (a throw publishes `"\(error)"` and dismisses — the viewer's load failure line), then fills state from `makeRecapDraft(roses: meeting.rosesMd, thorns: …, helpNeeded: …, personName: target.personName, occurredAt: meeting.occurredAt)`; the recipient field prefills `target.personEmail ?? ""`. The loaded meeting is kept for the polish input.
  - Fields top to bottom: **recipient** `TextField` (`recapRecipient`), **subject** `TextField` (`recapSubject`), **body** `TextField("", axis: .vertical).lineLimit(10...)` (`recapBody`) carrying `returnInsertsNewLine(text: $body, selection: $bodySelection)` — the builder's settle for the sheet's scroll: FormSheet scrolls, the field follows RecordView's no-ceiling discipline in spirit. Real focus parks on the body on open.
  - Actions row below the body:
    - **Polish Wording** (`recapPolish`): hidden when the freshly-read `model.notesPolisher.availability` is `.deviceNotEligible` (re-read on appear); disabled while polishing. Action: re-read availability; `.available` → run; else publish `notesPolishUnavailableSentence`. Run: `bodyAtRequest = body`; `try await model.notesPolisher.polish(RecapSections(roses: meeting.rosesMd, thorns: meeting.thornsMd, helpNeeded: meeting.helpNeededMd))` — the model's input is always the *stored fields*, never the body; success → `Self.polishReplacesBody` decides: replace `body = recapBody(roses: cleaned.roses, …)` else keep the user's text and publish `staleReport`; `.rateLimited` → its failure sentence; any throw → the other. No automatic retries.
    - **Open Email Draft** (`recapEmail`, `.keyboardShortcut(.defaultAction)`): `Self.emailRecipient(recipient)` — nil → publish `emailFailedReport`, keep the sheet. Else `NSSharingService(named: .composeEmail)` — nil → same report path; set `service.subject = subject`, `service.recipients = [recipient]`; `performItems([NSItemProvider(object: body as NSString)])` (discard the Bool if `@discardableResult`; verify at build) — true → publish `emailOpenedReport` + dismiss; false → `emailFailedReport`.
    - **Copy Recap** (`recapCopy`): `NSPasteboard.general` clearContents + setString(body) → publish `copiedReport`. Never consults the model or the mail client.
    - **Done** (`recapDone`): dismiss.
  - Debug walk: stops `[recipient, subject, body, polish, email, copy, done]` in body order, static and never empty, parked on its first; field stops park focus + `.whole` selection, button stops activate their action; `stopIdentifier` returns the `recap*` keys; the `focusWalk` modifier + claim + hidden report slot exactly as `MeetingView`'s.
- [ ] **Step 4: Run to verify green** — `(cd swift && swift test --filter RecapSheetRulesTests)`, then the full suite.
- [ ] **Step 5: Commit** — `recap: the recap sheet — an editable draft, optional polish, and the email handoff` (body: why the body is never the model's input, why the label is "Open Email Draft", the recipient rule).

### Task 5: The viewer's door + the detail's wiring

**Files:**
- Modify: `swift/Sources/TomKitUI/MeetingView.swift` (init + toolbar + walk), `swift/Sources/TomKitUI/PersonDetailView.swift` (state, sheet, onDismiss, overlay gate ~line 127), `swift/Sources/TomKitUI/TomIdentifiers.swift` (`meetingViewRecap`)
- Modify (test): `swift/Tests/TomKitTests/RecapSheetRulesTests.swift` (the gating static)

**Interfaces:**
- Consumes: `RecapTarget`, `RecapSheet` (Task 4); `MeetingEditTarget`'s shape.
- Produces: `MeetingView.init(target:model:onEdit:onRecap:)`; `MeetingView.recapEnabled(roses:thorns:helpNeeded:) -> Bool` (static, pinned); `TomIdentifiers.meetingViewRecap = "meeting-view-recap"` (the screen-naming convention — the spec's "recap-prepare-style" names yield to the collision-avoidance rule `TomIdentifiers` records for the viewer's toolbar keys).

- [ ] **Step 1: Write the failing test** — in `RecapSheetRulesTests.swift`:

```swift
func testTheRecapDoorNeedsOneNonBlankNoteField() {
    XCTAssertTrue(MeetingView.recapEnabled(roses: "- x", thorns: "", helpNeeded: ""))
    XCTAssertFalse(MeetingView.recapEnabled(roses: "", thorns: "  ", helpNeeded: "\n"))
    // A meeting carrying only Other Notes gets no recap: the door's gate sees
    // three fields, and Other Notes is not one of them.
    XCTAssertFalse(MeetingView.recapEnabled(roses: "", thorns: "", helpNeeded: ""))
}
```

- [ ] **Step 2: Run to verify failure** — `(cd swift && swift test --filter RecapSheetRulesTests)` — FAIL.
- [ ] **Step 3: Implement** —
  - `TomIdentifiers`: `meetingViewRecap = "meeting-view-recap"` beside the viewer's other two keys, with the convention's comment.
  - `MeetingView`: `init` gains `onRecap: @escaping @MainActor () -> Void`; the toolbar's Edit becomes a `ToolbarItemGroup(placement: .confirmationAction)` holding Edit (unchanged: default action, key, focus) then **Prepare Recap** — `.disabled(!Self.recapEnabled(roses:…, thorns:…, helpNeeded:…))` from the loaded meeting, `accessibilityIdentifier(TomIdentifiers.meetingViewRecap)`, `.focused($focused, equals: .recap)`; `Stop` gains `.recap`; `walkStops` becomes `[.edit, .recap, .done]` (body order); `stopIdentifier`/`activate` cover it; `prepareRecap()` = `onRecap(); dismiss()` — the Edit handoff's exact move. The header doc comment gains the door and the third stop.
  - `PersonDetailView`: `@State private var recapTarget: RecapTarget?` and `pendingRecap: RecapTarget?`; the viewer's sheet passes `onRecap: { pendingRecap = RecapTarget(id: target.id, personName: target.personName, personEmail: person?.email) }`; `onDismiss` becomes `{ presentPendingMeetingEdit(); presentPendingRecap() }` with `presentPendingRecap` mirroring `presentPendingMeetingEdit` (:628); a `.sheet(item: $recapTarget)` presents `RecapSheet(target: $0, model: model)`; the walk-report overlay gate (~line 127) gains `&& recapTarget == nil`.
- [ ] **Step 4: Run to verify green** — `(cd swift && swift test)` full suite; then `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project app/macos/Runner.xcodeproj -scheme Runner -configuration Debug -derivedDataPath app/build/macos build` (the app target compiles the new wiring).
- [ ] **Step 5: Commit** — `recap: the viewer's door — Prepare Recap, one sheet at a time` (body: the dismiss-then-present discipline, the gate's three-fields rule).

### Task 6: The XCUITest flow

**Files:**
- Create: `app/macos/RunnerUITests/RecapFlowTests.swift`

**Interfaces:**
- Consumes: the whole chain; `TomAppSession`'s launch env + `focus/activate/enter/tap/textElement/textElementContaining` idioms (the `EditFlowTests.swift:109-128` pattern); `TestSeed`'s meeting keys (`roses`/`thorns`/`help`/`notes`).
- Produces: nothing downstream.

- [ ] **Step 1: Write the flow test** — seed a person **Ada** with email `ada@example.com` and one meeting carrying all four note fields (the Other Notes words are the private marker: `"private: other notes text"`); launch with `TOM_TEST_DB_DIR` + the seed + `TOM_TEST_AI_RESPONSE` = `{"roses":"- shipped the thing cleanly","thorns":"- was blocked on the API","helpNeeded":"- your take on the retry policy, please"}`. The flow, per the house idioms:

```swift
// Row → viewer → the recap door:
try TomAppSession.focus(app, identifier: "meeting-1", maxHops: 24)
try TomAppSession.activate(app)
XCTAssertTrue(TomAppSession.textElement(app, "1:1 with Ada").waitForExistence(timeout: 10))
try TomAppSession.focus(app, identifier: "meeting-view-recap", maxHops: 24)
try TomAppSession.activate(app)
// The draft: TOM's headings over the seeded bullets; the private marker out.
XCTAssertTrue(TomAppSession.textElementContaining(app, "Roses").waitForExistence(timeout: 10))
XCTAssertTrue(TomAppSession.textElementContaining(app, "- shipped the thing").exists)
XCTAssertTrue(TomAppSession.textElementContaining(app, "private: other notes text")
    .waitForNonExistence(timeout: 5))
// Polish Wording (hooked): the body becomes the deterministic cleaned text.
try TomAppSession.focus(app, identifier: "recap-polish", maxHops: 24)
try TomAppSession.activate(app)
XCTAssertTrue(TomAppSession.textElementContaining(app, "shipped the thing cleanly")
    .waitForExistence(timeout: 10))
// Copy Recap: the pasteboard holds the re-rendered cleaned draft.
try TomAppSession.focus(app, identifier: "recap-copy", maxHops: 24)
try TomAppSession.activate(app)
XCTAssertEqual(NSPasteboard.general.string(forType: .string),
               "Roses\n- shipped the thing cleanly\n\nThorns\n- was blocked on the API\n\nHelp Needed\n- your take on the retry policy, please")
```

  (Open Email Draft is *not* driven — CI has no Mail; the handoff is hand-verified on the signed build, spec §7. A second, short test may assert the door stays disabled for an all-blank meeting if the walk makes it cheap — the static already pins the rule.)
- [ ] **Step 2: Run** — `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project app/macos/Runner.xcodeproj -scheme Runner -destination 'platform=macOS' test -only-testing:RunnerUITests/RecapFlowTests`. ~the suite's overhead; screen unlocked; never while another xcodebuild/swift run is alive; no stray TOM instance (the harness arbitrates frontmost by bundle id). Handed to Paul with the exact command if the agent cannot run it.
- [ ] **Step 3: Commit** — `recap: the flow test — seed, prepare, polish, copy` (body: what the hook carries and why Mail stays a hand check).

### Task 7: Docs + the whole loop

**Files:**
- Modify: `README.md` (the recap subsection where the viewer is documented — grep the README for the viewer's section; match the deliberate-detail register), `CLAUDE.md` (the TomKit file list gains `RecapDraft.swift` + `NotesPolisher.swift`; the TomKitUI list gains `RecapSheet.swift`), `.operator/index/index.md` (the new files + this plan/spec)

**Interfaces:**
- Consumes: everything above; spec §7 (the docs contract).
- Produces: nothing.

- [ ] **Step 1: README** — a recap subsection covering: what Prepare Recap assembles (the three fields, TOM's headings and order, Other Notes excluded, the recipient never to the model); that Polish Wording is optional and on-device (no network, no entitlement, ~3 s per call on this machine, greedy copyedit-only, the spike's drifts and the editable preview as the catch); the Open Email Draft label rationale (`composeEmail` pre-fills recipient and subject; the human sends); Copy Recap as the fallback; the degradation cases sentence-for-sentence; the `TOM_TEST_AI_RESPONSE` seam.
- [ ] **Step 2: CLAUDE.md + the index** — the file lists per the spec; the private index gains the new source files and the plan.
- [ ] **Step 3: The whole loop** — `./tool/dev.sh` (cargo test → debug dylib → swift test → Debug xcodebuild) green; report anything unrun (the XCUITest suite, the signed-build hand checks) with its exact command.
- [ ] **Step 4: Commit** — `docs: the recap flow — prepare, polish, and the email handoff`.

## What's left to the builder

- The `composeEmail` hand verification on the signed sandboxed build: which mail clients are present, long-body behavior, the no-recipient report path — hand checks, not assumptions (spec §7).
- The exact FoundationModels rate-limit error case's name at implementation time.
- The `performItems` return's discardability at implementation time.
- Sheet scroll behavior with a long body beyond `lineLimit(10...)` — follow what FormSheet does with the note fields' caps; adjust only if a real body breaks it.