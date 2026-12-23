# Due Catch Up and Dismiss Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add per-row `Catch Up` and `Dismiss` actions to the Due screen.

**Architecture:** Reuse existing `RecordView` and `TomService.skipOccurrence`. Add a narrow `AppModel.dismissDue(personId:dueOn:)` helper that skips the due slot and bumps `dataRevision`; `DueView` presents the record sheet itself and reloads after dismiss.

**Tech Stack:** Swift 6, SwiftUI, existing Rust/SQLite bridge.

**Spec:** User request, clarified 2026-12-23: Dismiss skips that due slot; Catch Up opens the Record 1:1 sheet.

## Global Constraints

- No new Rust, bridge, wire, or migration work.
- Dismiss must use `entry.dueOn`, not today.
- Catch Up must use existing `RecordView` and `RecordTarget`.
- No confirmation dialog.
- Focus walk must include both new actions after the row's drill-in stop.
- Report failure via `model.publishProblem` if skip throws; do not reload on failure.

## Review Focus

- Skipping a due slot whose next slot has already arrived must not clear the next unsettled slot; the core already chooses the newest unsettled slot, so the test uses an entry already settled next.
- The record sheet must hide DueView's focus report while open.
- A stale walk activation for a removed row must do nothing.
- Existing `due-<id>` row activation must still select the person.

---

### Task 1: Dismiss helper

**Files:**
- Modify: `swift/Sources/TomKit/AppModel.swift`
- Test: `swift/Tests/TomKitTests/AppModelTests.swift`

**Interfaces:**
- Produces: `public func dismissDue(personId: Int64, dueOn: CalendarDay) throws`

- [ ] **Step 1: Write failing test**

Add `testDismissDueSkipsTheDueSlotAndBumpsRevision` using a weekly person anchored `dayMinus(6)`, assert queue has one entry due `dayMinus(6)`, call `model.dismissDue(personId: alice.id, dueOn: dayMinus(6))`, assert `dueReport` is empty, `model.dataRevision == 1`, and no report is published.

- [ ] **Step 2: Run test to verify it fails**

Run: `cargo build -p tom-bridge && (cd swift && swift test --filter testDismissDueSkipsTheDueSlotAndBumpsRevision)`
Expected: FAIL because `dismissDue` does not exist.

- [ ] **Step 3: Implement helper**

In `AppModel`, near `archivePerson`:

```swift
public func dismissDue(personId: Int64, dueOn: CalendarDay) throws {
    try service.skipOccurrence(personId: personId, date: dueOn)
    dataRevision += 1
}
```

- [ ] **Step 4: Run focused test**

Run: `(cd swift && swift test --filter testDismissDueSkipsTheDueSlotAndBumpsRevision)`
Expected: PASS.

### Task 2: Due row buttons and sheet

**Files:**
- Modify: `swift/Sources/TomKitUI/DueView.swift`
- Modify: `swift/Sources/TomKitUI/TomIdentifiers.swift`

**Interfaces:**
- Consumes: `RecordTarget`, `RecordView`, `AppModel.dismissDue`.
- Produces: `TomIdentifiers.catchUp(personId:)`, `TomIdentifiers.dismissDue(personId:)`.

- [ ] **Step 1: Add identifiers**

```swift
static func catchUp(personId: Int64) -> String { "catch-up-\(personId)" }
static func dismissDue(personId: Int64) -> String { "dismiss-due-\(personId)" }
```

- [ ] **Step 2: Add DueView state and sheet**

Add `@State private var catchUpTarget: RecordTarget?` and `.sheet(item: $catchUpTarget) { RecordView(target: $0, model: model) }`.

- [ ] **Step 3: Add row actions**

In `row(_:)`, after `trailing(entry)`, add two labeled buttons. Catch Up uses `.bordered`, Dismiss uses `.borderless`. Each gets its identifier, `focused($focusedStop, equals: .catchUp(entry.personId))` or `.dismissDue(entry.personId)`, and `onKeyPress(.return)`.

- [ ] **Step 4: Wire actions**

```swift
private func catchUp(_ entry: DueEntry) {
    catchUpTarget = RecordTarget(id: entry.personId, personName: entry.name)
}

private func dismissDue(_ entry: DueEntry) {
    do {
        try model.dismissDue(personId: entry.personId, dueOn: entry.dueOn)
        reload()
    } catch {
        model.publishProblem("\(error)")
    }
}
```

- [ ] **Step 5: Hide focus report while sheet open**

Add `catchUpTarget == nil` to the DEBUG overlay gate.

### Task 3: Focus walk integration

**Files:**
- Modify: `swift/Sources/TomKitUI/DueView.swift`

**Interfaces:**
- Produces: `DueStop.catchUp(Int64)` and `DueStop.dismissDue(Int64)`.

- [ ] **Step 1: Extend `DueStop`.**

- [ ] **Step 2: Expand `walkStops`**

For each entry append `.row(id)`, `.catchUp(id)`, `.dismissDue(id)` in that order.

- [ ] **Step 3: Wire `activate` and `stopIdentifier`**

Guard catch-up/dismiss against entries still present, then call `catchUp(entry)` or `dismissDue(entry)`.

### Task 4: UI tests

**Files:**
- Modify: `app/macos/RunnerUITests/DueListTests.swift`

- [ ] **Step 1: Catch Up test**

Launch Alice weekly anchored 20 days ago. Wait `due-1`, focus `catch-up-1`, activate, assert `summary` appears and title text is `1:1 with Alice`.

- [ ] **Step 2: Dismiss test**

Launch Alice weekly anchored 6 days ago. Wait `due-1`, focus `dismiss-due-1`, activate, assert `due-1` gone and heading `Due for a 1:1` with empty-state text.

### Task 5: Verify and document

**Files:**
- Modify: `DESIGN.md` if Due section lacks skip description; otherwise no doc change.

- [ ] **Step 1:** Run `cargo test --workspace`.
- [ ] **Step 2:** Run `cargo build -p tom-bridge`.
- [ ] **Step 3:** Run `swift test` from `swift/`.
- [ ] **Step 4:** Report XCUITest not run unless a safe run is performed.
