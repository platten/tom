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

    /// The UTC calendar day `days` before today — how a test states "an
    /// anchor that makes this person overdue" without praying about the
    /// machine's zone (the same helper TestSeedTests keeps for its own ports).
    private func dayMinus(_ days: Int) -> CalendarDay {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let shifted = calendar.date(byAdding: .day, value: -days, to: Date())!
        let parts = calendar.dateComponents([.year, .month, .day], from: shifted)
        return CalendarDay(year: parts.year!, month: parts.month!, day: parts.day!)!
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

    // Task 9 moves the queue screen's two model-side promises into `AppModel`:
    // a due row selects its person over in People (the People screen reads
    // `selectedPersonId` once it exists), and the home-screen ⌘R wording —
    // `home_screen.dart`'s `_refreshFeeds` ported sentence-for-sentence, one
    // test per branch so the sentence that appears pins the branch that fired.

    /// A row press moves the detail to People and remembers which person,
    /// the two halves the UI test can then see (the swap) and read (the id).
    func testShowPersonSelectsPeopleAndRemembersThePerson() throws {
        try skipUnlessBridgeBuilt()
        let (bridge, service) = try TestSupport.makeInMemoryPair()
        defer { service.close() }
        let alice = try service.createPerson(draft: PersonDraft(name: "Alice", cadence: .weekly))
        let model = AppModel(bridge: bridge, service: service, scheduler: FakeScheduler())
        model.showPerson(id: alice.id)
        XCTAssertEqual(model.selection, .people)
        XCTAssertEqual(model.selectedPersonId, alice.id)
    }

    // Task 10 moves the person form's model-side promises here: the sheet's
    // presentation (add or edit — the id is the whole difference), the
    // submit that `home_screen.dart`'s `_addPerson` and `_PeopleScreen`'s save
    // did around their routes, the archive pair behind the list's restore
    // button, and the revision counter that tells the split views their data
    // moved (Dart refreshed queue and list together on one screen; here one
    // bump makes both re-read).

    /// Adding through the form creates the person, closes the sheet, reports
    /// live's snackbar sentence verbatim, and bumps the revision the views
    /// watch. Presentation comes first: nobody submits a form that never
    /// opened, and `presentPersonForm` with no id is the add half.
    func testSubmittingANewPersonCreatesReportsAndClosesTheForm() throws {
        try skipUnlessBridgeBuilt()
        let (bridge, service) = try TestSupport.makeInMemoryPair()
        defer { service.close() }
        let model = AppModel(bridge: bridge, service: service, scheduler: FakeScheduler())
        XCTAssertFalse(model.personFormPresented)
        model.presentPersonForm()
        XCTAssertTrue(model.personFormPresented)
        XCTAssertNil(model.personFormPersonId)
        let revision = model.dataRevision

        try model.submitPerson(
            draft: PersonDraft(name: "Bob", cadence: .weekly, cadenceAnchor: utcToday())
        )

        XCTAssertFalse(model.personFormPresented)
        XCTAssertEqual(try service.listPeople().map(\.name), ["Bob"])
        XCTAssertEqual(model.reports.visible.map(\.text), ["Added Bob"])
        XCTAssertEqual(model.dataRevision, revision + 1)
    }

    /// Editing updates in place and reports nothing — live's save returned to
    /// the list silently; only the add half ever said a word. And the anchor
    /// is untouchable through the form (there is no anchor control, ledgered
    /// ruling), so the *stored* day survives however wildly the submitted
    /// draft claims otherwise: the carry-through is a model guarantee, not a
    /// view's manners.
    func testEditingAPersonKeepsTheAnchorAndReportsNothing() throws {
        try skipUnlessBridgeBuilt()
        let (bridge, service) = try TestSupport.makeInMemoryPair()
        defer { service.close() }
        let alice = try service.createPerson(
            draft: PersonDraft(name: "Alice", email: "alice@example.com", team: "Platform",
                               cadence: .weekly, cadenceAnchor: CalendarDay(year: 2026, month: 6, day: 1)!,
                               notes: "Prefers mornings")
        )
        let model = AppModel(bridge: bridge, service: service, scheduler: FakeScheduler())
        model.presentPersonForm(editing: alice.id)
        XCTAssertEqual(model.personFormPersonId, alice.id)

        try model.submitPerson(
            draft: PersonDraft(name: "Alice Two", cadence: .monthly,
                               cadenceAnchor: CalendarDay(year: 2030, month: 1, day: 2)!)
        )

        let saved = try service.getPerson(id: alice.id)
        XCTAssertEqual(saved.name, "Alice Two")
        XCTAssertEqual(saved.cadence, .monthly)
        XCTAssertEqual(saved.cadenceAnchor, alice.cadenceAnchor)
        // The whole form updates at once — fields the draft left out keep
        // their values only because the form loads them; here the draft names
        // no email, so the wire's update writes what the draft carries. The
        // promise this test pins is the two the form cannot see: the name
        // moved, the anchor did not.
        XCTAssertEqual(saved.id, alice.id)
        XCTAssertTrue(model.reports.visible.isEmpty)
    }

    /// Archiving leaves the queue with nobody in it and says nothing — live's
    /// confirm popped back to the list without a word; the row vanishing is
    /// the report.
    func testArchivingAPersonLeavesTheQueueSilently() throws {
        try skipUnlessBridgeBuilt()
        let (bridge, service) = try TestSupport.makeInMemoryPair()
        defer { service.close() }
        let alice = try service.createPerson(
            draft: PersonDraft(name: "Alice", cadence: .weekly, cadenceAnchor: dayMinus(20))
        )
        let model = AppModel(bridge: bridge, service: service, scheduler: FakeScheduler())
        XCTAssertFalse(try service.dueReport(today: utcToday()).isEmpty)

        try model.archivePerson(id: alice.id)

        XCTAssertTrue(try service.listPeople().isEmpty)
        XCTAssertTrue(try service.dueReport(today: utcToday()).isEmpty)
        XCTAssertTrue(model.reports.visible.isEmpty)
        XCTAssertEqual(model.dataRevision, 1)
    }

    /// Restoring is archive's mirror with one word attached: live's home
    /// screen snacked 'Restored Bob' after flipping the flag back.
    func testRestoringAnArchivedPersonPutsThemBackAndReports() throws {
        try skipUnlessBridgeBuilt()
        let (bridge, service) = try TestSupport.makeInMemoryPair()
        defer { service.close() }
        let bob = try service.createPerson(
            draft: PersonDraft(name: "Bob", cadence: .monthly, cadenceAnchor: dayMinus(5))
        )
        try service.setPersonArchived(id: bob.id, archived: true)
        let model = AppModel(bridge: bridge, service: service, scheduler: FakeScheduler())

        try model.restorePerson(id: bob.id)

        XCTAssertEqual(try service.listPeople().map(\.name), ["Bob"])
        XCTAssertEqual(model.reports.visible.map(\.text), ["Restored Bob"])
    }

    /// Branch 1: "unscheduled" outranks everything — even a database with no
    /// feeds whatsoever reports the missing schedule, not the missing feed,
    /// exactly as the Dart handler checked `scheduled` first.
    func testHomeRefreshWithoutScheduleSaysThereIsNothingToRefresh() async throws {
        try skipUnlessBridgeBuilt()
        let (bridge, service) = try TestSupport.makeInMemoryPair()
        defer { service.close() }
        let model = AppModel(bridge: bridge, service: service, scheduler: FakeScheduler())
        model.refresher.setPolicy(FeedRefreshPolicy(interval: nil))
        await model.refreshFeedsFromHome()
        XCTAssertEqual(
            model.reports.visible.map(\.text),
            ["There is no feed schedule here to refresh"]
        )
    }

    /// Branch 2: a schedule on a database with no URL feed says so plainly —
    /// nothing is fetched, so nothing else is reported.
    func testHomeRefreshWithNoURLFeedSaysThereIsNothingToFetch() async throws {
        try skipUnlessBridgeBuilt()
        let (bridge, service) = try TestSupport.makeInMemoryPair()
        defer { service.close() }
        let model = AppModel(bridge: bridge, service: service, scheduler: FakeScheduler())
        await model.refreshFeedsFromHome()
        XCTAssertEqual(
            model.reports.visible.map(\.text),
            ["No URL feed is stored, so there is nothing to fetch"]
        )
    }

    /// Branch 3: while a pass is already in flight the second press sends the
    /// reader to the feeds screen instead of starting a second pass — and the
    /// first pass's own line lands afterwards, in order, on the same stack.
    func testHomeRefreshWhileAPassRunsSendsYouToTheFeedsScreen() async throws {
        try skipUnlessBridgeBuilt()
        let (bridge, service) = try TestSupport.makeInMemoryPair()
        defer { service.close() }
        let url = "https://feeds.test/work.ics"
        _ = try service.syncFeed(
            label: "Work", kind: .url, source: url,
            icsText: icsDoc(uid: "r@home", summary: "1:1 Alice",
                           start: utcDate(year: 2027, month: 6, day: 1, hour: 9)),
            etag: nil
        )
        let gate = Gate()
        let fetcher = FakeFetcher()
        await fetcher.offer(.result(.notModified), for: url, gate: gate)
        let model = AppModel(
            bridge: bridge, service: service, scheduler: FakeScheduler(), fetcher: fetcher
        )

        let pass = Task { await model.refreshFeedsFromHome() }
        // One request seen and parked at the gate: the pass is genuinely
        // mid-flight, the same way the refresher's overlap test learns it.
        try await fetcher.waitedUntilAtLeast(1)
        await model.refreshFeedsFromHome()
        XCTAssertEqual(
            model.reports.visible.map(\.text),
            ["Already fetching — open the feeds screen to see which"]
        )
        // The first pass finishes and reports its own line beside the refusal.
        await gate.openNow()
        await pass.value
        XCTAssertEqual(
            model.reports.visible.map(\.text),
            [
                "Already fetching — open the feeds screen to see which",
                "Work: up to date",
            ]
        )
    }

    /// Branch 4: every URL feed already checked recently means the due-only
    /// pass attempts nothing — and the home wording says "nothing was
    /// fetched", not the feeds-card wording, because on this screen the card
    /// is the explanation. The fake has no queued answer on purpose: had the
    /// pass forced every feed, its loud "no answer queued" line would land
    /// where this assertion expects the quiet one.
    func testHomeRefreshAfterEveryFeedWasRecentlyCheckedSaysNothingWasFetched() async throws {
        try skipUnlessBridgeBuilt()
        let (bridge, service) = try TestSupport.makeInMemoryPair()
        defer { service.close() }
        let stored = try service.syncFeed(
            label: "Work", kind: .url, source: "https://feeds.test/work.ics",
            icsText: icsDoc(uid: "n@home", summary: "1:1 Alice",
                           start: utcDate(year: 2027, month: 6, day: 1, hour: 9)),
            etag: nil
        )
        try service.markFeedChecked(id: stored.feedId, at: Date())
        let model = AppModel(
            bridge: bridge, service: service, scheduler: FakeScheduler(), fetcher: FakeFetcher()
        )
        await model.refreshFeedsFromHome()
        XCTAssertEqual(
            model.reports.visible.map(\.text),
            ["Nothing was fetched — see the card on this screen"]
        )
    }

    /// Branch 5: failures outrank ordinary lines, and every failed feed is
    /// named — the joined sentence the Dart handler built from
    /// `failed.map(…).join(' · ')`.
    func testHomeRefreshJoinsEveryFailedFeedLine() async throws {
        try skipUnlessBridgeBuilt()
        let (bridge, service) = try TestSupport.makeInMemoryPair()
        defer { service.close() }
        let urlA = "https://feeds.test/a.ics"
        let urlB = "https://feeds.test/b.ics"
        let doc = icsDoc(uid: "j@home", summary: "1:1", start: utcDate(year: 2027, month: 6, day: 1))
        _ = try service.syncFeed(label: "A", kind: .url, source: urlA, icsText: doc, etag: nil)
        _ = try service.syncFeed(label: "B", kind: .url, source: urlB, icsText: doc, etag: nil)
        let fetcher = FakeFetcher()
        await fetcher.offer(.fail(FeedFetchError(url: urlA, status: 500)), for: urlA)
        await fetcher.offer(.fail(FeedFetchError(url: urlB, status: 503)), for: urlB)
        let model = AppModel(
            bridge: bridge, service: service, scheduler: FakeScheduler(), fetcher: fetcher
        )
        await model.refreshFeedsFromHome()
        XCTAssertEqual(
            model.reports.visible.map(\.text),
            [
                "A: feed \(urlA) responded with HTTP 500"
                    + " · B: feed \(urlB) responded with HTTP 503"
            ]
        )
    }

    /// Branch 6: an ordinary pass reports its attempt lines joined the same
    /// way — the inserted/updated sentence, not a problem sentence.
    func testHomeRefreshReportsAnOrdinaryPassLine() async throws {
        try skipUnlessBridgeBuilt()
        let (bridge, service) = try TestSupport.makeInMemoryPair()
        defer { service.close() }
        let url = "https://feeds.test/work.ics"
        _ = try service.syncFeed(
            label: "Work", kind: .url, source: url,
            icsText: icsDoc(uid: "o@home", summary: "1:1 Alice",
                           attendees: ["alice@example.com"],
                           start: utcDate(year: 2027, month: 6, day: 1, hour: 9)),
            etag: nil
        )
        // The pass re-syncs from a fresh fetch: the fake answers with an ICS
        // holding one event the import inserts.
        let fetcher = FakeFetcher()
        await fetcher.offer(
            .result(.fresh(
                text: icsDoc(uid: "new@home", summary: "1:1 Alice",
                             attendees: ["alice@example.com"],
                             start: utcDate(year: 2027, month: 7, day: 1, hour: 9)),
                etag: "e1"
            )),
            for: url
        )
        let model = AppModel(
            bridge: bridge, service: service, scheduler: FakeScheduler(), fetcher: fetcher
        )
        await model.refreshFeedsFromHome()
        XCTAssertEqual(
            model.reports.visible.map(\.text),
            ["Work: 1 inserted, 0 updated"]
        )
    }

    // The debug focus router (its API is debug-only, and only the debug
    // router ever bumps the tick; `swift test` compiles it). The router is
    // deliberately a stack of tokens plus a counter — it runs no closures,
    // because the screens that own focusable stops observe the counter and
    // check `isTestFocusOwner` themselves; see the ledger's Task 10 ruling
    // on why Tab cannot walk those stops on this machine.

    /// Claiming pushes and releasing pops: the most recent claimer owns the
    /// walk, and releasing it hands ownership back to the screen under it —
    /// which is a sheet closing back onto its list.
    func testClaimedFocusOwnersStackLastClaimedOnTop() throws {
        try skipUnlessBridgeBuilt()
        let (bridge, service) = try TestSupport.makeInMemoryPair()
        defer { service.close() }
        let model = AppModel(bridge: bridge, service: service, scheduler: FakeScheduler())
        let list = model.claimTestFocus()
        let sheet = model.claimTestFocus()
        XCTAssertTrue(model.isTestFocusOwner(sheet))
        XCTAssertFalse(model.isTestFocusOwner(list))
        model.releaseTestFocus(sheet)
        XCTAssertTrue(model.isTestFocusOwner(list))
        model.releaseTestFocus(list)
        XCTAssertFalse(model.isTestFocusOwner(list))
    }

    /// Every hop is one bump of the counter the screens observe — and a hop
    /// with no screen claiming is harmless, because a menu press on a screen
    /// that never claimed (a screen without focusable stops) must not crash
    /// anything.
    func testAdvanceTestFocusTicksEvenWithNoOwner() throws {
        try skipUnlessBridgeBuilt()
        let (bridge, service) = try TestSupport.makeInMemoryPair()
        defer { service.close() }
        let model = AppModel(bridge: bridge, service: service, scheduler: FakeScheduler())
        let before = model.testFocusTick
        model.advanceTestFocus()
        XCTAssertEqual(model.testFocusTick, before + 1)
        let token = model.claimTestFocus()
        model.releaseTestFocus(token)
        model.advanceTestFocus()
        XCTAssertEqual(model.testFocusTick, before + 2)
    }

    /// The walk's firing half: one bump per requested activation of the
    /// walk's current stop, and — same contract as the hop — a bump with no
    /// screen claiming is harmless. On this SDK the screen's stop can never
    /// *hold* AppKit focus after a programmatic split navigation (the
    /// ledger's spike rulings), so firing arrives as this counter rather
    /// than as a Return typed at a focused element; the owning screen runs
    /// its own walk stop's real action, which is the same code its button
    /// and Return handler run.
    func testAdvanceTestActivationTicksEvenWithNoOwner() throws {
        try skipUnlessBridgeBuilt()
        let (bridge, service) = try TestSupport.makeInMemoryPair()
        defer { service.close() }
        let model = AppModel(bridge: bridge, service: service, scheduler: FakeScheduler())
        let before = model.testActivateTick
        model.advanceTestActivation()
        XCTAssertEqual(model.testActivateTick, before + 1)
        let token = model.claimTestFocus()
        model.releaseTestFocus(token)
        model.advanceTestActivation()
        XCTAssertEqual(model.testActivateTick, before + 2)
    }
}
