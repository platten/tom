import Foundation
import XCTest

// Port of the old restore suite — the native answer to
// the old restore dialog's prose. The old app drove its beats through injected file
// choosers and two seeded in-memory databases; the native shell always has the
// real `NSOpenPanel`, so these tests drive the real panel, and the two
// databases are two launched instances over scratch directories — a first
// instance exports a real backup read off disk (the old app's header rule), and a
// second restores it. The refuse beats restore files the test writes itself
// (garbage, a version-2 rewrite), which is also the old app's design.
//
// The panel beats ride the accessibility tree, and a witnessed GREEN run's
// own hierarchy dumps settled three things its failures left open. One: the
// panels bridge into TOM's tree fully — a Dialog identified `open-panel` or
// `save-panel`, browser rows and both buttons among its children, at every
// beat — so the gate timeouts blamed on panel *unreachability* were really a
// stuck file-replacement sheet, a channel problem, not a wall. Two: the panel
// service remembers the last *committed* directory per client bundle id across
// launches and tests (witness: a restore beat's fresh panel opened on another
// beat's save directory), so every launch below aims its panels at its own
// files directory through the debug `TOM_TEST_PANEL_DIR` seam instead of
// inheriting whatever memory the last launch left. Three: the open panel's
// ColumnView rows report frames far offscreen from their dialog, so a row
// `click()` dies with "Unable to find hit point" — selection by hand has
// nothing clickable to aim at. Four: plain keystrokes reach that panel only
// sometimes — green3's `app.typeText` of a file name selected its row and
// won the refusal in one launch and watched the same typing die in mid-air
// in four others of the very same run, and green2's ⇧G chord never raised
// the go-to sheet at all, while *element-targeted* typing at the save
// panel's name field never once failed — and the open panel has no field of
// its own to aim such typing at. So a file is chosen by *naming* it to the
// launch (`TOM_TEST_PANEL_FILE`): the panel opens on it selected, and the
// beat presses the panel's real Open button — the Cancel button's press
// passed as a witnessed green, the URL grant and the app's read of the file
// are fully real, and only the finger-selection is the launch's fact.
//
// Export drives its save panel on the keys `ExportFlowTests` proved for it:
// the base name typed at the focused name field (AppKit keeps the `.json`
// extension for itself), Return as the save — and the beat waits for the
// `save-panel` dialog to *leave* before believing the file exists, because a
// leftover of a previous run can raise a replacement sheet while `fileExists`
// truthfully answers about the leftover. That is why every beat's files
// directory carries a run-unique UUID: the runner's temporary directory
// persists across runs, and fixed file names survived into the next run's
// panels.
//
// Inside the confirmation dialog a bare Escape is likewise untried on this
// machine (and the deep-suite tail has denied typed keys to the app's own
// window before), so a dialog cancel is pressed as the debug walk presses
// anything else: a hop to the sheet's Cancel and a logical activation. The
// Escape shortcut stays production's gift to real keyboards; it is simply not
// a channel these tests can vouch for.
//
// One channel lesson moved a reader: the undo card is a whole-card Button,
// and on macOS a Button gives its text no children and no `value` — the text
// lives in `label` (the feed-problem banner commit established it). A reader
// watching the card's `value` would stay silent with the card on screen, so
// every undo-card read here is a predicate on `identifier` AND `label`, which
// is also the attribute the production card sets deliberately.
//
// Section changes ride the two debug menu leaves ("Go to Due List" and its
// new twin "Go to People") because sidebar row clicks are inert to
// synthesis (the Task 12 ruling that added the first leaf). The beats that
// walk focus inside the confirmation dialog launch in the due section, where
// the due screen is the only other focus-report author and stands down while
// the sheet is up; the beats that only read sentences and rows have no walk
// to disturb and choose whichever section their row checks live in.
//
// One old-suite beat has no home here: the copy deleted by hand before pressing
// the undo card needs the slot as a *file* the test deletes, and the runner
// has no hands either side of that wall — not inside TOM's container, and not
// under `/private/tmp` either (witnessed refusals on both). Its three
// answers — the sentence, no dialog, the offer gone — are pinned one layer
// down, in TomKit's `UndoRestoreTests`, where the test owns the directory the
// slot stands in.

@MainActor
final class RestoreFlowTests: XCTestCase {
    /// Serializes a seed document, as in the other flow tests.
    private func seed(_ payload: [String: Any]) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: payload)
        return String(decoding: data, as: UTF8.self)
    }

    /// The database the old app's export test seeded — the restoring *file*'s origin:
    /// one person, one meeting, one open item, and `never` so no feed pass
    /// stirs while a panel is being driven.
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

    /// The database being restored *into*: two people and nothing else, so
    /// the undo's sentence reads exactly "Undid the last restore 2 people"
    /// and every replacement is visible in the people list.
    private func restoreSeed() throws -> String {
        try seed([
            "people": [
                ["name": "Bob", "email": "bob@example.com", "cadence": "weekly", "anchorDaysAgo": 10],
                ["name": "Carol", "cadence": "none", "anchorDaysAgo": 5],
            ],
            "never": true,
        ])
    }

    /// The panel's focused text field — the save panel's name field, the
    /// go-to sheet's field; the predicate re-resolves on every read (the
    /// ExportFlowTests beat established both moments).
    private func focusedField(_ app: XCUIApplication) -> XCUIElement {
        app.textFields.matching(
            NSPredicate(format: "hasKeyboardFocus == 1")
        ).firstMatch
    }

    /// A parking place for backup files the beats exchange, unique to *this
    /// run*. Not inside TOM's container: a witnessed RED run showed the test
    /// runner cannot create anything under `…/Containers/com.platen.tom/Data/`
    /// at all ("Operation not permitted" on every one), while ExportFlowTests
    /// had proved the runner can *read* beside the database it watches —
    /// files inside went in only through panels, written by the app. The
    /// runner's own temporary directory is writable by it whatever its
    /// sandbox state, and a sandboxed TOM reaches those files exactly the way
    /// a real user's export reaches files anywhere else outside the container:
    /// through the user-selected read-write grant the panel hands back. The
    /// run-unique UUID is not decoration: that directory *persists across
    /// xcodebuild runs*, and a witnessed GREEN run watched fixed file names
    /// survive from the previous run into a save panel that then raised its
    /// file-replacement sheet at a name the beat thought it was proposing
    /// fresh — while `fileExists` greened on the leftover.
    private func filesRoot(_ prefix: String) throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    /// The copy the restore writes beside the database it replaces. Tests
    /// hold this as a *path* only — the undo card names it in its label, and
    /// that is how the beats read it. They do not open it inside TOM's
    /// container: the runner cannot reach in there (the `filesRoot` ruling —
    /// creation was witnessed denied, and reading is the same wall), so a
    /// `Data(contentsOf:)` here would throw mid-beat and abort the rest of
    /// the class, and even a non-throwing `fileExists` answers "false" to a
    /// path the sandbox hides, which is a lie dressed as a pass. Where a
    /// copy's presence or absence matters, the beats read what the app reads
    /// — the undo card standing or not on the due screen. The one beat that
    /// ever needed the copy as a *file* (deleted by hand) is not here — the
    /// file's own header says where that moved and why.
    private func slot(in databaseDirectory: URL) -> URL {
        databaseDirectory
            .appendingPathComponent("backups", isDirectory: true)
            .appendingPathComponent("before-restore.json")
    }

    /// The old app's save beat, on the keys `ExportFlowTests` proved for the save
    /// panel — the name field bridges to the test, the panel's buttons do
    /// not, so Return is the save. Only the *base* name is typed: the field
    /// holds its proposed name with the extension kept apart from it, and
    /// AppKit keeps `.json` for itself. The beat then waits for the panel's
    /// dialog to leave before polling the file, because a save that is stuck
    /// on a replacement sheet has written nothing while a leftover file
    /// stands where the poll will look (the `filesRoot` comment).
    private func exportViaPanel(_ app: XCUIApplication, to file: URL) throws {
        try TomAppSession.menu(app, "File", "Export Backup…")
        let nameField = focusedField(app)
        XCTAssertTrue(
            nameField.waitForExistence(timeout: 10),
            "the export command never opened its panel (no focused name field)"
        )
        nameField.typeText(file.deletingPathExtension().lastPathComponent + "\r")
        let panel = app.descendants(matching: .any).matching(identifier: "save-panel").firstMatch
        XCTAssertTrue(
            panel.waitForNonExistence(timeout: 15),
            "the save panel never closed — a file-replacement sheet may be waiting on a name that already exists"
        )
        let deadline = Date().addingTimeInterval(10)
        while !FileManager.default.fileExists(atPath: file.path), Date() < deadline {
            usleep(100_000)
        }
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: file.path),
            "the save panel closed without writing \(file.lastPathComponent)"
        )
    }

    /// The open panel as the app sees it: a Dialog bridged into the app's
    /// accessibility tree under the identifier `open-panel` — the failing
    /// GREEN run's hierarchy dumps name it at every beat, with the browser
    /// rows and both buttons among its children.
    private func restorePanel(_ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: "open-panel").firstMatch
    }

    /// One of the panel's own buttons, by the identifier the dumps name it
    /// with — `OKButton` (titled "Open", disabled until something is
    /// selected) and `CancelButton`.
    private func panelButton(_ app: XCUIApplication, _ identifier: String) -> XCUIElement {
        restorePanel(app).buttons.matching(identifier: identifier).firstMatch
    }

    /// Opens the restore panel and gates on the thing itself: nothing else
    /// in the app carries the `open-panel` identifier, so a beat that fails
    /// here failed at the command, honestly. (The dumps proved the panel
    /// *was* opening all along while the old ⇧G gate timed out — the gate
    /// was aimed at a channel the panel never answered.) The wait is a
    /// generous one because the launch's process may still be settling into
    /// its panel while an older launch's memory lingers.
    private func openRestore(_ app: XCUIApplication) throws {
        try TomAppSession.menu(app, "File", "Restore from Backup…")
        XCTAssertTrue(
            restorePanel(app).waitForExistence(timeout: 15),
            "the restore command never opened its panel (no open-panel dialog)"
        )
    }

    /// Chooses the file the launch named: gate on the Open button becoming
    /// enabled, then press. Selection is not driven by hand here — plain
    /// keystrokes reached this panel in one green3 launch and died in four,
    /// and its rows refuse hit-targeting (the header's second paragraph) —
    /// so a typed selection would make every beat a coin-flip. The launch
    /// hands the panel a URL (`TomAppSession.launch`'s `panelFile`) and
    /// AppKit opens standing on it; the enabled poll is the witness that
    /// this really happened — a panel that ignored its URL leaves Open
    /// disabled, and this gate fails honestly rather than the beat greening
    /// on a file nobody selected. The press is real: the same kind of button
    /// the panel-cancel beat pressed green.
    private func pickFile(_ app: XCUIApplication, _ file: URL) throws {
        let open = panelButton(app, "OKButton")
        XCTAssertTrue(
            open.waitForExistence(timeout: 10),
            "the restore panel opened with no Open button"
        )
        let deadline = Date().addingTimeInterval(10)
        while !open.isEnabled, Date() < deadline {
            usleep(100_000)
        }
        XCTAssertTrue(
            open.isEnabled,
            "the panel never arrived on \(file.lastPathComponent) selected — its launch named that file to pre-select (`TomAppSession.launch`'s `panelFile`), so a disabled Open means the seam never landed, not that a keystroke went missing: there is no keystroke here"
        )
        open.click()
    }

    /// The dialog's own walk: the sheet parks focus on Cancel when it
    /// appears, one hop lands on Replace everything, and the logical
    /// activation presses it (the ArchiveConfirmView protocol).
    private func confirmDialog(_ app: XCUIApplication) throws {
        try TomAppSession.focus(app, identifier: "restore-confirm")
        try TomAppSession.activate(app)
    }

    /// A banner carrying both phrases — the sentence style the export beat
    /// established for banners naming a path.
    private func banner(_ app: XCUIApplication, _ first: String, _ second: String) -> XCUIElement {
        app.descendants(matching: .any).matching(
            NSPredicate(format: "value CONTAINS %@ AND value CONTAINS %@", first, second)
        ).firstMatch
    }

    /// The undo card as a predicate: id and path together. The path rides
    /// `label` because the card is a Button and a Button gives its text no
    /// children and no value on this machine.
    private func undoCard(_ app: XCUIApplication, path: String) -> XCUIElement {
        app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier == %@ AND label CONTAINS %@", "undo-restore", path)
        ).firstMatch
    }

    /// The old app's full confirm beat: the dialog counts the file against the
    /// live database, the confirm replaces every row, the sentence names the
    /// counts and the copy, the copy holds what was there, and its path
    /// stands on the due screen as the way back.
    func testRestoreConfirmReplacesEveryRowAndNamesTheCopy() throws {
        let files = try filesRoot("restore-replace")
        let aliceBackup = files.appendingPathComponent("alice-backup.json")
        let directoryA = TomAppSession.scratch(prefix: "restore-replace-A")
        let first = TomAppSession.launch(
            dbDirectory: directoryA, seed: try exportSeed(), section: "due",
            panelDirectory: files
        )
        defer { first.terminate() }
        try TomAppSession.wait(first, identifier: "due")
        try exportViaPanel(first, to: aliceBackup)
        first.terminate()

        let directoryB = TomAppSession.scratch(prefix: "restore-replace-B")
        let slot = slot(in: directoryB)
        let app = TomAppSession.launch(
            dbDirectory: directoryB, seed: try restoreSeed(), section: "due",
            panelDirectory: files, panelFile: aliceBackup
        )
        defer { app.terminate() }
        try TomAppSession.wait(app, identifier: "due")

        try openRestore(app)
        try pickFile(app, aliceBackup)
        XCTAssertTrue(
            TomAppSession.element(app, identifier: "restore-dialog")
                .waitForExistence(timeout: 10),
            "the restore picked its file but no confirmation dialog came up"
        )
        // The dialog counts the file against this database: header, the
        // five table rows in their fixed order (row-by-row truth rides the
        // people list below), every warning the old app wrote, and the file's own
        // stamp — a real export carries one, so "Taken " is a real time.
        for sentence in ["Restore this backup?", "This database", "Backup", "people", "2"] {
            XCTAssertTrue(
                TomAppSession.textElement(app, sentence).waitForExistence(timeout: 10),
                "the dialog never showed \"\(sentence)\""
            )
        }
        for phrase in [
            "Restoring replaces every row", "can be undone from home",
            "Export your own copy", "Taken ",
        ] {
            XCTAssertTrue(
                TomAppSession.textElementContaining(app, phrase).waitForExistence(timeout: 10),
                "the dialog never said \"\(phrase)\"…"
            )
        }
        try confirmDialog(app)

        XCTAssertTrue(
            banner(app, "Restored 1 person · 1 meeting · 1 item", "copy saved to")
                .waitForExistence(timeout: 10),
            "no banner named the counts the restore promised and the copy it wrote"
        )

        // The old app read the copy's JSON from disk here; this beat cannot — the
        // slot lives inside TOM's container, which the runner has no hands
        // inside of (`slot`'s comment), and a read that throws mid-beat
        // would abort every later beat in this class. What the copy *is
        // for* is fully visible: it exists (the due screen below stands the
        // way back at its exact path, and the path only stands because the
        // app found the file), it was named in the banner just above, and
        // what it will restore is proven two ways downstream — this beat's
        // people list, and the round-trip beat undoing exactly this file.
        try TomAppSession.menu(app, "TOM Test", "Go to People")
        try TomAppSession.wait(app, identifier: "people")
        XCTAssertTrue(
            TomAppSession.textElement(app, "Alice").waitForExistence(timeout: 10),
            "the restored person never arrived in the people list"
        )
        XCTAssertTrue(
            TomAppSession.textElement(app, "Bob").waitForNonExistence(timeout: 10),
            "a person the file does not mention survived the restore"
        )
        XCTAssertTrue(
            TomAppSession.textElement(app, "Carol").waitForNonExistence(timeout: 10),
            "a person the file does not mention survived the restore"
        )

        try TomAppSession.menu(app, "TOM Test", "Go to Due List")
        try TomAppSession.wait(app, identifier: "due")
        XCTAssertTrue(
            undoCard(app, path: slot.path).waitForExistence(timeout: 10),
            "the due screen never offered the way back beside the copy's path"
        )
    }

    /// The two-call rule at the dialog: closing the confirmation is a cancel
    /// with nothing written — not half a restore.
    func testRestoreCancelAtTheDialogWritesNothing() throws {
        let files = try filesRoot("restore-dialog-cancel")
        let ownExport = files.appendingPathComponent("own-export.json")
        let directory = TomAppSession.scratch(prefix: "restore-dialog-cancel")
        let slot = slot(in: directory)
        let app = TomAppSession.launch(
            dbDirectory: directory, seed: try restoreSeed(), section: "people",
            panelDirectory: files, panelFile: ownExport
        )
        defer { app.terminate() }
        try TomAppSession.wait(app, identifier: "people")
        // Restoring one's own fresh export: contents equal live is fine
        // here — the assertion is that cancelling writes nothing at all.
        try exportViaPanel(app, to: ownExport)

        try openRestore(app)
        try pickFile(app, ownExport)
        XCTAssertTrue(
            TomAppSession.textElement(app, "Restore this backup?")
                .waitForExistence(timeout: 10),
            "the restore picked its file but never asked"
        )
        // The sheet's Cancel, walked the way its walk is walked — the walk
        // parks on Cancel when the sheet appears, and the logical press
        // fires it (the header's ruling on bare keys into a sheet; the
        // Escape key equivalent stays production's gift to real keyboards).
        try TomAppSession.focus(app, identifier: "cancel")
        try TomAppSession.activate(app)

        XCTAssertTrue(
            TomAppSession.textElement(app, "Restore cancelled").waitForExistence(timeout: 10),
            "the dialog cancel never said the old app's exact sentence"
        )
        XCTAssertTrue(
            TomAppSession.textElement(app, "Bob").waitForExistence(timeout: 10),
            "the cancelled restore touched the people"
        )
        XCTAssertTrue(
            TomAppSession.textElement(app, "Alice").waitForNonExistence(timeout: 10),
            "the cancelled restore wrote rows anyway"
        )
        // "Nothing was written" read the way the app reads it: the queue
        // offers no way back, because no copy beside the database exists
        // (`slot`'s comment on why no file probe can run here).
        try TomAppSession.menu(app, "TOM Test", "Go to Due List")
        try TomAppSession.wait(app, identifier: "due")
        XCTAssertTrue(
            undoCard(app, path: slot.path).waitForNonExistence(timeout: 10),
            "cancelling at the dialog offered a way back from a copy the cancel was never meant to write"
        )
    }

    /// Cancelling the panel itself says the same sentence and never asks —
    /// the dialog leaf is simply never there.
    func testRestorePanelCancelSaysCancelledAndNeverAsks() throws {
        // Even a panel nobody commits aims at its own directory: the seam is
        // what makes the panel's starting place a fact of this launch rather
        // than a memory of the last one.
        let files = try filesRoot("restore-panel-cancel")
        let directory = TomAppSession.scratch(prefix: "restore-panel-cancel")
        let slot = slot(in: directory)
        let app = TomAppSession.launch(
            dbDirectory: directory, seed: try restoreSeed(), section: "due",
            panelDirectory: files
        )
        defer { app.terminate() }
        try TomAppSession.wait(app, identifier: "due")

        try openRestore(app)
        let cancel = panelButton(app, "CancelButton")
        XCTAssertTrue(
            cancel.waitForExistence(timeout: 10),
            "the restore panel opened without a Cancel button"
        )
        cancel.click() // a cancelled modal panel publishes its sentence directly

        XCTAssertTrue(
            TomAppSession.textElement(app, "Restore cancelled").waitForExistence(timeout: 10),
            "the panel cancel never said the old app's exact sentence"
        )
        XCTAssertTrue(
            TomAppSession.element(app, identifier: "restore-dialog")
                .waitForNonExistence(timeout: 10),
            "a cancelled panel somehow got its question up"
        )
        // Already in the due section: the offer of a way back is the copy's
        // presence, seen by the app instead of by a forbidden file probe.
        XCTAssertTrue(
            undoCard(app, path: slot.path).waitForNonExistence(timeout: 10),
            "the cancelled panel offered a way back from a copy it was never meant to write"
        )
    }

    /// Review Focus 1: a file that is not a readable backup shows Rust's
    /// one-sentence refusal and writes nothing anywhere — no dialog, no copy,
    /// the rows untouched.
    func testRestoreGarbageFileRefusedBeforeAnyDialog() throws {
        let files = try filesRoot("restore-garbage")
        let garbage = files.appendingPathComponent("garbage.json")
        try "not json at all".write(to: garbage, atomically: true, encoding: .utf8)
        let directory = TomAppSession.scratch(prefix: "restore-garbage")
        let slot = slot(in: directory)
        let app = TomAppSession.launch(
            dbDirectory: directory, seed: try restoreSeed(), section: "people",
            panelDirectory: files, panelFile: garbage
        )
        defer { app.terminate() }
        try TomAppSession.wait(app, identifier: "people")

        // No scenery export to navigate the panel any more: the launch aimed
        // the panel at this beat's directory through the seam and named the
        // fixture to stand selected in it, so the beat only has to press
        // Open. (The export that used to sit here existed only to drag the
        // panel service's directory memory along — the seam does that
        // honestly now, which is the whole reason it was built.)
        try openRestore(app)
        try pickFile(app, garbage)

        // Refusals can arrive wrapped in the bridge's sentence, so the core
        // phrase is what is asserted — restore.rs's own words.
        XCTAssertTrue(
            TomAppSession.textElementContaining(app, "not a readable TOM backup")
                .waitForExistence(timeout: 10),
            "the garbage file was not refused in Rust's sentence"
        )
        XCTAssertTrue(
            TomAppSession.element(app, identifier: "restore-dialog")
                .waitForNonExistence(timeout: 10),
            "an unreadable file reached a confirmation dialog"
        )
        XCTAssertTrue(
            TomAppSession.textElement(app, "Bob").waitForExistence(timeout: 10),
            "the refused restore touched the people"
        )
        XCTAssertTrue(
            TomAppSession.textElement(app, "Alice").waitForNonExistence(timeout: 10),
            "the refused restore wrote rows anyway"
        )
        try TomAppSession.menu(app, "TOM Test", "Go to Due List")
        try TomAppSession.wait(app, identifier: "due")
        XCTAssertTrue(
            undoCard(app, path: slot.path).waitForNonExistence(timeout: 10),
            "the refused restore offered a way back from a copy it was never meant to write"
        )
    }

    /// The other refusal: a real export from a future version is read
    /// happily and then named by version — "this backup is version 2" —
    /// before any question is asked.
    func testRestoreVersionTwoFileRefusedBeforeAnyDialog() throws {
        let files = try filesRoot("restore-version")
        let ownExport = files.appendingPathComponent("own-export.json")
        let directory = TomAppSession.scratch(prefix: "restore-version")
        let slot = slot(in: directory)
        let app = TomAppSession.launch(
            dbDirectory: directory, seed: try restoreSeed(), section: "due",
            panelDirectory: files, panelFile: ownExport
        )
        defer { app.terminate() }
        try TomAppSession.wait(app, identifier: "due")
        try exportViaPanel(app, to: ownExport)

        // The old app's rewrite beat: read the real export back, make it claim
        // version 2, write it in place.
        var doc = try XCTUnwrap(
            JSONSerialization.jsonObject(with: try Data(contentsOf: ownExport)) as? [String: Any],
            "the export did not parse back"
        )
        doc["version"] = 2
        try JSONSerialization.data(withJSONObject: doc).write(to: ownExport)

        try openRestore(app)
        try pickFile(app, ownExport)

        XCTAssertTrue(
            TomAppSession.textElementContaining(app, "version 2")
                .waitForExistence(timeout: 10),
            "the too-new backup was not refused by its version"
        )
        XCTAssertTrue(
            TomAppSession.element(app, identifier: "restore-dialog")
                .waitForNonExistence(timeout: 10),
            "a too-new backup reached a confirmation dialog"
        )
        XCTAssertTrue(
            undoCard(app, path: slot.path).waitForNonExistence(timeout: 10),
            "the refused restore offered a way back from a copy it was never meant to write"
        )
    }

    /// The old app's round trip: restore, undo, and the world is back — and after
    /// the undo the card keeps offering, because an undo that re-snapshots
    /// like any other restore is itself undoable (the slot now holds the
    /// restored state, which is what a wrong undo would go back to).
    func testUndoRoundTripRestoresOnceAndKeepsOffering() throws {
        let files = try filesRoot("restore-roundtrip")
        let aliceBackup = files.appendingPathComponent("alice-backup.json")
        let directoryA = TomAppSession.scratch(prefix: "restore-roundtrip-A")
        let first = TomAppSession.launch(
            dbDirectory: directoryA, seed: try exportSeed(), section: "due",
            panelDirectory: files
        )
        defer { first.terminate() }
        try TomAppSession.wait(first, identifier: "due")
        try exportViaPanel(first, to: aliceBackup)
        first.terminate()

        let directoryB = TomAppSession.scratch(prefix: "restore-roundtrip-B")
        let slot = slot(in: directoryB)
        let app = TomAppSession.launch(
            dbDirectory: directoryB, seed: try restoreSeed(), section: "due",
            panelDirectory: files, panelFile: aliceBackup
        )
        defer { app.terminate() }
        try TomAppSession.wait(app, identifier: "due")

        try openRestore(app)
        try pickFile(app, aliceBackup)
        try confirmDialog(app)
        XCTAssertTrue(
            banner(app, "Restored 1 person · 1 meeting · 1 item", "copy saved to")
                .waitForExistence(timeout: 10),
            "the restore leg of the round trip never said its sentence"
        )
        // The old app read the copy's JSON here (`["Bob","Carol"]`); from outside
        // the container the card standing at the exact slot path is the
        // reachable half — the app found a copy there and offers it. What
        // that copy holds is proven behaviorally below: the undo restores
        // this very file and brings Bob and Carol back.
        XCTAssertTrue(
            undoCard(app, path: slot.path).waitForExistence(timeout: 10),
            "the due screen never offered the way back after the restore"
        )

        try TomAppSession.focus(app, identifier: "undo-restore")
        try TomAppSession.activate(app)
        XCTAssertTrue(
            TomAppSession.textElement(app, "Undo the last restore?")
                .waitForExistence(timeout: 10),
            "the undo never asked"
        )
        XCTAssertTrue(
            TomAppSession.textElementContaining(app, "just before that restore")
                .waitForExistence(timeout: 10),
            "the undo's dialog never said when its copy was taken"
        )
        XCTAssertTrue(
            TomAppSession.textElementContaining(app, "can be undone from home")
                .waitForExistence(timeout: 10),
            "the undo's dialog dropped a warning the restore's gives"
        )
        try confirmDialog(app)

        XCTAssertTrue(
            banner(app, "Undid the last restore 2 people", "copy saved to")
                .waitForExistence(timeout: 10),
            "the undo's sentence never named the counts it brought back"
        )
        // What the undo's own copy holds gets its proof below, one door
        // deeper than the old app's file read: pressing the card again restores
        // exactly the state this undo replaced.
        try TomAppSession.menu(app, "TOM Test", "Go to People")
        try TomAppSession.wait(app, identifier: "people")
        XCTAssertTrue(
            TomAppSession.textElement(app, "Bob").waitForExistence(timeout: 10),
            "the undo did not bring the replaced people back"
        )
        XCTAssertTrue(
            TomAppSession.textElement(app, "Carol").waitForExistence(timeout: 10),
            "the undo did not bring the replaced people back"
        )
        XCTAssertTrue(
            TomAppSession.textElement(app, "Alice").waitForNonExistence(timeout: 10),
            "the undo left the restored person in place"
        )

        // The card stays offering (the old restore dialog's comment and
        // its after-undo assertion are the authority here, against the plan
        // line that said "becomes unavailable after").
        try TomAppSession.menu(app, "TOM Test", "Go to Due List")
        try TomAppSession.wait(app, identifier: "due")
        XCTAssertTrue(
            undoCard(app, path: slot.path).waitForExistence(timeout: 10),
            "the undo consumed the way back instead of re-snapshotting"
        )
        // And that re-snapshot holds what it promised: the state this undo
        // replaced. The undo door needs no panel — it reads its own copy —
        // so this leg is the round trip one door deeper, and it is where
        // The old app's `namesInBackup == ["Alice"]` moves to: the second undo
        // restores exactly Alice's world back.
        try TomAppSession.focus(app, identifier: "undo-restore")
        try TomAppSession.activate(app)
        XCTAssertTrue(
            TomAppSession.textElement(app, "Undo the last restore?")
                .waitForExistence(timeout: 10),
            "the standing offer refused to ask when pressed a second time"
        )
        try confirmDialog(app)
        try TomAppSession.menu(app, "TOM Test", "Go to People")
        try TomAppSession.wait(app, identifier: "people")
        XCTAssertTrue(
            TomAppSession.textElement(app, "Alice").waitForExistence(timeout: 10),
            "the undo's copy did not restore the state the undo had replaced"
        )
        XCTAssertTrue(
            TomAppSession.textElement(app, "Bob").waitForNonExistence(timeout: 10),
            "the undo's restore left people the replaced state did not hold"
        )
    }

    /// An undo cancelled at its dialog changes nothing: the restored database
    /// stays, the restore's copy keeps its content, the offer stays.
    func testUndoCancelLeavesTheRestoredDatabaseAlone() throws {
        let files = try filesRoot("restore-undo-cancel")
        let aliceBackup = files.appendingPathComponent("alice-backup.json")
        let directoryA = TomAppSession.scratch(prefix: "restore-undo-cancel-A")
        let first = TomAppSession.launch(
            dbDirectory: directoryA, seed: try exportSeed(), section: "due",
            panelDirectory: files
        )
        defer { first.terminate() }
        try TomAppSession.wait(first, identifier: "due")
        try exportViaPanel(first, to: aliceBackup)
        first.terminate()

        let directoryB = TomAppSession.scratch(prefix: "restore-undo-cancel-B")
        let slot = slot(in: directoryB)
        let app = TomAppSession.launch(
            dbDirectory: directoryB, seed: try restoreSeed(), section: "due",
            panelDirectory: files, panelFile: aliceBackup
        )
        defer { app.terminate() }
        try TomAppSession.wait(app, identifier: "due")

        try openRestore(app)
        try pickFile(app, aliceBackup)
        try confirmDialog(app)
        XCTAssertTrue(
            undoCard(app, path: slot.path).waitForExistence(timeout: 10),
            "the restore leg never stood the card up"
        )

        try TomAppSession.focus(app, identifier: "undo-restore")
        try TomAppSession.activate(app)
        XCTAssertTrue(
            TomAppSession.textElement(app, "Undo the last restore?")
                .waitForExistence(timeout: 10),
            "the undo never asked"
        )
        try TomAppSession.focus(app, identifier: "cancel")
        try TomAppSession.activate(app)

        XCTAssertTrue(
            TomAppSession.textElement(app, "Undo cancelled").waitForExistence(timeout: 10),
            "the undo cancel never said the old app's exact sentence"
        )
        try TomAppSession.menu(app, "TOM Test", "Go to People")
        try TomAppSession.wait(app, identifier: "people")
        XCTAssertTrue(
            TomAppSession.textElement(app, "Alice").waitForExistence(timeout: 10),
            "the cancelled undo touched the restored database"
        )
        XCTAssertTrue(
            TomAppSession.textElement(app, "Bob").waitForNonExistence(timeout: 10),
            "the cancelled undo brought the replaced people back"
        )
        // That the copy survived the cancelled undo untouched rides here on
        // the offer standing (below) beside rows nobody rewrote: a cancel
        // runs no writer in this flow, and reading the file itself is out
        // of the runner's reach (`slot`'s comment).
        try TomAppSession.menu(app, "TOM Test", "Go to Due List")
        try TomAppSession.wait(app, identifier: "due")
        XCTAssertTrue(
            undoCard(app, path: slot.path).waitForExistence(timeout: 10),
            "a cancelled undo took the offer away"
        )
    }
}
