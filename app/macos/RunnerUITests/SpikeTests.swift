import XCTest

// The Task 4 viability spike: one test per capability XCUITest must have
// against this sandboxed app (the README records `osascript` refusing menu
// commands with -1719 and `screencapture` being denied — the accessibility
// APIs are a different mechanism, and these tests are the proof). They are
// permanent: if a future SDK change or entitlement slip breaks the harness
// itself, this suite says so before any real flow test does.

@MainActor
final class SpikeTests: XCTestCase {
    /// Scratch database directory for one launch — fresh name, never created by
    /// the test itself, because creating it is the app's job (`TOM_TEST_DB_DIR`
    /// makes TomKit build the directory). It lives inside TOM's own sandbox
    /// container because that is the only place sandboxed TOM may write; whether
    /// the runner's container permits *reading* that back is exactly what this
    /// spike learns. The real home comes from `getpwuid`, not `FileManager`'s:
    /// the runner process is itself sandboxed, into its own container, and its
    /// home redirects there — run 4 caught that producing a `com.platen.tom/Data`
    /// path double-nested inside the runner's container, where TOM can never
    /// write and the test could never look.
    private func scratchDirectory() -> URL {
        let realHome = getpwuid(getuid()).map { String(cString: $0.pointee.pw_dir) }
            ?? FileManager.default.homeDirectoryForCurrentUser.path
        return URL(fileURLWithPath: realHome, isDirectory: true)
            .appendingPathComponent("Library/Containers/com.platen.tom/Data", isDirectory: true)
            .appendingPathComponent("spike-\(UUID().uuidString)", isDirectory: true)
    }

    /// Can XCUITest launch the sandboxed app at all, and see its window?
    func testLaunchAndWindow() throws {
        let app = TomAppSession.launch(dbDirectory: scratchDirectory())
        defer { app.terminate() }
        let window = app.windows.matching(NSPredicate(format: "title == %@", "TOM")).firstMatch
        XCTAssertTrue(window.exists, "launch() waited for a window titled \"TOM\"")
    }

    /// Are launch-environment hooks honored across the process boundary — the
    /// seam every later flow test isolates its database behind?
    func testEnvironmentHookHonored() throws {
        let directory = scratchDirectory()
        let app = TomAppSession.launch(dbDirectory: directory)
        defer { app.terminate() }
        let database = directory.appendingPathComponent("tom.db")
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: database.path),
            "TOM_TEST_DB_DIR must move the database into \(directory.path)"
        )
    }

    /// Can the menu bar be enumerated and clicked — the capability Apple events
    /// refused (-1719)? "Close" is all the File menu holds in the Task 2 shell;
    /// the point is the firing the command directly. The menu bar flattens straight to leaves on this SDK (see TomAppSession.menu), and Close closes the last window, taking the app down with it; reaching that point without error is the pass condition.
    func testMenuBarDriving() throws {
        let app = TomAppSession.launch(dbDirectory: scratchDirectory())
        defer { app.terminate() }
        try TomAppSession.menu(app, "File", "Close")
    }

    /// Can a field be typed into and its text read back? The field is one of
    /// the harness probes in the placeholder view (see TomApp.swift).
    func testKeyboardTypingIntoField() throws {
        let app = TomAppSession.launch(dbDirectory: scratchDirectory())
        defer { app.terminate() }
        try TomAppSession.enter(app, "Ada", identifier: "spike-field")
        XCTAssertEqual(TomAppSession.text(app, identifier: "spike-field"), "Ada")
    }

    /// Can a control's action be fired and the resulting UI change observed?
    /// The button and label are harness probes in the placeholder view (see
    /// TomApp.swift). The firing is the window's default action reached by a
    /// typed Return — the one channel proven to arrive (see TomAppSession.tap)
    /// — and the identifier still gates the call: the control must exist.
    func testIdentifierTap() throws {
        let app = TomAppSession.launch(dbDirectory: scratchDirectory())
        defer { app.terminate() }
        try TomAppSession.wait(app, identifier: "spike-label")
        let label = TomAppSession.element(app, identifier: "spike-label")
        XCTAssertEqual(TomAppSession.text(app, identifier: "spike-label"), "not tapped")
        try TomAppSession.tap(app, identifier: "spike-button")
        let flipped = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value == %@", "tapped"), object: label
        )
        wait(for: [flipped], timeout: 10)
    }

}
