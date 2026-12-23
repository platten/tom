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

    /// Review Focus 4: a `before-restore.json` written by the *old* app —
    /// the meeting row carrying `notes_md` and none of the four field keys —
    /// still undoes after the upgrade. The door asks with the copy's own
    /// text, and the confirm's restore lands the old words in the renamed
    /// field with the three new ones empty.
    func testOldShapeSnapshotStillUndoes() throws {
        try skipUnlessBridgeBuilt()
        let bridge = try Bridge.load()
        let home = try tempDirectory().path
        let service = try openDefaultTom(bridge: bridge, home: home)
        defer { service.close() }
        // A live row, so the snapshot demonstrably replaces something.
        _ = try service.createPerson(draft: PersonDraft(name: "Live", cadence: .none))

        // Hand-write the old app's shape into the slot: version 1, the
        // meeting's notes under `notes_md`, no new keys anywhere.
        let oldShape = #"""
        {"version":1,
         "people":[{"id":1,"name":"Ada","email":null,"team":null,
                    "cadence":"none","cadence_anchor":null,"color_seed":0,
                    "notes":"","is_archived":false,
                    "created_at":"2026-01-05T09:00:00Z",
                    "updated_at":"2026-01-05T09:00:00Z"}],
         "meetings":[{"id":1,"person_id":1,"occurred_at":"2026-01-06T10:00:00Z",
                      "duration_min":30,"channel":null,"summary":"sync",
                      "notes_md":"went well",
                      "created_at":"2026-01-06T10:40:00Z",
                      "updated_at":"2026-01-06T10:40:00Z"}],
         "action_items":[],"calendar_feeds":[],"calendar_events":[]}
        """#
        let slot = URL(fileURLWithPath: home)
            .appendingPathComponent(".tom", isDirectory: true)
            .appendingPathComponent("backups", isDirectory: true)
            .appendingPathComponent("before-restore.json")
        try FileManager.default.createDirectory(
            at: slot.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try oldShape.write(to: slot, atomically: true, encoding: .utf8)

        let model = AppModel(bridge: bridge, service: service, scheduler: FakeScheduler())
        TomRootView.runUndoRestore(model: model)

        let prompt = try XCTUnwrap(model.restorePrompt, "an old-shape copy refused the undo door")
        XCTAssertTrue(prompt.undo)
        XCTAssertEqual(prompt.text, oldShape, "the door did not read the standing copy")
        XCTAssertEqual(prompt.preview.counts.meetings, 1, "the check could not read the old shape")

        // The confirm half: the old key rides the alias into the renamed
        // field, and the three new ones read "nothing written".
        let report = try service.restoreJson(text: prompt.text)
        XCTAssertEqual(report.counts.meetings, 1)
        let meeting = try XCTUnwrap(service.listRecentMeetings(limit: 1).first)
        XCTAssertEqual(meeting.summary, "sync")
        XCTAssertEqual(meeting.fieldValue("other_notes"), "went well", "the old key did not ride the alias")
        XCTAssertEqual(meeting.fieldValue("roses"), "")
        XCTAssertEqual(meeting.fieldValue("thorns"), "")
        XCTAssertEqual(meeting.fieldValue("help_needed"), "")
    }
}
