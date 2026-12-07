import XCTest

// Task 8: the shell — the split view the spec's Navigation section decides
// (sidebar Due / Calendar / People, Search below the divider, commands
// deep-linking into destinations). Row and heading identifiers are literals
// written at each call site — the `TomAppSession` discipline; the product's
// `TomIdentifiers` holds the same strings, and a rename the tests can't see
// is exactly what this file is for. The Calendar plan (Task 6) added a row;
// a later decision (2026-11-17) moved Calendar to stand right after Due; the
// Items plan (2026-12-07) added the open-items queue between Due and
// Calendar — the row order is pinned below as well as listed. The feeds
// screen left the rail for the Settings window's Feeds tab, so the rail is
// four rows now — the order witness below pins that too.
//
// What fires a control here, after Task 4's spike and Task 8's attribute
// dump: menu-bar leaf clicks and text typed at the focused field arrive every
// run; no synthesized mouse event has ever reached window contents (runs
// 16–23). A third channel was tried and deleted with this task — a raw
// accessibility press (`AXUIElementPerformAction`, the activation VoiceOver
// uses). The dump proved it dead at source, not merely unproven: the runner
// process is not accessibility-trusted (`AXIsProcessTrusted()` false), and
// every raw-AX attribute copy returned -25211 (`kAXErrorAPIDisabled`) — the
// walk could not even read the app's window list. Granting Accessibility to
// the xctrunner is a fragile manual step on this machine; the menu is the
// proven arm, so sidebar selection is pinned through the commands that
// deep-link into it.
//
// The chord itself (⌘F, ⌘⇧F) is pinned by TomKit's declaration tests (Task
// 7's finding: no ⌘ reads back off this SDK's bar, and the CGEvent chord
// channel is dead here); what this test pins is that the command *selects*.
// The People row stays without a selection proof of its own: no TomCommand
// leads to People, and with mouse and AX both inert nothing can press a row
// — the task that owns the People screen's firing surface (its "New Person…"
// command, ⌘N) inherits that proof, and this file will not pretend otherwise.
//
// Row titles assert through `value`, not `label` or `title`: the dump found a
// List row (kind 48) with both of those empty and its title in `value` —
// which is also the channel the retired identifier-tap spike used to read
// Text, so it is this SDK's content attribute.

@MainActor
final class ShellTests: XCTestCase {
    func testSidebarAndSelection() throws {
        let app = TomAppSession.launch(dbDirectory: TomAppSession.scratch(prefix: "shell"))
        defer { app.terminate() }

        // The queue is what the shell shows at its first beat — the old app's home
        // screen was the queue — and the sidebar carries four rows, each
        // titled and identified; search is the toolbar's field, not a row,
        // and the feeds screen lives in the Settings window's Feeds tab,
        // not on the rail.
        try TomAppSession.wait(app, identifier: "due")
        for (row, title) in [
            ("section-due", "Due"), ("section-items", "Items"),
            ("section-calendar", "Calendar"), ("section-people", "People"),
        ] {
            let element = TomAppSession.element(app, identifier: row)
            XCTAssertTrue(element.waitForExistence(timeout: 10), "no sidebar row \"\(row)\"")
            XCTAssertEqual(element.value as? String, title, "sidebar row \"\(row)\" must read \"\(title)\"")
        }
        // The order the rows paint in is part of the shell's promise — the
        // open items sit second, right after the queue, the month third —
        // and this is the only witness that can see it: nothing else in the
        // suite reads a row's position. Frames are trustworthy here (the
        // calendar cell test already trusts containment); comparing each
        // pair's vertical centre reads top-to-bottom order without caring
        // where the gaps fall.
        let topToBottom = ["section-due", "section-items", "section-calendar", "section-people"]
            .map { TomAppSession.element(app, identifier: $0) }
        for (earlier, later) in zip(topToBottom, topToBottom.dropFirst()) {
            XCTAssertLessThan(
                earlier.frame.midY, later.frame.midY,
                "sidebar rows out of order: \"\(earlier.identifier)\" must sit above \"\(later.identifier)\""
            )
        }
        XCTAssertFalse(
            TomAppSession.element(app, identifier: "section-search").exists,
            "search kept a sidebar row beside its toolbar field"
        )
        XCTAssertTrue(
            TomAppSession.searchField(app).waitForExistence(timeout: 10),
            "the window toolbar carries no search field"
        )
        // The detail holds the queue, not People: the swap has to be a swap.
        XCTAssertFalse(TomAppSession.element(app, identifier: "people").exists)

        // A command deep-links into its destination: "Search…" (⌘F) selects
        // Search through the shell's root claim, and the first beat's queue
        // is gone — the detail swapped, it did not stack.
        try TomAppSession.menu(app, "View", "Search…")
        try TomAppSession.wait(app, identifier: "search")
        XCTAssertFalse(TomAppSession.element(app, identifier: "due").exists)
        // And the command hands the toolbar field the caret even after a
        // navigation — the grant a detail's own field never got here.
        try TomAppSession.enterSearch(app, "zzz")
        XCTAssertEqual(TomAppSession.searchText(app), "zzz")

        // And again for "Calendar Feeds…" (⌘⇧F): the Settings window opens at
        // the Feeds tab — a separate window, so the main window's search
        // screen stays exactly where it was.
        try TomAppSession.menu(app, "View", "Calendar Feeds…")
        try TomAppSession.wait(app, identifier: "feeds")
        XCTAssertTrue(TomAppSession.element(app, identifier: "search").exists)
    }
}
