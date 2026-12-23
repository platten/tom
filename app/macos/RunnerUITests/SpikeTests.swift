import XCTest

// The Task 4 viability spike: one test per capability XCUITest must have
// against this app — the debug build runs unsandboxed (see
// `DebugProfile.entitlements`; the release build keeps the sandbox) —
// (DESIGN.md records `osascript` refusing menu
// commands with -1719 and `screencapture` being denied — the accessibility
// APIs are a different mechanism, and these tests are the proof). They are
// permanent: if a future SDK change or entitlement slip breaks the harness
// itself, this suite says so before any real flow test does.
//
// Two spike tests retired with Task 8: the typing probe and the identifier-
// tap probe lived in the placeholder view's harness probes, and the
// placeholder is gone now that the real root view arrived. Their proofs are
// inherited by Task 10's person form — its @FocusState first-field focus and
// its .defaultAction primary button are those same channels, and the form's
// flow tests drive them. The three survivors pin harness channels that
// outlive any view: launching and seeing the window, honoring the
// environment hooks, and firing menu commands.

@MainActor
final class SpikeTests: XCTestCase {
    /// Scratch database directory for one launch — fresh name, never created by
    /// the test itself, because creating it is the app's job (`TOM_TEST_DB_DIR`
    /// makes TomKit build the directory).
    ///
    /// Frozen record of what the original spike learned (runs 3/4, November
    /// 2026): it then lived inside TOM's own sandbox container because that
    /// was the only place sandboxed TOM may write, and the runner read it
    /// back fine — the real home coming from `getpwuid`, not `FileManager`'s,
    /// because the runner is itself sandboxed into its own container and its
    /// home redirects there (run 4 caught a `com.platen.tom/Data` path
    /// double-nested inside the runner's container, where TOM can never write
    /// and the test could never look). Since the machine's container wall
    /// turned machine-wide (December 2026: no process but the app can read
    /// inside the container — the owner's own Terminal gets EPERM listing
    /// `Data`), that answer is a permanent no, and the scratch space left the
    /// container for exactly that reason: the debug build runs unsandboxed
    /// and the seam is `/private/tmp/tom-ui-tests` (see
    /// `TomAppSession.scratch`'s doc and `DebugProfile.entitlements`). This
    /// spike now pins the seam as it stands.
    private func scratchDirectory() -> URL {
        URL(fileURLWithPath: "/private/tmp/tom-ui-tests", isDirectory: true)
            .appendingPathComponent("spike-\(UUID().uuidString)", isDirectory: true)
    }

    /// Can XCUITest launch the sandboxed app at all, and see its window?
    func testLaunchAndWindow() throws {
        let app = TomAppSession.launch(dbDirectory: scratchDirectory())
        defer { app.terminate() }
        XCTAssertTrue(
            TomAppSession.mainWindow(app).exists,
            "launch() waited for the main window (tom-main)"
        )
    }

    /// Are launch-environment hooks honored across the process boundary — the
    /// seam every later flow test isolates its database behind? The store is
    /// the Nitrite directory inside the hook directory, the layout
    /// `openDefaultTom` opens and `HooksTests` pins.
    func testEnvironmentHookHonored() throws {
        let directory = scratchDirectory()
        let app = TomAppSession.launch(dbDirectory: directory)
        defer { app.terminate() }
        let store = directory.appendingPathComponent("nitrite", isDirectory: true)
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: store.path),
            "TOM_TEST_DB_DIR must move the Nitrite store into \(store.path)"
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

}