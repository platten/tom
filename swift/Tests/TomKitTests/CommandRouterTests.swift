import XCTest

@testable import TomKit

/// What each handler does when reached: record its own name, so "who answered"
/// is a fact the test can read back.
actor Recorder {
    private(set) var calls: [String] = []
    func record(_ name: String) { calls.append(name) }
}

/// The port of the old commands suite's semantics: last claim answers, release
/// hands back (idempotently), and `invoke` deliberately ignores availability.
@MainActor
final class CommandRouterTests: XCTestCase {
    private func handler(_ recorder: Recorder, _ name: String) -> TomHandler {
        { await recorder.record(name) }
    }

    func testUnclaimedAndReleasedCommandsAreSilent() async {
        let router = CommandRouter()
        let recorder = Recorder()
        // A view-only test has no claim layer above it; a command nobody claimed
        // has nothing to run, and that is not an error.
        await router.invoke(.addPerson)
        router.claim([.addPerson: handler(recorder, "add")]).release()
        await router.invoke(.addPerson)
        let calls = await recorder.calls
        XCTAssertTrue(calls.isEmpty)
    }

    func testLastClaimAnswersAndReleaseHandsBack() async {
        let router = CommandRouter()
        let recorder = Recorder()
        let home = router.claim([.search: handler(recorder, "home")])
        let feeds = router.claim([.search: handler(recorder, "feeds")])
        await router.invoke(.search)
        feeds.release()
        await router.invoke(.search)
        let calls = await recorder.calls
        XCTAssertEqual(calls, ["feeds", "home"])
        home.release()
    }

    func testDoubleReleaseCannotPopTheClaimBelow() async {
        let router = CommandRouter()
        let recorder = Recorder()
        let outer = router.claim([.search: handler(recorder, "outer")])
        let inner = router.claim([.search: handler(recorder, "inner")])
        inner.release()
        // A teardown that runs twice must not reach past its own claim into the
        // view underneath.
        inner.release()
        await router.invoke(.search)
        let calls = await recorder.calls
        XCTAssertEqual(calls, ["outer"])
        outer.release()
    }

    func testInvokeIgnoresAvailability() async {
        let router = CommandRouter()
        let recorder = Recorder()
        XCTAssertTrue(router.available(.undoRestore))
        router.setAvailable(.undoRestore, false)
        XCTAssertFalse(router.available(.undoRestore))
        // A key binding cannot be greyed out, and a handler that explains beats
        // a greyed guess — so the menu state does not gate the invocation.
        router.claim([.undoRestore: handler(recorder, "undo")])
        await router.invoke(.undoRestore)
        let calls = await recorder.calls
        XCTAssertEqual(calls, ["undo"])
        router.setAvailable(.undoRestore, true)
        XCTAssertTrue(router.available(.undoRestore))
    }

    func testMenuContentIsTheSingleDeclaration() {
        XCTAssertEqual(
            TomCommand.allCases,
            [.addPerson, .exportBackup, .exportMeetings, .restoreBackup, .undoRestore, .search, .calendarFeeds, .refreshFeeds, .schedule1on1]
        )
        XCTAssertEqual(TomCommand.allCases.map(\.key), ["N", "E", "E", "O", nil, "F", "F", "R", nil])
        XCTAssertNil(TomCommand.undoRestore.key)  // deliberately keyless
        XCTAssertNil(TomCommand.schedule1on1.key)  // deliberately keyless, like undoRestore
        XCTAssertEqual(TomCommand.allCases.filter(\.shift), [.exportMeetings, .calendarFeeds])
        XCTAssertEqual(
            TomCommand.allCases.compactMap(\.chord),
            ["N", "E", "⇧E", "O", "F", "⇧F", "R"]
        )
        // The letters TOM claims are ones macOS leaves to the application; a
        // collision here is a menu item that silently never fires.
        for chord in TomCommand.allCases.compactMap(\.chord) {
            XCTAssertFalse(
                TomCommand.reservedMacChords.contains(chord),
                "\(chord) belongs to the system"
            )
        }
    }

    func testLabelsAndTooltipsAreThePortedProse() {
        let expected: [(TomCommand, String, String)] = [
            (.addPerson, "New Person…", "Add someone to your reports"),
            (.exportBackup, "Export Backup…", "Write everything to a JSON file you keep yourself"),
            (.exportMeetings, "Export 1:1s…", "Write the 1:1s and their notes to an Excel workbook, one sheet per person"),
            (.restoreBackup, "Restore from Backup…", "Replace every row with the contents of a JSON backup"),
            (.undoRestore, "Undo Last Restore", "Put back what the last restore replaced"),
            (.search, "Search…", "Find people, meetings and items by text"),
            (.calendarFeeds, "Calendar Feeds…", "Sync the calendars your 1:1s come from"),
            (.refreshFeeds, "Refresh Feeds Now", "Ask every URL feed for its calendar again, without waiting for the schedule"),
            (.schedule1on1, "Schedule new 1:1", "Put a 1:1 on the calendar"),
        ]
        XCTAssertEqual(expected.map(\.0), TomCommand.allCases)
        for (command, label, tooltip) in expected {
            XCTAssertEqual(command.label, label)
            XCTAssertEqual(command.tooltip, tooltip)
        }
    }
}
