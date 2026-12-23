import Foundation
import XCTest

@testable import TomKit

// The one lifetime object the screens stand on, and the queue they report to.
// What the old shell did inline at launch — build the service, read the stored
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

    /// (a2) The recap's model seam: the polisher is injected at construction
    /// and construction arms nothing — a hand-over mock is exactly the mock
    /// (the sheet's tests never meet the real model), and an unparameterised
    /// construction gets the system polisher.
    func testNotesPolisherIsInjectedAtConstructionAndNeverArmed() throws {
        try skipUnlessBridgeBuilt()
        let (bridge, service) = try TestSupport.makeInMemoryPair()
        defer { service.close() }

        let mock = MockNotesPolisher(
            response: RecapSections(roses: "a", thorns: "b", helpNeeded: "c"))
        let model = AppModel(
            bridge: bridge, service: service, scheduler: FakeScheduler(),
            notesPolisher: mock)
        XCTAssertTrue(model.notesPolisher is MockNotesPolisher)

        let defaulted = AppModel(bridge: bridge, service: service, scheduler: FakeScheduler())
        XCTAssertTrue(defaulted.notesPolisher is SystemNotesPolisher)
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
        // The policy answers the store, not because the skipped start moved
        // it — it returns before touching the refresher — but because the
        // model already read the store once at construction (the refusal
        // test's rule: the live policy answers the store's number from the
        // first frame). Construction arms nothing; arming is startSchedule's
        // alone, and the refusal above is the empty recorder.
        XCTAssertEqual(model.refresher.policy.storedMinutes, 30)
    }

    /// With no hooks, `startSchedule` hands the refresher the stored choice
    /// and arms it: startup once at the fixed delay, then the chosen minutes
    /// repeating — the same pair `FeedRefresherTests` drives by hand — and
    /// arms the notifier's sixty-second alert tick on the same scheduler.
    func testStartScheduleArmsTheStoredChoiceThroughTheScheduler() throws {
        try skipUnlessBridgeBuilt()
        let (bridge, service) = try TestSupport.makeInMemoryPair()
        defer { service.close() }
        try service.setFeedRefreshMinutes(minutes: 30)
        let scheduler = FakeScheduler()
        let model = AppModel(bridge: bridge, service: service, scheduler: scheduler)
        model.startSchedule()
        XCTAssertEqual(model.refresher.policy.storedMinutes, 30)
        XCTAssertEqual(scheduler.scheduled.map(\.interval), [4, 1_800, 60])
        XCTAssertEqual(scheduler.scheduled.map(\.repeats), [false, true, true])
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
    // The old home screen's `_refreshFeeds` ported sentence-for-sentence, one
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
    // submit that the old home screen's `_addPerson` and `_PeopleScreen`'s save
    // did around their routes, the archive pair behind the list's restore
    // button, and the revision counter that tells the split views their data
    // moved (the old app refreshed queue and list together on one screen; here one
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
    /// the list silently; only the add half ever said a word. And the form now
    /// *owns* the series: the draft's start day and hour are the form's, so
    /// they ride the wire as-is. A form that prefillles from the stored
    /// person and leaves them untouched is a no-op by construction; one that
    /// changed them has said what it means.
    func testEditingAPersonCarriesTheDraftsAnchorAndTime() throws {
        try skipUnlessBridgeBuilt()
        let (bridge, service) = try TestSupport.makeInMemoryPair()
        defer { service.close() }
        let alice = try service.createPerson(
            draft: PersonDraft(name: "Alice", email: "alice@example.com", team: "Platform",
                               cadence: .weekly, cadenceAnchor: CalendarDay(year: 2026, month: 6, day: 1)!,
                               seriesTime: "09:00",
                               notes: "Prefers mornings")
        )
        let model = AppModel(bridge: bridge, service: service, scheduler: FakeScheduler())
        model.presentPersonForm(editing: alice.id)
        XCTAssertEqual(model.personFormPersonId, alice.id)

        try model.submitPerson(
            draft: PersonDraft(name: "Alice Two", cadence: .monthly,
                               cadenceAnchor: CalendarDay(year: 2030, month: 1, day: 2)!,
                               seriesTime: "14:30")
        )

        let saved = try service.getPerson(id: alice.id)
        XCTAssertEqual(saved.name, "Alice Two")
        XCTAssertEqual(saved.cadence, .monthly)
        // The draft's day and hour are what the form said, not what the row
        // used to carry.
        XCTAssertEqual(saved.cadenceAnchor, CalendarDay(year: 2030, month: 1, day: 2))
        XCTAssertEqual(saved.seriesTime, "14:30")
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

    /// Dismissing a due entry skips that due slot, removes the person from
    /// the queue, bumps the revision, and says nothing.
    func testDismissDueSkipsTheDueSlotAndBumpsRevision() throws {
        try skipUnlessBridgeBuilt()
        let (bridge, service) = try TestSupport.makeInMemoryPair()
        defer { service.close() }
        let alice = try service.createPerson(
            draft: PersonDraft(name: "Alice", cadence: .weekly, cadenceAnchor: dayMinus(6))
        )
        let model = AppModel(bridge: bridge, service: service, scheduler: FakeScheduler())
        let due = try service.dueReport(today: utcToday())
        XCTAssertEqual(due.map(\.personId), [alice.id])
        XCTAssertEqual(due.map(\.dueOn), [dayMinus(6)])

        try model.dismissDue(personId: alice.id, dueOn: dayMinus(6))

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

    /// The feeds door's contract at the model: "Calendar Feeds…" selects the
    /// Feeds tab *and* bumps the tick — the tab first, so the window opens
    /// *at* Feeds, and the tick is the signal every door that can open the
    /// Settings window listens to: the shell while it is mounted, and the
    /// status item's label for as long as the app lives (the window can be
    /// closed while the app stays behind the menu bar).
    func testOpenFeedsSettingsSelectsTheTabAndTicks() throws {
        try skipUnlessBridgeBuilt()
        let (bridge, service) = try TestSupport.makeInMemoryPair()
        defer { service.close() }
        let model = AppModel(bridge: bridge, service: service, scheduler: FakeScheduler())
        let tick = model.settingsOpenTick
        model.openFeedsSettings()
        XCTAssertEqual(model.settingsTab, .feeds)
        XCTAssertEqual(model.settingsOpenTick, tick + 1)
    }

    /// Branch 1: "unscheduled" outranks everything — even a database with no
    /// feeds whatsoever reports the missing schedule, not the missing feed,
    /// exactly as the old handler checked `scheduled` first.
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
            ["Already fetching — open the feeds tab to see which"]
        )
        // The first pass finishes and reports its own line beside the refusal.
        await gate.openNow()
        await pass.value
        XCTAssertEqual(
            model.reports.visible.map(\.text),
            [
                "Already fetching — open the feeds tab to see which",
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
    /// named — the joined sentence the old handler built from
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
        let list = model.claimTestFocus(.main)
        let sheet = model.claimTestFocus(.main)
        XCTAssertTrue(model.isTestFocusOwner(sheet))
        XCTAssertFalse(model.isTestFocusOwner(list))
        model.releaseTestFocus(sheet)
        XCTAssertTrue(model.isTestFocusOwner(list))
        model.releaseTestFocus(list)
        XCTAssertFalse(model.isTestFocusOwner(list))
    }

    /// The same claim stack, across windows: a walk in one window never
    /// shadows the walk in the other. Claims in the Settings window (scope
    /// `.settings`) own the router while its tab is up; a navigation back
    /// to a main-window section hands the walk to the main window even —
    /// and deliberately — while the Settings window is still up, and the
    /// settings claim stays on the stack so it can still answer if the
    /// harness switches back.
    func testTestFocusClaimsAreWindowScoped() throws {
        try skipUnlessBridgeBuilt()
        let (bridge, service) = try TestSupport.makeInMemoryPair()
        defer { service.close() }
        let model = AppModel(bridge: bridge, service: service, scheduler: FakeScheduler())
        let main = model.claimTestFocus(.main)
        let feeds = model.claimTestFocus(.settings)
        // The newest claim took the router, and the claims record that.
        XCTAssertTrue(model.isTestFocusOwner(feeds))
        XCTAssertFalse(model.isTestFocusOwner(main))
        // A navigation back to the main window hands the walk back to it,
        // with the Settings claim left in the stack.
        model.setTestFocusScope(.main)
        XCTAssertTrue(model.isTestFocusOwner(main))
        XCTAssertFalse(model.isTestFocusOwner(feeds))
        // And the main window can be owned again by claiming a fresh screen
        // — the scope follows the surface the harness is driving.
        let settings = model.claimTestFocus(.settings)
        XCTAssertTrue(model.isTestFocusOwner(settings))
        XCTAssertFalse(model.isTestFocusOwner(main))
        model.setTestFocusScope(.main)
        XCTAssertTrue(model.isTestFocusOwner(main))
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
        let token = model.claimTestFocus(.main)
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
        let token = model.claimTestFocus(.main)
        model.releaseTestFocus(token)
        model.advanceTestActivation()
        XCTAssertEqual(model.testActivateTick, before + 2)
    }

    // Task 11 moves the person detail's mutations into `AppModel`: the walk
    // back to the list, the item row's four buttons (complete, carry, pin,
    // reopen), the item-text rename with live's guard sentence, the meeting
    // edit with its two guards, and the meeting delete that keeps the items
    // it spawned (the dialog promises exactly that). Each is the model half
    // of an old-app callback on the old person screen — service call, revision
    // bump, and the words live said (usually none).

    /// A person with one meeting and two open items, the shape most of these
    /// tests need — created through the real calls, as everywhere here.
    private func seededDetailShape(
        _ service: TomService
    ) throws -> (person: Person, meeting: Meeting, items: [ActionItem]) {
        let person = try service.createPerson(
            draft: PersonDraft(name: "Alice", cadence: .weekly, cadenceAnchor: dayMinus(20))
        )
        let meeting = try service.createMeeting(
            draft: MeetingDraft(
                personId: person.id, occurredAt: Date(), summary: "Sync",
                newActionItems: ["Review deck", "Book offsite"]
            )
        )
        let items = try service.listOpenItemsForPerson(personId: person.id)
        return (person, meeting, items)
    }

    /// The detail's back button: the section stays People, the person clears
    /// — the old app's popped route, expressed as the one property the drill-in set.
    func testShowPersonListDropsThePersonAndKeepsPeopleSelected() throws {
        try skipUnlessBridgeBuilt()
        let (bridge, service) = try TestSupport.makeInMemoryPair()
        defer { service.close() }
        let alice = try service.createPerson(draft: PersonDraft(name: "Alice", cadence: .weekly))
        let model = AppModel(bridge: bridge, service: service, scheduler: FakeScheduler())
        model.showPerson(id: alice.id)
        model.showPersonList()
        XCTAssertEqual(model.selection, .people)
        XCTAssertNil(model.selectedPersonId)
    }

    /// Complete: the row crosses to done, quietly — live's button refreshed
    /// the screen and said nothing — and the revision tells every view.
    func testCompletingAnItemMovesItToDoneQuietly() throws {
        try skipUnlessBridgeBuilt()
        let (bridge, service) = try TestSupport.makeInMemoryPair()
        defer { service.close() }
        let (person, _, items) = try seededDetailShape(service)
        let model = AppModel(bridge: bridge, service: service, scheduler: FakeScheduler())
        let revision = model.dataRevision

        try model.completeItem(id: items[0].id)

        XCTAssertEqual(try service.listOpenItemsForPerson(personId: person.id).map(\.id),
                       [items[1].id])
        XCTAssertEqual(try service.listDoneItemsForPerson(personId: person.id).map(\.id),
                       [items[0].id])
        XCTAssertTrue(model.reports.visible.isEmpty)
        XCTAssertEqual(model.dataRevision, revision + 1)
    }

    /// Reopen: done's mirror, same silence — live's 'Recently done' row put
    /// the item back on the open list with one press.
    func testReopeningADoneItemPutsItBackOpen() throws {
        try skipUnlessBridgeBuilt()
        let (bridge, service) = try TestSupport.makeInMemoryPair()
        defer { service.close() }
        let (person, _, items) = try seededDetailShape(service)
        _ = try service.completeItem(id: items[0].id)
        let model = AppModel(bridge: bridge, service: service, scheduler: FakeScheduler())

        try model.reopenItem(id: items[0].id)

        XCTAssertEqual(try service.listOpenItemsForPerson(personId: person.id).map(\.id).sorted(),
                       [items[0].id, items[1].id].sorted())
        XCTAssertTrue(try service.listDoneItemsForPerson(personId: person.id).isEmpty)
    }

    /// The open row with this id — every item these tests inspect stays open
    /// through the action under test, so reading it back costs no new wire
    /// method (`get_action_item` does not exist and nothing here needs it).
    private func openRow(
        _ service: TomService, personId: Int64, id: Int64
    ) throws -> ActionItem? {
        try service.listOpenItemsForPerson(personId: personId).first { $0.id == id }
    }

    /// Pin is a toggle the model passes straight through, both ways, each
    /// bumping the revision the lists watch (pinned rows sort first live).
    func testPinningAnItemHoldsUntilReleased() throws {
        try skipUnlessBridgeBuilt()
        let (bridge, service) = try TestSupport.makeInMemoryPair()
        defer { service.close() }
        let (person, _, items) = try seededDetailShape(service)
        let model = AppModel(bridge: bridge, service: service, scheduler: FakeScheduler())
        let revision = model.dataRevision

        try model.setItemPinned(id: items[0].id, pinned: true)
        XCTAssertEqual(try openRow(service, personId: person.id, id: items[0].id)?.pinned, true)
        try model.setItemPinned(id: items[0].id, pinned: false)
        XCTAssertEqual(try openRow(service, personId: person.id, id: items[0].id)?.pinned, false)
        XCTAssertEqual(model.dataRevision, revision + 2)
    }

    /// Carry over replaces the row — the core retires the old one as
    /// 'carried' and opens a fresh row tallied by one (`carried_from_id`
    /// points back, `carry_count` counts the crosses) — and live's subtitle
    /// reads that tally as 'carried ×N'. The open list keeps the same length.
    func testCarryingAnItemOverRetiresTheRowAndTalliesTheCarry() throws {
        try skipUnlessBridgeBuilt()
        let (bridge, service) = try TestSupport.makeInMemoryPair()
        defer { service.close() }
        let (person, _, items) = try seededDetailShape(service)
        let model = AppModel(bridge: bridge, service: service, scheduler: FakeScheduler())

        try model.carryItem(id: items[0].id)

        XCTAssertNil(try openRow(service, personId: person.id, id: items[0].id))
        let fresh = try service
            .listOpenItemsForPerson(personId: person.id)
            .first { $0.carriedFromId == items[0].id }
        XCTAssertEqual(fresh?.text, "Review deck")
        XCTAssertEqual(fresh?.carryCount, 1)
        XCTAssertEqual(try service.listOpenItemsForPerson(personId: person.id).count, 2)
    }

    /// Rename writes the *trimmed* text — live's field value went to
    /// `editItemText` as typed around whitespace — and says nothing on the
    /// success path.
    func testRenamingAnItemWritesTheTrimmedText() throws {
        try skipUnlessBridgeBuilt()
        let (bridge, service) = try TestSupport.makeInMemoryPair()
        defer { service.close() }
        let (person, _, items) = try seededDetailShape(service)
        let model = AppModel(bridge: bridge, service: service, scheduler: FakeScheduler())
        let revision = model.dataRevision

        let saved = try model.renameItem(id: items[1].id, text: "  Book offsite room  ")

        XCTAssertTrue(saved)
        XCTAssertEqual(try openRow(service, personId: person.id, id: items[1].id)?.text,
                       "Book offsite room")
        XCTAssertTrue(model.reports.visible.isEmpty)
        XCTAssertEqual(model.dataRevision, revision + 1)
    }

    /// The guard live showed as a snackbar: nothing but spaces is refused
    /// with live's sentence verbatim, the old text stands, nothing is bumped.
    func testRenamingAnItemToNothingRefusesAndSaysSo() throws {
        try skipUnlessBridgeBuilt()
        let (bridge, service) = try TestSupport.makeInMemoryPair()
        defer { service.close() }
        let (person, _, items) = try seededDetailShape(service)
        let model = AppModel(bridge: bridge, service: service, scheduler: FakeScheduler())
        let revision = model.dataRevision

        let saved = try model.renameItem(id: items[1].id, text: "   ")

        XCTAssertFalse(saved)
        XCTAssertEqual(model.reports.visible.map(\.text), ["An item needs text"])
        XCTAssertEqual(try openRow(service, personId: person.id, id: items[1].id)?.text,
                       "Book offsite")
        XCTAssertEqual(model.dataRevision, revision)
    }

    /// Meeting edit, guard one: an empty summary refuses with live's sentence
    /// and changes nothing.
    func testSavingAMeetingWithoutASummaryRefuses() throws {
        try skipUnlessBridgeBuilt()
        let (bridge, service) = try TestSupport.makeInMemoryPair()
        defer { service.close() }
        let (_, meeting, _) = try seededDetailShape(service)
        let model = AppModel(bridge: bridge, service: service, scheduler: FakeScheduler())
        let revision = model.dataRevision

        let saved = try model.saveMeeting(
            id: meeting.id, summary: "  ", durationText: "30", channel: nil,
            notes: MeetingNotes(), occurredAt: meeting.occurredAt
        )

        XCTAssertFalse(saved)
        XCTAssertEqual(model.lastFormRejection, "A summary is required")
        XCTAssertTrue(model.reports.visible.isEmpty)
        XCTAssertEqual(try service.getMeeting(id: meeting.id).summary, "Sync")
        XCTAssertEqual(model.dataRevision, revision)
    }

    /// Meeting edit, guard two: duration is optional — empty means "no
    /// duration" exactly like live's `durationText.isEmpty ? null : …` — but
    /// a non-empty non-number refuses with live's sentence and writes nothing.
    func testSavingAMeetingDistinguishesNoDurationFromNotANumber() throws {
        try skipUnlessBridgeBuilt()
        let (bridge, service) = try TestSupport.makeInMemoryPair()
        defer { service.close() }
        let (_, meeting, _) = try seededDetailShape(service)
        let model = AppModel(bridge: bridge, service: service, scheduler: FakeScheduler())

        // Empty is allowed and stores "no duration".
        XCTAssertTrue(try model.saveMeeting(
            id: meeting.id, summary: "Sync", durationText: "", channel: nil,
            notes: MeetingNotes(), occurredAt: meeting.occurredAt
        ))
        XCTAssertNil(try service.getMeeting(id: meeting.id).durationMin)

        // Words are not a number: refused, nothing moved.
        let revision = model.dataRevision
        XCTAssertFalse(try model.saveMeeting(
            id: meeting.id, summary: "Sync", durationText: "half an hour", channel: nil,
            notes: MeetingNotes(), occurredAt: meeting.occurredAt
        ))
        XCTAssertEqual(model.lastFormRejection, "Duration must be a number")
        XCTAssertTrue(model.reports.visible.isEmpty)
        XCTAssertNil(try service.getMeeting(id: meeting.id).durationMin)
        // The refusal left the counter exactly where the accepted save put it.
        XCTAssertEqual(model.dataRevision, revision)
    }

    /// The accepted save updates in place and keeps what the form never
    /// sees: id, person, and creation instant ride through from the stored
    /// row (live rebuilt the whole `Meeting` from `getMeeting` for exactly
    /// this). Summary is trimmed, notes are not (live sent the raw text),
    /// a blanked channel stores nil, and the edit says nothing — live popped
    /// back silently.
    func testSavingAMeetingUpdatesItsFieldsAndKeepsTheRest() throws {
        try skipUnlessBridgeBuilt()
        let (bridge, service) = try TestSupport.makeInMemoryPair()
        defer { service.close() }
        let (person, meeting, items) = try seededDetailShape(service)
        _ = try service.completeItem(id: items[0].id)
        let stored = try service.getMeeting(id: meeting.id)
        let model = AppModel(bridge: bridge, service: service, scheduler: FakeScheduler())
        let revision = model.dataRevision
        let when = utcDate(year: 2026, month: 11, day: 2, hour: 9)

        let saved = try model.saveMeeting(
            id: meeting.id, summary: "  Sync #2  ", durationText: "30", channel: "   ",
            notes: MeetingNotes(otherNotes: "Talked it  through"), occurredAt: when
        )

        XCTAssertTrue(saved)
        let updated = try service.getMeeting(id: meeting.id)
        XCTAssertEqual(updated.id, meeting.id)
        XCTAssertEqual(updated.personId, person.id)
        XCTAssertEqual(updated.createdAt, stored.createdAt)
        XCTAssertEqual(updated.summary, "Sync #2")
        XCTAssertEqual(updated.durationMin, 30)
        XCTAssertNil(updated.channel) // blanked to nothing, trimmed empty → nil
        XCTAssertEqual(updated.fieldValue("other_notes"), "Talked it  through") // notes ride raw
        XCTAssertEqual(updated.occurredAt, when)
        XCTAssertTrue(model.reports.visible.isEmpty)
        XCTAssertEqual(model.dataRevision, revision + 1)
        // And a real channel stores as itself — the nil above is the blank,
        // not a stub that ignores the field.
        XCTAssertTrue(try model.saveMeeting(
            id: meeting.id, summary: "Sync #2", durationText: "30", channel: "meet",
            notes: MeetingNotes(), occurredAt: when
        ))
        XCTAssertEqual(try service.getMeeting(id: meeting.id).channel, "meet")
    }

    /// Delete keeps the items it spawned — the confirm dialog's sentence
    /// promises it, and the whole edit-flow port leans on items outliving
    /// their meeting. Silent, like live's confirm.
    func testDeletingAMeetingKeepsTheItemsItSpawned() throws {
        try skipUnlessBridgeBuilt()
        let (bridge, service) = try TestSupport.makeInMemoryPair()
        defer { service.close() }
        let (person, meeting, items) = try seededDetailShape(service)
        _ = try service.completeItem(id: items[0].id)
        let model = AppModel(bridge: bridge, service: service, scheduler: FakeScheduler())
        let revision = model.dataRevision

        try model.deleteMeeting(id: meeting.id)

        XCTAssertTrue(try service.listMeetings(personId: person.id, offset: 0, limit: 20).isEmpty)
        XCTAssertEqual(
            try service.listOpenItemsForPerson(personId: person.id).map(\.text),
            ["Book offsite"]
        )
        XCTAssertEqual(
            try service.listDoneItemsForPerson(personId: person.id).map(\.text),
            ["Review deck"]
        )
        XCTAssertTrue(model.reports.visible.isEmpty)
        XCTAssertEqual(model.dataRevision, revision + 1)
    }

    // Task 12 moves the record screen's model side here: the meeting created
    // with its spawned items (`createMeeting(draft:)`'s `newActionItems`), and
    // the two refusal sentences the old record screen's `_save` checked before
    // anything was sent — in the old app's order, summary before duration, because
    // that is the order the snackbars appeared.

    /// A record creates the meeting and its items: the summary trims, a blank
    /// duration is genuinely *no* duration, a blanked channel is nil, and the
    /// notes ride raw — the old app passed `_notes.text` untrimmed. Item texts trim
    /// per the old app's `_save` (map-then-where-notEmpty), blank rows dropped, and
    /// the survivors spawn from the new meeting in order — Review deck first,
    /// Book offsite second, the exact ids the flow test later fires. Success
    /// says nothing, the way live popped back.
    func testRecordingAMeetingCreatesItWithTrimmedItemsAndDropsBlankRows() throws {
        try skipUnlessBridgeBuilt()
        let (bridge, service) = try TestSupport.makeInMemoryPair()
        defer { service.close() }
        let alice = try service.createPerson(draft: PersonDraft(name: "Alice", cadence: .weekly))
        let model = AppModel(bridge: bridge, service: service, scheduler: FakeScheduler())
        let revision = model.dataRevision

        let recorded = try model.recordMeeting(
            personId: alice.id,
            summary: " Sync ",
            durationText: "",
            channel: "   ",
            notes: MeetingNotes(otherNotes: " Talked through Q4 "),
            occurredAt: Date(),
            itemTexts: ["Review deck", "   ", "Book offsite"]
        )

        XCTAssertTrue(recorded)
        let meetings = try service.listMeetings(personId: alice.id, offset: 0, limit: 20)
        XCTAssertEqual(meetings.count, 1)
        XCTAssertEqual(meetings[0].summary, "Sync")
        XCTAssertNil(meetings[0].durationMin)
        XCTAssertNil(meetings[0].channel)
        XCTAssertEqual(meetings[0].fieldValue("other_notes"), " Talked through Q4 ")
        let items = try service.listOpenItemsForPerson(personId: alice.id)
        XCTAssertEqual(items.map(\.text), ["Review deck", "Book offsite"])
        XCTAssertEqual(items.map(\.sourceMeetingId), [meetings[0].id, meetings[0].id])
        XCTAssertTrue(model.reports.visible.isEmpty)
        XCTAssertEqual(model.dataRevision, revision + 1)
    }

    func testRecordingReadsLiveSchemaAndFreezesEachMeeting() throws {
        try skipUnlessBridgeBuilt()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let schema = directory.appendingPathComponent("schema.json")
        let bridge = try Bridge.load()
        let service = try TomService(bridge: bridge, handle: bridge.open(
            path: directory.appendingPathComponent("nitrite").path
        ))
        defer { service.close() }
        let alice = try service.createPerson(draft: PersonDraft(name: "Alice", cadence: .weekly))
        let model = AppModel(bridge: bridge, service: service, scheduler: FakeScheduler())
        for (label, email) in [("Decisions", true), ("Follow-up", false)] {
            let json = """
            {"fields":[{"key":"decisions","label":"\(label)","email":\(email)}]}
            """
            try Data(json.utf8).write(to: schema)
            XCTAssertTrue(try model.recordMeeting(
                personId: alice.id, summary: label, durationText: "", channel: nil,
                notes: MeetingNotes(), occurredAt: Date(), itemTexts: []
            ))
        }
        let meetings = try service.listMeetings(personId: alice.id, offset: 0, limit: 20)
        XCTAssertEqual(Dictionary(uniqueKeysWithValues: meetings.map { ($0.summary, $0.fields) }), [
            "Decisions": [MeetingField(key: "decisions", label: "Decisions", email: true, value: "")],
            "Follow-up": [MeetingField(key: "decisions", label: "Follow-up", email: false, value: "")],
        ])
    }

    /// The record sheet's field list is the schema read when the sheet
    /// opens — the UI's answer to a JSON schema modification is the next
    /// open rendering the modification, never a list cached at launch.
    /// The test stands in for the two opens: read the fields the file
    /// starts as, modify the file (a renamed label, an added field), read
    /// again — the second read carries the modification, key, label, and
    /// email flag together, in the file's order.
    func testRecordFieldsFollowsAJSONSchemaModification() throws {
        try skipUnlessBridgeBuilt()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let schema = directory.appendingPathComponent("schema.json")
        let bridge = try Bridge.load()
        let service = try TomService(bridge: bridge, handle: bridge.open(
            path: directory.appendingPathComponent("nitrite").path
        ))
        defer { service.close() }
        let model = AppModel(bridge: bridge, service: service, scheduler: FakeScheduler())

        try Data(#"{"fields":[{"key":"roses","label":"Roses","email":true},{"key":"thorns","label":"Thorns","email":false}]}"#.utf8).write(to: schema)
        XCTAssertEqual(try model.recordFields(), [
            MeetingField(key: "roses", label: "Roses", email: true, value: ""),
            MeetingField(key: "thorns", label: "Thorns", email: false, value: ""),
        ])

        try Data(#"{"fields":[{"key":"roses","label":"Wins","email":true},{"key":"thorns","label":"Thorns","email":false},{"key":"help","label":"Help wanted","email":false}]}"#.utf8).write(to: schema)
        XCTAssertEqual(try model.recordFields(), [
            MeetingField(key: "roses", label: "Wins", email: true, value: ""),
            MeetingField(key: "thorns", label: "Thorns", email: false, value: ""),
            MeetingField(key: "help", label: "Help wanted", email: false, value: ""),
        ])
    }

    /// The empty-summary refusal: one sentence, no meeting, no revision —
    /// live's guard ran before `createMeeting`, so a refused record writes
    /// nothing and the sheet can stay open on the words.
    func testRecordingWithoutASummaryRefusesAndSaysWhy() throws {
        try skipUnlessBridgeBuilt()
        let (bridge, service) = try TestSupport.makeInMemoryPair()
        defer { service.close() }
        let alice = try service.createPerson(draft: PersonDraft(name: "Alice", cadence: .weekly))
        let model = AppModel(bridge: bridge, service: service, scheduler: FakeScheduler())
        let revision = model.dataRevision

        let recorded = try model.recordMeeting(
            personId: alice.id,
            summary: "  ",
            durationText: "",
            channel: "",
            notes: MeetingNotes(),
            occurredAt: Date(),
            itemTexts: ["Review deck"]
        )

        XCTAssertFalse(recorded)
        XCTAssertEqual(model.lastFormRejection, "A summary is required")
        XCTAssertTrue(model.reports.visible.isEmpty)
        XCTAssertTrue(try service.listMeetings(personId: alice.id, offset: 0, limit: 20).isEmpty)
        XCTAssertEqual(model.dataRevision, revision)
    }

    /// The duration refusal: neither empty nor a whole number, and — in
    /// The old app's order — only reached once the summary has already passed.
    func testRecordingWithANonNumericDurationRefusesAndSaysWhy() throws {
        try skipUnlessBridgeBuilt()
        let (bridge, service) = try TestSupport.makeInMemoryPair()
        defer { service.close() }
        let alice = try service.createPerson(draft: PersonDraft(name: "Alice", cadence: .weekly))
        let model = AppModel(bridge: bridge, service: service, scheduler: FakeScheduler())
        let revision = model.dataRevision

        let recorded = try model.recordMeeting(
            personId: alice.id,
            summary: "Sync",
            durationText: "soon",
            channel: "",
            notes: MeetingNotes(),
            occurredAt: Date(),
            itemTexts: []
        )

        XCTAssertFalse(recorded)
        XCTAssertEqual(model.lastFormRejection, "Duration must be a number")
        XCTAssertTrue(model.reports.visible.isEmpty)
        XCTAssertTrue(try service.listMeetings(personId: alice.id, offset: 0, limit: 20).isEmpty)
        XCTAssertEqual(model.dataRevision, revision)
    }

    // MARK: - The Obsidian export's door

    /// The record door syncs the new meeting to Obsidian right behind the
    /// row — nothing carried as previous, because a record moves no file.
    func testRecordingASyncedMeetingAsksObsidianToSyncIt() throws {
        try skipUnlessBridgeBuilt()
        let (bridge, service) = try TestSupport.makeInMemoryPair()
        defer { service.close() }
        let alice = try service.createPerson(draft: PersonDraft(name: "Alice", cadence: .weekly))
        let sync = FakeObsidianSync()
        let model = AppModel(
            bridge: bridge, service: service, scheduler: FakeScheduler(),
            obsidianSync: sync
        )

        let recorded = try model.recordMeeting(
            personId: alice.id, summary: "Sync", durationText: "30",
            channel: nil, notes: MeetingNotes(), occurredAt: Date(), itemTexts: []
        )

        XCTAssertTrue(recorded)
        let meetings = try service.listMeetings(personId: alice.id, offset: 0, limit: 20)
        XCTAssertEqual(sync.synced, [ObsidianSyncCall(id: meetings[0].id, previous: nil)])
        XCTAssertTrue(model.reports.visible.isEmpty)
    }

    /// The edit door hands the row as it stood over to the export — the
    /// moved-file rule's raw material — after the row has landed.
    func testSavingAMeetingHandsObsidianThePreviousRow() throws {
        try skipUnlessBridgeBuilt()
        let (bridge, service) = try TestSupport.makeInMemoryPair()
        defer { service.close() }
        let alice = try service.createPerson(draft: PersonDraft(name: "Alice", cadence: .weekly))
        let meeting = try service.createMeeting(
            draft: MeetingDraft(personId: alice.id, occurredAt: Date(), summary: "Sync")
        )
        let stored = try service.getMeeting(id: meeting.id)
        let sync = FakeObsidianSync()
        let model = AppModel(
            bridge: bridge, service: service, scheduler: FakeScheduler(),
            obsidianSync: sync
        )

        XCTAssertTrue(try model.saveMeeting(
            id: meeting.id, summary: "Sync", durationText: "", channel: nil,
            notes: MeetingNotes(otherNotes: "Talked through Q4"),
            occurredAt: meeting.occurredAt
        ))
        XCTAssertEqual(sync.synced, [ObsidianSyncCall(id: meeting.id, previous: stored)])
    }

    /// A refused save syncs nothing: the door runs after the guards, so the
    /// vault never sees a meeting that was never written.
    func testARefusedRecordSyncsNothing() throws {
        try skipUnlessBridgeBuilt()
        let (bridge, service) = try TestSupport.makeInMemoryPair()
        defer { service.close() }
        let alice = try service.createPerson(draft: PersonDraft(name: "Alice", cadence: .weekly))
        let sync = FakeObsidianSync()
        let model = AppModel(
            bridge: bridge, service: service, scheduler: FakeScheduler(),
            obsidianSync: sync
        )

        XCTAssertFalse(try model.recordMeeting(
            personId: alice.id, summary: "  ", durationText: "", channel: nil,
            notes: MeetingNotes(), occurredAt: Date(), itemTexts: []
        ))
        XCTAssertTrue(sync.synced.isEmpty)
    }

    /// A failed sync is a published problem and never a failed save: the row
    /// already landed, and a vault that cannot be reached must not un-land
    /// it.
    func testAFailingObsidianSyncPublishesAProblemAndKeepsTheSave() throws {
        try skipUnlessBridgeBuilt()
        let (bridge, service) = try TestSupport.makeInMemoryPair()
        defer { service.close() }
        let alice = try service.createPerson(draft: PersonDraft(name: "Alice", cadence: .weekly))
        let sync = FakeObsidianSync(
            thrown: TomError(message: "The Obsidian folder is no longer there")
        )
        let model = AppModel(
            bridge: bridge, service: service, scheduler: FakeScheduler(),
            obsidianSync: sync
        )

        XCTAssertTrue(try model.recordMeeting(
            personId: alice.id, summary: "Sync", durationText: "", channel: nil,
            notes: MeetingNotes(), occurredAt: Date(), itemTexts: []
        ))
        let meetings = try service.listMeetings(personId: alice.id, offset: 0, limit: 20)
        XCTAssertEqual(meetings.count, 1)
        XCTAssertEqual(
            model.reports.visible.map(\.text),
            ["Obsidian sync: The Obsidian folder is no longer there"]
        )
    }

    /// A delete syncs nothing: the file is the user's to keep, by their own
    /// choice.
    func testDeletingAMeetingSyncsNothing() throws {
        try skipUnlessBridgeBuilt()
        let (bridge, service) = try TestSupport.makeInMemoryPair()
        defer { service.close() }
        let alice = try service.createPerson(draft: PersonDraft(name: "Alice", cadence: .weekly))
        let meeting = try service.createMeeting(
            draft: MeetingDraft(personId: alice.id, occurredAt: Date(), summary: "Sync")
        )
        let sync = FakeObsidianSync()
        let model = AppModel(
            bridge: bridge, service: service, scheduler: FakeScheduler(),
            obsidianSync: sync
        )

        try model.deleteMeeting(id: meeting.id)

        XCTAssertTrue(sync.synced.isEmpty)
        XCTAssertTrue(model.reports.visible.isEmpty)
    }

    // MARK: - Search state (Task 13)

    /// The person, meeting and item all carrying the word, the shape the old app's
    /// search fixture keeps: the snippet is the wire's `<mark>`-wrapped text
    /// exactly as `search_results.json` shows it.
    private func seededSearchShape(_ service: TomService) throws {
        let alice = try service.createPerson(
            draft: PersonDraft(
                name: "Alice", cadence: .weekly, notes: "Follows the revenue pipeline"
            )
        )
        try service.createMeeting(
            draft: MeetingDraft(
                personId: alice.id, occurredAt: Date(), summary: "Coffee chat",
                fields: [MeetingField(key: "other_notes", label: "Other Notes", email: false, value: "Talked about the revenue deck")],
                newActionItems: ["Review revenue deck"]
            )
        )
    }

    /// The query lives on the model, not the view: the old app's search screen stayed
    /// mounted under a pushed person route, so backing out returned to the
    /// SAME query and results — a section switch unmounts the native screen,
    /// and model-held state is what re-renders the same thing on re-entry.
    /// Blank clears, the old app's `_search` verbatim: trim, blank → results nil.
    func testSearchBlankClearsResults() throws {
        try skipUnlessBridgeBuilt()
        let (bridge, service) = try TestSupport.makeInMemoryPair()
        defer { service.close() }
        try seededSearchShape(service)
        let model = AppModel(bridge: bridge, service: service, scheduler: FakeScheduler())

        model.searchQuery = "revenue"
        model.runSearch()
        XCTAssertNotNil(model.searchResults)
        XCTAssertFalse(model.searchResults!.meetings.isEmpty)
        XCTAssertTrue(model.searchResults!.meetings[0].snippet.contains("<mark>revenue</mark>"))

        model.searchQuery = "   "
        model.runSearch()
        XCTAssertNil(model.searchResults)
    }

    /// One query, three kinds of hit — and the item line carries "revenue
    /// deck" in its words, which is what the screen renders with the markers
    /// gone (`Snippet.segments` strips them; raw here still holds them).
    func testSearchFindsAllThreeKinds() throws {
        try skipUnlessBridgeBuilt()
        let (bridge, service) = try TestSupport.makeInMemoryPair()
        defer { service.close() }
        try seededSearchShape(service)
        let model = AppModel(bridge: bridge, service: service, scheduler: FakeScheduler())

        model.searchQuery = "revenue"
        model.runSearch()
        let results = try XCTUnwrap(model.searchResults)
        XCTAssertGreaterThanOrEqual(results.people.count, 1)
        XCTAssertGreaterThanOrEqual(results.meetings.count, 1)
        XCTAssertGreaterThanOrEqual(results.items.count, 1)
        let item = try XCTUnwrap(results.items.first)
        XCTAssertTrue(item.item.text.contains("revenue deck"))
        XCTAssertTrue(item.snippet.contains("revenue"))
    }

    /// A failed fetch shows NOTHING and reports nothing: the old app's `_search`
    /// swallowed the throw into `results = null`, and the run must not
    /// publish either — a search that cannot reach the database is not an
    /// event worth a banner. (`TomService.close()` is idempotent — TomService.swift:32
    /// zeroes the handle — so the defer after an early close is safe.)
    func testSearchFailureShowsNothing() throws {
        try skipUnlessBridgeBuilt()
        let (bridge, service) = try TestSupport.makeInMemoryPair()
        let model = AppModel(bridge: bridge, service: service, scheduler: FakeScheduler())
        let revision = model.dataRevision
        service.close()

        model.searchQuery = "revenue"
        model.runSearch()

        XCTAssertNil(model.searchResults)
        XCTAssertEqual(model.reports.visible.map(\.text), [])
        XCTAssertEqual(model.dataRevision, revision)
    }

    // MARK: - Feeds screen state (Task 14)

    // Task 14 moves the feeds screen's own ⌘R wording and the interval
    // choice's store-first order here. The feeds ⌘R is the old feeds screen's
    // `_refreshFromCommand` ported: NO schedule guard (the buttons on this
    // screen are the manual version of the schedule's attempts and answer
    // even under "never"), a running pass points at the spinners rather than
    // at another screen, and the pass is FORCED — recently-checked is no
    // reason to skip here, so the quiet "nothing was fetched" branch does not
    // exist and an empty attempt list stays silent.

    /// The schedule guard home has is absent here: even a refresher explicitly
    /// unscheduled answers the missing-feed sentence, because on this screen
    /// a manual press works under "never" (the old feeds screen's own comment).
    func testFeedsScreenRefreshWithNoURLFeedSaysThereIsNothingToFetch() async throws {
        try skipUnlessBridgeBuilt()
        let (bridge, service) = try TestSupport.makeInMemoryPair()
        defer { service.close() }
        let model = AppModel(bridge: bridge, service: service, scheduler: FakeScheduler())
        model.refresher.setPolicy(FeedRefreshPolicy(interval: nil))
        await model.refreshFeedsFromFeeds()
        XCTAssertEqual(
            model.reports.visible.map(\.text),
            ["No URL feed is stored, so there is nothing to fetch"]
        )
    }

    /// A second press while a pass is in flight points at the spinners on
    /// THIS screen (home sends the reader elsewhere — there is nowhere else
    /// to send someone already here), and the first pass's own line lands
    /// afterwards, in order.
    func testFeedsScreenRefreshWhileAPassRunsSaysTheSpinnersSayWhich() async throws {
        try skipUnlessBridgeBuilt()
        let (bridge, service) = try TestSupport.makeInMemoryPair()
        defer { service.close() }
        let url = "https://feeds.test/work.ics"
        _ = try service.syncFeed(
            label: "Work", kind: .url, source: url,
            icsText: icsDoc(uid: "r@feeds", summary: "1:1 Alice",
                           start: utcDate(year: 2027, month: 6, day: 1, hour: 9)),
            etag: nil
        )
        let gate = Gate()
        let fetcher = FakeFetcher()
        await fetcher.offer(.result(.notModified), for: url, gate: gate)
        let model = AppModel(
            bridge: bridge, service: service, scheduler: FakeScheduler(), fetcher: fetcher
        )

        let pass = Task { await model.refreshFeedsFromFeeds() }
        try await fetcher.waitedUntilAtLeast(1)
        await model.refreshFeedsFromFeeds()
        XCTAssertEqual(
            model.reports.visible.map(\.text),
            ["Already fetching — the spinners say which"]
        )
        await gate.openNow()
        await pass.value
        XCTAssertEqual(
            model.reports.visible.map(\.text),
            [
                "Already fetching — the spinners say which",
                "Work: up to date",
            ]
        )
    }

    /// The feeds pass is FORCED: a feed checked this very moment is a feed
    /// the home pass would skip into its "nothing was fetched" quiet, while
    /// this one fetches it anyway — the fake's queued answer is consumed and
    /// its line reported. Unforced the attempt list would be empty and this
    /// screen's empty-attempts rule silent, so an empty report here is the
    /// tell that force was forgotten.
    func testFeedsScreenRefreshForcesEvenRecentlyCheckedFeeds() async throws {
        try skipUnlessBridgeBuilt()
        let (bridge, service) = try TestSupport.makeInMemoryPair()
        defer { service.close() }
        let url = "https://feeds.test/work.ics"
        let stored = try service.syncFeed(
            label: "Work", kind: .url, source: url,
            icsText: icsDoc(uid: "f@feeds", summary: "1:1 Alice",
                           start: utcDate(year: 2027, month: 6, day: 1, hour: 9)),
            etag: nil
        )
        try service.markFeedChecked(id: stored.feedId, at: Date())
        let fetcher = FakeFetcher()
        await fetcher.offer(.result(.notModified), for: url)
        let model = AppModel(
            bridge: bridge, service: service, scheduler: FakeScheduler(), fetcher: fetcher
        )
        await model.refreshFeedsFromFeeds()
        XCTAssertEqual(
            model.reports.visible.map(\.text),
            ["Work: up to date"]
        )
    }

    /// The interval choice goes through the real store FIRST and re-arms the
    /// schedule through the injected recorder — the plan's "policy swap is
    /// live without relaunch" lands here, not in XCUITest, because a UI test
    /// process cannot read `refresher.policy` (the ledger's Task 14 ruling).
    /// 360 minutes arms the fixed startup delay and the 21,600-second repeat,
    /// and the notifier's sixty-second tick rides the same schedule, and it
    /// says nothing on the way.
    func testChoosingAnIntervalStoresItAndReArmsTheSchedule() throws {
        try skipUnlessBridgeBuilt()
        let (bridge, service) = try TestSupport.makeInMemoryPair()
        defer { service.close() }
        let scheduler = FakeScheduler()
        let model = AppModel(bridge: bridge, service: service, scheduler: scheduler)

        XCTAssertTrue(model.chooseFeedInterval(minutes: 360))

        XCTAssertEqual(try service.feedRefreshMinutes(), 360)
        XCTAssertEqual(model.refresher.policy.storedMinutes, 360)
        XCTAssertEqual(scheduler.scheduled.map(\.interval), [4, 21_600, 60])
        XCTAssertEqual(scheduler.scheduled.map(\.repeats), [false, true, true])
        XCTAssertTrue(model.reports.visible.isEmpty)
    }

    /// "Never" is a stored CHOICE — the nil is written, not left absent —
    /// and the schedule stops: an earlier schedulable number is gone, and
    /// the live policy answers unscheduled.
    func testChoosingNeverStoresTheChosenNilAndStopsTheSchedule() throws {
        try skipUnlessBridgeBuilt()
        let (bridge, service) = try TestSupport.makeInMemoryPair()
        defer { service.close() }
        try service.setFeedRefreshMinutes(minutes: 30)
        let scheduler = FakeScheduler()
        let model = AppModel(bridge: bridge, service: service, scheduler: scheduler)

        XCTAssertTrue(model.chooseFeedInterval(minutes: nil))

        XCTAssertNil(try service.feedRefreshMinutes())
        XCTAssertFalse(model.refresher.policy.scheduled)
    }

    /// A refused interval (0 is below the core's floor) publishes the core's
    /// own sentence verbatim, and NOTHING else moves: the store keeps its
    /// number, the policy keeps its interval, the scheduler was never touched
    /// — the old app's `_chooseMinutes` only re-armed after the store accepted. The
    /// sentence is the WHOLE `err` envelope text: the hand-written wire says
    /// the message is `TomError`'s Display, "written to be shown to the
    /// user" (dispatch.rs), and Validation's Display is deliberately
    /// category-prefixed (the core leaves only Restore and Io bare).
    func testChoosingARefusedIntervalReportsTheCoreSentenceAndKeepsEverything() throws {
        try skipUnlessBridgeBuilt()
        let (bridge, service) = try TestSupport.makeInMemoryPair()
        defer { service.close() }
        try service.setFeedRefreshMinutes(minutes: 30)
        let scheduler = FakeScheduler()
        let model = AppModel(bridge: bridge, service: service, scheduler: scheduler)

        XCTAssertFalse(model.chooseFeedInterval(minutes: 0))

        XCTAssertEqual(
            model.reports.visible.map(\.text),
            ["validation error: a check interval must be between 1 minute and 7 days, or never"]
        )
        XCTAssertEqual(try service.feedRefreshMinutes(), 30)
        XCTAssertEqual(model.refresher.policy.storedMinutes, 30)
        XCTAssertTrue(scheduler.scheduled.isEmpty)
    }

    // MARK: - Report kinds (Task 15)

    // The old app kept two snackbars: `_report` said ordinary things in grey and
    // `showProblem`/`showError` said failures in red (the old shared helpers).
    // The branches above already pin WHICH sentence appears at each site;
    // what the UI tests cannot pin is the color — red-versus-grey is
    // invisible to the accessibility runner — so the KIND each sentence
    // publishes as is pinned here, one branch at a time, per the brief's
    // classification table.

    /// A failed home pass publishes its joined line as a PROBLEM — the old app's
    /// `showProblem` — while the guards above it answer ordinary (pinned by
    /// the next test).
    func testFailedHomePassPublishesAProblemNotAnOrdinaryReport() async throws {
        try skipUnlessBridgeBuilt()
        let (bridge, service) = try TestSupport.makeInMemoryPair()
        defer { service.close() }
        let url = "https://feeds.test/a.ics"
        _ = try service.syncFeed(
            label: "A", kind: .url, source: url,
            icsText: icsDoc(uid: "k1@home", summary: "1:1",
                           start: utcDate(year: 2027, month: 6, day: 1)),
            etag: nil
        )
        let fetcher = FakeFetcher()
        await fetcher.offer(.fail(FeedFetchError(url: url, status: 500)), for: url)
        let model = AppModel(
            bridge: bridge, service: service, scheduler: FakeScheduler(), fetcher: fetcher
        )
        await model.refreshFeedsFromHome()
        XCTAssertEqual(model.reports.visible.count, 1)
        XCTAssertTrue(model.reports.visible[0].problem)
    }

    /// The refusal sentences stay ordinary: every `_refreshFeeds` guard
    /// answered the old app's `_report`, not `showProblem` — "there is no schedule"
    /// is a fact about a switch, not a failure.
    func testHomeGuardSentencesStayOrdinaryKind() async throws {
        try skipUnlessBridgeBuilt()
        let (bridge, service) = try TestSupport.makeInMemoryPair()
        defer { service.close() }
        let model = AppModel(bridge: bridge, service: service, scheduler: FakeScheduler())
        model.refresher.setPolicy(FeedRefreshPolicy(interval: nil))
        await model.refreshFeedsFromHome()
        XCTAssertEqual(model.reports.visible.count, 1)
        XCTAssertFalse(model.reports.visible[0].problem)
    }

    /// "Nothing was fetched — see the card on this screen" points at a red
    /// card: the old app wrote it through `showProblem` (the old home screen), so
    /// the sentence is problem-kind like the card it names.
    func testNothingWasFetchedHomeLineIsAProblem() async throws {
        try skipUnlessBridgeBuilt()
        let (bridge, service) = try TestSupport.makeInMemoryPair()
        defer { service.close() }
        let stored = try service.syncFeed(
            label: "Work", kind: .url, source: "https://feeds.test/work.ics",
            icsText: icsDoc(uid: "k2@home", summary: "1:1 Alice",
                           start: utcDate(year: 2027, month: 6, day: 1, hour: 9)),
            etag: nil
        )
        try service.markFeedChecked(id: stored.feedId, at: Date())
        let model = AppModel(
            bridge: bridge, service: service, scheduler: FakeScheduler(), fetcher: FakeFetcher()
        )
        await model.refreshFeedsFromHome()
        XCTAssertEqual(model.reports.visible.count, 1)
        XCTAssertEqual(
            model.reports.visible[0].text,
            "Nothing was fetched — see the card on this screen"
        )
        XCTAssertTrue(model.reports.visible[0].problem)
    }

    /// The feeds screen's failed join is the same red join the old app's
    /// `_refreshAll` published through `showProblem`.
    func testFeedsScreenFailedJoinIsAProblem() async throws {
        try skipUnlessBridgeBuilt()
        let (bridge, service) = try TestSupport.makeInMemoryPair()
        defer { service.close() }
        let url = "https://feeds.test/a.ics"
        _ = try service.syncFeed(
            label: "A", kind: .url, source: url,
            icsText: icsDoc(uid: "k3@feeds", summary: "1:1",
                           start: utcDate(year: 2027, month: 6, day: 1)),
            etag: nil
        )
        let fetcher = FakeFetcher()
        await fetcher.offer(.fail(FeedFetchError(url: url, status: 503)), for: url)
        let model = AppModel(
            bridge: bridge, service: service, scheduler: FakeScheduler(), fetcher: fetcher
        )
        await model.refreshFeedsFromFeeds()
        XCTAssertEqual(model.reports.visible.count, 1)
        XCTAssertTrue(model.reports.visible[0].problem)
    }

    /// The interval refusal is the old app's `_chooseMinutes` `showError` — red —
    /// and its sentence is the core's own (pinned verbatim above); this adds
    /// the color that sentence carries.
    func testRefusedIntervalPublishesTheCoreSentenceAsAProblem() throws {
        try skipUnlessBridgeBuilt()
        let (bridge, service) = try TestSupport.makeInMemoryPair()
        defer { service.close() }
        let model = AppModel(bridge: bridge, service: service, scheduler: FakeScheduler())

        XCTAssertFalse(model.chooseFeedInterval(minutes: 0))

        XCTAssertEqual(model.reports.visible.count, 1)
        XCTAssertTrue(model.reports.visible[0].problem)
    }

    /// `refreshAll()` is the toolbar button's method — the old app's `_refreshAll`
    /// called straight from the button, guards and all its joins living in
    /// AppModel so the ⌘R handler can delegate to it. A failed join here is
    /// the same red sentence the command path publishes.
    func testRefreshAllJoinsFailedLinesAsAProblem() async throws {
        try skipUnlessBridgeBuilt()
        let (bridge, service) = try TestSupport.makeInMemoryPair()
        defer { service.close() }
        let url = "https://feeds.test/a.ics"
        _ = try service.syncFeed(
            label: "A", kind: .url, source: url,
            icsText: icsDoc(uid: "k4@all", summary: "1:1",
                           start: utcDate(year: 2027, month: 6, day: 1)),
            etag: nil
        )
        let fetcher = FakeFetcher()
        await fetcher.offer(.fail(FeedFetchError(url: url, status: 500)), for: url)
        let model = AppModel(
            bridge: bridge, service: service, scheduler: FakeScheduler(), fetcher: fetcher
        )
        await model.refreshAll()
        XCTAssertEqual(model.reports.visible.count, 1)
        XCTAssertTrue(model.reports.visible[0].problem)
        XCTAssertTrue(model.reports.visible[0].text.contains("responded with HTTP 500"))
    }

    /// The same button's happy path is an ordinary report — the toolbar
    /// button and the ⌘R handler share the body, so they must share the
    /// kind too.
    func testRefreshAllReportsASuccessfulPassAsAnOrdinaryReport() async throws {
        try skipUnlessBridgeBuilt()
        let (bridge, service) = try TestSupport.makeInMemoryPair()
        defer { service.close() }
        let url = "https://feeds.test/work.ics"
        _ = try service.syncFeed(
            label: "Work", kind: .url, source: url,
            icsText: icsDoc(uid: "k5@all", summary: "1:1 Alice",
                           start: utcDate(year: 2027, month: 6, day: 1, hour: 9)),
            etag: nil
        )
        let fetcher = FakeFetcher()
        await fetcher.offer(.result(.notModified), for: url)
        let model = AppModel(
            bridge: bridge, service: service, scheduler: FakeScheduler(), fetcher: fetcher
        )
        await model.refreshAll()
        XCTAssertEqual(
            model.reports.visible.map(\.text),
            ["Work: up to date"]
        )
        XCTAssertFalse(model.reports.visible[0].problem)
    }

    /// A per-feed button press publishes the attempt's own line, RED when
    /// the fetch failed — the old app's `_refreshFeed` branched red-versus-plain on
    /// the attempt, and that branch is view logic with a decision in it, so
    /// it lives in AppModel where it can be pinned.
    func testRefreshOneFeedFromFeedsMarksAFailedAttemptAProblem() async throws {
        try skipUnlessBridgeBuilt()
        let (bridge, service) = try TestSupport.makeInMemoryPair()
        defer { service.close() }
        let url = "https://feeds.test/work.ics"
        _ = try service.syncFeed(
            label: "Work", kind: .url, source: url,
            icsText: icsDoc(uid: "k6@one", summary: "1:1",
                           start: utcDate(year: 2027, month: 6, day: 1)),
            etag: nil
        )
        let feed = try service.listFeeds()[0]
        let fetcher = FakeFetcher()
        await fetcher.offer(.fail(FeedFetchError(url: url, status: 500)), for: url)
        let model = AppModel(
            bridge: bridge, service: service, scheduler: FakeScheduler(), fetcher: fetcher
        )
        await model.refreshOneFeedFromFeeds(feed)
        XCTAssertEqual(model.reports.visible.count, 1)
        XCTAssertTrue(model.reports.visible[0].problem)
        XCTAssertTrue(model.reports.visible[0].text.contains("responded with HTTP 500"))
    }

    /// The success side of the same branch: "up to date" is ordinary.
    func testRefreshOneFeedFromFeedsReportsASuccessfulAttemptAsOrdinary() async throws {
        try skipUnlessBridgeBuilt()
        let (bridge, service) = try TestSupport.makeInMemoryPair()
        defer { service.close() }
        let url = "https://feeds.test/work.ics"
        _ = try service.syncFeed(
            label: "Work", kind: .url, source: url,
            icsText: icsDoc(uid: "k7@one", summary: "1:1",
                           start: utcDate(year: 2027, month: 6, day: 1)),
            etag: nil
        )
        let feed = try service.listFeeds()[0]
        let fetcher = FakeFetcher()
        await fetcher.offer(.result(.notModified), for: url)
        let model = AppModel(
            bridge: bridge, service: service, scheduler: FakeScheduler(), fetcher: fetcher
        )
        await model.refreshOneFeedFromFeeds(feed)
        XCTAssertEqual(
            model.reports.visible.map(\.text),
            ["Work: up to date"]
        )
        XCTAssertFalse(model.reports.visible[0].problem)
    }

    /// The schedule door's one move: from any section, "Schedule new 1:1"
    /// selects Calendar and raises the one-shot add-event request.
    func testScheduleNew1on1SelectsCalendarAndRaisesRequest() throws {
        try skipUnlessBridgeBuilt()
        let (bridge, service) = try TestSupport.makeInMemoryPair()
        defer { service.close() }
        let model = AppModel(bridge: bridge, service: service, scheduler: FakeScheduler())
        model.selection = .people

        model.scheduleNew1on1()

        XCTAssertEqual(model.selection, .calendar)
        XCTAssertNotNil(model.addEventRequest)
    }

    /// A detail sheet of the current section carries a draft; a schedule
    /// raised while one is up defers its navigation, so the sheet — and the
    /// draft in it — is not unmounted away, and the deferred navigation lands
    /// with the request still standing when the last sheet closes.
    func testScheduleNew1on1DefersNavigationWhileADetailSheetIsUp() throws {
        try skipUnlessBridgeBuilt()
        let (bridge, service) = try TestSupport.makeInMemoryPair()
        defer { service.close() }
        let model = AppModel(bridge: bridge, service: service, scheduler: FakeScheduler())
        model.selection = .people

        model.setDetailSheetPresented(true) // the record sheet is up
        model.scheduleNew1on1()

        XCTAssertEqual(model.selection, .people, "the navigation was not deferred")
        XCTAssertNotNil(model.addEventRequest, "the request was not raised")

        model.setDetailSheetPresented(false) // the sheet dismissed

        XCTAssertEqual(model.selection, .calendar, "the deferred navigation did not land")
        XCTAssertNotNil(model.addEventRequest, "the request did not stand through the deferral")
    }

    /// The request is a trigger, not state: consuming hands the day over
    /// once, and a second consume finds nothing.
    func testConsumeAddEventRequestClears() throws {
        try skipUnlessBridgeBuilt()
        let (bridge, service) = try TestSupport.makeInMemoryPair()
        defer { service.close() }
        let model = AppModel(bridge: bridge, service: service, scheduler: FakeScheduler())
        model.scheduleNew1on1()

        XCTAssertNotNil(model.consumeAddEventRequest())
        XCTAssertNil(model.consumeAddEventRequest())
        XCTAssertNil(model.addEventRequest)
    }
}
