import Foundation
import XCTest

@testable import TomKit
import TomKitUI

// The restore/undo flow's model-side branches, the ones XCUITest watches walk
// toward but can never *reach* from inside its own sandbox. The undo door's
// missing-copy guard is the case that forced this file: the flow's UI beat
// (deleted-copy → "nothing to undo" → card gone) cannot run here, because the
// runner cannot delete a file inside TOM's container and cannot run a database
// anywhere the sandboxed app may also reach — witnessed on both walls with
// `NSCocoaErrorDomain` 513. The behavior is the same promise the old app's
// `restoreLastBackup` guard made, and it is pinned here instead, where the
// slot is a file the test itself wrote.

@MainActor
final class UndoRestoreTests: XCTestCase {
    /// A scratch home a restore can write beside — the same seam
    /// `AppModelTests` uses, since the undo snapshot exists only for
    /// file-backed databases.
    private func tempDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    /// A file-backed database whose slot holds a real restore's copy: export,
    /// change a row, restore — the dance `AppModelTests`' availability test
    /// proves fills the slot.
    private func restoredModel() throws -> (AppModel, TomService) {
        let bridge = try Bridge.load()
        let service = try openDefaultTom(bridge: bridge, home: try tempDirectory().path)
        _ = try service.createPerson(draft: PersonDraft(name: "Before", cadence: .none))
        let exported = try service.exportJson()
        _ = try service.createPerson(draft: PersonDraft(name: "After", cadence: .none))
        _ = try service.restoreJson(text: exported)
        return (AppModel(bridge: bridge, service: service, scheduler: FakeScheduler()), service)
    }

    /// The deleted UI beat's three answers, from the app's side of the wall:
    /// the sentence, no dialog, and the offer re-read away (card down, menu
    /// grey) — the copy deleted by a hand outside the app entirely.
    func testPressingUndoAfterDeletingTheCopySaysItIsGone() throws {
        try skipUnlessBridgeBuilt()
        let (model, service) = try restoredModel()
        defer { service.close() }
        let path = try XCTUnwrap(model.undoBackupPath, "the restore wrote no copy beside the database")
        XCTAssertTrue(model.router.available(.undoRestore))

        try FileManager.default.removeItem(atPath: path)
        TomRootView.runUndoRestore(model: model)

        XCTAssertEqual(
            model.reports.visible.map(\.text),
            ["That copy is no longer there — nothing to undo"]
        )
        XCTAssertNil(model.restorePrompt, "a missing copy still got a confirmation prompt")
        XCTAssertNil(model.undoBackupPath, "the due screen would still draw the dead offer")
        XCTAssertFalse(model.router.available(.undoRestore), "the menu still promised an undo")
    }

    /// The same door's other side, pinned at the layer beneath the dialog's
    /// words: with a real copy standing, the undo press asks rather than
    /// writes — an undo-kind prompt carrying the copy's own checked text,
    /// publishing nothing until the dialog's confirm is the writer.
    func testPressingUndoWithACopyStandingAsksWithTheCopyItFound() throws {
        try skipUnlessBridgeBuilt()
        let (model, service) = try restoredModel()
        defer { service.close() }
        let path = try XCTUnwrap(model.undoBackupPath)

        TomRootView.runUndoRestore(model: model)

        let prompt = try XCTUnwrap(model.restorePrompt, "the undo door never asked")
        XCTAssertTrue(prompt.undo, "the undo opened a plain restore's dialog")
        XCTAssertEqual(prompt.text, try String(contentsOfFile: path, encoding: .utf8),
                       "the dialog was handed a payload that is not the standing copy")
        XCTAssertTrue(model.reports.visible.isEmpty,
                      "the undo door said a word before anyone answered its question")
    }
}
