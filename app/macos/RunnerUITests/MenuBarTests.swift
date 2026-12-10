import XCTest

// Task 7: the menu bar built from the one command declaration — the port of
// the old command catalog's pair (labels, order, tooltips, keys declared once
// and read by every surface). Titles are literals written at each call site,
// the `TomAppSession` discipline: menu titles are part of the UI's contract
// with its tests, and importing them from product code would hide a rename
// until the next test run instead of failing one.
//
// The enumeration is deliberately flat. On this SDK the menu bar exposes zero
// top-level containers and its items flatten straight to leaves (run 11b:
// labels empty, titles populated, no accessibility identifiers), so membership
// in "File" versus "View" cannot be queried — the same limitation
// `TomAppSession.menu` documents when it clicks a closed leaf by title. What
// *is* observable is the relative order of TOM's eight items in the flattened
// bar, which follows menu-bar order left to right (the GREEN run asserted it
// against this order and passed), and enabled state: SwiftUI's `.disabled`
// reaches `isEnabled` even while every menu is closed (the GREEN run read the
// fresh-database undo greyed without opening anything). Two of TOM's titles
// are equal in no menu (the old catalog's note holds here too — firstMatch on a
// shared title would be ambiguous, and no TomCommand shares one).
//
// The key equivalents cannot be asserted here, and this is measured, not
// assumed: no XCUITest attribute carries a menu item's ⌘ chord on this SDK.
// The RED run (before any TOM menu existed) dumped every item in the bar
// whose title/label/value/placeholder held a ⌘ — zero, including the system's
// own Quit ⌘Q and Close ⌘W — and after the wiring every TOM item reads
// «title="New Person…" label="" value="" enabled=true». A human sees the
// chord in the open menu; the accessibility tree never prints it. The
// declaration itself is where the chords are pinned instead:
// `testMenuContentIsTheSingleDeclaration` (TomKit) asserts the exact keys,
// the keyless undo, the shift on Calendar Feeds alone, and non-collision with
// macOS's reserved chords, and `TomCommands.commandButton` builds every
// shortcut by reading `command.key`/`command.shift` — there is no second
// writing of a chord to go stale, which is the drift this assertion was
// written to catch. What that leaves uncovered is a SwiftUI regression that
// drops `.keyboardShortcut` from the buttons: it would sail through this file
// and TomKit's test alike, and no automated check here catches it.

@MainActor
final class MenuBarTests: XCTestCase {
    /// TOM's nine items in menu-bar order: File makes a record — a person or a
    /// scheduled 1:1 — pairs the two export doors with the backup pair and
    /// their undo, View says where you are looking and how it got there.
    /// Spelled out from the old command catalog, not imported from the Swift
    /// enum — call-site literals, see the file header.
    private static let tomTitles = [
        "New Person…", "Schedule new 1:1", "Export Backup…", "Export 1:1s…", "Restore from Backup…", "Undo Last Restore",
        "Search…", "Calendar Feeds…", "Refresh Feeds Now",
    ]

    func testMenuTitlesAndOrder() throws {
        let app = TomAppSession.launch(dbDirectory: TomAppSession.scratch(prefix: "menubar"))
        defer { app.terminate() }

        let leaves = app.descendants(matching: .menuItem)
        // The RED gate: until the commands exist, none of TOM's titles will.
        // The failure message dumps what the bar *does* hold of TOM's items.
        let undo = leaves.matching(NSPredicate(format: "title == %@", "Undo Last Restore")).firstMatch
        XCTAssertTrue(
            undo.waitForExistence(timeout: 10),
            "TOM's menu bar carries no commands of its own yet. Bar:\n\(Self.describe(leaves))"
        )

        // Nine titles, in menu-bar order, filtered out of the flattened bar
        // (the bar also holds the system's own items; those are the system's
        // to order). The status menu is a second surface carrying the same
        // declaration — its "Schedule new 1:1" leaf flattens into the bar too
        // (after the app menu's, menu-bar order left to right) — so the
        // assertion pins the app menu's sequence as the bar's opening run.
        let titles = leaves.allElementsBoundByIndex.map(\.title)
        let filtered = titles.filter { Self.tomTitles.contains($0) }
        XCTAssertEqual(
            Array(filtered.prefix(Self.tomTitles.count)),
            Self.tomTitles,
            "expected TOM's titles in order; bar:\n\(Self.describe(leaves))"
        )

        // A fresh database has written no undo copy, so the app knows it
        // cannot honour the command — greyed from the first redraw, readable
        // from the closed bar (file header). Every other item answers
        // whatever the database can actually do when reached (see
        // CommandRouter.setAvailable for why only undo is pre-greyed), so
        // none of them is grey here.
        XCTAssertFalse(undo.isEnabled, "fresh database, nothing to undo; saw \(Self.describe(undo))")
    }

    /// The residency: ⌘Q closes the open windows and keeps the process —
    /// the schedule and the notifier ring on behind the status item — and
    /// only the status menu's Quit TOM ends the app. The typed-key channel
    /// (the harness's proven one) fires ⌘Q; the status item is clicked like
    /// any menu-bar leaf.
    func testQuitKeepsTheAppAliveAndTheStatusItemEndsIt() throws {
        let app = TomAppSession.launch(dbDirectory: TomAppSession.scratch(prefix: "residency"))
        defer { app.terminate() }
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 30))

        // ⌘Q: the windows close, the app stays. The state itself is not the
        // contract — "the process outlived its window" is.
        app.typeKey("q", modifierFlags: .command)
        let main = app.windows.matching(identifier: "tom-main").firstMatch
        XCTAssertTrue(main.waitForNonExistence(timeout: 10), "⌘Q left the main window open")
        XCTAssertNotEqual(app.state, .notRunning, "the process did not outlive its window")

        // The status item: the second menu bar — the app's own menu bar is
        // the first (witnessed by the 2026-12-09 probe; its item carries the
        // symbol's accessibility label, "Two People", so it is found by
        // position, never by title). Its leaves are queried inside its own
        // tree, not app-wide: the app menu carries a same-named "Quit TOM"
        // leaf that stays frameless while the status menu is open.
        let statusItem = app.menuBars.element(boundBy: 1)
        XCTAssertTrue(statusItem.waitForExistence(timeout: 10), "no status item in the menu bar")
        statusItem.click()
        let open = statusItem.descendants(matching: .any)
            .matching(NSPredicate(format: "title == %@", "Open TOM")).firstMatch
        XCTAssertTrue(open.waitForExistence(timeout: 10), "the status menu carries no Open TOM")
        open.click()
        let reopened = app.windows.matching(identifier: "tom-main").firstMatch
        XCTAssertTrue(reopened.waitForExistence(timeout: 10), "Open TOM did not bring the window back")
        XCTAssertEqual(
            app.windows.matching(identifier: "tom-main").count, 1,
            "Open TOM brought back a second window instead of the one"
        )

        statusItem.click()
        let quit = statusItem.descendants(matching: .any)
            .matching(NSPredicate(format: "title == %@", "Quit TOM")).firstMatch
        XCTAssertTrue(quit.waitForExistence(timeout: 10), "the status menu carries no Quit TOM")
        quit.click()
        XCTAssertTrue(app.wait(for: .notRunning, timeout: 10), "Quit TOM did not end the app")
    }

    /// The other half of the quit rule: the first ⌘Q (window open) closes
    /// the window and keeps the process — pinned in
    /// `testQuitKeepsTheAppAliveAndTheStatusItemEndsIt` — and the second ⌘Q,
    /// with no window standing, ends the app: it is already quit to the menu
    /// bar, so ⌘Q means get out.
    func testTheSecondQuitEndsWhatTheFirstLeftAlive() throws {
        let app = TomAppSession.launch(dbDirectory: TomAppSession.scratch(prefix: "residency"))
        defer { app.terminate() }
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 30))

        app.typeKey("q", modifierFlags: .command)
        let main = app.windows.matching(identifier: "tom-main").firstMatch
        XCTAssertTrue(main.waitForNonExistence(timeout: 10), "⌘Q left the main window open")
        XCTAssertNotEqual(app.state, .notRunning, "the process did not outlive its window")

        // No window stands: the app is already quit to the menu bar — the
        // second ⌘Q terminates.
        app.activate()
        app.typeKey("q", modifierFlags: .command)
        XCTAssertTrue(app.wait(for: .notRunning, timeout: 10), "the second ⌘Q did not end the app")
    }

    /// The status menu's Schedule leaf is the same declaration the File menu
    /// reads: from another section it navigates to Calendar and the add-event
    /// sheet stands for today. Saved, not cancelled — the chip on today's
    /// cell is the proof the request's day arrived. The walk's save stop
    /// activation IS the button's real action, and the person comes
    /// pre-filled (Ada is the seeded database's only one).
    func testScheduleNew1on1FromTheStatusItemNavigatesAndPresentsTheSheet() throws {
        let spec = try! seed(["people": [["name": "Ada", "cadence": "none"]]])
        let app = TomAppSession.launch(
            dbDirectory: TomAppSession.scratch(prefix: "schedule"),
            seed: spec,
            section: "due"
        )
        defer { app.terminate() }

        let statusItem = app.menuBars.element(boundBy: 1)
        XCTAssertTrue(statusItem.waitForExistence(timeout: 10), "no status item in the menu bar")
        statusItem.click()
        let schedule = statusItem.descendants(matching: .any)
            .matching(NSPredicate(format: "title == %@", "Schedule new 1:1")).firstMatch
        XCTAssertTrue(schedule.waitForExistence(timeout: 10), "the status menu carries no Schedule new 1:1")
        schedule.click()

        // Navigated to Calendar, and the sheet is up for today — the same
        // add sheet the calendar's own create door opens.
        XCTAssertTrue(
            TomAppSession.textElement(app, "Add event").waitForExistence(timeout: 10),
            "Schedule new 1:1 presented no add-event sheet"
        )

        try TomAppSession.focus(app, identifier: "add-event-save")
        try TomAppSession.activate(app)
        XCTAssertTrue(
            TomAppSession.element(app, identifier: "calendar-event-1").waitForExistence(timeout: 10),
            "the save created no event on today's cell"
        )
    }

    /// Schedule new 1:1 from residency: with no window open, the status leaf
    /// raises the window itself and then routes — the request lands somewhere
    /// seen, the calendar's add sheet standing for today.
    func testScheduleNew1on1FromResidencyRaisesTheWindow() throws {
        let spec = try! seed(["people": [["name": "Ada", "cadence": "none"]]])
        let app = TomAppSession.launch(
            dbDirectory: TomAppSession.scratch(prefix: "schedule-residency"),
            seed: spec,
            section: "due"
        )
        defer { app.terminate() }
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 30))

        // ⌘Q: the window closes, the process lives.
        app.typeKey("q", modifierFlags: .command)
        XCTAssertTrue(
            app.windows.matching(identifier: "tom-main").firstMatch.waitForNonExistence(timeout: 10),
            "⌘Q left the main window open"
        )

        let statusItem = app.menuBars.element(boundBy: 1)
        XCTAssertTrue(statusItem.waitForExistence(timeout: 10), "no status item in the menu bar")
        statusItem.click()
        let schedule = statusItem.descendants(matching: .any)
            .matching(NSPredicate(format: "title == %@", "Schedule new 1:1")).firstMatch
        XCTAssertTrue(schedule.waitForExistence(timeout: 10), "the status menu carries no Schedule new 1:1")
        schedule.click()

        // The window is raised, and the sheet stands for today.
        XCTAssertTrue(
            app.windows.matching(identifier: "tom-main").firstMatch.waitForExistence(timeout: 10),
            "Schedule new 1:1 did not raise the window"
        )
        XCTAssertTrue(
            TomAppSession.textElement(app, "Add event").waitForExistence(timeout: 10),
            "Schedule new 1:1 from residency presented no add-event sheet"
        )
    }

    /// Schedule from the status menu while a detail sheet holds a draft: the
    /// navigation defers, so the record sheet — and the draft typed into it —
    /// is not unmounted away, and the calendar's add sheet stands for today
    /// exactly once the sheet is dismissed.
    func testScheduleNew1on1DefersWhileARecordSheetHoldsADraft() throws {
        let app = TomAppSession.launch(
            dbDirectory: TomAppSession.scratch(prefix: "schedule-defer"),
            seed: try seed([
                "people": [["name": "Ada", "cadence": "weekly", "anchorDaysAgo": 6]],
            ])
        )
        defer { app.terminate() }
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 30))

        // Fire the due row: Ada's detail opens, and the record sheet over it.
        try TomAppSession.wait(app, identifier: "due-1")
        try TomAppSession.pressFocused(app, identifier: "due-1")
        try TomAppSession.wait(app, identifier: "people")
        try TomAppSession.focus(app, identifier: "record-meeting", maxHops: 24)
        try TomAppSession.activate(app)
        try TomAppSession.wait(app, identifier: "summary")

        // Type a draft into Roses.
        try TomAppSession.focus(app, identifier: "roses", maxHops: 24)
        try TomAppSession.activate(app)
        try TomAppSession.enter(app, "Shipped the release", identifier: "roses")

        // Schedule from the status menu: the navigation defers.
        let statusItem = app.menuBars.element(boundBy: 1)
        XCTAssertTrue(statusItem.waitForExistence(timeout: 10), "no status item in the menu bar")
        statusItem.click()
        let schedule = statusItem.descendants(matching: .any)
            .matching(NSPredicate(format: "title == %@", "Schedule new 1:1")).firstMatch
        XCTAssertTrue(schedule.waitForExistence(timeout: 10), "the status menu carries no Schedule new 1:1")
        schedule.click()

        // The record sheet is still up and the draft is intact; the add sheet
        // has not presented (the navigation is deferred, not lost).
        let roses = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier == %@", "roses")).firstMatch
        XCTAssertTrue(
            roses.waitForExistence(timeout: 5),
            "the schedule navigation discarded the open record sheet"
        )
        XCTAssertEqual(
            roses.value as? String, "Shipped the release",
            "the deferred schedule did not preserve the draft"
        )
        XCTAssertFalse(
            TomAppSession.textElement(app, "Add event").exists,
            "the add sheet presented before the record sheet was dismissed"
        )

        // Dismiss the record sheet (⌘. is its cancel action): the deferred
        // navigation lands, and the add sheet stands for today.
        app.typeKey(".", modifierFlags: .command)
        XCTAssertTrue(
            TomAppSession.textElement(app, "Add event").waitForExistence(timeout: 10),
            "the deferred schedule never presented the add-event sheet"
        )
    }

    /// The archive's release: the detail's own archive confirm sheet carries
    /// the flag, and confirming it REMOVES the detail — the archived person
    /// leaves `selectedPersonId`, so the view is torn down and its sheet's
    /// change observer never runs on the way out. The wait therefore rides the
    /// view's disappearance, not the sheet's close: a Schedule deferred by the
    /// confirm sheet is not stranded behind it, and the add sheet lands once
    /// the detail is gone.
    func testArchiveRemovingTheDetailReleasesADeferredSchedule() throws {
        let app = TomAppSession.launch(
            dbDirectory: TomAppSession.scratch(prefix: "schedule-archive-release"),
            seed: try seed([
                "people": [["name": "Alice", "cadence": "weekly", "anchorDaysAgo": 20]],
            ])
        )
        defer { app.terminate() }
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 30))

        // Fire the due row: Alice's detail opens; ask to archive her through
        // the detail's own toolbar, so the confirm sheet is up over it.
        try TomAppSession.wait(app, identifier: "due-1")
        try TomAppSession.pressFocused(app, identifier: "due-1")
        try TomAppSession.wait(app, identifier: "edit-person")
        try TomAppSession.focus(app, identifier: "archive-person", maxHops: 24)
        try TomAppSession.activate(app)
        XCTAssertTrue(
            TomAppSession.textElement(app, "Archive Alice?").waitForExistence(timeout: 10),
            "the detail's archive never asked through the shared sheet"
        )

        // Schedule from the status menu while the confirm sheet is up: the
        // navigation defers — the sheet's owner holds the flag.
        let statusItem = app.menuBars.element(boundBy: 1)
        XCTAssertTrue(statusItem.waitForExistence(timeout: 10), "no status item in the menu bar")
        statusItem.click()
        let schedule = statusItem.descendants(matching: .any)
            .matching(NSPredicate(format: "title == %@", "Schedule new 1:1")).firstMatch
        XCTAssertTrue(schedule.waitForExistence(timeout: 10), "the status menu carries no Schedule new 1:1")
        schedule.click()

        // The add sheet has not presented (deferred, not lost).
        XCTAssertFalse(
            TomAppSession.textElement(app, "Add event").exists,
            "the add sheet presented before the archive removed the detail"
        )

        // Confirm the archive: the detail is removed, and its disappearance —
        // not the sheet's observer — releases the wait. The add sheet lands.
        try TomAppSession.focus(app, identifier: "confirm-archive", maxHops: 24)
        try TomAppSession.activate(app)
        XCTAssertTrue(
            TomAppSession.textElement(app, "Add event").waitForExistence(timeout: 10),
            "the deferred schedule stranded behind the archive's removed detail"
        )
    }

    /// A compact dump for failure messages: every flattened item answering to
    /// one of TOM's titles — enough to see TOM's shape in the bar without
    /// pasting the system's whole 143 leaves into a log.
    private static func describe(_ leaves: XCUIElementQuery) -> String {
        leaves.allElementsBoundByIndex
            .filter { tomTitles.contains($0.title) }
            .map { describe($0) }
            .joined(separator: "\n")
    }

    private static func describe(_ item: XCUIElement) -> String {
        guard item.exists else { return "«missing»" }
        let value = item.value as? String
        return "«title=\"\(item.title)\" label=\"\(item.label)\" value=\(value.map { "\"\($0)\"" } ?? "nil") enabled=\(item.isEnabled)»"
    }
}
