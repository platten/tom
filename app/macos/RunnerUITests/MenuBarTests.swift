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
// *is* observable is the relative order of TOM's seven items in the flattened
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
    /// TOM's seven items in menu-bar order: File makes a record and pairs the
    /// two halves of the backup with their undo, View says where you are
    /// looking and how it got there. Spelled out from the old command catalog, not
    /// imported from the Swift enum — call-site literals, see the file header.
    private static let tomTitles = [
        "New Person…", "Export Backup…", "Restore from Backup…", "Undo Last Restore",
        "Search…", "Calendar Feeds…", "Refresh Feeds Now",
    ]

    func testMenuTitlesAndOrder() throws {
        let app = TomAppSession.launch(dbDirectory: TomAppSession.scratch(prefix: "menubar"))
        defer { app.terminate() }

        let leaves = app.descendants(matching: .menuItem)
        // The RED gate: until the commands exist, none of TOM's titles will.
        // The failure message dumps what the bar *does* hold of TOM's seven.
        let undo = leaves.matching(NSPredicate(format: "title == %@", "Undo Last Restore")).firstMatch
        XCTAssertTrue(
            undo.waitForExistence(timeout: 10),
            "TOM's menu bar carries no commands of its own yet. Bar:\n\(Self.describe(leaves))"
        )

        // Seven titles, in menu-bar order, filtered out of the flattened bar
        // (the bar also holds the system's own items; those are the system's
        // to order).
        let titles = leaves.allElementsBoundByIndex.map(\.title)
        XCTAssertEqual(
            titles.filter { Self.tomTitles.contains($0) },
            Self.tomTitles,
            "expected the seven titles in order; bar:\n\(Self.describe(leaves))"
        )

        // A fresh database has written no undo copy, so the app knows it
        // cannot honour the command — greyed from the first redraw, readable
        // from the closed bar (file header). Every other item answers
        // whatever the database can actually do when reached (see
        // CommandRouter.setAvailable for why only undo is pre-greyed), so
        // none of them is grey here.
        XCTAssertFalse(undo.isEnabled, "fresh database, nothing to undo; saw \(Self.describe(undo))")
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
