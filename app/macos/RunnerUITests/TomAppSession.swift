import AppKit
import XCTest

// The one doorway every TOM flow test launches and drives the app through.
// Locators are identifier literals written at each call site — the same
// discipline as the old app's `find.byKey(ValueKey("…"))`: the identifier strings are
// part of the UI's contract with its tests, and importing them from product
// code would hide a rename until the next test run instead of failing one.

/// A façade operation could not reach its element.
enum SessionFailure: Error, CustomStringConvertible {
    case missingElement
    /// The focused-element wait of `pressFocused` spent all three activation
    /// offers while the window WAS key — the denial report ("window not key")
    /// does not reach here, because that state falls back to the product's
    /// own walk (`pressFocused`'s reroute). The report is `focusReport`'s
    /// clause naming the main window's keyboard focus and whatever element
    /// holds it — a named holder says the grant landed on the wrong element,
    /// and "no element holds focus" says SwiftUI's grant never fired inside
    /// the key window.
    case focusNeverArrived(String)

    var description: String {
        switch self {
        case .missingElement: "the element never appeared"
        case .focusNeverArrived(let report):
            "no element held keyboard focus after three activation offers (\(report))"
        }
    }
}

enum TomAppSession {
    /// How long a wait has before the element is declared gone.
    private static let timeout: TimeInterval = 10

    /// A fresh scratch database directory for one launch, named `prefix`-UUID,
    /// under `/private/tmp/tom-ui-tests` — outside the app container, because
    /// no process but the app can read inside its container on this machine
    /// (witnessed machine-wide: even the owner's own Terminal gets EPERM
    /// listing the container's `Data` directory), so a test that must read
    /// back what TOM wrote — a feed's seen file, an exported file — must not
    /// write it there. The debug profile runs unsandboxed for exactly this
    /// (see `DebugProfile.entitlements`): the app writes the scratch space
    /// freely, and the runner reads it back; the release profile keeps the
    /// sandbox and carries no such seam at all. The test still never creates
    /// the directory — the app's own `createDirectory` builds it at launch.
    /// `SpikeTests` keeps its own copy — the spike is a frozen record of
    /// what each run learned; every flow test from Task 7 on calls this
    /// instead.
    static func scratch(prefix: String) -> URL {
        URL(fileURLWithPath: "/private/tmp/tom-ui-tests", isDirectory: true)
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
    }

    /// TOM's bundle id — the façade is TOM-specific; the menu-bar probe in
    /// run 11 matched on it too.
    private static let bundleID = "com.platen.tom"

    /// Launches TOM against scratch space: the database lands under
    /// `dbDirectory` (`TOM_TEST_DB_DIR`), when `feedBase` is given every
    /// feed request is redirected to that origin (`TOM_TEST_FEED_BASE`), when
    /// `feedSpec` is given TOM starts its own canned feed server at launch
    /// from the document (`TOM_TEST_FEED_SPEC` — see TomKit's
    /// `TestFeedServer`, the app-side answer to the runner's missing
    /// `network.server` entitlement), when `seed` is given TOM populates the
    /// scratch database from it at launch (`TOM_TEST_SEED` — see TomKit's
    /// `TestSeed`), and when `section` is given TOM opens with that rail
    /// section already selected at the first frame (`TOM_TEST_SECTION` — a
    /// `TomSection` rawValue; see TomKit's `TestHooks`), when `calendarMonth`
    /// is given the Calendar screen opens on that month (`TOM_TEST_CALENDAR_MONTH`
    /// — `yyyy-MM`; see TomKit's `TestHooks`), and when
    /// `panelDirectory` is given TOM's save/open panels open there
    /// (`TOM_TEST_PANEL_DIR` — the panel service's directory memory is
    /// per-bundle-id and survives launches, so a flow test that writes its
    /// file this run must name where the panel should be looking; see TomKit's
    /// `TestHooks`), and when `panelFile` is given TOM's open panel opens
    /// already standing on that file, selected (`TOM_TEST_PANEL_FILE` —
    /// hand-held selection needs a keystroke channel green3 watched arrive
    /// alive in one launch and die in four, so the file is named to the
    /// launch instead; see TomKit's `TestHooks`), and when `aiResponse` is
    /// given the recap's mocked model answers with it (`TOM_TEST_AI_RESPONSE`
    /// — the recap JSON; the shell's polisher becomes the `MockNotesPolisher`;
    /// see TomKit's `TestHooks`). All nine hooks are
    /// debug-build behavior — see TomKit's `TestHooks`.
    /// Waits for the main window and for TOM to really be the active app
    /// before returning, so the first click of a test lands on its control
    /// rather than merely activating the app (run 16: a tap fired at t=3.7s
    /// while TOM was still settling synthesized cleanly and pressed nothing).
    /// The window is found by its scene id, `tom-main`, not its title: each
    /// screen's navigation title becomes the window's title ("Due",
    /// "Feeds", a person's name), so "TOM" names no window once a screen is
    /// up — the redesign's launch run watched System Events report the
    /// window as "Feeds".
    @MainActor
    static func launch(
        dbDirectory: URL, feedBase: String? = nil, feedSpec: String? = nil,
        seed: String? = nil, section: String? = nil, calendarMonth: String? = nil,
        panelDirectory: URL? = nil, panelFile: URL? = nil, aiResponse: String? = nil
    ) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["TOM_TEST_DB_DIR"] = dbDirectory.path
        if let feedBase {
            app.launchEnvironment["TOM_TEST_FEED_BASE"] = feedBase
        }
        if let feedSpec {
            app.launchEnvironment["TOM_TEST_FEED_SPEC"] = feedSpec
        }
        if let seed {
            app.launchEnvironment["TOM_TEST_SEED"] = seed
        }
        if let section {
            app.launchEnvironment["TOM_TEST_SECTION"] = section
        }
        if let calendarMonth {
            app.launchEnvironment["TOM_TEST_CALENDAR_MONTH"] = calendarMonth
        }
        if let panelDirectory {
            app.launchEnvironment["TOM_TEST_PANEL_DIR"] = panelDirectory.path
        }
        if let panelFile {
            app.launchEnvironment["TOM_TEST_PANEL_FILE"] = panelFile.path
        }
        if let aiResponse {
            app.launchEnvironment["TOM_TEST_AI_RESPONSE"] = aiResponse
        }
        // Test launches ignore persisted window state, measured 2026-12-16:
        // a saved `tom-main` state restored through
        // `SwiftUI.AppWindowsController` with `onCorrectWorkspace=0` left the
        // restored window `pendingMiniaturizeViaRestoration, skipping
        // ordering` — the window object stood but was never ordered front,
        // invisible to the tree, and every launch since failed the same way
        // while the app lived. The healthy launch that day read
        // `hasPersistentStateToRestore=0` and built its window fresh. The
        // argument cuts the state store in both directions, so a launch also
        // cannot poison the next — the isolation the per-launch scratch
        // database already gives the data, extended to the window itself.
        app.launchArguments += ["-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        let window = mainWindow(app)
        XCTAssertTrue(
            window.waitForExistence(timeout: 30),
            "TOM launched but its main window (tom-main) never appeared"
        )
        bringForward(app)
        return app
    }

    /// Blocks until TOM is the session's frontmost application. `activate()`
    /// alone only reports the request was accepted; a click racing the
    /// activation itself becomes the activation. The arbiter is what
    /// `NSWorkspace` reports as frontmost, not `NSRunningApplication.isActive`
    /// — the runner process reads that session state truthfully (run 14 saw
    /// TOM frontmost from here while it was still settling), and `isActive`
    /// can read true while the window is visually behind something else.
    ///
    /// Once frontmost, it asks the one question frontmost does not answer:
    /// whether any of TOM's windows actually holds keyboard focus. The Task
    /// 16 forensics showed a deep-suite launch that was frontmost — its menus
    /// owned the menu bar in the failure snapshot — while no window of the
    /// process was key and every typed key landed nowhere; three runner-side
    /// re-activations did not heal that, because the lever that takes a key
    /// window back belongs to the app, not to the process asking from outside.
    /// So when no window is key the façade presses the debug "Take Key
    /// Window" leaf: an in-process `activate` plus `makeKeyAndOrderFront`,
    /// delivered through the menu channel that answers even when windows
    /// refuse (the same leaf-click route `focus` and `activate` ride, which
    /// kept working at the very tail where `pressFocused` died). When a
    /// window is already key the leaf stays unpressed — healthy launches pay
    /// one predicate read and nothing else.
    @MainActor
    private static func bringForward(_ app: XCUIApplication) {
        app.activate()
        let deadline = Date().addingTimeInterval(timeout)
        while NSWorkspace.shared.frontmostApplication?.bundleIdentifier != bundleID,
              Date() < deadline
        {
            usleep(100_000)
        }
        usleep(500_000) // activation animates; events before it settles race it
        if !windowIsKey(app) {
            try? menu(app, "TOM Test", "Take Key Window")
        }
    }

    /// Whether any of TOM's windows holds keyboard focus — asked as a query
    /// predicate, because `hasKeyboardFocus` exists on this SDK as a query
    /// attribute and not as a Swift property of `XCUIElement` (the Task 16
    /// compile proved it).
    @MainActor
    private static func windowIsKey(_ app: XCUIApplication) -> Bool {
        app.windows.matching(
            NSPredicate(format: "hasKeyboardFocus == 1")
        ).firstMatch.exists
    }

    /// Whether either hosted panel is standing: the save/open panels bridge
    /// as dialogs named by their identifiers (the Task 17 machine fact), and
    /// the chord channel asks this before deciding whether taking a key
    /// window is legal — see `chord`. A plain `exists` read, not a wait: the
    /// answer is only a fork, and a missing panel is the no-panel branch.
    @MainActor
    private static func panelIsOpen(_ app: XCUIApplication) -> Bool {
        app.descendants(matching: .any).matching(identifier: "save-panel").firstMatch.exists
            || app.descendants(matching: .any).matching(identifier: "open-panel").firstMatch.exists
    }

    /// TOM's main window, by the id its `Window` scene declares — the one
    /// name that holds whichever screen is up (see `launch`).
    static func mainWindow(_ app: XCUIApplication) -> XCUIElement {
        app.windows.matching(identifier: "tom-main").firstMatch
    }

    /// The element every identifier locator resolves through — anywhere in the
    /// hierarchy, whatever kind it turns out to be.
    static func element(_ app: XCUIApplication, identifier: String) -> XCUIElement {
        app.descendants(matching: .any)[identifier].firstMatch
    }

    /// Waits until an identifier exists, or throws.
    static func wait(
        _ app: XCUIApplication, identifier: String, timeout: TimeInterval = timeout
    ) throws {
        let found = element(app, identifier: identifier)
        guard found.waitForExistence(timeout: timeout) else {
            throw SessionFailure.missingElement
        }
    }

    /// Fires the action of the control named by `identifier`, where that
    /// control is the window's **default action** —
    /// `.keyboardShortcut(.defaultAction)`, which is how TOM's forms declare
    /// their primary button — triggered by a Return typed at the focused text
    /// field. The window's key-equivalent handling routes that Return to the
    /// default button, and typed text is the one event channel this machine
    /// delivers to a window: no synthesized mouse event has ever reached TOM's
    /// contents (runs 16–23: element-level and coordinate-level tap, click,
    /// and press, element-targeted `typeKey`, and raw CGEvents all
    /// synthesized cleanly and fired nothing, even with the element hittable,
    /// TOM frontmost, its window focused, and run 20's screenshot showing the
    /// window centered on the only display), while typed text and menu-bar
    /// clicks arrived every single time. The precondition is therefore each
    /// screen's focus contract — its form focuses a field — and a screen
    /// holding no focused field fails the wait, an honest failure. Commands
    /// beyond the primary button go through `menu`; a secondary button earns
    /// a keyboard or menu route the day a flow test needs it fired.
    @MainActor
    static func tap(_ app: XCUIApplication, identifier: String) throws {
        bringForward(app)
        guard element(app, identifier: identifier).waitForExistence(timeout: timeout) else {
            throw SessionFailure.missingElement
        }
        let focusedField = app.textFields.matching(
            NSPredicate(format: "hasKeyboardFocus == 1")
        ).firstMatch
        guard focusedField.waitForExistence(timeout: timeout) else {
            throw SessionFailure.missingElement
        }
        focusedField.typeText("\r")
    }

    /// Types `text` into the field named by `identifier`, waiting until the
    /// field holds keyboard focus. Activates TOM first: launching through the
    /// runner can leave it settling into the foreground.
    ///
    /// The façade cannot focus a field itself, and does not try: no
    /// synthesized click moves keyboard focus on this runner (run 15: tapping
    /// an unfocused field left focus where it was), and keystrokes reach only
    /// the focused element (run 14: typeText into the focused field landed,
    /// HID-level injection landed nowhere). So focus is the product's to
    /// grant — `@FocusState` on a form's first field, which is what a real
    /// macOS form does when it opens — and entering text means waiting for
    /// that grant, then typing. A field no view ever focuses fails the wait,
    /// which is the honest failure: the product broke its own focus contract.
    @MainActor
    static func enter(_ app: XCUIApplication, _ text: String, identifier: String) throws {
        app.activate()
        let focused = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier == %@ AND hasKeyboardFocus == 1", identifier)
        ).firstMatch
        guard focused.waitForExistence(timeout: timeout) else {
            throw SessionFailure.missingElement
        }
        focused.typeText(text)
    }

    /// The window toolbar's search field. A `.searchable` field vends no
    /// accessibility identifier — the Batch 0 spike found exactly one
    /// `searchFields` element, unidentified, its placeholder the prompt — so
    /// it is found by type rather than by the `query` word it carried when
    /// it lived on the search screen.
    static func searchField(_ app: XCUIApplication) -> XCUIElement {
        app.searchFields.firstMatch
    }

    /// `enter` for the toolbar search field: waits for the field to hold
    /// keyboard focus (the caret a launch into search, or ⌘F, hands it) and
    /// types there.
    @MainActor
    static func enterSearch(_ app: XCUIApplication, _ text: String) throws {
        app.activate()
        let focused = app.searchFields.matching(
            NSPredicate(format: "hasKeyboardFocus == 1")
        ).firstMatch
        guard focused.waitForExistence(timeout: timeout) else {
            throw SessionFailure.missingElement
        }
        focused.typeText(text)
    }

    /// The search field's current text, or nil when there is no field.
    static func searchText(_ app: XCUIApplication) -> String? {
        let field = searchField(app)
        guard field.exists else { return nil }
        return field.value as? String
    }

    /// The element's current text, or nil when it is not there (or holds no
    /// string) — callers decide whether absence is a failure. The existence
    /// guard is load-bearing, not politeness: reading `.value` on an element
    /// that never matches throws a snapshot error out of the test rather
    /// than answering nil (the Task 10 walk run died exactly there while
    /// probing a not-yet-visible report).
    static func text(_ app: XCUIApplication, identifier: String) -> String? {
        let found = element(app, identifier: identifier)
        guard found.exists else { return nil }
        return found.value as? String
    }

    /// The content element whose text is exactly `text` — the `value`
    /// channel Task 8's attribute dump established as this SDK's content
    /// attribute (List rows and Text alike carry their words there). A flow
    /// test asserting "the screen says this sentence" asks through here.
    static func textElement(_ app: XCUIApplication, _ text: String) -> XCUIElement {
        app.descendants(matching: .any).matching(
            NSPredicate(format: "value == %@", text)
        ).firstMatch
    }

    /// The content element whose text *contains* `text` — for the subtitles
    /// that carry more words than an assertion cares to name.
    static func textElementContaining(_ app: XCUIApplication, _ text: String) -> XCUIElement {
        app.descendants(matching: .any).matching(
            NSPredicate(format: "value CONTAINS %@", text)
        ).firstMatch
    }

    /// "Presses" the row named by `identifier` the only way this runner can
    /// press a plain focusable element: wait for it to hold keyboard focus,
    /// then type Return at it — the same proven typed-key channel `tap` rides
    /// for default buttons, aimed at the focused element instead of at a
    /// field. The precondition is the product's focus contract (a screen
    /// that owns focus puts it on its rows); a row no view ever focuses
    /// fails the wait, which is the honest failure — see `enter`.
    ///
    /// The wait is offered three times, and every offer goes through
    /// `bringForward`, which now asks the app to take its own key window
    /// whenever none holds focus. That is the ledger's Task 16 ruling: deep
    /// in a full suite (the last class, after ~25 launches, three runs in a
    /// row, on a binary that passes when run in isolation) the due row's
    /// keyboard focus simply never arrives — the window exists, its rows
    /// exist, text reads work, and the failure snapshot's hierarchy shows the
    /// app owning the menu bar while its windows are all not-key, which is
    /// what a *denied key window* looks like from outside. Runner-side
    /// re-activation and an accessibility raise of the window were both
    /// offered and both witnessed powerless at the tail (attempt 3 carried
    /// them and failed identically); the app's own `makeKeyAndOrderFront`,
    /// pressed through the menu leaf, is the lever left — and attempt 4
    /// witnessed that lever fire and still be refused: the failing launch's
    /// hierarchy dump shows the app owning the menu bar with the leaf
    /// registered and clickable, while every window stayed not-key. No offer
    /// weakens the typed assertion — every offer still demands the row itself
    /// hold focus before anything is typed.
    ///
    /// When all three offers fail, `focusReport` decides what the failure is.
    /// A key window means the denial is absent and a real press should have
    /// landed: the throw is unchanged, a named holder naming a grant on the
    /// wrong element, no holder naming a grant that never fired. "Window not
    /// key" is the environment denial itself, and the façade then falls back
    /// to the two channels the same forensics watched keep answering exactly
    /// where the typed key dies: the product's logical walk (`focus` — zero
    /// hops when its report already names the stop) and its in-process
    /// activation (`activate` — which runs that stop's real action, the same
    /// code a window-routed Return would have triggered). The reroute is not
    /// silent: it attaches a note so the result records that this beat walked
    /// instead of typing. What it gives up — the Return's passage through the
    /// real window — rides every other `pressFocused` call site, where the
    /// typed channel answers at every launch this denial does not reach.
    @MainActor
    static func pressFocused(_ app: XCUIApplication, identifier: String) throws {
        let focused = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier == %@ AND hasKeyboardFocus == 1", identifier)
        ).firstMatch
        for offer in 1...3 {
            bringForward(app)
            if focused.waitForExistence(timeout: timeout) {
                focused.typeText("\r")
                return
            }
        }
        let report = focusReport(app)
        if report.contains("window not key") {
            XCTContext.runActivity(named: "pressFocused walked instead of typed") { activity in
                let note = XCTAttachment(string: """
                pressFocused(\"\(identifier)\"): three activation offers left the window not \
                key (\(report)) — the session denied this launch its key window even after \
                the app's own Take Key Window press. The beat routes through the product's \
                walk and activation instead, which run that stop's real action in-process — \
                the same code a window-routed Return triggers. This attachment marks the \
                reroute so it is recorded in the result rather than silent.
                """)
                note.lifetime = .keepAlways
                activity.add(note)
            }
            try focus(app, identifier: identifier)
            try activate(app)
            return
        }
        throw SessionFailure.focusNeverArrived(report)
    }

    /// The clause `pressFocused` names its failure with: whether a window
    /// holds keyboard focus (a real user's click would make one key; a
    /// test's `activate` can leave the app frontmost-but-without-a-key-
    /// window), and which element, if any, currently holds focus at all.
    /// Both are asked as query predicates — `hasKeyboardFocus` exists as a
    /// query attribute on this SDK but not as a Swift property of
    /// `XCUIElement` (the Task 16 compile proved it) — which is also how
    /// every other focus read in this file works.
    @MainActor
    private static func focusReport(_ app: XCUIApplication) -> String {
        let key = app.windows.matching(
            NSPredicate(format: "hasKeyboardFocus == 1")
        ).firstMatch
        let keyState = key.exists ? "key" : "not key"
        let holder = app.descendants(matching: .any).matching(
            NSPredicate(format: "hasKeyboardFocus == 1")
        ).firstMatch
        let holderState: String
        if holder.exists {
            let name = holder.identifier.isEmpty
                ? "an element without an identifier"
                : "\"\(holder.identifier)\""
            holderState = "focus is on \(name)"
        } else {
            holderState = "no element holds focus"
        }
        return "window \(keyState), \(holderState)"
    }

    /// Opens the popup button named by `identifier` by pressing its own
    /// accessibility action. This is the only channel on this machine that
    /// opens such a popup: typed keys cannot — Return and Space were each
    /// aimed at the focused `feed-interval` popup and bounced off, the
    /// element dump after each press still showing the button closed (Task 14's
    /// ruled experiment's third and fourth runs) — and synthesized mouse
    /// events never reach window contents at all (runs 16–23). `click` works
    /// here anyway because it presses through accessibility, which is also how
    /// menu-bar leaves answer with a `{0, 0}` rect (`menu`). What opening did
    /// is the caller's next query: a popup's items exist only while open.
    @MainActor
    static func openPopup(_ app: XCUIApplication, identifier: String) throws {
        bringForward(app)
        let popup = element(app, identifier: identifier)
        guard popup.waitForExistence(timeout: timeout) else {
            throw SessionFailure.missingElement
        }
        popup.click()
    }

    /// Clicks the OPEN popup's item by title. No `bringForward`, no
    /// `app.activate()`: unlike the menu-bar leaves `menu` clicks without ever
    /// opening a menu, an open popup menu is in tracking, and re-activating
    /// the app dismisses it before the click arrives. Matching is by title
    /// for the same reason `menu` matches there — menu items carry no
    /// accessibility identifier (run 5), the title is the populated attribute.
    @MainActor
    static func pickPopup(_ app: XCUIApplication, title: String) throws {
        let item = app.descendants(matching: .menuItem).matching(
            NSPredicate(format: "title == %@", title)
        ).firstMatch
        guard item.waitForExistence(timeout: timeout) else {
            throw SessionFailure.missingElement
        }
        item.click()
    }

    /// The button whose visible label is exactly `label` — the `label`
    /// channel, where Task 10's hierarchy dump found SwiftUI's button titles
    /// (a button here carries its words on `label`, not on `value`, so
    /// `textElement` can never answer "the form named its button Add").
    static func buttonElement(_ app: XCUIApplication, _ label: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label == %@", label)).firstMatch
    }

    /// Whether the button whose visible label is exactly `label` is a
    /// **painted** control: it exists and is hittable. Existence alone
    /// carries the original bug's blind spot — the unpainted toolbar button
    /// vended an accessibility element too — so a flow test that depends on
    /// a button asks through here before driving it. `isHittable` (the
    /// element's own paint proof: a real frame, enabled) is the harness's
    /// scroll-into-view equivalent: this SDK vends no scroll API on the
    /// element or the query (the round-2 compile proved it), and a button
    /// clipped below the fold reports false — exactly the case the guard
    /// must catch.
    static func hittableButton(
        _ app: XCUIApplication, _ label: String, timeout: TimeInterval = timeout
    ) -> Bool {
        let button = buttonElement(app, label)
        guard button.waitForExistence(timeout: timeout) else { return false }
        return button.isHittable
    }

    /// Walks the screen's stops through the debug router — a "TOM Test" >
    /// "Focus Next" menu click is one hop, and each screen's *logical* walk
    /// pointer answers it, reported in the invisible `focus-report` text the
    /// walking screen draws (`FOCUS <stop identifier>`; `AppModel`'s router
    /// comment tells why the walk is logical and not AppKit focus: after a
    /// programmatic split navigation this SDK refuses every focus write a
    /// detail makes, the Task 10 spike rulings) — until the report names
    /// `identifier`. Like the Tab walk it replaces, it advances by predicate
    /// rather than counting hops: a screen whose visible stops change beneath
    /// the walk (an archived section expanding) would make a remembered hop
    /// count a lie. Throws when the walk never arrives within `maxHops` —
    /// an honest failure: the screen broke its walk contract by not
    /// declaring that control a stop, or not claiming it to the router.
    @MainActor
    static func focus(_ app: XCUIApplication, identifier: String, maxHops: Int = 12) throws {
        bringForward(app)
        let wanted = "FOCUS \(identifier)"
        let report = element(app, identifier: "focus-report")
        for _ in 0..<maxHops {
            // A short existence wait covers the moment a freshly navigated
            // screen has not drawn its report yet; after that the read is a
            // plain equality poll.
            if report.waitForExistence(timeout: 1), (report.value as? String) == wanted {
                return
            }
            try menu(app, "TOM Test", "Focus Next")
        }
        throw SessionFailure.missingElement
    }

    /// Fires the walk's current stop: a "TOM Test" > "Activate Focused"
    /// menu click bumps `testActivateTick` and the owning screen runs that
    /// stop's real action — its own button code (`AppModel`'s router tells
    /// why a menu stands in for Return: a typed Return reaches only what
    /// really holds keyboard focus, and a split detail never gets it here).
    /// There is nothing to wait for here, as with `pressFocused`: what the
    /// fire did is the assertion — or the next `focus` — that follows.
    @MainActor
    static func activate(_ app: XCUIApplication) throws {
        bringForward(app)
        try menu(app, "TOM Test", "Activate Focused")
    }

    /// Fires the menu command `itemTitle` and returns. Activates TOM first:
    /// the system menu bar carries only the frontmost app's menus, and
    /// launching through the runner leaves TOM in the background (run 4:
    /// "File" never existed until the app came forward).
    ///
    /// There is no open-then-click on this SDK: the menu bar exposes zero
    /// top-level containers, and its `menuItems` flatten straight to leaf
    /// items with empty labels and populated titles (run 11b: `tops = 0`,
    /// 143 leaves, identifiers are ObjC selector names). Clicking a closed
    /// leaf fires its command directly — run 13 watched `Close` close the
    /// last window and take the app down with it. `menuTitle` names the
    /// owning menu for the call site's readability; the leaf query cannot
    /// consult it because the flattening dropped the parent, and titles are
    /// the only populated attribute to match on (run 5: menu items carry no
    /// accessibility identifier). Two menus sharing an item title would be
    /// ambiguous here — firstMatch takes the first; no TomCommand does that.
    @MainActor
    static func menu(_ app: XCUIApplication, _ menuTitle: String, _ itemTitle: String) throws {
        app.activate()
        let item = app.descendants(matching: .menuItem).matching(
            NSPredicate(format: "title == %@", itemTitle)
        ).firstMatch
        guard item.waitForExistence(timeout: timeout) else {
            throw SessionFailure.missingElement
        }
        item.click()
    }

    /// Sends ⌘ (and ⇧ when `chord` starts with "⇧") plus the remaining key —
    /// e.g. `"n"` for ⌘N, `"⇧z"` for ⇧⌘Z.
    ///
    /// Two channels died with witnesses. The first was the bare `activate` +
    /// raw `CGEvent` post to `.cghidEventTap`: red3 watched nine chords die in
    /// mid-air there. The second was that same raw post after `bringForward`
    /// (frontmost poll, animation settle, conditional Take Key Window): the
    /// chordfix run watched ⌘N die 450 ms after its key window was proven
    /// taken and its field's focus reported, and ⌘E die on a fresh launch —
    /// every windowed chord in that run died on the HID tap while menu leaves
    /// and element-targeted typing kept answering. The surviving channel is
    /// therefore the synthesizer's own: `typeKey(_:modifierFlags:)` — the
    /// label the compiler itself corrected from `flags:` — aimed at the app
    /// element, the sibling of the `typeText` that has landed on this machine
    /// every single time, with the ⌘/⇧ flags handed to the same synthesizer
    /// instead of posted behind its back. TOM is brought forward first (the
    /// key-window lesson of Task 16 still applies — a chord on a frontmost
    /// app with no key window goes nowhere whatever the channel). The
    /// exception is a panel beat: the save/open panel is hosted out of
    /// process and its dialog — not TOM's window — holds the key there, and
    /// asking the app for its key window mid-panel would steal it from the
    /// panel. A bare activate is what the Export flow's ⌘⇧G beat has always
    /// proven at the panel, so the panel keeps the bare activate.
    @MainActor
    static func chord(_ app: XCUIApplication, _ chord: String) throws {
        if panelIsOpen(app) {
            app.activate()
        } else {
            bringForward(app)
        }
        var flags: XCUIElement.KeyModifierFlags = [.command]
        var key = Array(chord.lowercased())
        if key.first == "⇧" {
            flags.insert(.shift)
            key.removeFirst()
        }
        guard let character = key.first else {
            throw SessionFailure.missingElement
        }
        app.typeKey(String(character), modifierFlags: flags)
    }
}

/// Serializes a seed document for `launch`'s `seed:` — every flow test that
/// seeds carried its own private copy of exactly this function; this is the
/// one place it lives now. The payload goes through `JSONSerialization`
/// rather than a written-out JSON string because the JSON literals carry no
/// CRLF, and the ICS payload must keep its real line endings (the wire
/// parses `\r\n`).
func seed(_ payload: [String: Any]) throws -> String {
    let data = try JSONSerialization.data(withJSONObject: payload)
    return String(decoding: data, as: UTF8.self)
}

/// A canned-answer document for the app's launch hook — `{"paths": …}`,
/// the shape TomKit's `TestFeedServer` parses: an entry naming a status
/// always fails with it, an entry naming a body (and optionally an ETag)
/// is the conditional pair, and an entry adding `"failFirst"` answers
/// that many requests with the status before it starts honouring the
/// body — the heal shape. The three flow files that built one wrote
/// byte-identical bodies; this carries the fullest of their sentences.
func feedSpec(_ paths: [String: [String: Any]]) throws -> String {
    try seed(["paths": paths])
}
