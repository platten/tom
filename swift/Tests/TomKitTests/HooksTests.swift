import Foundation
import XCTest

@testable import TomKit

// The debug-only environment seams every XCUITest will launch with — the
// database directory, the feed origin, and the launch seed Task 9 adds — plus
// the file-backed behavior only a file-backed database can prove: the
// pre-restore snapshot. Everything here lives under `FileManager.default.temporaryDirectory`
// — the real `~/.tom` stays untouched, which is exactly what the `home:` seam of
// `openDefaultTom` was cut for.

// `withEnv` lives in `TestSupport.swift` since Task 6 — `AppModelTests` reads
// the same launch gate this file tests.

@MainActor
final class HooksTests: XCTestCase {
    private func tempDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    /// (a) A fresh home directory gets the `.tom/tom.db` layout the README
    /// documents, and the service is really usable there.
    func testHomeDirectoryBecomesTheDatabaseHome() throws {
        try skipUnlessBridgeBuilt()
        let home = try tempDirectory()
        let service = try openDefaultTom(bridge: try Bridge.load(), home: home.path)
        defer { service.close() }

        let database = home.appendingPathComponent(".tom").appendingPathComponent("tom.db")
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: database.path),
            "opening against a home must create \(database.path)"
        )
        let person = try service.createPerson(draft: PersonDraft(name: "Hooked", cadence: .weekly))
        XCTAssertEqual(try service.getPerson(id: person.id).name, "Hooked")
    }

    /// (b) `TOM_TEST_DB_DIR` outranks the home directory — the whole point of the
    /// hook is that a XCUITest can redirect the app without faking a home — and
    /// the hook directory is created when it does not exist yet.
    func testDbDirectoryHookBeatsHomeAndIsCreated() throws {
        try skipUnlessBridgeBuilt()
        let home = try tempDirectory()
        let hook = try tempDirectory().appendingPathComponent("not-yet-created", isDirectory: true)
        try withEnv("TOM_TEST_DB_DIR", hook.path) {
            XCTAssertTrue(TestHooks.enabled)
            XCTAssertEqual(TestHooks.dbDirectory, hook.path)
            let service = try openDefaultTom(bridge: try Bridge.load(), home: home.path)
            defer { service.close() }

            let database = hook.appendingPathComponent("tom.db")
            XCTAssertTrue(
                FileManager.default.fileExists(atPath: database.path),
                "the hook directory must be created and hold \(database.path)"
            )
            XCTAssertFalse(
                FileManager.default.fileExists(atPath: home.appendingPathComponent(".tom").path),
                "the hook wins: home must not be written at all"
            )
        }
        // The seam closes the moment the environment does.
        XCTAssertNil(TestHooks.dbDirectory)
        XCTAssertFalse(TestHooks.enabled)
    }

    /// (c) The rewrite keeps everything past the origin and swaps everything
    /// before it; with no base it is the identity.
    func testRewriteSwapsOriginAndKeepsPathAndQuery() throws {
        let url = try XCTUnwrap(URL(string: "https://feeds.example.com/ics/alice.ics?token=7"))
        let rewritten = rewrite(url, base: "http://127.0.0.1:49213")
        XCTAssertEqual(rewritten.absoluteString, "http://127.0.0.1:49213/ics/alice.ics?token=7")
        XCTAssertEqual(rewrite(url, base: nil), url)
    }

    /// A set `TOM_TEST_FEED_BASE` redirects the request the fetcher actually
    /// makes — path and query intact — which is how an XCUITest points feeds at
    /// a loopback server instead of the internet.
    func testFeedBaseHookRedirectsTheRequestTheFetcherMakes() async throws {
        let stub = StubHTTPClient()
        let doc = icsDoc(
            uid: "h@feed",
            summary: "Hooked 1:1",
            start: utcDate(year: 2027, month: 6, day: 1, hour: 14)
        )
        await stub.respond(status: 200, body: Data(doc.utf8))
        let fetcher = FeedFetcher(client: stub)

        try await withEnv("TOM_TEST_FEED_BASE", "http://127.0.0.1:5599") {
            XCTAssertEqual(TestHooks.feedBase, "http://127.0.0.1:5599")
            let result = try await fetcher.fetch(url: "https://cal.example/a.ics?token=7", etag: nil)
            XCTAssertEqual(result, .fresh(text: doc, etag: nil))
        }
        // `await` before `XCTUnwrap`: its autoclosure does not suspend.
        let sent = await stub.request()
        let request = try XCTUnwrap(sent)
        XCTAssertEqual(request.url?.absoluteString, "http://127.0.0.1:5599/a.ics?token=7")
    }

    /// (d) A restore on a file-backed database writes what it is about to destroy
    /// to `<dir>/backups/before-restore.json` first. The snapshot is one document
    /// format with `export_json` — no `meta` object — so its row arrays carry the
    /// pre-restore counts.
    func testFileBackedRestoreSnapshotsWhatItReplaces() throws {
        try skipUnlessBridgeBuilt()
        let home = try tempDirectory()
        let service = try openDefaultTom(bridge: try Bridge.load(), home: home.path)
        defer { service.close() }

        try service.createPerson(draft: PersonDraft(name: "Exported", cadence: .weekly))
        let exported = try service.exportJson()
        // Change the database *after* the export so "the snapshot holds the
        // pre-restore rows" is distinguishable from "the snapshot is the export".
        try service.createPerson(draft: PersonDraft(name: "Added after export", cadence: .none))
        let preRestore = try service.currentCounts()
        XCTAssertEqual(preRestore.people, 2)

        let report = try service.restoreJson(text: exported)
        let slot = home
            .appendingPathComponent(".tom")
            .appendingPathComponent("backups")
            .appendingPathComponent("before-restore.json")
        XCTAssertEqual(report.backupPath, slot.path)
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: slot.path),
            "the restore must leave its safety copy at \(slot.path)"
        )

        let snapshot = try JSONSerialization.jsonObject(with: Data(contentsOf: slot))
            as? [String: Any]
        let snapshotCounts = try XCTUnwrap(snapshot)
        let rows: [(String, Int64)] = [
            ("people", preRestore.people),
            ("meetings", preRestore.meetings),
            ("action_items", preRestore.actionItems),
            ("calendar_feeds", preRestore.calendarFeeds),
            ("calendar_events", preRestore.calendarEvents),
        ]
        for (key, expected) in rows {
            XCTAssertEqual(
                (snapshotCounts[key] as? [Any])?.count, Int(expected),
                "snapshot array \(key) must hold the pre-restore rows"
            )
        }

        // The restore's own report is what the database became — the export.
        XCTAssertEqual(report.counts.people, 1)
        // Restoring the same file again returns the same counts the first swap
        // produced…
        let second = try service.restoreJson(text: exported)
        XCTAssertEqual(second.counts, report.counts)
        // …and the slot is where the app finds an "undo the last restore".
        XCTAssertEqual(try service.restoreBackupPath(), slot.path)
    }

    /// (e) An in-memory database has no directory to write beside: no snapshot
    /// path in the report, none on offer afterwards.
    func testInMemoryRestoreReportsNoSnapshot() throws {
        try skipUnlessBridgeBuilt()
        let source = try TestSupport.makeInMemoryService()
        try source.createPerson(draft: PersonDraft(name: "Memory only", cadence: .weekly))
        let exported = try source.exportJson()

        let target = try TestSupport.makeInMemoryService()
        defer { target.close() }
        let report = try target.restoreJson(text: exported)
        XCTAssertNil(report.backupPath)
        XCTAssertNil(try target.restoreBackupPath())
    }

    /// (f) The recap mock's canned answer: `TOM_TEST_AI_RESPONSE` decodes as
    /// the recap JSON and counts as a test launch; a malformed value is
    /// logged and skipped, never a crash (the seed's rule).
    func testAiResponseHookDecodesAndCountsAsAEnabledLaunch() throws {
        try withEnv("TOM_TEST_AI_RESPONSE", #"{"roses":"a","thorns":"","helpNeeded":""}"#) {
            XCTAssertEqual(TestHooks.aiResponse, RecapSections(roses: "a", thorns: "", helpNeeded: ""))
            XCTAssertTrue(TestHooks.enabled)
        }
        try withEnv("TOM_TEST_AI_RESPONSE", "not json") {
            XCTAssertNil(TestHooks.aiResponse) // NSLog-and-continue, never a crash
        }
    }

    /// A seed is refused unless a scratch database stands ready to land on.
    /// The app's launch hands whatever `seedJSON` answers to the service it
    /// already opened, so honouring a seed alone would write seed rows into
    /// the user's real database — a launch mistake, not a test mode, and the
    /// refusal named in `TestHooks.seedJSON`'s comment lives right here.
    /// With scratch it is honoured, and even then it stays data, not a mode:
    /// it never switches `enabled` on its own. (`TomAppSession.launch` always
    /// sets the database directory, so every real seed launch is a full
    /// scratch launch anyway; the unit tests that drive `TestSeed.apply`
    /// directly hand it literal JSON, which this guard does not gate.)
    func testSeedHookRefusesWithoutScratchAndIsNeverAMode() throws {
        try withEnv("TOM_TEST_SEED", "{\"people\":[]}") {
            XCTAssertNil(TestHooks.seedJSON)
            XCTAssertFalse(TestHooks.enabled)
        }
        try withEnv("TOM_TEST_DB_DIR", NSTemporaryDirectory() + "tom-seed-scratch-none") {
            try withEnv("TOM_TEST_SEED", "{\"people\":[]}") {
                XCTAssertEqual(TestHooks.seedJSON, "{\"people\":[]}")
                XCTAssertTrue(TestHooks.enabled)
            }
        }
        XCTAssertNil(TestHooks.seedJSON)
    }
}
