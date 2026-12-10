# Menu-bar residency implementation plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The process outlives the window — closing TOM (or ⌘Q) keeps the app alive in the menu bar, the status item anchors it (Open TOM, Schedule new 1:1, Start at Login, Quit TOM), and the 1:1 notifications keep ringing with no window anywhere.

**Architecture:** Three TomKit seams, then the shell. The notifier's ledger gets seeded from the system's pending requests before its first diff, so a relaunch's first pass cancels what a previous life armed. `TomCommand` gains `schedule1on1`, which `AppModel` answers by selecting Calendar and raising a one-shot request `CalendarView` consumes into its existing add-event sheet. A `LaunchAtLogin` seam wraps `SMAppService.mainApp` the way `NotificationArming` wraps the notification center. The shell adds a `MenuBarExtra` scene and an `NSApplicationDelegateAdaptor` whose `applicationShouldTerminate` rebinds ⌘Q to window close; the status menu's Quit TOM is the one terminator.

**Tech Stack:** Swift 6 (strict concurrency), SwiftUI scenes (`MenuBarExtra`, `Window`, `Settings`), UserNotifications, ServiceManagement (`SMAppService`), XCTest, XCUITest.

**Spec:** `superpowers/specs/2026-12-09-menu-bar-residency-design.md`

## Global Constraints

- Swift-only: no Rust, schema, wire, or fixture changes.
- macOS 26 floor; zero new dependencies — `UserNotifications` is already imported, `ServiceManagement` is system.
- `startSchedule()` stays out of views; the `MenuBarExtra` scene is shell, like the Window and Settings scenes.
- One command declaration behind the menus: the status menu's window-action leaf rides `TomCommand` and the router like every menu leaf; the shell-only items (Open TOM, Start at Login, Quit TOM) are the shell's.
- Swift 6 strict concurrency: the new seams are `Sendable` like `NotificationArming`; the production implementations carry the same `supported`-style guards the notification center needed (the xctest host is a bare process where system services trap).
- UI tests drive typed keys, default-action buttons, and menu leaves — no synthesized mouse reaches window contents; whatever the status item cannot witness, unit tests and hand checks carry.
- Byte-tested sentences wherever a sentence exists; the toggle's checkmark and the NSLog failure path carry the rest.
- Commits: `area: lowercase sentence`, on main as the work completes; DESIGN.md is updated in the same work — "write it down".
- `Runner` stays `TomApp.swift` only: the delegate and the status-menu view live in that file as private types, like `TomCommands`.

## Review Focus

The five input classes or failure modes the spec implies but no task's tests
exercise that are most likely to bite a person using this software:

- **⌘Q with a window open closes it and the app lives; ⌘Q with no window
  open terminates.** The rule a person meets every day. Pinned by task 4's
  runner witness and task 5's hand check.
- **Schedule new 1:1 from another section navigates first, then presents the
  sheet for today; from Calendar it presents directly.** Pinned by task 2's
  handler tests and task 4's UI witness.
- **A ghost armed in a previous life of the app (an event deleted while quit)
  is cancelled by the relaunch's first diff, never rung.** Pinned by task 1's
  seed test.
- **The XCUITest runner's terminate under the intercept must not hang the
  suite**; the hooks-enabled allowance is the branch when it does. Pinned by
  task 4's witness step.
- **Open TOM with the window open but unfocused focuses it without a second
  window; from closed it reopens.** Pinned by task 4's witness step.

---

### Task 1: The notifier's ledger seed

The system keeps and delivers local notifications after a full termination
(Apple: "If the delivery of the notification occurs when your app isn't
running or in the background, the system interacts with the user for you") —
the ledger's claim that pending requests die with the process is wrong on
delivery. A relaunch therefore inherits requests its fresh ledger does not
know: an event deleted or moved while the app was quit leaves a ghost no diff
ever cancels, because the cancel loop walks the ledger. Seed the ledger from
the center before the first diff.

**Files:**
- Modify: `swift/Sources/TomKit/OneOnOneNotifier.swift` (the protocol, `SystemNotificationArming`, `start()`, the wrong comment)
- Test: `swift/Tests/TomKitTests/OneOnOneNotifierTests.swift` (`FakeArming` + the new test)

**Interfaces:**
- Consumes: the existing `NotificationArming` protocol (`arm`/`cancel`/`pendingIdentifiers`) and `OneOnOneNotifier.refresh()`'s diff.
- Produces: `NotificationArming.seedLedger(completion: @escaping @Sendable () -> Void)` — merges the center's `tom.`-namespace pending identifiers into the arming's ledger, then calls `completion`. `OneOnOneNotifier.start()` becomes: request permission → `arming.seedLedger { first diff }` → arm the tick as today.

- [ ] **Step 1: Write the failing test**

`FakeArming` gains `let seededIDs: Set<String>` (init param, default `[]`),
an arm-count record (`armCounts: [String: Int]`, incremented in `arm`), and
a `seedLedger(completion:)` that inserts a dummy `Armed` entry for each
seeded id (the diff reads keys, never specs) and calls `completion`
synchronously — the fake's ledger behaves like a relaunched system's.

```swift
func testSeedCancelsGhostsFromAPreviousLife() throws {
    // A previous life armed both: the ghost (its event deleted since) and
    // the live one. The seed puts them in the ledger; the first diff in
    // start() cancels the ghost and leaves the live one untouched —
    // already pending, so the diff never re-arms it.
    let liveID = "tom.evt-<the seeded event's id>"
    let arming = FakeArming(seededIDs: ["tom.ghost", liveID])
    // Harness per the file's existing shape: a service with one event at
    // `liveID`, starting in the future (the `localDay(_:)` anchor style).
    let notifier = OneOnOneNotifier(service: service, arming: arming,
                                     scheduler: RecordingScheduler(), now: ...)
    notifier.start()
    XCTAssert(arming.cancelledNow == ["tom.ghost"])
    XCTAssert(arming.pendingIdentifiers().contains(liveID))
    XCTAssert(arming.armCounts[liveID] == nil)   // never armed this life
}
```

Exact assertions: the ghost is cancelled; the live id stays pending; the
live id carries no arm this life (the diff arms a pending identifier never).

- [ ] **Step 2: Run the test to verify it fails**

Run: `cd swift && swift test --filter OneOnOneNotifierTests`
Expected: compile failure — `seedLedger` is not on the protocol or the fake.

- [ ] **Step 3: Implement the seed**

In `OneOnOneNotifier.swift`:

1. Add to the `NotificationArming` protocol, with the house doc-comment
   register:

```swift
/// Merges the system's pending `tom.`-namespace identifiers into the
/// arming's ledger — the seed that lets a relaunch's first diff judge
/// requests a previous life armed — then calls `completion`. The ask is
/// completion-delivered like the center's own; the fake calls it at once.
func seedLedger(completion: @escaping @Sendable () -> Void)
```

2. `SystemNotificationArming.seedLedger`: `guard Self.supported else {
   completion(); return }`; otherwise
   `UNUserNotificationCenter.current().getPendingNotificationRequests` →
   filter `hasPrefix("tom.")` → `lock.withLock { pending.formUnion(ids) }` →
   `completion()`.

3. Reshape `start()`:

```swift
public func start() {
    SystemNotificationArming.requestAuthorization()
    arming.seedLedger { [weak self] in
        Task { @MainActor in self?.refresh() }
    }
    _ = scheduler.schedule(interval: Self.tick, repeats: true) { ... } // unchanged
}
```

4. Correct the wrong comment: pending requests do not die with the process —
   the *ledger* resets at launch while the system keeps and delivers them.

- [ ] **Step 4: Run the test to verify it passes**

Run: `cd swift && swift test --filter OneOnOneNotifierTests`
Expected: PASS, the pre-existing diff tests included.

- [ ] **Step 5: Commit**

```bash
git add swift/Sources/TomKit/OneOnOneNotifier.swift swift/Tests/TomKitTests/OneOnOneNotifierTests.swift
git commit -m "notifier: the relaunch's first pass seeds the ledger — a ghost a previous life armed is cancelled, not rung"
```

---

### Task 2: `schedule1on1` — the declaration, the handler, and the calendar's door

**Files:**
- Modify: `swift/Sources/TomKit/CommandRouter.swift` (the `TomCommand` case and its exhaustive switches)
- Modify: `swift/Sources/TomKit/AppModel.swift` (the request + the two methods)
- Modify: `swift/Sources/TomKitUI/CalendarView.swift` (the consume doors)
- Test: `swift/Tests/TomKitTests/CommandRouterTests.swift`, `swift/Tests/TomKitTests/AppModelTests.swift`

**Interfaces:**
- Consumes: the existing `TomCommand` declaration shape (exhaustive `label`/`tooltip`/`key` switches, `shift`, `chord`), `AppModel.selection`, `CalendarView`'s `@State private var sheet: Sheet?` with `case add(day: Date)`, and `AddEventSheet(model:day:people:created:)`.
- Produces: `TomCommand.schedule1on1` — label `"Schedule new 1:1"`, tooltip `"Put a 1:1 on the calendar"`, `key` nil (the keyless-command precedent: undo goes without a modifier, and so does this). `AppModel.scheduleNew1on1()` (@MainActor): `selection = .calendar`, then `addEventRequest = Date()`. `AppModel.addEventRequest: Date?` (`public private(set)`, observable). `AppModel.consumeAddEventRequest() -> Date?` (reads and clears).

- [ ] **Step 1: Write the failing declaration test**

In `CommandRouterTests.swift`, mirror the file's existing declaration pins
(the label/chord/disjointness tests). New test `testSchedule1on1Declaration`
(or the file's naming style): `TomCommand.schedule1on1.label == "Schedule
new 1:1"`, `.key == nil`, `.chord == nil`, and the case is in
`allCases` with a non-empty tooltip.

- [ ] **Step 2: Write the failing handler tests**

In `AppModelTests.swift`, the file's existing model-harness shape:

- `testScheduleNew1on1SelectsCalendarAndRaisesRequest`: from any section,
  `model.scheduleNew1on1()` → `model.selection == .calendar` and
  `model.addEventRequest != nil`.
- `testConsumeAddEventRequestClears`: `consumeAddEventRequest()` returns the
  raised day and a second call returns nil.

- [ ] **Step 3: Run both to verify they fail**

Run: `cd swift && swift test --filter "CommandRouterTests|AppModelTests"`
Expected: compile failure — the case and the methods do not exist.

- [ ] **Step 4: Implement the command**

`CommandRouter.swift`: add `case schedule1on1` to the enum (after
`refreshFeeds` — menu order is declaration order, and this is the newest
door); `label` → `"Schedule new 1:1"`; `tooltip` → `"Put a 1:1 on the
calendar"`; `key` → `nil`. `shift` and `chord` need no change (a keyless
command's chord is nil by construction).

- [ ] **Step 5: Implement the handler**

`AppModel.swift`, beside `openFeedsSettings` (the model-handler precedent):

```swift
/// The one-shot request behind "Schedule new 1:1": the day the calendar
/// should present its add-event sheet for. A trigger, not state — the
/// view consumes it (see `consumeAddEventRequest`), so a request raised
/// while the calendar is up presents at once and one raised from another
/// section presents when the calendar appears.
public private(set) var addEventRequest: Date?

public func scheduleNew1on1() {
    selection = .calendar
    addEventRequest = Date()
}

/// Takes the request if one stands. The view's door: called from
/// `CalendarView`'s appear and change handlers, and only there.
public func consumeAddEventRequest() -> Date? {
    let raised = addEventRequest
    addEventRequest = nil
    return raised
}
```

- [ ] **Step 6: Implement the calendar's consume doors**

`CalendarView.swift`, beside the existing `.onAppear { reload() }`:

```swift
.onAppear {
    // A request raised from another section arrives here: the destination
    // view is fresh, and a change the view was not on screen for is one
    // onChange never saw.
    if let day = model.consumeAddEventRequest() { sheet = .add(day: day) }
}
.onChange(of: model.addEventRequest) {
    // The same door for the case it can see: the request raised while the
    // calendar is already up. Consuming clears it, so the second firing
    // (the clear) finds nothing.
    if let day = model.consumeAddEventRequest() { sheet = .add(day: day) }
}
```

(The existing `.onAppear { reload() }` stays — the new handler joins it, it
does not replace it.)

- [ ] **Step 7: Run the tests to verify they pass**

Run: `cd swift && swift test`
Expected: PASS — the declaration and handler tests green, the pre-existing
suite unchanged.

- [ ] **Step 8: Commit**

```bash
git add swift/Sources/TomKit/CommandRouter.swift swift/Sources/TomKit/AppModel.swift swift/Sources/TomKitUI/CalendarView.swift swift/Tests/TomKitTests/CommandRouterTests.swift swift/Tests/TomKitTests/AppModelTests.swift
git commit -m "commands: schedule new 1:1 — the declaration, the handler, and the calendar's door"
```

---

### Task 3: The `LaunchAtLogin` seam

**Files:**
- Create: `swift/Sources/TomKit/LaunchAtLogin.swift`
- Modify: `swift/Sources/TomKit/AppModel.swift` (the init seam + the public let)
- Test: `swift/Tests/TomKitTests/LaunchAtLoginTests.swift` (new)

**Interfaces:**
- Consumes: `ServiceManagement`'s `SMAppService.mainApp` (`status` — `.notFound`/`.enabled`/`.requiresApproval`; `register()`/`unregister()`, both throwing); the `NotificationArming` `supported`-guard precedent (the bundle-path tell).
- Produces: `protocol LaunchAtLogin: Sendable { var isEnabled: Bool { get }; func setEnabled(_ enabled: Bool) throws }`; `SystemLaunchAtLogin: LaunchAtLogin` (`isEnabled` is `SMAppService.mainApp.status == .enabled`; `setEnabled` registers or unregisters; inert outside an app); `AppModel.launchAtLogin: any LaunchAtLogin` — an init seam parameter defaulting to `SystemLaunchAtLogin()`, beside `notifierArming`.

- [ ] **Step 1: Write the failing tests**

`LaunchAtLoginTests.swift`:

- `testSystemSeamIsInertOutsideTheApp`: the xctest host is not a `.app` —
  `SystemLaunchAtLogin().isEnabled == false` and
  `try SystemLaunchAtLogin().setEnabled(true)` does not throw. (The guard's
  contract; the production behavior is the signed build's hand check.)
- `testAppModelOwnsTheLaunchAtLoginSeam`: a fake injected at init is the
  seam the model exposes — `model.launchAtLogin === fake` (identity, or the
  file's existing injection-assertion style). The fake records `setEnabled`
  calls and scripts its status, pinning the shape the status menu's toggle
  rides.

- [ ] **Step 2: Run the tests to verify they fail**

Run: `cd swift && swift test --filter LaunchAtLoginTests`
Expected: compile failure — the protocol and the seam do not exist.

- [ ] **Step 3: Implement the seam**

`LaunchAtLogin.swift`:

```swift
import Foundation
import ServiceManagement

/// Who can put TOM on the login clock and read whether it stands there.
/// The seam's job is the same `NotificationArming`'s: a test cannot move
/// the system's login items, but it can record its own.
public protocol LaunchAtLogin: Sendable {
    var isEnabled: Bool { get }
    func setEnabled(_ enabled: Bool) throws
}

/// The production implementation: `SMAppService.mainApp`, sandbox-safe
/// (the release profile keeps the sandbox), macOS 13+. The login item
/// points at the bundle the app runs from — a dev build registered from
/// DerivedData is the honest behavior, not a bug to fix.
public final class SystemLaunchAtLogin: LaunchAtLogin, @unchecked Sendable {
    // The same tell the notification center needed: the xctest host's main
    // bundle is a tool directory. Witness what SMAppService does there
    // before trusting the guard's shape (the spec's builder item).
    private static let supported = Bundle.main.bundlePath.hasSuffix(".app")

    public init() {}

    public var isEnabled: Bool {
        guard Self.supported else { return false }
        return SMAppService.mainApp.status == .enabled
    }

    public func setEnabled(_ enabled: Bool) throws {
        guard Self.supported else { return }
        if enabled { try SMAppService.mainApp.register() }
        else { try SMAppService.mainApp.unregister() }
    }
}
```

Witness step (inside this step): in the xctest host, evaluate
`SMAppService.mainApp.status` — if it traps, the `supported` guard is load-
bearing (keep it); if it answers `.notFound`, the guard still stands (it is
the notification center's precedent and costs nothing). Record which in the
commit message or the task report.

`AppModel.swift`: add the init parameter
`launchAtLogin: any LaunchAtLogin = SystemLaunchAtLogin()` after
`notifierArming`, store it as `public let launchAtLogin: any LaunchAtLogin`,
with the house's construction-arms-nothing comment discipline.

- [ ] **Step 4: Run the tests to verify they pass**

Run: `cd swift && swift test --filter LaunchAtLoginTests`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add swift/Sources/TomKit/LaunchAtLogin.swift swift/Sources/TomKit/AppModel.swift swift/Tests/TomKitTests/LaunchAtLoginTests.swift
git commit -m "seam: start at login over SMAppService, inert outside the app"
```

---

### Task 4: The shell — the status item, the two Quits, start at login

**Files:**
- Modify: `app/macos/Runner/TomApp.swift` (the `MenuBarExtra` scene, the private `TomStatusMenu` view, the private `TomAppDelegate`, the `@NSApplicationDelegateAdaptor`, the floor claim, the File-menu leaf)
- Test: `app/macos/RunnerUITests/` — the witness steps below decide what the suite can carry; a new `ResidencyTests.swift` or an extension of `ShellTests`/`CommandsFlowTests`, the witness's call

**Interfaces:**
- Consumes: `.schedule1on1` through `model.router.invoke` (task 2); `model.launchAtLogin` (task 3); `openWindow(id: "tom-main")`; the shell's existing AppKit window-reading pattern (the debug "Take Key Window" handler: find by scene-id prefix `tom-main`, Settings by `com_apple_SwiftUI_Settings`).
- Produces: the shell's residency shape — nothing downstream.

- [ ] **Step 1: Wire the command into the shell**

In `TomApp.swift`'s floor claim (the `.calendarFeeds` precedent):
`.schedule1on1: { model.scheduleNew1on1() }`. In `TomCommands`' File group
(`CommandGroup(after: .newItem)`), add `commandButton(.schedule1on1)`
directly after `commandButton(.addPerson)` — the File group's "make" actions
sit together; the helper carries the label, tooltip, and keylessness from
the declaration. Build (`xcodebuild ... build`) to check compile.

- [ ] **Step 2: Write the terminate intercept**

In `TomApp.swift`, a private `TomAppDelegate: NSObject, NSApplicationDelegate`
(the file keeps `Runner = TomApp.swift only`; `TomCommands` is the precedent):

```swift
/// The quit model's AppKit half. ⌘Q (and the app menu's Quit item) close
/// the open windows and keep the process; the status menu's Quit TOM sets
/// `allowTerminate` first, and only that terminate goes through. With no
/// window open, ⌘Q terminates — the app is already "quit to the menu bar",
/// so ⌘Q means get out.
private final class TomAppDelegate: NSObject, NSApplicationDelegate {
    var allowTerminate = false

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !allowTerminate else { return .terminateNow }
        let main = NSApp.windows.first {
            $0.isVisible && $0.identifier?.rawValue.hasPrefix("tom-main") == true
        }
        let settings = NSApp.windows.first {
            $0.isVisible
                && $0.identifier?.rawValue.hasPrefix("com_apple_SwiftUI_Settings") == true
        }
        var closedAny = false
        if let main { main.close(); closedAny = true }
        if let settings { settings.close(); closedAny = true }
        return closedAny ? .terminateCancel : .terminateNow
    }
}
```

Attach it: `@NSApplicationDelegateAdaptor(TomAppDelegate.self) private var appDelegate`
on `TomApp`. The status menu reaches the flag through
`NSApp.delegate as? TomAppDelegate`.

Tolerated experiment (the spec's builder item, not the design): try
retitling the app menu's Quit item through `NSApp.mainMenu` so the label
says what the action does ("Close Window" or similar); witness whether the
title sticks and whether SwiftUI's menu rebuild reverts it. The design does
not depend on the outcome either way.

- [ ] **Step 3: Write the status item**

A private `TomStatusMenu: View` in `TomApp.swift` (the MenuBarExtra content
needs an environment host for `openWindow`; the closure is a ViewBuilder).
It takes `model: AppModel?` — the `TomCommands` precedent: a nil model means
the launch never opened its database, and the items are present and do
nothing, the honest shape for a shell already broken in a way the log says
out loud:

- **Open TOM** — `openWindow(id: "tom-main")` (via
  `@Environment(\.openWindow)`) plus `NSApp.activate(ignoringOtherApps:
  true)`. The fallback when `openWindow` does not focus a live window: the
  "Take Key Window" pattern — find the window by its scene-id prefix,
  `makeKeyAndOrderFront(nil)`.
- **Schedule new 1:1** — the `TomCommands.fire(_:)` shape:
  `guard let model else { return }; Task { await model.router.invoke(.schedule1on1) }`.
- **Start at Login** — `Toggle("Start at Login", isOn: ...)`: the binding
  reads `model.launchAtLogin.isEnabled`; the set does
  `do { try model.launchAtLogin.setEnabled(on) } catch { NSLog(...) }` —
  the checkmark is the truth, not a promise, and a failed flip re-reads on
  the next open. Witness the `Toggle`'s rendering under
  `.menuBarExtraStyle(.menu)`; the fallback is a `Button` whose label draws
  the checkmark state itself.
- Divider, then **Quit TOM** —
  `(NSApp.delegate as? TomAppDelegate)?.allowTerminate = true;
  NSApp.terminate(nil)`.

The scene, in `TomApp`'s `body` beside the Window and Settings scenes:

```swift
MenuBarExtra("TOM", systemImage: "person.2") {
    TomStatusMenu(model: model)
}
.menuBarExtraStyle(.menu)
```

(The SF Symbol is the initial label — zero new assets; a template version of
the duet mark is follow-up if Paul wants the brand in the menu bar.)

- [ ] **Step 4: Witness the runner under the intercept**

Run one UI class: `xcodebuild -project app/macos/Runner.xcodeproj -scheme
Runner -destination 'platform=macOS' test -only-testing:RunnerUITests/ShellTests`
(with the `DEVELOPER_DIR` prefix the repo uses). The question: does the
runner's between-test terminate hang when `applicationShouldTerminate`
cancels it?

- Branch A — no hang: keep the intercept as written.
- Branch B — hang: allow termination while the test hooks are enabled
  (`#if DEBUG` + `TestHooks.enabled`, the hooks' existing rule), and the
  ⌘Q-residency witness rides task 5's hand-check list instead of the suite.

Record the branch in the task report.

- [ ] **Step 5: Witness reopen and focus**

Hand-witness on a running debug build (the machine's mouse never synthesized
into window contents, but these are shell-level moves):

- Dock-click with no window open: does SwiftUI reopen the `Window` scene on
  its own? If not, the fallback is `applicationShouldHandleReopen` → the
  same window-reading pattern as Open TOM.
- Open TOM from the status menu with the window open but unfocused: focus,
  no second window.
- Open TOM with the window closed: it reopens.

- [ ] **Step 6: Witness what the suite can reach**

Try to reach the MenuBarExtra's menu from `XCUIApplication` (the system menu
bar's right side has never been driven on this machine). If reachable, a flow
test witnesses: Open TOM from a closed window; Schedule new 1:1 presenting
the add-event sheet (the sheet's `TomIdentifiers` — `eventPerson`,
`eventDate`, `addEventSave` — are the witnesses), saved or cancelled. If not
reachable, report it: the seam unit tests (tasks 2–3) carry the logic and
the shell rides task 5's hand checks. Do not over-promise the suite.

- [ ] **Step 7: Commit**

```bash
git add app/macos/Runner/TomApp.swift app/macos/RunnerUITests/
git commit -m "shell: TOM lives in the menu bar — the status item, the two Quits, start at login"
```

---

### Task 5: Write it down, run the whole loop, hand to Paul's eyes

**Files:**
- Modify: `DESIGN.md` (the residency section; the alerts section's sentence)
- Modify: `README.md` (the user-facing face)
- Modify: `CLAUDE.md` (the file lists)
- Modify: `.operator/index/index.md` (the new and changed files)

- [ ] **Step 1: DESIGN.md**

A new section beside "1:1-time alerts" (the house register — the *why*, in
deliberate detail): the process outlives the window; closing the window (or
⌘Q) keeps the menu-bar item, the Dock icon, the schedule, and the notifier
alive; the two Quits and why ⌘Q stops terminating (the status menu's Quit
TOM is the one terminator, plainly named); the status menu's four items;
start at login over `SMAppService.mainApp` (sandbox-safe, no plist key); the
ledger seed (the system keeps and delivers armed requests after a full
termination; the relaunch's first diff judges them, so a ghost is cancelled
and a live one is never re-armed); the ⌘Q seam — no app-terminator
`CommandGroupPlacement` exists on macOS 26, so the intercept is an
`NSApplicationDelegateAdaptor`, and the app menu's Quit item keeps its label
while its action closes the window.

Re-aim the alerts section's sentence: "The app must be running for a 1:1 to
ring" becomes the truth that matters — the *process* must have run, and now
it almost always lives; armed requests ring even after a full Quit.

- [ ] **Step 2: README.md**

The user-facing face, plain prose: TOM keeps ringing with the window closed;
the status menu (Open TOM, Schedule new 1:1, Start at Login, Quit TOM);
closing the window or ⌘Q closes the window, the status menu's Quit TOM
quits; Start at Login puts TOM on the login clock. Match the README's
existing register.

- [ ] **Step 3: CLAUDE.md and the operator index**

CLAUDE.md: the TomKit file list gains `LaunchAtLogin.swift`; the shell's
note gains the MenuBarExtra scene, the status-menu view, and the terminate
intercept (all inside `TomApp.swift` — "Runner = TomApp.swift only" still
holds); the command list gains `schedule1on1`.
`.operator/index/index.md`: the new file, the changed files, and this spec
and plan under `superpowers/`.

- [ ] **Step 4: Run the whole loop**

```sh
cargo test --workspace
cargo build -p tom-bridge
(cd swift && swift test)          # the full native suite
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild \
  -project app/macos/Runner.xcodeproj -scheme Runner \
  -configuration Debug -derivedDataPath app/build/macos build
```

Plus the UI classes the witness steps touched (`-only-testing:`), reported
with exact commands and exit statuses.

- [ ] **Step 5: The hand-check list (Paul's eyes, on a running build)**

- Close the window → the app lives, the status item remains, a 1:1
  notification still fires (arm one near-term, close, wait).
- ⌘Q with a window open → the window closes, the app lives; ⌘Q again with no
  window → it terminates.
- Open TOM from the status menu — open window (focus) and closed window
  (reopen).
- Schedule new 1:1 from another section → the calendar comes up and the
  add-event sheet is open for today; save one.
- Start at Login → the checkmark sticks across a relaunch.
- Quit TOM → it terminates; relaunch → no ghost banner for an event deleted
  while quit.
- Signed release build: Start at Login under the sandbox.

- [ ] **Step 6: The final gate**

Dispatch paladin for a read-only security/risk review of the settled scope
(the orchestrator's final gate), then report completion with what was run
and what rode as hand checks.

- [ ] **Step 7: Commit**

```bash
git add DESIGN.md README.md CLAUDE.md .operator/index/index.md
git commit -m "docs: the residency section, the README's face, and the file lists"
```

## Non-Goals

- No pure menu-bar mode (no `LSUIElement`; the Dock icon stays).
- No notification actions, categories, or attachments — banner plus the
  default sound, exactly as today.
- No change to the notifier's window (seven days), tick (sixty seconds), or
  diff mechanics; the ledger seed is the only change it gets.
- No new windows; the Settings scene is untouched.
- No dynamic status-menu content; the menu is the four items named above.
- No template menu-bar icon in this work — the SF Symbol ships, the duet-mark
  template is follow-up (built 2026-12-10 — see the duet spec's menu-bar
  variant).
- No keyboard chord for `schedule1on1` — keyless by decision, the undo
  precedent.
