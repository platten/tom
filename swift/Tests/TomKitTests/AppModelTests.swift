import Foundation
import XCTest

@testable import TomKit

// The one lifetime object the screens stand on, and the queue they report to.
// What `main.dart` did inline at launch — build the service, read the stored
// policy before the schedule exists, hold the scope that is never disposed,
// start the schedule after everything else — is what these tests pin into a
// type. The queue semantics port as-is per the design's ruling: "brief
// messages stack and appear in order, so back-to-back operations both report."

@MainActor
final class AppModelTests: XCTestCase {
    /// A scratch home a restore can write beside — the undo snapshot slot
    /// exists only for file-backed databases, which `HooksTests` pins both
    /// ways (file-backed writes it, in-memory never does).
    private func tempDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    /// (a) Undo availability is exactly the snapshot slot: a fresh database
    /// greys the command from its first redraw, and a restore un-greys it.
    func testUndoAvailabilityFollowsTheSnapshotSlot() throws {
        try skipUnlessBridgeBuilt()
        // Fresh: `restoreBackupPath()` answers nil, so `AppModel.init` greys
        // the command before anyone refreshes anything.
        let (freshBridge, fresh) = try TestSupport.makeInMemoryPair()
        defer { fresh.close() }
        XCTAssertFalse(
            AppModel(bridge: freshBridge, service: fresh, scheduler: FakeScheduler())
                .router.available(.undoRestore)
        )

        // File-backed: the restore's own safety copy is what puts the command
        // back — and the code that restores is the code that knows to refresh.
        let bridge = try Bridge.load()
        let home = try tempDirectory()
        let service = try openDefaultTom(bridge: bridge, home: home.path)
        defer { service.close() }
        let model = AppModel(bridge: bridge, service: service, scheduler: FakeScheduler())
        XCTAssertFalse(model.router.available(.undoRestore))
        let exported = try service.exportJson()
        // Change the rows first, so the restore really swaps something and the
        // slot really fills.
        try service.createPerson(draft: PersonDraft(name: "After the export", cadence: .none))
        _ = try service.restoreJson(text: exported)
        model.refreshUndoAvailability()
        XCTAssertTrue(model.router.available(.undoRestore))
        // A fresh model against the same database finds the slot at init —
        // next launch, the menu is right before any restore happens.
        XCTAssertTrue(
            AppModel(bridge: bridge, service: service, scheduler: FakeScheduler())
                .router.available(.undoRestore)
        )
    }

    /// (b) The queue: publishing while earlier reports are visible appends
    /// (never replaces), and dismissing the middle drops only the middle.
    func testReportsStackInPublishOrderAndOneDismissalDropsOnlyItsOwn() {
        let queue = ReportQueue()
        let first = Report(text: "Ada added")
        let second = Report(text: "Meeting logged")
        let third = Report(text: "Backup written")
        queue.publish(first)
        queue.publish(second)
        queue.publish(third)
        // Back-to-back operations both report — oldest first, publish order.
        XCTAssertEqual(
            queue.visible.map(\.text),
            ["Ada added", "Meeting logged", "Backup written"]
        )
        queue.dismiss(id: second.id)
        XCTAssertEqual(queue.visible.map(\.text), ["Ada added", "Backup written"])
        XCTAssertEqual(queue.visible.map(\.id), [first.id, third.id])
        // The same words twice are two reports: `Report`s answer to their ids,
        // which is what lets one dismissal leave the neighbour standing.
        queue.publish(Report(text: "Ada added"))
        XCTAssertEqual(
            queue.visible.map(\.text),
            ["Ada added", "Backup written", "Ada added"]
        )
    }

    /// (c) A launched app pointed at a scratch database but given no loopback
    /// feed origin starts nothing: the schedule is the thing that fires with
    /// nobody pressing anything, and it must not fetch the real internet to
    /// service a UI test that only moved the rows.
    func testHookModeWithoutFeedBaseStartsNothing() throws {
        try skipUnlessBridgeBuilt()
        let (bridge, service) = try TestSupport.makeInMemoryPair()
        defer { service.close() }
        // A schedulable stored choice on purpose: were `startSchedule` to
        // reach the refresher, the recorder would see it. The test asserts
        // the refusal, not the empty default.
        try service.setFeedRefreshMinutes(minutes: 30)
        let scheduler = FakeScheduler()
        let model = AppModel(bridge: bridge, service: service, scheduler: scheduler)
        try withEnv("TOM_TEST_DB_DIR", FileManager.default.temporaryDirectory.path) {
            XCTAssertTrue(TestHooks.enabled)
            XCTAssertNil(TestHooks.feedBase)
            model.startSchedule()
        }
        XCTAssertTrue(scheduler.scheduled.isEmpty)
        // Even the policy stayed put — the skip returns before touching the
        // refresher at all, so it keeps the hour it was built with.
        XCTAssertEqual(model.refresher.policy.storedMinutes, 60)
    }

    /// With no hooks, `startSchedule` hands the refresher the stored choice
    /// and arms it: startup once at the fixed delay, then the chosen minutes
    /// repeating — the same pair `FeedRefresherTests` drives by hand.
    func testStartScheduleArmsTheStoredChoiceThroughTheScheduler() throws {
        try skipUnlessBridgeBuilt()
        let (bridge, service) = try TestSupport.makeInMemoryPair()
        defer { service.close() }
        try service.setFeedRefreshMinutes(minutes: 30)
        let scheduler = FakeScheduler()
        let model = AppModel(bridge: bridge, service: service, scheduler: scheduler)
        model.startSchedule()
        XCTAssertEqual(model.refresher.policy.storedMinutes, 30)
        XCTAssertEqual(scheduler.scheduled.map(\.interval), [4, 1_800])
        XCTAssertEqual(scheduler.scheduled.map(\.repeats), [false, true])
        XCTAssertTrue(scheduler.scheduled.allSatisfy(\.live))
    }

    /// `AppModel.publish` reaches the queue the views read — the one call
    /// every screen makes when something finishes.
    func testPublishReachesTheQueueTheViewsRead() throws {
        try skipUnlessBridgeBuilt()
        let (bridge, service) = try TestSupport.makeInMemoryPair()
        defer { service.close() }
        let model = AppModel(bridge: bridge, service: service, scheduler: FakeScheduler())
        model.publish("Backup written")
        XCTAssertEqual(model.reports.visible.map(\.text), ["Backup written"])
    }
}
