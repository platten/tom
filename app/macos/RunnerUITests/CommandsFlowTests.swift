import XCTest

// Port of the old commands suite's group "the keys" — the chord half of
// the command contract: every shortcut reaches the same handler its menu item
// reaches, from every screen, with the per-screen wording both sides wrote, a
// second pass while busy refused rather than crashed, and ⌘Z inside a field
// belonging to the field (Review Focus 5).
//
// This class is the first witness of a chord pressed from an app WINDOW.
// Before it, the only chord ever posted on this machine was ExportFlowTests'
// ⇧G at the out-of-process save panel; ⌘N/E/O/F/⇧F/R had only ever been fired
// through menu leaves. The delivery door the chords ride is the menu items'
// own key equivalents (the ⌘ letters `TomCommand` declares), so a chord and
// its leaf are the same item fired two ways — but "should" is not "witnessed",
// and these beats are where it gets witnessed.
//
// One sentence here is the reason the class exists at all: the screens nobody
// claims — People (whose view claims nothing) and Search (which claims only
// ⌘F) — answer ⌘R from the shell's floor claim, which shipped as a
// placeholder. The first beat below is the failing witness of that, and the
// floor's wiring into `refreshFeedsFromHome` (the old app's floor was home's own
// handler; DueView already claims the same function) is the production change
// it drives. The remaining beats are ports of the old app's beats whose doors were
// already wired; they ride the new chord channel, which is itself the new
// coverage (the ledger's coverage-re-port rulings).
//
// Navigation is by menu leaves only (sidebar row clicks are inert to
// synthesis — the Task 12 ruling), caret beats launch into their own section
// (a focus write after a programmatic navigation is refused on this machine —
// the Task 13 ruling), a dialog cancel is a walked Cancel rather than a bare
// Escape (the Task 17 ruling), and the panels behave as the Task 17/18 files
// describe: the save panel's buttons do not bridge but its keys do, while the
// open panel's Cancel button does.
//
// The busy beat does not schedule its own pass — it lets the launch's own
// startup pass (one pass ~4 s after the model starts, `FeedRefresher.arm`)
// own the in-flight state, exactly as the old app's comment described that beat
// ("started by the schedule rather than by the key"). `delayMs` on the canned
// path holds the reply while the seen-file record lands at once, so the test
// knows the pass is in flight by the fact rather than by a sleep, and every
// refusal lands inside the hold (20 s here, generous against a walk).

@MainActor
final class CommandsFlowTests: XCTestCase {
    /// Serializes a seed document, as in the other flow tests.
    private func seed(_ payload: [String: Any]) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: payload)
        return String(decoding: data, as: UTF8.self)
    }

    /// A canned-answer document for the app's launch hook — `{"paths": …}`,
    /// the shape TomKit's `TestFeedServer` parses.
    private func feedSpec(_ paths: [String: [String: Any]]) throws -> String {
        try seed(["paths": paths])
    }

    /// Waits until the record names at least `count` requests, then answers
    /// with how many it finally read — a shortfall fails showing the record
    /// rather than throwing.
    private func waitSeen(_ directory: URL, atLeast count: Int) -> Int {
        let url = directory.appendingPathComponent("feed-seen.jsonl")
        func countNow() -> Int {
            guard let data = try? Data(contentsOf: url) else { return 0 }
            return String(decoding: data, as: UTF8.self)
                .split(separator: "\n").count
        }
        let deadline = Date().addingTimeInterval(15)
        while countNow() < count, Date() < deadline {
            usleep(100_000)
        }
        return countNow()
    }

    /// The seen file's recorded `If-None-Match` values in arrival order (nil
    /// where the client sent none) — the port of the old app's `sentTokens` tokens.
    private func seenTokens(_ directory: URL) -> [String?] {
        let url = directory.appendingPathComponent("feed-seen.jsonl")
        guard let data = try? Data(contentsOf: url) else { return [] }
        var out: [String?] = []
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
            guard let lineData = line.data(using: .utf8),
                  let entry = (try? JSONSerialization.jsonObject(with: lineData))
                    as? [String: Any]
            else { continue }
            out.append(entry["ifNoneMatch"] as? String)
        }
        return out
    }

    /// A one-VEVENT VCALENDAR with BARE newlines (the `icsText` rule from
    /// `FeedsFlowTests`: typed into a field each newline arrives as Return,
    /// and here it only ever crosses the socket, but the parser's rule is the
    /// same text). `daysFromNow` keeps events inside the screen's window.
    private func icsText(uid: String, summary: String, daysFromNow: Int) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let start = calendar.date(
            byAdding: .day, value: daysFromNow,
            to: calendar.date(bySettingHour: 12, minute: 0, second: 0, of: Date())!
        )!
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        formatter.timeZone = TimeZone(identifier: "UTC")!
        return [
            "BEGIN:VCALENDAR", "VERSION:2.0", "PRODID:-//TOM tests//EN",
            "BEGIN:VEVENT", "UID:\(uid)", "SUMMARY:\(summary)",
            "DTSTART:\(formatter.string(from: start))",
            "END:VEVENT", "END:VCALENDAR",
        ].joined(separator: "\n")
    }

    /// The panel's focused text field (the save panel's name field), predicate
    /// re-resolving on every read — the Export/Restore files' established pair.
    private func focusedField(_ app: XCUIApplication) -> XCUIElement {
        app.textFields.matching(NSPredicate(format: "hasKeyboardFocus == 1")).firstMatch
    }

    /// A run-unique parking place for backup files (the UUID rule: the
    /// runner's temporary directory survives across runs and fixed names
    /// walked into later panels).
    private func filesRoot(_ prefix: String) throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    /// The export seed (one person, one meeting, one open item, `never`) and
    /// the restore-into seed (Bob and Carol), verbatim from RestoreFlowTests:
    /// the undo leg's sentences depend on exactly these counts.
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

    private func restoreSeed() throws -> String {
        try seed([
            "people": [
                ["name": "Bob", "email": "bob@example.com", "cadence": "weekly", "anchorDaysAgo": 10],
                ["name": "Carol", "cadence": "none", "anchorDaysAgo": 5],
            ],
            "never": true,
        ])
    }

    /// The copy the restore writes beside the database — held as a path only
    /// (the runner has no hands inside TOM's container; the undo card at this
    /// exact path IS the app's own read of it).
    private func slot(in databaseDirectory: URL) -> URL {
        databaseDirectory
            .appendingPathComponent("backups", isDirectory: true)
            .appendingPathComponent("before-restore.json")
    }

    /// The old app's save beat on the keys the export file proved: the name field
    /// bridges, its buttons do not, so Return IS the save; the panel's exit
    /// is awaited before the file is polled.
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

    private func restorePanel(_ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: "open-panel").firstMatch
    }

    private func panelButton(_ app: XCUIApplication, _ identifier: String) -> XCUIElement {
        restorePanel(app).buttons.matching(identifier: identifier).firstMatch
    }

    private func openRestore(_ app: XCUIApplication) throws {
        try TomAppSession.menu(app, "File", "Restore from Backup…")
        XCTAssertTrue(
            restorePanel(app).waitForExistence(timeout: 15),
            "the restore command never opened its panel (no open-panel dialog)"
        )
    }

    /// The launch named the file (`panelFile`), AppKit opens standing on it,
    /// and the enabled poll is the witness that the seam landed; the press is
    /// real (the same button the panel-cancel beat presses green).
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
            "the panel never arrived on \(file.lastPathComponent) selected — its launch named that file to pre-select, so a disabled Open means the seam never landed"
        )
        open.click()
    }

    /// The confirmation dialog's Cancel, walked rather than typed (the Task
    /// 17 ruling on bare keys into a sheet).
    private func cancelDialog(_ app: XCUIApplication) throws {
        try TomAppSession.focus(app, identifier: "cancel")
        try TomAppSession.activate(app)
    }

    /// The undo card as a predicate: id and path together (a Button carries
    /// its text in `label`, not `value`, on this machine).
    private func undoCard(_ app: XCUIApplication, path: String) -> XCUIElement {
        app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier == %@ AND label CONTAINS %@", "undo-restore", path)
        ).firstMatch
    }

    /// The floor's ⌘R on the two screens nobody claims: People (whose view
    /// claims nothing at all) and Search (which claims only ⌘F). This is the
    /// RED witness the class was written for — while the shell's floor claim
    /// carries its placeholder, the chord here answers the placeholder and
    /// this beat fails; the floor wired into home's own refresh handler is
    /// what greens it, exactly as the old app's floor answered home's handler.
    func testFloorRefreshChordAnswersHomeSentencesOnPeopleAndSearch() throws {
        let app = TomAppSession.launch(
            dbDirectory: TomAppSession.scratch(prefix: "commands-floor"),
            seed: try seed(["never": true]),
            section: "due"
        )
        defer { app.terminate() }
        try TomAppSession.wait(app, identifier: "due")

        try TomAppSession.menu(app, "TOM Test", "Go to People")
        try TomAppSession.wait(app, identifier: "people")
        try TomAppSession.chord(app, "R")
        XCTAssertTrue(
            TomAppSession.textElementContaining(app, "There is no feed schedule here to refresh")
                .waitForExistence(timeout: 10),
            "⌘R on the people screen never answered the floor's home sentence"
        )

        try TomAppSession.menu(app, "View", "Search…")
        try TomAppSession.wait(app, identifier: "search")
        try TomAppSession.chord(app, "R")
        XCTAssertTrue(
            TomAppSession.textElementContaining(app, "There is no feed schedule here to refresh")
                .waitForExistence(timeout: 10),
            "⌘R on the search screen never answered the floor's home sentence"
        )
    }

    /// The old app's per-screen wordings: the home screen refuses ⌘R with the
    /// schedule sentence while the feeds screen — which has no schedule guard
    /// at all — says nothing is fetchable. Both screens' claims were already
    /// wired; this beat is the ports' ride on the new chord channel (the
    /// ledger's coverage re-port ruling).
    func testRefreshChordWordingsDifferByScreen() throws {
        let app = TomAppSession.launch(
            dbDirectory: TomAppSession.scratch(prefix: "commands-wording"),
            seed: try seed(["never": true]),
            section: "due"
        )
        defer { app.terminate() }
        try TomAppSession.wait(app, identifier: "due")

        try TomAppSession.chord(app, "R")
        XCTAssertTrue(
            TomAppSession.textElementContaining(app, "There is no feed schedule here to refresh")
                .waitForExistence(timeout: 10),
            "⌘R on the due screen never said the schedule sentence"
        )

        try TomAppSession.menu(app, "View", "Calendar Feeds…")
        try TomAppSession.wait(app, identifier: "feeds")
        try TomAppSession.chord(app, "R")
        XCTAssertTrue(
            TomAppSession.textElementContaining(app, "No URL feed is stored, so there is nothing to fetch")
                .waitForExistence(timeout: 10),
            "⌘R on the feeds screen never said the nothing-fetchable sentence"
        )
    }

    /// The old app's ⌘R-fetches beat, witnessed through the chord channel where the
    /// home handler can reach it without racing its own launch: the launch's
    /// startup pass fetches the never-checked seed feed (the row's "checked"
    /// segment is the witness that pass completed — a sync alone never
    /// stamps it), and the chord on the feeds screen then FORCES a refetch:
    /// the stored ETag rides the second request and the server answers 304,
    /// so "up to date" is the conditional path's own sentence, and the seen
    /// file is the old app's `sentTokens` read from the other end of the socket.
    func testRefreshChordFromFeedsRefetchesConditionallyWhenFree() throws {
        let directory = TomAppSession.scratch(prefix: "commands-fetch")
        let app = TomAppSession.launch(
            dbDirectory: directory,
            feedSpec: try feedSpec([
                "/work.ics": [
                    "body": icsText(uid: "w1@cmd", summary: "Weekly sync", daysFromNow: 2),
                    "etag": "\"v2\"",
                ]
            ]),
            seed: try seed([
                "feeds": [[
                    "label": "Work", "source": "https://x/work.ics",
                    "ics": icsText(uid: "w1@cmd", summary: "Kickoff", daysFromNow: 2),
                ]],
                "minutes": 60,
            ]),
            section: "feeds"
        )
        defer { app.terminate() }
        try TomAppSession.wait(app, identifier: "feeds")

        // The startup pass owns the first fetch on a scheduled launch (the
        // arm rule); wait for its completion, so this beat's chord meets a
        // free bus rather than racing for who owns the pass.
        XCTAssertTrue(
            TomAppSession.textElementContaining(app, "checked").waitForExistence(timeout: 15),
            "the launch's own startup pass never stamped the feed row checked"
        )
        XCTAssertEqual(waitSeen(directory, atLeast: 1), 1, "the startup pass asked twice")

        try TomAppSession.chord(app, "R")
        XCTAssertTrue(
            TomAppSession.textElementContaining(app, "Work: up to date").waitForExistence(timeout: 10),
            "the forced chord refetch never came back up to date"
        )
        XCTAssertEqual(
            seenTokens(directory).count, 2,
            "the chord from the feeds screen never refetched"
        )
        XCTAssertEqual(
            seenTokens(directory).map { $0 ?? "none" }, ["none", "\"v2\""],
            "the chord's refetch did not carry the stored ETag"
        )
    }

    /// The old app's busy beat: with a pass genuinely in flight — the launch's own
    /// startup pass, its reply held by `delayMs` while its request stands
    /// recorded in the seen file — a second refresh is refused on every door
    /// the user can press, in each door's own sentence, and adds no request
    /// of its own. The app stays alive and keeps answering its keys
    /// throughout; that is the "not a crash" half.
    func testSecondRefreshWhileBusyRefusedOnEveryDoorAndKeepsThePassAlone() throws {
        let directory = TomAppSession.scratch(prefix: "commands-busy")
        let app = TomAppSession.launch(
            dbDirectory: directory,
            feedSpec: try feedSpec([
                "/work.ics": [
                    "body": icsText(uid: "b1@cmd", summary: "Weekly sync", daysFromNow: 2),
                    "etag": "\"v1\"",
                    // The hold must outlast the whole exchange, not merely
                    // outlive its start — two runs watched 30 s expire before
                    // the per-feed press arrived (the first burned the clock
                    // in two dead chords' 10 s waits, the second in the focus
                    // walk's hops) and then watched the button answer 304
                    // legitimately while the beat called it a guard leak: its
                    // own seen file proved the second request carried the
                    // held reply's `v1` ETag, so the pass had finished first.
                    // 120 s covers the longest witnessed beat with room.
                    "delayMs": 120000,
                ]
            ]),
            seed: try seed([
                "feeds": [[
                    "label": "Work", "source": "https://x/work.ics",
                    "ics": icsText(uid: "b1@cmd", summary: "Kickoff", daysFromNow: 2),
                ]],
                "minutes": 60,
            ]),
            section: "due"
        )
        defer { app.terminate() }
        try TomAppSession.wait(app, identifier: "due")

        // The record lands before the held reply — the in-flight fact the
        // presses ride on, not a guessed sleep.
        XCTAssertEqual(waitSeen(directory, atLeast: 1) >= 1, true,
                       "no fetch ever started, so no press is a busy press")

        try TomAppSession.chord(app, "R")
        XCTAssertTrue(
            TomAppSession.textElementContaining(
                app, "Already fetching — open the feeds screen to see which"
            ).waitForExistence(timeout: 10),
            "⌘R while a pass was in flight never reached the home refusal"
        )

        try TomAppSession.menu(app, "View", "Calendar Feeds…")
        try TomAppSession.wait(app, identifier: "feeds")
        try TomAppSession.chord(app, "R")
        XCTAssertTrue(
            TomAppSession.textElementContaining(
                app, "Already fetching — the spinners say which"
            ).waitForExistence(timeout: 10),
            "⌘R on the feeds screen while busy never reached the spinner refusal"
        )

        try TomAppSession.focus(app, identifier: "refresh-1", maxHops: 24)
        try TomAppSession.activate(app)
        XCTAssertTrue(
            TomAppSession.textElementContaining(app, "Work: already fetching that one")
                .waitForExistence(timeout: 10),
            "the per-feed button while busy never reached its own refusal"
        )

        // Refusals refuse: the whole exchange asked the server exactly the
        // one question the in-flight pass asked — the old app's exactly-one-request
        // assertion read off the wire.
        XCTAssertEqual(
            waitSeen(directory, atLeast: 1), 1,
            "a refused pass fired a request of its own (the busy guard leaked)"
        )
        // Alive and key-driven: the search chord still moves the screen.
        try TomAppSession.chord(app, "F")
        try TomAppSession.wait(app, identifier: "search")
        XCTAssertFalse(
            TomAppSession.element(app, identifier: "feeds").exists,
            "the feeds detail stayed under the search screen"
        )
    }

    /// The old app's ⌘N beat on the chord door: the same handler the menu leaf fires
    /// (the floor's `presentPersonForm`), the form's own first-field focus
    /// grant arriving under a chord-opened sheet exactly as under a leaf-opened
    /// one, and the submit reaching the row — "Added Bob".
    func testAddPersonChordOpensTheFormTheMenuLeafOpensAndAdds() throws {
        let app = TomAppSession.launch(
            dbDirectory: TomAppSession.scratch(prefix: "commands-add"),
            seed: "{}",
            section: "due"
        )
        defer { app.terminate() }
        try TomAppSession.wait(app, identifier: "due")

        try TomAppSession.chord(app, "N")
        XCTAssertTrue(
            TomAppSession.textElement(app, "New person").waitForExistence(timeout: 10),
            "⌘N never opened the person form"
        )
        // The caret is the chord-opened sheet's own contract (WidgetTests'
        // leaf-opened beat established it; the claim body is the same one).
        try TomAppSession.enter(app, "Bob", identifier: "person-name")
        try TomAppSession.pressFocused(app, identifier: "person-name")
        XCTAssertTrue(
            TomAppSession.textElement(app, "Added Bob").waitForExistence(timeout: 10),
            "the chord-opened form never snacked the old app's add sentence"
        )
        try TomAppSession.menu(app, "TOM Test", "Go to People")
        try TomAppSession.wait(app, identifier: "people")
        XCTAssertTrue(
            TomAppSession.textElement(app, "Bob").waitForExistence(timeout: 10),
            "the added person never appeared in the people list"
        )
    }

    /// The panel chords: ⌘E opens the save panel the menu item opens, ⌘O the
    /// open panel, and each dismissed exactly as its leaf's panel does — the
    /// save panel on its own key at the name field (its buttons do not
    /// bridge), the open panel by its real Cancel button (it does). Nothing
    /// is written and both say their cancelled sentence.
    func testExportAndRestoreChordsOpenThePanelsTheirMenuItemsOpen() throws {
        let files = try filesRoot("commands-panels")
        let app = TomAppSession.launch(
            dbDirectory: TomAppSession.scratch(prefix: "commands-panels"),
            seed: "{}",
            section: "due",
            panelDirectory: files
        )
        defer { app.terminate() }
        try TomAppSession.wait(app, identifier: "due")

        try TomAppSession.chord(app, "E")
        let save = app.descendants(matching: .any).matching(identifier: "save-panel").firstMatch
        XCTAssertTrue(
            save.waitForExistence(timeout: 15),
            "⌘E never opened its panel (no save-panel dialog)"
        )
        let nameField = focusedField(app)
        XCTAssertTrue(
            nameField.waitForExistence(timeout: 10),
            "the save panel came up with no focused name field"
        )
        nameField.typeText("\u{1b}") // the field's own Escape — the panel's Cancel key
        XCTAssertTrue(
            save.waitForNonExistence(timeout: 15),
            "the save panel never closed"
        )
        XCTAssertTrue(
            TomAppSession.textElement(app, "Export cancelled").waitForExistence(timeout: 10),
            "the ⌘E panel cancel never said the old app's sentence"
        )
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: files.path)
        XCTAssertTrue(
            leftovers.isEmpty,
            "a cancelled save panel wrote: \(leftovers)"
        )

        try TomAppSession.chord(app, "O")
        XCTAssertTrue(
            restorePanel(app).waitForExistence(timeout: 15),
            "⌘O never opened its panel (no open-panel dialog)"
        )
        let cancel = panelButton(app, "CancelButton")
        XCTAssertTrue(
            cancel.waitForExistence(timeout: 10),
            "the open panel opened without a Cancel button"
        )
        cancel.click()
        XCTAssertTrue(
            TomAppSession.textElement(app, "Restore cancelled").waitForExistence(timeout: 10),
            "the ⌘O panel cancel never said the old app's sentence"
        )
        XCTAssertTrue(
            TomAppSession.element(app, identifier: "restore-dialog")
                .waitForNonExistence(timeout: 10),
            "a cancelled panel somehow got its question up"
        )
    }

    /// The old app's once-then-caret ⌘F beat, reshaped to the launch the caret can
    /// live in (the Task 13 ruling): standing ON the search screen with a
    /// query typed, a second ⌘F must not move or clear anything, and the
    /// caret lands on the field — proven the SearchFlowTests way, by typing
    /// appending right after (the focused-wait inside `enter` IS the caret
    /// proof on this machine).
    func testSecondSearchChordKeepsTheQueryAndTakesTheCaret() throws {
        let app = TomAppSession.launch(
            dbDirectory: TomAppSession.scratch(prefix: "commands-search"),
            seed: "{}",
            section: "search"
        )
        defer { app.terminate() }
        try TomAppSession.wait(app, identifier: "search")
        try TomAppSession.enter(app, "hello", identifier: "query")

        try TomAppSession.chord(app, "F")
        XCTAssertEqual(
            TomAppSession.text(app, identifier: "query"), "hello",
            "the second ⌘F moved the screen off search or cleared the query"
        )
        try TomAppSession.enter(app, " world", identifier: "query")
        XCTAssertEqual(
            TomAppSession.text(app, identifier: "query"), "hello world",
            "the second ⌘F never took the caret"
        )
        XCTAssertTrue(
            TomAppSession.element(app, identifier: "search").exists,
            "the screen moved out from under the chord"
        )
    }

    /// The same beat for ⌘⇧F on the feeds screen: the feeds claim answers it
    /// while the screen is already up, keeping the half-typed label and
    /// taking the caret.
    func testSecondFeedsChordKeepsTheLabelAndTakesTheCaret() throws {
        let app = TomAppSession.launch(
            dbDirectory: TomAppSession.scratch(prefix: "commands-feeds"),
            seed: "{}",
            section: "feeds"
        )
        defer { app.terminate() }
        try TomAppSession.wait(app, identifier: "feeds")
        try TomAppSession.enter(app, "Work", identifier: "feed-label")

        try TomAppSession.chord(app, "⇧F")
        XCTAssertEqual(
            TomAppSession.text(app, identifier: "feed-label"), "Work",
            "the second ⌘⇧F moved or cleared the half-typed label"
        )
        try TomAppSession.enter(app, " HQ", identifier: "feed-label")
        XCTAssertEqual(
            TomAppSession.text(app, identifier: "feed-label"), "Work HQ",
            "the second ⌘⇧F never took the caret"
        )
        XCTAssertTrue(
            TomAppSession.element(app, identifier: "feeds").exists,
            "the screen moved out from under the chord"
        )
    }

    /// Review Focus 5, the brief's line: ⌘Z pressed inside the person form's
    /// notes field undoes what was typed there and never opens a restore
    /// question. The field-undo half asserts only that the typed run did NOT
    /// survive as it was (AppKit owns how it groups an undo of one typed
    /// burst — a full clear or a partial one are both undos; survival is the
    /// only anti-witness); the never-a-restore half is absolute: no dialog,
    /// no missing-copy sentence, the form still standing.
    func testUndoChordInsideTheNotesFieldUndoesTypingNeverARestore() throws {
        let app = TomAppSession.launch(
            dbDirectory: TomAppSession.scratch(prefix: "commands-undo-key"),
            seed: "{}",
            section: "due"
        )
        defer { app.terminate() }
        try TomAppSession.wait(app, identifier: "due")

        try TomAppSession.chord(app, "N")
        XCTAssertTrue(
            TomAppSession.textElement(app, "New person").waitForExistence(timeout: 10),
            "⌘N never opened the person form"
        )
        try TomAppSession.enter(app, "Ada", identifier: "person-name")
        // The walk to the notes field, fired the way the sheet-proven pattern
        // fires it: the stop reports, the activation grants real focus.
        try TomAppSession.focus(app, identifier: "person-notes", maxHops: 24)
        try TomAppSession.activate(app)
        try TomAppSession.enter(app, "note one", identifier: "person-notes")

        try TomAppSession.chord(app, "Z")
        XCTAssertNotEqual(
            TomAppSession.text(app, identifier: "person-notes"), "note one",
            "⌘Z inside the notes field left the typed text untouched — the field editor never got the chord"
        )
        XCTAssertTrue(
            TomAppSession.element(app, identifier: "restore-dialog")
                .waitForNonExistence(timeout: 3),
            "⌘Z opened the restore question"
        )
        XCTAssertTrue(
            TomAppSession.textElement(app, "That copy is no longer there — nothing to undo")
                .waitForNonExistence(timeout: 3),
            "⌘Z reached the undo handler and its missing-copy sentence"
        )
        XCTAssertTrue(
            TomAppSession.element(app, identifier: "person-name").exists,
            "the form did not survive its own field undo"
        )
    }

    /// The old app's "the copy makes Undo live" beat on the menu door: after a real
    /// restore, the flattened File leaf reads enabled (the MenuBarTests idiom
    /// — `isEnabled` answers through a closed bar), the leaf's click asks its
    /// question, and a walked Cancel leaves everything standing.
    func testRestoreMakesTheUndoLeafLiveAndItsCancelChangesNothing() throws {
        let files = try filesRoot("commands-undo-leaf")
        let aliceBackup = files.appendingPathComponent("alice-backup.json")
        let directoryA = TomAppSession.scratch(prefix: "commands-undo-leaf-A")
        let first = TomAppSession.launch(
            dbDirectory: directoryA, seed: try exportSeed(), section: "due",
            panelDirectory: files
        )
        defer { first.terminate() }
        try TomAppSession.wait(first, identifier: "due")
        try exportViaPanel(first, to: aliceBackup)
        first.terminate()

        let directoryB = TomAppSession.scratch(prefix: "commands-undo-leaf-B")
        let slot = slot(in: directoryB)
        let app = TomAppSession.launch(
            dbDirectory: directoryB, seed: try restoreSeed(), section: "due",
            panelDirectory: files, panelFile: aliceBackup
        )
        defer { app.terminate() }
        try TomAppSession.wait(app, identifier: "due")

        try openRestore(app)
        try pickFile(app, aliceBackup)
        try TomAppSession.focus(app, identifier: "restore-confirm")
        try TomAppSession.activate(app)
        // CONTAINS, not exact equality: the report element carries the counts
        // *and* the copy note in one string — RestoreFlowTests' banner
        // predicate proves both substrings live on one element — so an exact
        // read of the counts could never land. red3 died on exactly that
        // locator; whether the restore itself ran is what the enabled Undo
        // leaf below is the witness for, as written.
        XCTAssertTrue(
            TomAppSession.textElementContaining(app, "Restored 1 person · 1 meeting · 1 item")
                .waitForExistence(timeout: 10),
            "the restore leg never said its counts"
        )

        // The menu leaf itself: a fresh-database bar greys it (MenuBarTests'
        // witnessed assertion); after a real restore it lives.
        let leaf = app.descendants(matching: .menuItem)
            .matching(NSPredicate(format: "title == %@", "Undo Last Restore"))
            .firstMatch
        XCTAssertTrue(
            leaf.waitForExistence(timeout: 10),
            "the File menu lost its undo leaf"
        )
        XCTAssertTrue(
            leaf.isEnabled,
            "a restored database still greyed its way back"
        )

        try TomAppSession.menu(app, "File", "Undo Last Restore")
        XCTAssertTrue(
            TomAppSession.textElement(app, "Undo the last restore?").waitForExistence(timeout: 10),
            "the live leaf never asked"
        )
        try cancelDialog(app)
        XCTAssertTrue(
            TomAppSession.textElement(app, "Undo cancelled").waitForExistence(timeout: 10),
            "the undo cancel never said the old app's exact sentence"
        )
        XCTAssertTrue(
            undoCard(app, path: slot.path).waitForExistence(timeout: 10),
            "a cancelled undo took the offer away"
        )
    }
}
