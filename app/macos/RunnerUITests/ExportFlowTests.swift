import Foundation
import XCTest

// Port of the old export suite's save/cancel beats — the native answer to
// the old export dialog's prose. The old app drove its beats through a
// `MissingPluginException` fallback (a widget test has no save panel, so the
// fake written there lands in a temp directory); the native shell always has
// the real `NSSavePanel`, so these tests drive the real panel, exactly as the
// plan's shared preamble demands: ⌘⇧G to a scratch path, Return to accept.
// The old-suite fallback beat is not ported (ruling: the panel always exists
// natively; cancel says "Export cancelled" and writes nothing).
//
// The success sentence names the file the user chose (`Exported to <path>`),
// and the file is checked where the old app checked it — parsed, its array lengths
// against what `currentCounts` would say for the seeded database: one person,
// one meeting, one open item, no feeds, no events (ruling: the document
// carries no counts field; the lengths are the counts). The seed is the old app's:
// Alice weekly, one Sync meeting, one open "ship it" item.
//
// The keyboard beats ride proven channels only: menu leaf press for the
// command, typed keys at the focused field (the panel focuses its name field
// by AppKit default, the go-to sheet focuses its own field, and a Return
// typed at a focused field fires the window's default button — `tap`'s
// rule). This port's run answered the ledger's known unknown about pressing
// panel buttons: the save panel is hosted out-of-process, so its name field
// bridges into the app's query tree but its Save/Cancel buttons do not —
// and its own keys still reach it, because typed keys go to the focused
// element wherever it lives. The panel's keys are its buttons: Return is
// Save, Escape is Cancel, and that is how both beats are driven.

@MainActor
final class ExportFlowTests: XCTestCase {
    /// Serializes a seed document, as in the other flow tests.
    private func seed(_ payload: [String: Any]) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: payload)
        return String(decoding: data, as: UTF8.self)
    }

    /// The database the old app's export test seeded: one person, one meeting with
    /// one open item, and the "never" interval so no feed pass stirs while
    /// the panel is being driven.
    private func exportSeed() throws -> String {
        try seed([
            "people": [[
                "name": "Alice", "email": "alice@example.com",
                "cadence": "weekly", "anchorDaysAgo": 20,
            ]],
            "meetings": [[
                "person": "Alice", "occurredDaysAgo": 2, "summary": "Sync",
                "items": [["text": "ship it"]],
            ]],
            "never": true,
        ])
    }

    /// The save panel's focused text field — the name field while the panel
    /// stands alone, the go-to sheet's field while that sheet is open. The
    /// predicate re-resolves on every read, so the same query answers both
    /// moments; exactly one field holds focus at a time.
    private func focusedField(_ app: XCUIApplication) -> XCUIElement {
        app.textFields.matching(
            NSPredicate(format: "hasKeyboardFocus == 1")
        ).firstMatch
    }

    /// The old app's save beat: the suggested name is the plan's (a local stamp in
    /// `tom-backup-…json`), the path the user chooses wins over it, the file
    /// parses to the whole database, and the banner names the chosen path.
    func testExportWritesChosenFileAndNamesThePath() throws {
        let directory = TomAppSession.scratch(prefix: "export-save")
        let app = TomAppSession.launch(
            dbDirectory: directory, seed: try exportSeed(), section: "due"
        )
        defer { app.terminate() }
        try TomAppSession.wait(app, identifier: "due")

        try TomAppSession.menu(app, "File", "Export Backup…")
        // The panel's gate is its focused name field, not a button: the save
        // panel is hosted out-of-process, and the machine fact this port
        // learned is that its field bridges into the app's query tree while
        // its buttons do not. Everything the panel needs can still be said
        // on the keyboard, which is also what a user's hands do.
        let nameField = focusedField(app)
        XCTAssertTrue(
            nameField.waitForExistence(timeout: 10),
            "the export command never opened its panel (no focused name field)"
        )

        // The panel proposes the plan's name — `tom-backup-` plus the local
        // stamp. The extension is deliberately absent from what the field
        // reports: AppKit shows the basename and manages the extension
        // itself, so a missing `.json` here is the panel speaking, not the
        // product falling silent (the written file settles that).
        let suggested = nameField.value as? String ?? ""
        XCTAssertTrue(
            suggested.hasPrefix("tom-backup-"),
            "the panel proposed \(suggested.isEmpty ? "nothing" : "\"\(suggested)\"") instead of a tom-backup stamp name"
        )

        // The user's move: ⌘⇧G, the full path typed at the go-to field, a
        // Return to accept it — and AppKit gives the name field back holding
        // the basename.
        let chosen = directory.appendingPathComponent("chosen-by-user.json")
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

        // Written where the user pointed, and it is the whole database.
        let deadline = Date().addingTimeInterval(10)
        while !FileManager.default.fileExists(atPath: chosen.path), Date() < deadline {
            usleep(100_000)
        }
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: chosen.path),
            "the panel never wrote \(chosen.lastPathComponent)"
        )
        let data = try Data(contentsOf: chosen)
        let doc = try XCTUnwrap(
            JSONSerialization.jsonObject(with: data) as? [String: Any],
            "the written file is not a JSON document"
        )
        XCTAssertEqual(doc["version"] as? Int, 1)
        XCTAssertTrue(
            (doc["exported_at"] as? String ?? "").hasSuffix("Z"),
            "the export stamp is not a UTC instant"
        )
        let people = try XCTUnwrap(doc["people"] as? [[String: Any]])
        XCTAssertEqual(people.count, 1)
        XCTAssertEqual(people.first?["name"] as? String, "Alice")
        let meetings = try XCTUnwrap(doc["meetings"] as? [[String: Any]])
        XCTAssertEqual(meetings.count, 1)
        XCTAssertEqual(meetings.first?["summary"] as? String, "Sync")
        let items = try XCTUnwrap(doc["action_items"] as? [[String: Any]])
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items.first?["status"] as? String, "open")
        XCTAssertEqual((doc["calendar_feeds"] as? [Any])?.count ?? -1, 0)
        XCTAssertEqual((doc["calendar_events"] as? [Any])?.count ?? -1, 0)

        // And the sentence the old app showed on a snackbar is the banner here —
        // naming the path the user chose, not the suggested name.
        let banner = app.descendants(matching: .any).matching(
            NSPredicate(format: "value CONTAINS %@ AND value CONTAINS %@", "Exported to", "chosen-by-user.json")
        ).firstMatch
        XCTAssertTrue(
            banner.waitForExistence(timeout: 10),
            "no banner named the file the export wrote"
        )
    }

    /// The old app's cancel beat: the banner says "Export cancelled" in its exact
    /// words, the panel goes away, and nothing was written anywhere the seed
    /// could have aimed.
    func testExportCancelSaysCancelledAndWritesNothing() throws {
        let directory = TomAppSession.scratch(prefix: "export-cancel")
        let app = TomAppSession.launch(
            dbDirectory: directory, seed: try exportSeed(), section: "due"
        )
        defer { app.terminate() }
        try TomAppSession.wait(app, identifier: "due")

        try TomAppSession.menu(app, "File", "Export Backup…")
        let nameField = focusedField(app)
        XCTAssertTrue(
            nameField.waitForExistence(timeout: 10),
            "the export command never opened its panel (no focused name field)"
        )
        // Escape is Cancel — AppKit gives the panel's Cancel button that key
        // equivalent, and typed keys reach the focused field wherever the
        // panel is hosted. An accessibility press of the button was tried
        // first and does not reach this out-of-process panel; the key is the
        // channel the ledger now records.
        nameField.typeText("\u{1b}")

        XCTAssertTrue(
            TomAppSession.textElementContaining(app, "Export cancelled")
                .waitForExistence(timeout: 10),
            "the cancel never said the old app's sentence"
        )
        // The panel has left when nothing holds keyboard focus again: the
        // due screen underneath owns no text field at all.
        var panelStands = true
        let gone = Date().addingTimeInterval(10)
        while panelStands, Date() < gone {
            panelStands = focusedField(app).exists
            usleep(100_000)
        }
        XCTAssertFalse(panelStands, "the panel stood after its Escape was pressed")

        // Nothing written: neither the suggested name nor a user-chosen one
        // landed in the scratch directory (the database itself is tom.db —
        // no file here is allowed to be an export).
        let entries = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        XCTAssertFalse(
            entries.contains { $0.hasPrefix("tom-backup-") || $0.hasPrefix("chosen-by-user") },
            "the cancelled export wrote \(entries.filter { $0.hasPrefix("tom-backup-") || $0.hasPrefix("chosen-by-user") })"
        )
    }
}
