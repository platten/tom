# Menu-bar residency: TOM lives in the status bar, and the 1:1 keeps ringing

Date: 2026-12-09
Status: drafted — approach and three decisions approved by Paul 2026-12-09
("Follow your picked recommendations. Also provide the option in menubar to
start on boot."); builder check pending; the implementation plan follows.

## Intent

Paul: "I would like to be notified when a 1:1 is due to start." The notifier
already rings — `OneOnOneNotifier` arms a banner-plus-sound notification at
every event's exact start instant (DESIGN.md, "1:1-time alerts") — but it
rings only while the process lives, and today the app's life is bound to its
window's life: ⌘Q ends the process, and with it the tick that arms, the
feed schedule, and every pending alert the app itself put on the clock.

Paul's answer: TOM should stay in the background. "Tom could quit to the
status bar. The drop down on the task bar could also have: Open TOM, Schedule
new 1:1 and Quit. This way the notifications could fire even if the
application is not running in the dock. Closing the TOM window (or File Quit)
would quit the main window but not the menubar item, and notifications could
continue to work." Later: the menu also carries a **start on boot** option.

The feature is therefore a residency change, not a notification change: the
process outlives the window, the status item is the app's anchor, and the
existing notifier rides the process it already needs.

## Decisions (Paul, 2026-12-09)

1. **The Dock icon stays.** Standard app — no `LSUIElement`, no accessory
   activation policy. "Not running in the dock" means "no window open", which
   is exactly the state where the notifications keep firing. The Dock icon is
   the reopen handle; the status item is the always-visible anchor.
2. **Two Quits, plainly labeled.** The status-menu item reads **Quit TOM**
   and is the one true terminator. Closing the window — the red button,
   ⌘W, or ⌘Q — closes the main window only; the app lives in the menu bar
   and the Dock. ⌘Q stops terminating, which is the deliberate break from
   Mac habit: the terminator moves to the status menu, where it is named.
3. **Schedule new 1:1 reuses the existing sheet.** The status-menu item
   brings the main window forward, selects Calendar, and presents the same
   `AddEventSheet` a day click opens, seeded with today — the person picker,
   the cadence seeding, and the save rules all ride `CalendarView`'s existing
   ownership. No standalone quick-add sheet.
4. **Start at Login** is a checkmark toggle in the status menu, over
   `SMAppService.mainApp`.

## Goals

- Closing the main window (or ⌘Q) keeps the process, the menu-bar item, the
  Dock icon, the feed schedule, and the notifier's tick alive; armed 1:1
  notifications keep firing with no window anywhere.
- A `MenuBarExtra` status item whose menu holds: **Open TOM**, **Schedule new
  1:1**, **Start at Login** (checkmark), a separator, **Quit TOM**.
- **Open TOM** opens or focuses the main window from any state — closed
  window, app alive, window key or not.
- **Schedule new 1:1** opens the window, selects Calendar, and presents the
  add-event sheet for today through the one command declaration.
- **Start at Login** registers/unregisters the app as a login item and shows
  the truth (`SMAppService.mainApp.status`).
- The notifier's ledger agrees with the system across a full termination: a
  request armed in an earlier life of the app is never a ghost, and a live
  one is never re-armed.
- User-visible behavior pinned by tests where the harness can reach it; the
  rest witnessed by hand on a running build.
- DESIGN.md, README.md, CLAUDE.md, and the operator index updated in the same
  work.

## Non-goals

- No pure menu-bar mode (no `LSUIElement`; the Dock icon stays).
- No notification actions, categories, or attachments — banner plus the
  default sound, exactly as today.
- No change to the notifier's window (seven days), tick (sixty seconds), or
  diff mechanics; the ledger seed is the only change it gets.
- No new windows; the Settings scene is untouched.
- No background arming before the app has ever run — the tick still arms, it
  just no longer dies with the window.
- No dynamic status-menu content (next 1:1, due counts); the menu is the
  four items named above.
- No template menu-bar icon in this work: the label ships as an SF Symbol;
  a duet-mark template asset was the named follow-up — built 2026-12-10, see
  the duet spec's menu-bar variant.

## Constraints (house rules this rides)

- Swift-only: no Rust, schema, wire, or fixture changes.
- macOS 26 floor; zero new dependencies — `UserNotifications` is already
  imported, `ServiceManagement` is system.
- `startSchedule()` stays out of views; the shell's launch rule is unchanged.
  The MenuBarExtra scene is shell, like the Window scene.
- One command declaration behind the menus: a status-menu item that fires a
  window action rides `TomCommand` and the router like every menu leaf does.
  The shell-only items (Open TOM, Start at Login, Quit TOM) are the shell's.
- Swift 6 strict concurrency: the new seams are `Sendable` like
  `NotificationArming` and `FeedScheduling`; the production implementations
  carry the same `supported`-style guards the notification center needed (the
  xctest host is a bare process where system services trap).
- UI tests drive typed keys, default-action buttons, and menu leaves — no
  synthesized mouse reaches window contents; whatever the status item cannot
  witness, unit tests and hand checks carry.
- Byte-tested sentences wherever a sentence exists; the toggle's checkmark
  and the NSLog failure path carry the rest.
- Commits: `area: lowercase sentence`, on main as the work completes;
  DESIGN.md is updated in the same work — "write it down".

## Approaches considered

### Residency

- **Pure menu-bar app (`LSUIElement`, no Dock icon)** — rejected: the Dock
  icon is the reopen handle and the icon duet's home; accessory apps need
  deliberate `NSApp.activate` handling to bring a window forward reliably,
  and the app menu only paints while a window is key. More machinery for
  less.
- **Keep the window's life and the process's life as they are** — rejected:
  that is today's behavior, and today's behavior is the complaint. ⌘Q ends
  everything.
- **Window close keeps the process; ⌘Q rebinds to window close; the status
  menu owns the terminator (chosen)** — the standard Mac shape with the one
  deliberate twist Paul named: ⌘Q closes, the status menu quits.

### The ⌘Q rebind seam

- **`CommandGroup(replacing:)` on an app-terminator placement** — rejected
  by the SDK: `CommandGroupPlacement` vends `appInfo`, `appSettings`,
  `appVisibility` — there is no terminator placement on macOS 26 (verified
  against the SDK's swiftinterface, 2026-12-09).
- **`NSApplicationDelegateAdaptor` intercept (chosen)** —
  `applicationShouldTerminate` cancels the terminate and closes the open
  windows; the status menu's Quit TOM sets a flag first so its terminate is
  allowed through. The rule: ⌘Q closes every open window and stays if at
  least one was open; with no window open, ⌘Q terminates (the app is already
  "quit to the menu bar", so ⌘Q means get out).
- **Menu surgery on `NSApp.mainMenu`** — rejected as the primary seam:
  SwiftUI owns the app menu and may rebuild it; the intercept is one
  documented AppKit hook. The item's label ("Quit TOM" while it closes the
  window) is the known cost — retitling through the menu is a tolerated
  experiment, not the design.

### Open TOM / reopen

- **`openWindow(id: "tom-main")` + `NSApp.activate`** — the SwiftUI way; on
  an existing `Window` scene it should focus the live window. Witness in the
  spike; the fallback is the AppKit pattern the shell already carries
  (find the window by its scene id, `makeKeyAndOrderFront` — the debug
  focus walk's "Take Key Window" move).
- **Dock-click reopen** — SwiftUI's `Window` scene is expected to reopen on
  dock click while the process lives; the spike witnesses it, and the
  fallback is `applicationShouldHandleReopen` → `openWindow`.

### Start at Login

- **`SMAppService.mainApp`** — register/unregister, status-read for the
  checkmark; works sandboxed (the release profile keeps the sandbox), macOS
  13+. No `Info.plist` key; the login item is written by the service.
- **`SMLoginItemSetEnabled`** — rejected: the helper-app era API; `mainApp`
  is the whole answer for this app.

### The notifier ledger across termination

- Apple's docs: "If the delivery of the notification occurs when your app
  isn't running or in the background, the system interacts with the user for
  you" — local notifications survive full termination and still ring. The
  code comment in `OneOnOneNotifier` claiming pending requests die with the
  process is wrong on delivery (it stays true of the *ledger*, which resets
  at launch).
- Consequence of surviving requests: after a full Quit and relaunch, the
  system may hold requests the fresh ledger does not know — an event deleted
  or moved while TOM was quit (feed re-sync at launch removes feed events)
  leaves a ghost that no diff ever cancels, because the cancel loop walks
  the ledger.
- **Seed, don't query on demand (chosen)** — at launch, seed the ledger from
  `getPendingNotificationRequests` (completion-based, so async) before the
  first diff runs; the first refresh then cancels ghosts and re-arms the
  desired set through the existing diff. Querying the center per pass is
  rejected: the ask is completion-based and the tick is synchronous by design.

## Design

### 1. The status item — `app/macos/Runner/TomApp.swift`

- A `MenuBarExtra("TOM", systemImage: "person.2")` scene with
  `.menuBarExtraStyle(.menu)`, added to `TomApp`'s scenes beside the `Window`
  and `Settings` scenes. The SF Symbol is the initial label — zero new
  assets, reads at menu-bar size; a template version of the duet mark is
  follow-up work if Paul wants the brand in the menu bar.
- The menu, top to bottom:
  - **Open TOM** — `openWindow(id: "tom-main")` plus `NSApp.activate`;
    focuses the live window when one is open, reopens when none is.
  - **Schedule new 1:1** — fires `.schedule1on1` through
    `model.router` exactly as `TomCommands` fires every command leaf (the
    same `fire(_:)` shape: a menu action starts the router's task).
  - **Start at Login** — a checkmark over the `LaunchAtLogin` seam's status;
    the tap flips it (register/unregister). A failed flip logs and the
    checkmark re-reads on the next open — the checkmark is the truth, not a
    promise.
  - Divider.
  - **Quit TOM** — sets the terminate flag, then `NSApp.terminate`.
- The status item is always present, window open or not.

### 2. The quit model — `TomApp.swift` + a shell delegate

- An `NSApplicationDelegateAdaptor` carries the terminate intercept:
  - `applicationShouldTerminate` — when the flag is not set (⌘Q, the app
    menu's Quit): close every open app window (the main window by its scene
    id, the Settings window by the system's own identifier — the pattern the
    "Take Key Window" handler already reads); cancel the terminate when at
    least one window was open, allow it when none was.
  - When the flag is set (the status menu's Quit TOM): allow.
- The app menu's Quit item keeps SwiftUI's label ("Quit TOM", ⌘Q) while its
  action closes the window — the known cost of no terminator placement.
  Retitling it through `NSApp.mainMenu` is a tolerated experiment in the
  build (witness whether the title sticks and whether SwiftUI's menu rebuild
  reverts it); the design does not depend on it.
- Dock-click reopen: witnessed in the spike; `applicationShouldHandleReopen`
  → `openWindow(id: "tom-main")` is the fallback when SwiftUI does not
  reopen the `Window` scene on its own.
- Window close (red button, ⌘W) needs no change: closing the last window
  already leaves the process, the Dock icon, and the new status item alive.

### 3. Schedule new 1:1 — `TomKit` + `CalendarView`

- `TomCommand` gains `schedule1on1` — label "Schedule new 1:1", no chord
  (the keyless-command precedent stands: undo goes without a modifier, and
  so does this). It is a command because it is a menu leaf that fires a
  window action: the app menu, the status menu, and any future chord read
  the one declaration.
- The shell's floor claim gains its handler (the `.calendarFeeds`
  precedent): `.schedule1on1: { model.scheduleNew1on1() }`.
- `AppModel.scheduleNew1on1()` — `selection = .calendar` (the same move a
  rail click makes; selection is the model's) and raise a one-shot add-event
  request carrying today's `CalendarDay`. The request is model state, not
  view state: the house rule keeps launched and cross-surface behavior out
  of views, and a view that observes the model is how this app already works.
- `CalendarView` observes the request (`.onChange`/`.task(id:)` — the
  implementer's call) and presents the existing `AddEventSheet(model:day:
  people:)` seeded with the request's day, clearing the request on dismiss.
  The sheet's ownership, save rules (no save without a person; end defaults
  to +1h), people list, and reload callback are all `CalendarView`'s today —
  the new path adds a trigger, nothing else.
- A request raised while the calendar is already up presents the sheet
  directly; a request raised from another section navigates first, then
  presents (the selection move and the sheet are one handler's sequence).

### 4. Start at Login — `TomKit` seam + the status menu

- A `LaunchAtLogin` protocol seam in `swift/Sources/TomKit`, shaped like
  `NotificationArming`: the current status and a set. The production
  implementation wraps `SMAppService.mainApp` (`status == .enabled` reads
  true; `register()`/`unregister()` flip it) and carries a `supported`-style
  guard — the xctest host is a bare process where the service may trap, the
  same tell the notification center needed (the bundle-path check).
- The status menu's toggle reads the seam for the checkmark and calls the
  set on tap; a throw logs (NSLog, the shell's existing honest-log shape)
  and leaves the checkmark to re-read. No report banner: the banner lives in
  a window that may not be open, and the checkmark is the state.
- Sandboxed release profile: `SMAppService.mainApp` works sandboxed; the
  signed build witnesses it (hand check below). The login item points at the
  bundle the app runs from — a dev build registered from DerivedData is the
  honest behavior, not a bug to fix.

### 5. The notifier ledger seed — `OneOnOneNotifier.swift`

- `NotificationArming` gains a read of the system's pending identifiers
  (the protocol already has `pendingIdentifiers()`; the production
  implementation's ledger is private — the seed needs the *center's* list,
  so the arming seam gains one method: every identifier the center currently
  holds, completion-delivered). The fake records its own.
- `OneOnOneNotifier.start()` becomes: request permission → seed the ledger
  from the center's pending list (async) → run the first diff when the seed
  lands → arm the tick as today. The seed merges the center's `tom.`-
  namespace identifiers into the ledger before the first diff, so the diff
  cancels ghosts (events deleted or moved while the app was quit) and re-
  arms the desired set through its existing rules. A tick that beats the
  seed is harmless: the diff is idempotent and the seed only ever adds
  identifiers the diff then judges.
- The comment claiming pending requests die with the process is corrected —
  they die with the *ledger*; the system keeps and delivers them.

### 6. Tests

- `TomKitTests`:
  - the `schedule1on1` command declaration — label, no chord;
  - `AppModel.scheduleNew1on1()` — selection moves to calendar, the
    request carries today, the request clears on dismissal;
  - the `LaunchAtLogin` seam with the fake — status read, register/unregister
    calls, the throw path logs and leaves the status;
  - the notifier's ledger seed — a fake arming seeded with a ghost
    identifier: the first pass cancels the ghost and keeps the live one; a
    live identifier is never re-armed (the existing diff tests carry the
    rest).
- `RunnerUITests`: the status item's reachability is a spike — if
  `XCUIApplication` can see the MenuBarExtra's menu (the system menu bar's
  right side has never been driven on this machine), a flow test witnesses
  Open TOM from a closed window and the Quit flag's behavior; if it cannot,
  the seam unit tests carry the logic and the shell is witnessed by hand,
  reported as such. No over-promise: the suite's menu-lever discipline
  (MenuBarTests reads the app menu bar) does not extend to the status item
  until witnessed.
- The existing suite stays green: the ⌘Q intercept must not break the
  runner's launch/teardown (the runner terminates the app between tests —
  the spike witnesses whether `applicationShouldTerminate`'s cancel hangs
  `XCUIApplication.terminate()`, and the mitigation if it does: allow
  termination while the test hooks are enabled, the hooks' existing rule).

### 7. Docs

- **DESIGN.md** — a new section beside "1:1-time alerts" (the residency
  section: the process outlives the window, the two Quits, the status menu's
  four items, start at login, the ledger seed) and the "1:1-time alerts"
  section's "The app must be running for a 1:1 to ring" sentence re-aimed:
  the *process* must have run, and now it almost always lives.
- **README.md** — the user-facing face: TOM keeps ringing with the window
  closed; the status menu (Open TOM, Schedule new 1:1, Start at Login, Quit
  TOM); ⌘Q closes, the status menu quits.
- **CLAUDE.md** — the shell and TomKit file lists gain the delegate, the
  command case, and the seam.
- `.operator/index/index.md` gains the new files when the work lands.

## What's left to the builder

- The MenuBarExtra menu's exact accessibility shape (what XCUITest can
  reach) — the spike decides whether the UI suite witnesses it.
- Whether SwiftUI reopens the `Window` scene on dock click, and whether
  `openWindow(id:)` focuses a live window — witnessed; the AppKit fallbacks
  are named above.
- Whether the app menu's Quit item survives retitling through
  `NSApp.mainMenu` — tolerated experiment, the design does not depend on it.
- The `applicationShouldTerminate` intercept's behavior under the XCUITest
  runner's terminate — witnessed; the hooks-enabled allowance is the
  mitigation.
- `SMAppService` behavior in the xctest host (trap or `.notFound`) — the
  `supported` guard's shape follows the witness.

## Verification

- `(cd swift && swift test)` — the command declaration, the model handler,
  the launch seam, the ledger seed.
- `cargo test --workspace` — the untouched path, runs as the loop requires.
- `./tool/dev.sh` — the whole loop.
- `RunnerUITests` — the status-item spike's outcome rides in the report;
  ~35 min, unlocked screen, manual.
- Hand checks on a running build: close the window → the app lives, the
  status item remains, a 1:1 notification still fires; Open TOM from the
  status menu (closed and open window); Schedule new 1:1 presents the sheet
  for today and saves; Start at Login registers and the checkmark sticks
  across a relaunch; Quit TOM terminates; relaunch → no ghost notification
  for an event deleted while quit.
- Signed release build: `SMAppService.mainApp` under the sandbox (the
  sandbox keeps its release profile) — hand check.
