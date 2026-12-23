import Foundation
import XCTest

// The Excel export door's beats, driven through the same proven channels the
// backup export's suite rides: the menu leaf (or the ⌘⇧E chord) for the
// command — both now open the export sheet, and the sheet's Export is fired
// through the debug walk's activation (the button's own code); the save panel's
// focused name field as its gate (its Save/Cancel buttons never bridge into
// the app's query tree, its keys always reach it), ⌘⇧G plus a typed path plus
// a Return for the save. The written file is checked the way a workbook
// can be checked from the runner side: its first two bytes are the zip magic
// — the content itself is the core's business, pinned by its own tests. The
// range's two witnesses ride the walk's value stops: a recent week that
// covers recent 1:1s, and an ancient window that covers none.

@MainActor
final class MeetingsExportTests: XCTestCase {
    /// Two people with saved 1:1s — Alice's older one carries the notes this
    /// export exists to carry — and the "never" interval so no feed pass stirs
    /// while the panel is being driven.
    private func meetingsSeed() throws -> String {
        try seed([
            "people": [
                ["name": "Alice", "cadence": "weekly"],
                ["name": "Bob", "cadence": "weekly"],
            ],
            "meetings": [
                [
                    "person": "Alice", "occurredDaysAgo": 9, "summary": "Weekly sync",
                    "notes": "Decided to split, the work\nNext: draft",
                ],
                ["person": "Alice", "occurredDaysAgo": 2, "summary": "Weekly sync"],
                ["person": "Bob", "occurredDaysAgo": 4, "summary": "B sync"],
            ],
            "never": true,
        ])
    }

    /// The save panel's focused text field — the name field while the panel
    /// stands alone, the go-to sheet's field while that sheet is open.
    private func focusedField(_ app: XCUIApplication) -> XCUIElement {
        app.textFields.matching(
            NSPredicate(format: "hasKeyboardFocus == 1")
        ).firstMatch
    }

    /// Whether the export sheet still stands — its range switch is the
    /// element only the sheet draws.
    private func sheetStanding(_ app: XCUIApplication) -> Bool {
        app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier == %@", "export-range")
        ).firstMatch.exists
    }

    func testExportWritesAWorkbookAndNamesThePath() throws {
        let directory = TomAppSession.scratch(prefix: "meetings-save")
        let app = TomAppSession.launch(
            dbDirectory: directory, seed: try meetingsSeed(), section: "due"
        )
        defer { app.terminate() }
        try TomAppSession.wait(app, identifier: "due")

        try TomAppSession.menu(app, "File", "Export 1:1s…")
        // The menu leaf opens the sheet, not the panel: the walk's Export
        // activation is the button's own code, and the flow behind it runs.
        try TomAppSession.focus(app, identifier: "export-go")
        try TomAppSession.activate(app)
        let nameField = focusedField(app)
        XCTAssertTrue(
            nameField.waitForExistence(timeout: 10),
            "the export sheet's Export never opened the panel (no focused name field)"
        )

        // The panel proposes the workbook's stamped name.
        let suggested = nameField.value as? String ?? ""
        XCTAssertTrue(
            suggested.hasPrefix("tom-one-on-ones-"),
            "the panel proposed \(suggested.isEmpty ? "nothing" : "\"\(suggested)\"") instead of a tom-one-on-ones stamp name"
        )

        // The user's move: ⌘⇧G, the full path typed at the go-to field, a
        // Return to accept it — and AppKit gives the name field back holding
        // the basename.
        let chosen = directory.appendingPathComponent("chosen.xlsx")
        try TomAppSession.chord(app, "⇧g")
        let goTo = focusedField(app)
        XCTAssertTrue(
            goTo.waitForExistence(timeout: 10),
            "the go-to sheet never focused its field"
        )
        goTo.typeText(chosen.path + "\r")
        let named = focusedField(app)
        XCTAssertTrue(
            named.waitForExistence(timeout: 10),
            "no field held focus after the go-to sheet closed"
        )
        named.typeText("\r") // the panel's default Save button

        let deadline = Date().addingTimeInterval(10)
        while !FileManager.default.fileExists(atPath: chosen.path), Date() < deadline {
            usleep(100_000)
        }
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: chosen.path),
            "the panel never wrote \(chosen.lastPathComponent)"
        )
        // A workbook is a zip: its magic is the runner side's honest check,
        // the sheet content is the core's own tests' business.
        let data = try Data(contentsOf: chosen)
        XCTAssertEqual(
            data.prefix(2), Data([0x50, 0x4B]),
            "the written file is not a zip (no PK magic)"
        )

        // The banner names the file the user chose.
        let banner = app.descendants(matching: .any).matching(
            NSPredicate(format: "value CONTAINS %@ AND value CONTAINS %@", "Exported to", "chosen.xlsx")
        ).firstMatch
        XCTAssertTrue(
            banner.waitForExistence(timeout: 10),
            "no banner named the file the export wrote"
        )
    }

    func testChordOpensThePanelTheMenuLeafOpens() throws {
        let directory = TomAppSession.scratch(prefix: "meetings-chord")
        let app = TomAppSession.launch(
            dbDirectory: directory, seed: try meetingsSeed(), section: "due"
        )
        defer { app.terminate() }
        try TomAppSession.wait(app, identifier: "due")

        try TomAppSession.chord(app, "⇧e")
        // The chord opens what the menu opens — the sheet, witnessed by its
        // own Cancel: the walk's cancel stop is the sheet's.
        try TomAppSession.focus(app, identifier: "cancel")
        try TomAppSession.activate(app)
        // The sheet is gone: nothing focused, no range switch standing.
        usleep(300_000)
        XCTAssertFalse(
            focusedField(app).exists,
            "the sheet's cancel left something focused"
        )
        XCTAssertFalse(
            sheetStanding(app),
            "the sheet is still standing after its cancel"
        )
    }

    func testEmptyDatabaseRefusesWithoutAPanel() throws {
        let directory = TomAppSession.scratch(prefix: "meetings-empty")
        let app = TomAppSession.launch(
            dbDirectory: directory, seed: try seed(["never": true]), section: "due"
        )
        defer { app.terminate() }
        try TomAppSession.wait(app, identifier: "due")

        try TomAppSession.menu(app, "File", "Export 1:1s…")
        try TomAppSession.focus(app, identifier: "export-go")
        try TomAppSession.activate(app)

        // The core's refusal is a banner, and no panel ever stands: a save
        // panel would leave a focused name field, and none may appear.
        XCTAssertTrue(
            TomAppSession.textElementContaining(app, "No 1:1s to export yet")
                .waitForExistence(timeout: 10),
            "the empty export never said its sentence"
        )
        // Give any (wrongly opened) panel time to show, then check once: the
        // flow opens no panel at all, so nothing will close it in the
        // meantime.
        usleep(300_000)
        XCTAssertFalse(
            focusedField(app).exists,
            "a panel stood for an empty export"
        )
    }

    func testAncientRangeRefusesWithoutAPanel() throws {
        let directory = TomAppSession.scratch(prefix: "meetings-ancient")
        let app = TomAppSession.launch(
            dbDirectory: directory, seed: try meetingsSeed(), section: "due"
        )
        defer { app.terminate() }
        try TomAppSession.wait(app, identifier: "due")

        try TomAppSession.menu(app, "File", "Export 1:1s…")
        // The walk's ancient stop turns the range on at a window four hundred
        // days back — a window the seed's 1:1s cannot fall inside.
        try TomAppSession.focus(app, identifier: "range-ancient")
        try TomAppSession.activate(app)
        try TomAppSession.focus(app, identifier: "export-go")
        try TomAppSession.activate(app)

        // The range's own sentence — a different fact from the empty
        // database's — and no panel ever stands.
        XCTAssertTrue(
            TomAppSession.textElementContaining(app, "No 1:1s in the selected date range")
                .waitForExistence(timeout: 10),
            "the ancient range never said its sentence"
        )
        usleep(300_000)
        XCTAssertFalse(
            focusedField(app).exists,
            "a panel stood for a range that matched nothing"
        )
    }

    func testRecentWeekRangeExportsTheWorkbook() throws {
        let directory = TomAppSession.scratch(prefix: "meetings-recent-week")
        let app = TomAppSession.launch(
            dbDirectory: directory, seed: try meetingsSeed(), section: "due"
        )
        defer { app.terminate() }
        try TomAppSession.wait(app, identifier: "due")

        try TomAppSession.menu(app, "File", "Export 1:1s…")
        // The walk's recent-week stop turns the range on at the last seven
        // days — the seed's 2- and 4-day 1:1s fall inside, the 9-day one
        // does not. Row-level pinning is the core's business; the
        // runner-side honest check stays the zip.
        try TomAppSession.focus(app, identifier: "range-recent-week")
        try TomAppSession.activate(app)
        try TomAppSession.focus(app, identifier: "export-go")
        try TomAppSession.activate(app)

        let nameField = focusedField(app)
        XCTAssertTrue(
            nameField.waitForExistence(timeout: 10),
            "the ranged export never opened the panel (no focused name field)"
        )
        let chosen = directory.appendingPathComponent("ranged.xlsx")
        try TomAppSession.chord(app, "⇧g")
        let goTo = focusedField(app)
        XCTAssertTrue(
            goTo.waitForExistence(timeout: 10),
            "the go-to sheet never focused its field"
        )
        goTo.typeText(chosen.path + "\r")
        let named = focusedField(app)
        XCTAssertTrue(
            named.waitForExistence(timeout: 10),
            "no field held focus after the go-to sheet closed"
        )
        named.typeText("\r") // the panel's default Save button

        let deadline = Date().addingTimeInterval(10)
        while !FileManager.default.fileExists(atPath: chosen.path), Date() < deadline {
            usleep(100_000)
        }
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: chosen.path),
            "the panel never wrote \(chosen.lastPathComponent)"
        )
        let data = try Data(contentsOf: chosen)
        XCTAssertEqual(
            data.prefix(2), Data([0x50, 0x4B]),
            "the written file is not a zip (no PK magic)"
        )
        let banner = app.descendants(matching: .any).matching(
            NSPredicate(format: "value CONTAINS %@ AND value CONTAINS %@", "Exported to", "ranged.xlsx")
        ).firstMatch
        XCTAssertTrue(
            banner.waitForExistence(timeout: 10),
            "no banner named the file the ranged export wrote"
        )
    }
}